//! PipeWire device profiles, which `Quickshell.Services.Pipewire` does not
//! expose (it has nodes, not devices). The service runs `pw-dump --monitor`
//! (one long-lived process in the backend, restarted with backoff when it
//! exits or is missing), keeps the `Audio/Device` objects and publishes them
//! as one small topic. Switching a profile runs
//! `pw-cli set-param <device> Profile '{ index: N, save: true }'`.
//!
//! The profile rules ported from the AGS shell live here (unit-tested):
//! the sound panel offers a device's available profiles, best priority
//! first; the bluetooth panel offers a headset's A2DP/HFP/HSP profiles,
//! available ones first, as "Music: …" / "Handsfree: …".

use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;
use tokio::io::AsyncReadExt;
use tokio::process::Command;
use tokio::sync::watch;

const MIN_BACKOFF: Duration = Duration::from_millis(500);
const MAX_BACKOFF: Duration = Duration::from_secs(30);

/// One profile as a panel offers it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ProfileView {
    pub index: i64,
    pub label: String,
    pub available: bool,
}

/// One PipeWire audio device (a sound card, a Bluetooth headset).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DeviceView {
    /// PipeWire object id; nodes refer to it as `device.id`.
    pub id: u32,
    pub name: String,
    pub description: String,
    /// `api.bluez5.address` (upper case) for Bluetooth devices.
    pub bluez_address: Option<String>,
    /// Index of the active profile.
    pub active: Option<i64>,
    /// Sound panel: available profiles, highest priority first.
    pub profiles: Vec<ProfileView>,
    /// Bluetooth panel: headset profiles, available ones first.
    pub headset_profiles: Vec<ProfileView>,
}

/// `state.audio.devices`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct DevicesView {
    /// `pw-dump` is running (PipeWire reachable).
    pub connected: bool,
    /// Sorted by id.
    pub devices: Vec<DeviceView>,
}

#[derive(Debug, Clone, PartialEq)]
struct Profile {
    index: i64,
    name: String,
    description: String,
    /// "yes" | "no" | "unknown".
    available: String,
    priority: i64,
}

impl Profile {
    fn from_json(v: &Value) -> Option<Self> {
        Some(Self {
            index: v.get("index")?.as_i64()?,
            name: v
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned(),
            description: v
                .get("description")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned(),
            available: v
                .get("available")
                .and_then(Value::as_str)
                .unwrap_or("unknown")
                .to_owned(),
            priority: v.get("priority").and_then(Value::as_i64).unwrap_or(0),
        })
    }

    fn available(&self) -> bool {
        self.available != "no"
    }

    fn text(&self) -> &str {
        if self.description.is_empty() {
            &self.name
        } else {
            &self.description
        }
    }
}

/// Labels made unique by appending the profile name to duplicates (AGS).
fn unique(profiles: &[&Profile], label: impl Fn(&Profile) -> String) -> Vec<ProfileView> {
    let labels: Vec<String> = profiles.iter().map(|p| label(p)).collect();
    let mut counts: HashMap<&str, usize> = HashMap::new();
    for l in &labels {
        *counts.entry(l.as_str()).or_default() += 1;
    }
    profiles
        .iter()
        .zip(&labels)
        .map(|(p, l)| ProfileView {
            index: p.index,
            label: if counts[l.as_str()] > 1 {
                format!("{l} ({})", p.name)
            } else {
                l.clone()
            },
            available: p.available(),
        })
        .collect()
}

/// Sound panel (AGS `ProfileRow`): unavailable profiles dropped, the rest
/// by priority, highest first.
fn panel_profiles(all: &[Profile]) -> Vec<ProfileView> {
    let mut list: Vec<&Profile> = all.iter().filter(|p| p.available()).collect();
    list.sort_by_key(|p| std::cmp::Reverse(p.priority));
    unique(&list, |p| p.text().to_owned())
}

fn is_headset(p: &Profile) -> bool {
    let name = p.name.to_lowercase();
    ["a2dp", "handsfree", "headset", "hfp", "hsp"]
        .iter()
        .any(|k| name.contains(k))
}

