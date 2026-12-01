//! Screen brightness for the OSD (AGS `service/Osd.ts`), which Quickshell
//! doesn't provide.
//!
//! - Device: the first `/sys/class/backlight/*` (by name) whose
//!   `max_brightness` is above 0 (`HF_SHELL_BACKLIGHT_DIR` overrides the
//!   directory, for tests).
//! - Scans and reads run off the runtime thread; wake-ups coalesce.
//! - Changes come from inotify on the device's directory (the kernel
//!   notifies `actual_brightness` on every change and a write notifies
//!   `brightness`), not from polling (AGS polled every 250 ms).
//! - Hotplug: inotify on the class directory (enough for a plain directory)
//!   and kernel uevents for `SUBSYSTEM=backlight` (sysfs doesn't report new
//!   class links to inotify, e.g. a GPU driver loading after the shell).
//!   AGS found its device once and kept it forever.
//! - The first reading of a device is its baseline; after that a change
//!   above 0.5 % is published (`osd.brightness`).

use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::path::{Path, PathBuf};

use notify::{RecursiveMode, Watcher};
use tokio::io::unix::AsyncFd;
use tokio::sync::{broadcast, mpsc, watch};

const DEFAULT_DIR: &str = "/sys/class/backlight";
const THRESHOLD: f64 = 0.005;

pub fn dir_from_env() -> PathBuf {
    std::env::var_os("HF_SHELL_BACKLIGHT_DIR")
        .filter(|d| !d.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(DEFAULT_DIR))
}

fn read_number(path: &Path) -> Option<f64> {
    std::fs::read_to_string(path).ok()?.trim().parse().ok()
}

/// The first device by name with a positive maximum.
pub fn pick_device(dir: &Path) -> Option<PathBuf> {
    let mut names: Vec<PathBuf> = std::fs::read_dir(dir)
        .ok()?
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .collect();
    names.sort();
    names
        .into_iter()
        .find(|dev| read_number(&dev.join("max_brightness")).is_some_and(|max| max > 0.0))
}

/// Brightness as a fraction of the maximum, clamped to 0..1.
pub fn read_level(device: &Path) -> Option<f64> {
    let max = read_number(&device.join("max_brightness")).filter(|m| *m > 0.0)?;
    let current = read_number(&device.join("brightness"))?;
    Some((current / max).clamp(0.0, 1.0))
}

/// The baseline rule: what to show for a reading, if anything.
#[derive(Debug, Default)]
pub struct Baseline {
    device: Option<PathBuf>,
    last: Option<f64>,
}

impl Baseline {
    pub fn observe(&mut self, device: Option<&Path>, level: Option<f64>) -> Option<f64> {
        if self.device.as_deref() != device {
            self.device = device.map(Path::to_path_buf);
            self.last = level;
            return None;
        }
        let level = level?;
        let changed = self
            .last
            .is_some_and(|last| (level - last).abs() > THRESHOLD);
        self.last = Some(level);
        changed.then_some(level)
    }
}

/// What a kernel uevent (`ACTION=…\0SUBSYSTEM=…\0…`) means for us: `None`
/// if it isn't about a backlight device; `Some(true)` for add/remove/move
/// (the device watch is registered again, with a new baseline);
/// `Some(false)` otherwise, e.g. `change`, which the backlight core emits on
/// every brightness change: only a re-read, so that change is still shown.
pub fn uevent_wake(message: &[u8]) -> Option<bool> {
    let mut backlight = false;
    let mut topology = false;
    for field in message.split(|b| *b == 0) {
        match field {
            b"SUBSYSTEM=backlight" => backlight = true,
            b"ACTION=add" | b"ACTION=remove" | b"ACTION=move" => topology = true,
            _ => {}
        }
    }
    backlight.then_some(topology)
}

/// The service: the device in use (name) and brightness changes.
pub struct Backlight {
    device: watch::Sender<Option<String>>,
    changes: broadcast::Sender<f64>,
}

impl Default for Backlight {
    fn default() -> Self {
        Self {
            device: watch::Sender::new(None),
            changes: broadcast::channel(16).0,
        }
    }
}

