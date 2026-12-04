//! Runs the Quickshell UI as a child process and keeps it running.
//!
//! - Crash or non-zero exit (including `pkill quickshell`): restart with
//!   exponential backoff, reset after the UI has been up for a while.
//! - Clean exit (status 0, e.g. `Quickshell.quit()`): the backend exits too.
//! - `[appearance] scale` changed: stop the UI and start it again at once
//!   with the new `QT_SCALE_FACTOR` (not a crash: no backoff).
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

use crate::config::Config;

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

pub async fn run(
    ui: UiCommand,
    mut config: watch::Receiver<Config>,
    mut shutdown: watch::Receiver<bool>,
) -> Result<()> {
    let mut backoff = MIN_BACKOFF;
    'start: loop {
        let scale = config.borrow_and_update().scale;
        let mut child = spawn(&ui, scale)?;
        let started = Instant::now();
        tracing::info!(pid = child.id(), qml = %ui.qml_dir.display(), scale, "UI started");

        loop {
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
                    continue 'start;
                }
                // The scale is fixed when Qt starts: a new one needs a new UI
                // process (its state goes, as on any UI restart).
                Ok(()) = config.changed() => {
                    let next = config.borrow_and_update().scale;
                    if next != scale {
                        tracing::info!(from = scale, to = next, "UI scale changed; restarting the UI");
                        terminate(child).await;
                        continue 'start;
                    }
                }
                _ = shutdown.changed() => {
                    terminate(child).await;
                    return Ok(());
                }
            }
        }
    }
}

fn spawn(ui: &UiCommand, scale: f64) -> Result<Child> {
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
        scale,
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
/// (adwaita, hicolor), baked in at build time; `scale` is `[appearance]
/// scale`, always passed, so an inherited `QT_SCALE_FACTOR` doesn't size
/// the shell (the inherited one goes on as
/// `HF_SHELL_SESSION_QT_SCALE_FACTOR`, for the apps the UI starts).
fn ui_env(
    get: impl Fn(&str) -> Option<OsString>,
    fallback_data_dirs: Option<&str>,
    scale: f64,
) -> Vec<(OsString, OsString)> {
    let mut env = vec![("QT_SCALE_FACTOR".into(), scale.to_string().into())];
    // The session's own value, for the apps the UI starts (they must not
    // get the shell's scale).
    if let Some(session) = get("QT_SCALE_FACTOR").filter(|v| !v.is_empty()) {
        env.push(("HF_SHELL_SESSION_QT_SCALE_FACTOR".into(), session));
    }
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
        env_scaled(vars, fallback, 1.0)
    }

    fn env_scaled(
        vars: &[(&str, &str)],
        fallback: Option<&str>,
        scale: f64,
    ) -> Vec<(String, String)> {
        let get = |name: &str| {
            vars.iter()
                .find(|(k, _)| *k == name)
                .map(|(_, v)| OsString::from(v))
        };
        ui_env(get, fallback, scale)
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
    fn ui_scale_is_the_qt_scale_factor() {
        let env = env_scaled(&[], None, 1.25);
        assert_eq!(lookup(&env, "QT_SCALE_FACTOR"), Some("1.25"));
        // Always set: an inherited QT_SCALE_FACTOR doesn't size the shell.
        let env = env_scaled(&[("QT_SCALE_FACTOR", "2")], None, 1.0);
        assert_eq!(lookup(&env, "QT_SCALE_FACTOR"), Some("1"));
    }

    #[test]
    fn the_sessions_own_qt_scale_factor_is_kept_for_launched_apps() {
        let env = env_scaled(&[("QT_SCALE_FACTOR", "2")], None, 1.25);
        assert_eq!(lookup(&env, "HF_SHELL_SESSION_QT_SCALE_FACTOR"), Some("2"));
        // Unset in the session: nothing to restore (the UI unsets it).
        let env = env_scaled(&[], None, 1.25);
        assert_eq!(lookup(&env, "HF_SHELL_SESSION_QT_SCALE_FACTOR"), None);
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