/// Bluetooth panel (AGS `headsetProfiles` / `profileLabel`): headset
/// profiles, available first (otherwise in PipeWire's order), labelled by
/// kind, unavailable ones marked.
fn headset_profiles(all: &[Profile]) -> Vec<ProfileView> {
    let mut list: Vec<&Profile> = all.iter().filter(|p| is_headset(p)).collect();
    list.sort_by_key(|p| !p.available());
    unique(&list, |p| {
        let name = p.name.to_lowercase();
        let kind = if name.contains("a2dp") {
            "Music"
        } else if name.contains("handsfree") || name.contains("headset") || name.contains("hfp") {
            "Handsfree"
        } else {
            "Profile"
        };
        let unavailable = if p.available() { "" } else { " (unavailable)" };
        format!("{kind}: {}{unavailable}", p.text())
    })
}

/// The audio devices `pw-dump` reported so far, merged per id. Nothing
/// else is retained (streams, links and metadata churn constantly).
#[derive(Debug, Default)]
pub struct Dump {
    objects: BTreeMap<u32, Value>,
}

/// Merge `update` into `base`: objects key by key (a partial update keeps
/// what it doesn't mention), anything else (param lists) replaced.
fn merge(base: &mut Value, update: Value) {
    match (base, update) {
        (Value::Object(base), Value::Object(update)) => {
            for (k, v) in update {
                match base.get_mut(&k) {
                    Some(existing) => merge(existing, v),
                    None => {
                        base.insert(k, v);
                    }
                }
            }
        }
        (base, update) => *base = update,
    }
}

fn is_audio_device(o: &Value) -> bool {
    o.get("type").and_then(Value::as_str) == Some("PipeWire:Interface:Device")
        && o.pointer("/info/props/media.class").and_then(Value::as_str) == Some("Audio/Device")
}

impl Dump {
    /// Apply one `pw-dump` array: new or changed objects, and removals
    /// (`"info": null`, or `"props": null` for globals pw-dump has no info
    /// handler for). Returns whether a retained device changed.
    pub fn apply(&mut self, update: Vec<Value>) -> bool {
        let mut changed = false;
        for object in update {
            let Some(id) = object
                .get("id")
                .and_then(Value::as_u64)
                .and_then(|id| u32::try_from(id).ok())
            else {
                continue;
            };
            let removed = object.get("info").is_some_and(Value::is_null)
                || object.get("props").is_some_and(Value::is_null);
            if removed {
                changed |= self.objects.remove(&id).is_some();
                continue;
            }
            match self.objects.get_mut(&id) {
                // A full object (it has a type) replaces; a partial update
                // merges into what we have.
                Some(existing) => {
                    let before = existing.clone();
                    if object.get("type").is_some() {
                        *existing = object;
                    } else {
                        merge(existing, object);
                    }
                    if !is_audio_device(existing) {
                        self.objects.remove(&id);
                        changed = true;
                    } else {
                        changed |= *existing != before;
                    }
                }
                None if is_audio_device(&object) => {
                    self.objects.insert(id, object);
                    changed = true;
                }
                None => {}
            }
        }
        changed
    }

    /// Number of retained devices.
    #[cfg(test)]
    pub fn retained(&self) -> usize {
        self.objects.len()
    }

    pub fn view(&self) -> Vec<DeviceView> {
        self.objects
            .iter()
            .filter_map(|(&id, o)| {
                let info = o.get("info")?;
                let props = info.get("props")?;
                let prop = |k: &str| props.get(k).and_then(Value::as_str).map(str::to_owned);
                let params = info.get("params");
                let list = |k: &str| -> Vec<Profile> {
                    params
                        .and_then(|p| p.get(k))
                        .and_then(Value::as_array)
                        .map(|a| a.iter().filter_map(Profile::from_json).collect())
                        .unwrap_or_default()
                };
                let all = list("EnumProfile");
                let name = prop("device.name").unwrap_or_default();
                Some(DeviceView {
                    id,
                    description: prop("device.description")
                        .or_else(|| prop("device.nick"))
                        .unwrap_or_else(|| name.clone()),
                    name,
                    bluez_address: prop("api.bluez5.address").map(|a| a.to_uppercase()),
                    active: list("Profile").first().map(|p| p.index),
                    profiles: panel_profiles(&all),
                    headset_profiles: headset_profiles(&all),
                })
            })
            .collect()
    }
}