impl Backlight {
    pub fn device(&self) -> Option<String> {
        self.device.borrow().clone()
    }

    pub fn subscribe(&self) -> broadcast::Receiver<f64> {
        self.changes.subscribe()
    }

    pub async fn run(&self, dir: PathBuf) {
        // Wake-ups: `true` when the class directory's entries changed (a
        // device added, removed or re-created), which needs the device watch
        // registered again: inotify drops a watch whose inode went away.
        let (tx, mut rx) = mpsc::unbounded_channel::<bool>();
        let watch_tx = tx.clone();
        let class_dir = dir.clone();
        let mut watcher = match notify::recommended_watcher(
            move |event: notify::Result<notify::Event>| {
                use notify::event::{AccessKind, AccessMode, EventKind};
                let Ok(event) = event else { return };
                // Our own reads produce access events; only react to changes.
                if matches!(event.kind, EventKind::Access(kind) if kind != AccessKind::Close(AccessMode::Write))
                {
                    return;
                }
                let entries = event
                    .paths
                    .iter()
                    .any(|p| p.parent() == Some(class_dir.as_path()));
                let _ = watch_tx.send(entries || matches!(event.kind, EventKind::Remove(_)));
            },
        ) {
            Ok(watcher) => Some(watcher),
            Err(err) => {
                tracing::warn!(%err, "backlight: no inotify; brightness changes are not shown");
                None
            }
        };
        if let Some(w) = watcher.as_mut()
            && let Err(err) = w.watch(&dir, RecursiveMode::NonRecursive)
        {
            tracing::info!(%err, dir = %dir.display(), "backlight: not watching the class directory");
        }
        tokio::spawn(uevents(tx));

        let mut baseline = Baseline::default();
        // The device whose watch is installed (only after it succeeded).
        let mut watched: Option<PathBuf> = None;
        let mut published: Option<Option<String>> = None;
        let mut rewatch = true;
        loop {
            // Directory and file reads off the runtime thread (an override
            // may point anywhere); wake-ups meanwhile coalesce into one scan.
            let scan_dir = dir.clone();
            let Ok((device, level)) = tokio::task::spawn_blocking(move || {
                let device = pick_device(&scan_dir);
                let level = device.as_deref().and_then(read_level);
                (device, level)
            })
            .await
            else {
                return;
            };
            if device != watched || rewatch {
                if let Some(w) = watcher.as_mut() {
                    if let Some(old) = watched.take() {
                        let _ = w.unwatch(&old);
                    }
                    if let Some(new) = &device {
                        match w.watch(new, RecursiveMode::NonRecursive) {
                            Ok(()) => watched = Some(new.clone()),
                            Err(err) => {
                                tracing::warn!(%err, device = %new.display(), "backlight: not watching the device; retrying on the next event")
                            }
                        }
                    }
                }
                // A re-created device (same name, new inode) is a new device.
                if rewatch {
                    baseline = Baseline::default();
                }
            }
            if let Some(level) = baseline.observe(device.as_deref(), level) {
                let _ = self.changes.send(level);
            }
            // Published after its baseline: once `status` names a device,
            // its next change is shown.
            let name = device
                .as_deref()
                .and_then(Path::file_name)
                .map(|n| n.to_string_lossy().into_owned());
            if published.as_ref() != Some(&name) {
                tracing::info!(device = ?name, "backlight device");
                self.device.send_replace(name.clone());
                published = Some(name);
            }
            // A failed watch is retried on the next wake-up.
            rewatch = device.is_some() && watched.is_none();
            match rx.recv().await {
                Some(entries) => rewatch |= entries,
                None => return,
            }
            while let Ok(entries) = rx.try_recv() {
                rewatch |= entries;
            }
        }
    }
}

