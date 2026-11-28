//! Watches `config.toml` and publishes the resolved [`Config`].
//!
//! The parent directory is watched (inotify via `notify`), not the file, so
//! atomic replaces and Home Manager's symlink swaps are seen. Events are
//! debounced by 100 ms, matching the AGS implementation. Subscribers only wake
//! when the resolved config actually changed.

use std::path::{Path, PathBuf};
use std::time::Duration;

use notify::{RecursiveMode, Watcher};
use tokio::sync::{mpsc, watch};

use crate::config::{self, Config};

const DEBOUNCE: Duration = Duration::from_millis(100);

/// Load the config now and keep it updated. Returns the receiver; the watcher
/// lives as long as the spawned task.
pub fn spawn(path: PathBuf) -> watch::Receiver<Config> {
    let (tx, rx) = watch::channel(config::load(&path));
    let (event_tx, event_rx) = mpsc::unbounded_channel();

    let watcher = match start_watcher(&path, event_tx) {
        Ok(watcher) => Some(watcher),
        Err(err) => {
            tracing::warn!(path = %path.display(), %err, "not watching config for changes");
            None
        }
    };

    tokio::spawn(async move {
        // Keep the watcher alive for the lifetime of this task.
        let _watcher = watcher;
        reload_loop(path, tx, event_rx).await;
    });

    rx
}

fn start_watcher(
    path: &Path,
    events: mpsc::UnboundedSender<()>,
) -> notify::Result<notify::RecommendedWatcher> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let file_name = path.file_name().map(ToOwned::to_owned);

    let mut watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
        let Ok(event) = event else { return };
        // Our own reads produce open/close-nowrite events; only react to writes.
        use notify::event::{AccessKind, AccessMode, EventKind};
        if matches!(event.kind, EventKind::Access(kind) if kind != AccessKind::Close(AccessMode::Write))
        {
            return;
        }
        let relevant = event
            .paths
            .iter()
            .any(|p| p.file_name() == file_name.as_deref());
        if relevant {
            let _ = events.send(());
        }
    })?;
    watcher.watch(parent, RecursiveMode::NonRecursive)?;
    Ok(watcher)
}

async fn reload_loop(
    path: PathBuf,
    tx: watch::Sender<Config>,
    mut events: mpsc::UnboundedReceiver<()>,
) {
    while events.recv().await.is_some() {
        // Debounce: wait for a quiet period, swallowing further events.
        loop {
            match tokio::time::timeout(DEBOUNCE, events.recv()).await {
                Ok(Some(())) => continue,
                Ok(None) => return,
                Err(_) => break,
            }
        }
        let config = config::load(&path);
        let changed = tx.send_if_modified(|current| {
            if *current == config {
                false
            } else {
                *current = config;
                true
            }
        });
        if changed {
            tracing::info!(path = %path.display(), "config reloaded");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn publishes_changes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        std::fs::write(&path, "[colors]\nbg = \"000000\"\n").unwrap();

        let mut rx = spawn(path.clone());
        assert_eq!(rx.borrow().theme.colors["bg"], "#000000");

        // Atomic replace, like Home Manager does.
        let tmp = dir.path().join("config.toml.tmp");
        std::fs::write(&tmp, "[colors]\nbg = \"ffffff\"\n").unwrap();
        std::fs::rename(&tmp, &path).unwrap();

        tokio::time::timeout(Duration::from_secs(5), rx.changed())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(rx.borrow().theme.colors["bg"], "#ffffff");
    }
}