/// Splits `pw-dump`'s output (a sequence of JSON arrays, pretty-printed)
/// into arrays as they complete.
#[derive(Debug, Default)]
pub struct Splitter {
    buf: Vec<u8>,
}

impl Splitter {
    pub fn push(&mut self, bytes: &[u8]) -> Vec<Vec<Value>> {
        self.buf.extend_from_slice(bytes);
        let mut out = Vec::new();
        let mut consumed = 0;
        let mut stream = serde_json::Deserializer::from_slice(&self.buf).into_iter::<Vec<Value>>();
        loop {
            match stream.next() {
                Some(Ok(array)) => {
                    consumed = stream.byte_offset();
                    out.push(array);
                }
                Some(Err(err)) if err.is_eof() => break,
                Some(Err(err)) => {
                    // Out of sync (not expected from pw-dump): drop what we have.
                    tracing::warn!(%err, "unparsable pw-dump output, skipping it");
                    consumed = self.buf.len();
                    break;
                }
                None => {
                    consumed = self.buf.len();
                    break;
                }
            }
        }
        self.buf.drain(..consumed);
        out
    }
}

/// A PipeWire tool: `$HF_SHELL_PW_DUMP` / `$HF_SHELL_PW_CLI` (tests), else
/// the packaged one baked in at build time (the flake), else `$PATH`.
fn tool(env: Option<OsString>, packaged: Option<&str>, name: &str) -> OsString {
    env.filter(|v| !v.is_empty())
        .or_else(|| packaged.map(OsString::from))
        .unwrap_or_else(|| name.into())
}

fn pw_dump() -> OsString {
    tool(
        std::env::var_os("HF_SHELL_PW_DUMP"),
        option_env!("HF_SHELL_DEFAULT_PW_DUMP"),
        "pw-dump",
    )
}

fn pw_cli() -> OsString {
    tool(
        std::env::var_os("HF_SHELL_PW_CLI"),
        option_env!("HF_SHELL_DEFAULT_PW_CLI"),
        "pw-cli",
    )
}

/// A profile choice for a device, remembering which card it was made for
/// (`device.name`), so a new card that reuses the id doesn't inherit it.
#[derive(Debug, Clone, PartialEq, Eq)]
struct ProfileRequest {
    index: i64,
    name: String,
}

/// Profile requests, one running per device; a request made while one runs
/// waits, and a newer one replaces it (only the latest choice matters).
#[derive(Debug, Default)]
struct ProfileQueue {
    /// Device → the request waiting behind the running one (if any).
    running: HashMap<u32, Option<ProfileRequest>>,
}

impl ProfileQueue {
    /// Returns the request to run now, or None when it has to wait.
    fn request(&mut self, device: u32, req: ProfileRequest) -> Option<ProfileRequest> {
        match self.running.get_mut(&device) {
            Some(waiting) => {
                *waiting = Some(req);
                None
            }
            None => {
                self.running.insert(device, None);
                Some(req)
            }
        }
    }

    /// The running request finished: the next one to run, if one waits.
    fn done(&mut self, device: u32) -> Option<ProfileRequest> {
        match self.running.get_mut(&device) {
            Some(waiting @ Some(_)) => waiting.take(),
            _ => {
                self.running.remove(&device);
                None
            }
        }
    }
}

pub struct AudioDevices {
    tx: watch::Sender<DevicesView>,
    queue: Mutex<ProfileQueue>,
}

impl Default for AudioDevices {
    fn default() -> Self {
        Self {
            tx: watch::channel(DevicesView::default()).0,
            queue: Mutex::new(ProfileQueue::default()),
        }
    }
}