/// Kernel uevents for backlight devices, as wake-ups. Without the socket
/// (e.g. a sandbox), hotplug relies on inotify alone.
async fn uevents(tx: mpsc::UnboundedSender<bool>) {
    let fd = match uevent_socket() {
        Ok(fd) => fd,
        Err(err) => {
            tracing::info!(%err, "backlight: no uevent socket; hotplug via inotify only");
            return;
        }
    };
    // SAFETY: the OwnedFd moves into the AsyncFd, which keeps it open and
    // returns the same descriptor for its whole lifetime.
    let fd = match unsafe { AsyncFd::register(fd) } {
        Ok(fd) => fd,
        Err(_) => {
            tracing::info!("backlight: uevent socket not pollable");
            return;
        }
    };
    let mut buf = vec![0u8; 8192];
    loop {
        let Ok(mut guard) = fd.readable().await else {
            return;
        };
        // SAFETY: recv into an owned buffer of the given length.
        let n = unsafe {
            libc::recv(
                guard.get_inner().as_raw_fd(),
                buf.as_mut_ptr().cast(),
                buf.len(),
                0,
            )
        };
        if n < 0 {
            let err = std::io::Error::last_os_error();
            if err.kind() == std::io::ErrorKind::WouldBlock {
                guard.clear_ready();
                continue;
            }
            tracing::info!(%err, "backlight: uevent socket failed");
            return;
        }
        if let Some(rewatch) = uevent_wake(&buf[..n as usize])
            && tx.send(rewatch).is_err()
        {
            return;
        }
    }
}

