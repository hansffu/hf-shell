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