impl AudioDevices {
    pub fn subscribe(&self) -> watch::Receiver<DevicesView> {
        self.tx.subscribe()
    }

    /// Keep `pw-dump --monitor` running and publish what it reports.
    pub async fn run(&self) {
        let mut backoff = MIN_BACKOFF;
        let mut warned = false;
        loop {
            let child = Command::new(pw_dump())
                .args(["--monitor", "--no-colors"])
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .kill_on_drop(true)
                .spawn();
            match child {
                Ok(mut child) => {
                    warned = false;
                    let started = tokio::time::Instant::now();
                    if let Some(mut stdout) = child.stdout.take() {
                        self.follow(&mut stdout).await;
                    }
                    let _ = child.kill().await;
                    if started.elapsed() > MAX_BACKOFF {
                        backoff = MIN_BACKOFF;
                    }
                    tracing::info!("pw-dump exited; device profiles unavailable until it restarts");
                }
                Err(err) => {
                    if !warned {
                        tracing::warn!(%err, "cannot run pw-dump; no audio device profiles");
                        warned = true;
                    }
                }
            }
            self.tx.send_if_modified(|v| {
                let changed = *v != DevicesView::default();
                *v = DevicesView::default();
                changed
            });
            tokio::time::sleep(backoff).await;
            backoff = (backoff * 2).min(MAX_BACKOFF);
        }
    }

    async fn follow(&self, stdout: &mut tokio::process::ChildStdout) {
        let mut dump = Dump::default();
        let mut splitter = Splitter::default();
        let mut chunk = vec![0u8; 64 * 1024];
        self.publish(&dump);
        loop {
            match stdout.read(&mut chunk).await {
                Ok(0) | Err(_) => return,
                Ok(n) => {
                    let arrays = splitter.push(&chunk[..n]);
                    if arrays.is_empty() {
                        continue;
                    }
                    let mut changed = false;
                    for array in arrays {
                        changed |= dump.apply(array);
                    }
                    if changed {
                        self.publish(&dump);
                    }
                }
            }
        }
    }

    pub(crate) fn publish(&self, dump: &Dump) {
        let view = DevicesView {
            connected: true,
            devices: dump.view(),
        };
        self.tx.send_if_modified(|v| {
            let changed = *v != view;
            if changed {
                *v = view;
            }
            changed
        });
    }

    /// A request for a known device's available profile that isn't active
    /// yet, or None.
    fn request_for(&self, device: u32, index: i64) -> Option<ProfileRequest> {
        self.tx
            .borrow()
            .devices
            .iter()
            .find(|d| d.id == device)
            .filter(|d| Self::offers(d, index))
            .map(|d| ProfileRequest {
                index,
                name: d.name.clone(),
            })
    }

    /// Still the same card (by name), still offering the profile.
    fn still_valid(&self, device: u32, req: &ProfileRequest) -> bool {
        self.tx
            .borrow()
            .devices
            .iter()
            .any(|d| d.id == device && d.name == req.name && Self::offers(d, req.index))
    }

    fn offers(d: &DeviceView, index: i64) -> bool {
        d.active != Some(index)
            && d.profiles
                .iter()
                .chain(&d.headset_profiles)
                .any(|p| p.index == index && p.available)
    }

    /// Switch `device` to profile `index` (saved, as WirePlumber does for a
    /// user choice). Ignored unless it is a known, available profile.
    /// Requests run one at a time per device, so an earlier choice can't be
    /// applied after a later one; a waiting one is checked again before it
    /// runs (the card or profile may be gone by then). The UI shows what
    /// PipeWire then reports.
    pub fn set_profile(self: &Arc<Self>, device: u32, index: i64) {
        let Some(req) = self.request_for(device, index) else {
            tracing::warn!(
                device,
                index,
                "audio.set_profile: not an available, inactive profile"
            );
            return;
        };
        let Some(first) = self.queue.lock().unwrap().request(device, req) else {
            return;
        };
        let this = self.clone();
        tokio::spawn(async move {
            let mut next = Some(first);
            while let Some(req) = next {
                if this.still_valid(device, &req) {
                    run_set_profile(device, req.index).await;
                } else {
                    tracing::info!(
                        device,
                        index = req.index,
                        "dropping a profile choice that is no longer offered"
                    );
                }
                next = this.queue.lock().unwrap().done(device);
            }
        });
    }
}