fn uevent_socket() -> std::io::Result<OwnedFd> {
    // SAFETY: plain socket(2)/bind(2) calls; the fd is owned right away.
    unsafe {
        let raw = libc::socket(
            libc::AF_NETLINK,
            libc::SOCK_DGRAM | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK,
            libc::NETLINK_KOBJECT_UEVENT,
        );
        if raw < 0 {
            return Err(std::io::Error::last_os_error());
        }
        let fd = OwnedFd::from_raw_fd(raw);
        let mut addr: libc::sockaddr_nl = std::mem::zeroed();
        addr.nl_family = libc::AF_NETLINK as libc::sa_family_t;
        addr.nl_groups = 1; // kernel uevents
        let rc = libc::bind(
            fd.as_raw_fd(),
            (&addr as *const libc::sockaddr_nl).cast(),
            std::mem::size_of::<libc::sockaddr_nl>() as libc::socklen_t,
        );
        if rc < 0 {
            return Err(std::io::Error::last_os_error());
        }
        Ok(fd)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn device(dir: &Path, name: &str, max: &str, current: &str) -> PathBuf {
        let dev = dir.join(name);
        std::fs::create_dir_all(&dev).unwrap();
        std::fs::write(dev.join("max_brightness"), max).unwrap();
        std::fs::write(dev.join("brightness"), current).unwrap();
        dev
    }

    #[test]
    fn picks_the_first_device_by_name_with_a_maximum() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(pick_device(dir.path()), None);
        device(dir.path(), "c_panel", "100", "10");
        device(dir.path(), "a_zero", "0", "0");
        let b = device(dir.path(), "b_panel", "200", "50\n");
        assert_eq!(pick_device(dir.path()), Some(b.clone()));
        assert_eq!(read_level(&b), Some(0.25));
        assert_eq!(pick_device(&dir.path().join("missing")), None);
    }

    #[test]
    fn levels_are_clamped_and_need_numbers() {
        let dir = tempfile::tempdir().unwrap();
        let over = device(dir.path(), "over", "100", "150");
        assert_eq!(read_level(&over), Some(1.0));
        let junk = device(dir.path(), "junk", "100", "x");
        assert_eq!(read_level(&junk), None);
    }

    #[test]
    fn the_first_reading_is_a_baseline_then_changes_over_half_a_percent() {
        let a = Path::new("/a");
        let mut b = Baseline::default();
        assert_eq!(b.observe(Some(a), Some(0.5)), None);
        assert_eq!(b.observe(Some(a), Some(0.504)), None);
        assert_eq!(b.observe(Some(a), Some(0.7)), Some(0.7));
        assert_eq!(b.observe(Some(a), Some(0.7)), None);
        // An unreadable value doesn't move the baseline.
        assert_eq!(b.observe(Some(a), None), None);
        assert_eq!(b.observe(Some(a), Some(0.8)), Some(0.8));
    }

    #[test]
    fn a_new_device_starts_a_new_baseline() {
        let mut b = Baseline::default();
        assert_eq!(b.observe(Some(Path::new("/a")), Some(0.5)), None);
        assert_eq!(b.observe(Some(Path::new("/b")), Some(0.9)), None);
        assert_eq!(b.observe(None, None), None);
        assert_eq!(b.observe(Some(Path::new("/b")), Some(0.1)), None);
        assert_eq!(b.observe(Some(Path::new("/b")), Some(0.2)), Some(0.2));
        // Unreadable at first: the first value read is the baseline.
        assert_eq!(b.observe(Some(Path::new("/c")), None), None);
        assert_eq!(b.observe(Some(Path::new("/c")), Some(0.6)), None);
        assert_eq!(b.observe(Some(Path::new("/c")), Some(0.9)), Some(0.9));
    }

    #[test]
    fn classifies_backlight_uevents() {
        let msg = |action: &str, subsystem: &str| {
            format!(
                "{action}@/devices/x/backlight/intel_backlight\0ACTION={action}\0SUBSYSTEM={subsystem}\0"
            )
        };
        // Topology: the device watch is registered again.
        for action in ["add", "remove", "move"] {
            assert_eq!(
                uevent_wake(msg(action, "backlight").as_bytes()),
                Some(true),
                "{action}"
            );
        }
        // A brightness change (sysfs or hotkey): only a re-read, so the
        // baseline stays and the change is shown.
        assert_eq!(
            uevent_wake(msg("change", "backlight").as_bytes()),
            Some(false)
        );
        assert_eq!(uevent_wake(msg("add", "drm").as_bytes()), None);
        assert_eq!(
            uevent_wake(b"add@/devices/x\0ACTION=add\0SUBSYSTEM=drm\0DEVNAME=backlight\0"),
            None
        );
    }

    #[tokio::test]
    async fn publishes_changes_of_a_hotplugged_device() {
        let dir = tempfile::tempdir().unwrap();
        let service = std::sync::Arc::new(Backlight::default());
        let mut changes = service.subscribe();
        let run = service.clone();
        let path = dir.path().to_path_buf();
        tokio::spawn(async move { run.run(path).await });
        // Appears complete, as a sysfs device does (built aside, moved in).
        let staging = tempfile::tempdir_in(dir.path().parent().unwrap()).unwrap();
        let built = device(staging.path(), "panel", "100", "40");
        let dev = dir.path().join("panel");
        std::fs::rename(&built, &dev).unwrap();
        for _ in 0..200 {
            if service.device().is_some() {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        assert_eq!(service.device().as_deref(), Some("panel"));
        std::fs::write(dev.join("brightness"), "60").unwrap();
        let level = tokio::time::timeout(std::time::Duration::from_secs(5), changes.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(level, 0.6);
    }

    #[tokio::test]
    async fn a_device_recreated_under_the_same_name_is_watched_again() {
        let dir = tempfile::tempdir().unwrap();
        let staging = tempfile::tempdir_in(dir.path().parent().unwrap()).unwrap();
        let first = device(staging.path(), "panel", "100", "40");
        let dev = dir.path().join("panel");
        std::fs::rename(&first, &dev).unwrap();
        let service = std::sync::Arc::new(Backlight::default());
        let mut changes = service.subscribe();
        let run = service.clone();
        let path = dir.path().to_path_buf();
        tokio::spawn(async move { run.run(path).await });
        wait_device(&service, Some("panel")).await;
        // Gone and back under the same name (a new inode) before a rescan.
        std::fs::remove_dir_all(&dev).unwrap();
        let second = device(staging.path(), "panel", "100", "30");
        std::fs::rename(&second, &dev).unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        std::fs::write(dev.join("brightness"), "80").unwrap();
        let level = tokio::time::timeout(std::time::Duration::from_secs(5), changes.recv())
            .await
            .expect("changes of the recreated device are seen")
            .unwrap();
        // The recreated device starts a new baseline (30 isn't shown).
        assert_eq!(level, 0.8);
    }

    async fn wait_device(service: &Backlight, want: Option<&str>) {
        for _ in 0..300 {
            if service.device().as_deref() == want {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        panic!("device is {:?}, want {want:?}", service.device());
    }
}
