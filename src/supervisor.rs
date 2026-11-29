//! Runs the Quickshell UI as a child process and keeps it running.
//!
//! - Crash or non-zero exit (including `pkill quickshell`): restart with
//!   exponential backoff, reset after the UI has been up for a while.
//! - Clean exit (status 0, e.g. `Quickshell.quit()`): the backend exits too.
//! - Backend shutdown: SIGTERM to the UI, SIGKILL after a grace period.
//! - The UI gets `PR_SET_PDEATHSIG`, so it never outlives the backend even
//!   if the backend is SIGKILLed.

use std::ffi::OsString;
use std::path::PathBuf;
use std::process::Stdio;
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use tokio::process::{Child, Command};
use tokio::sync::watch;

const MIN_BACKOFF: Duration = Duration::from_millis(500);
const MAX_BACKOFF: Duration = Duration::from_secs(30);
const STABLE_AFTER: Duration = Duration::from_secs(60);
const TERMINATE_GRACE: Duration = Duration::from_secs(2);
const DEFAULT_ICON_THEME: &str = "Papirus-Dark";

pub struct UiCommand {
    pub quickshell: OsString,
    pub qml_dir: PathBuf,
    pub socket: PathBuf,
    /// Running the installed (immutable) QML: disable Quickshell's file watcher.
    pub packaged: bool,
}

pub async fn run(ui: UiCommand, mut shutdown: watch::Receiver<bool>) -> Result<()> {
    let mut backoff = MIN_BACKOFF;
    loop {
        let mut child = spawn(&ui)?;
        let started = Instant::now();
        tracing::info!(pid = child.id(), qml = %ui.qml_dir.display(), "UI started");

        tokio::select! {
            status = child.wait() => {
                let status = status.context("waiting for the UI process")?;
                if status.success() {
                    tracing::info!("UI exited cleanly; shutting down");
                    return Ok(());
                }
                if started.elapsed() >= STABLE_AFTER {
                    backoff = MIN_BACKOFF;
                }
                tracing::warn!(%status, ?backoff, "UI exited unexpectedly; restarting");
                tokio::select! {
                    _ = tokio::time::sleep(backoff) => {}
                    _ = shutdown.changed() => return Ok(()),
                }
                backoff = (backoff * 2).min(MAX_BACKOFF);
            }
            _ = shutdown.changed() => {
                terminate(child).await;
                return Ok(());
            }
        }
    }
}

fn spawn(ui: &UiCommand) -> Result<Child> {
    let mut cmd = Command::new(&ui.quickshell);
    cmd.arg("-p")
        .arg(&ui.qml_dir)
        .env("HF_SHELL_SOCKET", &ui.socket)
        // Quickshell's crash handler relaunches the shell itself, outside our
        // supervision. Restarting is our job.
        .env("QS_DISABLE_CRASH_HANDLER", "1")
        .stdin(Stdio::null())
        .kill_on_drop(true);
    cmd.envs(ui_env(
        |name| std::env::var_os(name),
        option_env!("HF_SHELL_FALLBACK_DATA_DIRS"),
    ));
    if ui.packaged && std::env::var_os("QS_DISABLE_FILE_WATCHER").is_none() {
        cmd.env("QS_DISABLE_FILE_WATCHER", "1");
    }
    // SAFETY: prctl is async-signal-safe; nothing else runs between fork and exec.
    unsafe {
        cmd.pre_exec(|| {
            if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    cmd.spawn()
        .with_context(|| format!("starting {}", ui.quickshell.to_string_lossy()))
}

/// Extra environment for the UI process. `get` reads the backend's
/// environment; `fallback_data_dirs` are the packaged fallback icon themes
/// (adwaita, hicolor), baked in at build time.
fn ui_env(
    get: impl Fn(&str) -> Option<OsString>,
    fallback_data_dirs: Option<&str>,
) -> Vec<(OsString, OsString)> {
    let mut env = Vec::new();
    // Quickshell reads its icon theme from QS_ICON_THEME at startup.
    let theme = get("HF_SHELL_ICON_THEME")
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| DEFAULT_ICON_THEME.into());
    env.push(("QS_ICON_THEME".into(), theme));

    if let Some(fallback) = fallback_data_dirs.filter(|d| !d.is_empty()) {
        let current = get("XDG_DATA_DIRS")
            .filter(|v| !v.is_empty())
            .unwrap_or_else(|| "/usr/local/share:/usr/share".into());
        let mut dirs: Vec<PathBuf> = std::env::split_paths(&current).collect();
        let before = dirs.len();
        for dir in std::env::split_paths(fallback) {
            if !dirs.contains(&dir) {
                dirs.push(dir);
            }
        }
        if dirs.len() != before
            && let Ok(joined) = std::env::join_paths(dirs)
        {
            env.push(("XDG_DATA_DIRS".into(), joined));
        }
    }
    env
}

async fn terminate(mut child: Child) {
    if let Some(pid) = child.id() {
        // SAFETY: plain kill(2) on our own child.
        unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM) };
    }
    if tokio::time::timeout(TERMINATE_GRACE, child.wait())
        .await
        .is_err()
    {
        tracing::warn!("UI did not exit after SIGTERM; killing it");
        let _ = child.kill().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env_of(vars: &[(&str, &str)], fallback: Option<&str>) -> Vec<(String, String)> {
        let get = |name: &str| {
            vars.iter()
                .find(|(k, _)| *k == name)
                .map(|(_, v)| OsString::from(v))
        };
        ui_env(get, fallback)
            .into_iter()
            .map(|(k, v)| {
                (
                    k.to_string_lossy().into_owned(),
                    v.to_string_lossy().into_owned(),
                )
            })
            .collect()
    }

    fn lookup<'a>(env: &'a [(String, String)], key: &str) -> Option<&'a str> {
        env.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
    }

    #[test]
    fn icon_theme_defaults_to_papirus_dark() {
        let env = env_of(&[], None);
        assert_eq!(lookup(&env, "QS_ICON_THEME"), Some("Papirus-Dark"));
        let env = env_of(&[("HF_SHELL_ICON_THEME", "")], None);
        assert_eq!(lookup(&env, "QS_ICON_THEME"), Some("Papirus-Dark"));
    }

    #[test]
    fn icon_theme_comes_from_hf_shell_icon_theme() {
        let env = env_of(&[("HF_SHELL_ICON_THEME", "Adwaita")], None);
        assert_eq!(lookup(&env, "QS_ICON_THEME"), Some("Adwaita"));
    }

    #[test]
    fn fallback_icon_dirs_are_appended_to_xdg_data_dirs() {
        let env = env_of(&[("XDG_DATA_DIRS", "/run/sw/share")], Some("/nix/a:/nix/b"));
        assert_eq!(
            lookup(&env, "XDG_DATA_DIRS"),
            Some("/run/sw/share:/nix/a:/nix/b")
        );
        // Unset: the XDG default comes first, so system data still wins.
        let env = env_of(&[], Some("/nix/a"));
        assert_eq!(
            lookup(&env, "XDG_DATA_DIRS"),
            Some("/usr/local/share:/usr/share:/nix/a")
        );
        // Already present (e.g. a nested shell): inherited unchanged.
        let env = env_of(&[("XDG_DATA_DIRS", "/nix/a:/x")], Some("/nix/a"));
        assert_eq!(lookup(&env, "XDG_DATA_DIRS"), None);
        // No baked-in fallback (plain cargo build): leave it alone.
        let env = env_of(&[("XDG_DATA_DIRS", "/x")], None);
        assert_eq!(lookup(&env, "XDG_DATA_DIRS"), None);
    }
}