async fn run_set_profile(device: u32, index: i64) {
    let param = format!("{{ index: {index}, save: true }}");
    let status = Command::new(pw_cli())
        .args(["set-param", &device.to_string(), "Profile", &param])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .await;
    match status {
        Ok(s) if s.success() => {}
        Ok(s) => tracing::warn!(device, index, %s, "pw-cli set-param Profile failed"),
        Err(err) => tracing::warn!(device, index, %err, "cannot run pw-cli"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn profile(index: i64, name: &str, description: &str, available: &str, priority: i64) -> Value {
        json!({ "index": index, "name": name, "description": description, "available": available, "priority": priority })
    }

    fn device(id: u32, props: Value, enum_profiles: Vec<Value>, active: Option<i64>) -> Value {
        let mut params = json!({ "EnumProfile": enum_profiles });
        if let Some(a) = active {
            params["Profile"] = json!([{ "index": a }]);
        }
        json!({ "id": id, "type": "PipeWire:Interface:Device", "info": { "props": props, "params": params } })
    }

    fn card() -> Value {
        device(
            40,
            json!({ "media.class": "Audio/Device", "device.name": "alsa_card.pci", "device.description": "Built-in Audio" }),
            vec![
                profile(0, "off", "Off", "yes", 0),
                profile(
                    1,
                    "output:analog-stereo",
                    "Analog Stereo Output",
                    "yes",
                    6500,
                ),
                profile(
                    2,
                    "output:hdmi-stereo",
                    "Digital Stereo (HDMI) Output",
                    "no",
                    5900,
                ),
                profile(
                    3,
                    "output:analog-stereo+input",
                    "Analog Stereo Duplex",
                    "unknown",
                    6565,
                ),
            ],
            Some(1),
        )
    }

    fn headset() -> Value {
        device(
            41,
            json!({ "media.class": "Audio/Device", "device.name": "bluez_card.11_22", "device.description": "WH-1000XM4", "api.bluez5.address": "11:22:33:44:55:01" }),
            vec![
                profile(0, "off", "Off", "yes", 0),
                profile(
                    1,
                    "headset-head-unit",
                    "Headset Head Unit (HSP/HFP)",
                    "no",
                    30,
                ),
                profile(
                    2,
                    "a2dp-sink",
                    "High Fidelity Playback (A2DP Sink)",
                    "yes",
                    40,
                ),
                profile(
                    3,
                    "a2dp-sink-sbc",
                    "High Fidelity Playback (A2DP Sink)",
                    "yes",
                    20,
                ),
            ],
            Some(2),
        )
    }

    fn labels(list: &[ProfileView]) -> Vec<&str> {
        list.iter().map(|p| p.label.as_str()).collect()
    }

    #[test]
    fn panel_profiles_drop_unavailable_and_sort_by_priority() {
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        let view = dump.view();
        assert_eq!(view.len(), 1);
        let d = &view[0];
        assert_eq!(
            (d.id, d.description.as_str(), d.active),
            (40, "Built-in Audio", Some(1))
        );
        assert_eq!(
            labels(&d.profiles),
            ["Analog Stereo Duplex", "Analog Stereo Output", "Off"]
        );
        assert!(d.headset_profiles.is_empty());
        assert_eq!(d.bluez_address, None);
    }

    #[test]
    fn headset_profiles_are_labelled_available_first_and_made_unique() {
        let mut dump = Dump::default();
        dump.apply(vec![headset()]);
        let d = &dump.view()[0];
        assert_eq!(d.bluez_address.as_deref(), Some("11:22:33:44:55:01"));
        assert_eq!(
            labels(&d.headset_profiles),
            [
                "Music: High Fidelity Playback (A2DP Sink) (a2dp-sink)",
                "Music: High Fidelity Playback (A2DP Sink) (a2dp-sink-sbc)",
                "Handsfree: Headset Head Unit (HSP/HFP) (unavailable)",
            ]
        );
        assert_eq!(
            d.headset_profiles
                .iter()
                .map(|p| p.available)
                .collect::<Vec<_>>(),
            [true, true, false]
        );
    }

    #[test]
    fn non_audio_devices_and_other_objects_are_ignored() {
        let mut dump = Dump::default();
        dump.apply(vec![
            device(50, json!({ "media.class": "Video/Device" }), vec![], None),
            json!({ "id": 51, "type": "PipeWire:Interface:Node", "info": { "props": { "media.class": "Audio/Sink" } } }),
            json!({ "no": "id" }),
        ]);
        assert!(dump.view().is_empty());
    }

    #[test]
    fn updates_merge_and_removals_drop_the_device() {
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        // A params-only update (pw-dump --monitor sends what changed).
        dump.apply(vec![
            json!({ "id": 40, "info": { "params": { "Profile": [{ "index": 3 }] } } }),
        ]);
        let d = &dump.view()[0];
        assert_eq!(d.active, Some(3));
        assert_eq!(d.description, "Built-in Audio");
        assert_eq!(d.profiles.len(), 3);
        dump.apply(vec![json!({ "id": 40, "info": null })]);
        assert!(dump.view().is_empty());
    }

    #[test]
    fn only_audio_devices_are_retained_and_other_churn_changes_nothing() {
        let mut dump = Dump::default();
        assert!(dump.apply(vec![card()]));
        let before = dump.view();
        // Streams, links, nodes and metadata come and go: nothing retained,
        // nothing to republish.
        assert!(!dump.apply(vec![
            json!({ "id": 60, "type": "PipeWire:Interface:Node", "info": { "props": { "media.class": "Stream/Output/Audio" } } }),
            json!({ "id": 61, "type": "PipeWire:Interface:Link", "info": { "state": "active" } }),
            json!({ "id": 62, "type": "PipeWire:Interface:Metadata", "props": { "metadata.name": "default" }, "metadata": [] }),
            json!({ "id": 60, "info": null }),
            json!({ "id": 62, "props": null }),
        ]));
        assert_eq!(dump.retained(), 1);
        assert_eq!(dump.view(), before);
        // A partial update for an id that isn't retained is ignored too.
        assert!(!dump.apply(vec![
            json!({ "id": 63, "info": { "params": { "Profile": [{ "index": 1 }] } } })
        ]));
        assert_eq!(dump.retained(), 1);
    }

    #[test]
    fn removal_by_props_null_drops_a_device_too() {
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        assert!(dump.apply(vec![json!({ "id": 40, "props": null })]));
        assert!(dump.view().is_empty());
    }

    #[test]
    fn an_id_reused_by_a_non_device_drops_the_device() {
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        assert!(dump.apply(vec![
            json!({ "id": 40, "type": "PipeWire:Interface:Node", "info": { "props": {} } })
        ]));
        assert_eq!(dump.retained(), 0);
    }

    #[test]
    fn profile_requests_run_one_at_a_time_per_device_latest_wins() {
        let mut q = ProfileQueue::default();
        let r = |index| ProfileRequest {
            index,
            name: "card".into(),
        };
        assert_eq!(q.request(40, r(3)), Some(r(3))); // runs now
        assert_eq!(q.request(40, r(0)), None); // waits
        assert_eq!(q.request(40, r(1)), None); // replaces the waiting one
        assert_eq!(q.request(41, r(2)), Some(r(2))); // other device: independent
        assert_eq!(q.done(40), Some(r(1))); // the latest waiting request next
        assert_eq!(q.done(40), None); // idle again
        assert_eq!(q.request(40, r(0)), Some(r(0)));
        assert_eq!(q.done(41), None);
    }

    #[test]
    fn a_waiting_request_is_revalidated_against_the_device_it_was_made_for() {
        let service = AudioDevices::default();
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        service.publish(&dump);
        let req = service.request_for(40, 3).expect("valid when made");
        assert!(service.still_valid(40, &req));
        // The profile becomes unavailable while an earlier command runs.
        let mut unavailable = card();
        unavailable["info"]["params"]["EnumProfile"][3]["available"] = json!("no");
        dump.apply(vec![unavailable]);
        service.publish(&dump);
        assert!(!service.still_valid(40, &req));
        // The card goes away and another one reuses its id.
        let mut other = card();
        other["info"]["props"]["device.name"] = json!("alsa_card.usb");
        dump.apply(vec![json!({ "id": 40, "info": null }), other]);
        service.publish(&dump);
        assert!(service.request_for(40, 3).is_some());
        assert!(!service.still_valid(40, &req));
    }

    #[test]
    fn tools_resolve_override_then_packaged_default_then_path() {
        assert_eq!(
            tool(Some("/x/pw-dump".into()), Some("/nix/pw-dump"), "pw-dump"),
            "/x/pw-dump"
        );
        assert_eq!(
            tool(Some("".into()), Some("/nix/pw-dump"), "pw-dump"),
            "/nix/pw-dump"
        );
        assert_eq!(tool(None, Some("/nix/pw-dump"), "pw-dump"), "/nix/pw-dump");
        assert_eq!(tool(None, None, "pw-dump"), "pw-dump");
    }

    #[test]
    fn description_falls_back_to_nick_then_name() {
        let mut dump = Dump::default();
        dump.apply(vec![
            device(1, json!({ "media.class": "Audio/Device", "device.name": "n1", "device.nick": "Nick" }), vec![], None),
            device(2, json!({ "media.class": "Audio/Device", "device.name": "n2" }), vec![], None),
        ]);
        let v = dump.view();
        assert_eq!(
            (v[0].description.as_str(), v[1].description.as_str()),
            ("Nick", "n2")
        );
    }

    #[test]
    fn splitter_yields_arrays_as_they_complete() {
        let mut s = Splitter::default();
        assert!(s.push(b"[\n  { \"id\": 1 },\n").is_empty());
        let out = s.push(b"  { \"id\": 2 }\n]\n[\n  { \"id\"");
        assert_eq!(out, vec![vec![json!({ "id": 1 }), json!({ "id": 2 })]]);
        let out = s.push(b": 3 }\n]\n");
        assert_eq!(out, vec![vec![json!({ "id": 3 })]]);
        assert!(s.push(b"\n").is_empty());
    }

    #[test]
    fn splitter_recovers_from_garbage() {
        let mut s = Splitter::default();
        assert!(s.push(b"oops\n").is_empty());
        assert_eq!(s.push(b"[{\"id\":4}]"), vec![vec![json!({ "id": 4 })]]);
    }

    #[test]
    fn set_profile_accepts_only_available_inactive_profiles() {
        let service = AudioDevices::default();
        let mut dump = Dump::default();
        dump.apply(vec![headset(), card()]);
        service.publish(&dump);
        assert!(service.request_for(41, 3).is_some());
        assert!(service.request_for(40, 3).is_some()); // "unknown" availability is offered
        assert!(service.request_for(41, 1).is_none()); // unavailable
        assert!(service.request_for(41, 2).is_none()); // already active
        assert!(service.request_for(40, 2).is_none()); // unavailable, not offered
        assert!(service.request_for(99, 0).is_none()); // unknown device
    }

    #[tokio::test]
    async fn publishes_only_on_change() {
        let service = AudioDevices::default();
        let mut rx = service.subscribe();
        let mut dump = Dump::default();
        dump.apply(vec![card()]);
        service.publish(&dump);
        assert!(rx.has_changed().unwrap());
        rx.borrow_and_update();
        service.publish(&dump);
        assert!(!rx.has_changed().unwrap());
    }
}
