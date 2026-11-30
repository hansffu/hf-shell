//! Primary output resolution. The UI reports which screens exist
//! (`ui.screens`); the backend decides which one is "primary" (the output
//! that gets notification popups, the OSD and the tray) and publishes it as
//! `state.primary_output`. The settings panel can override it (a choice
//! the backend persists in `$XDG_STATE_HOME/hf-shell/primary-output`).

use std::path::{Path, PathBuf};

use serde::Serialize;

/// The primary output: the first entry of the configured priority list
/// (`[outputs] primary`) that is connected, else the first connected screen,
/// else none.
pub fn resolve_primary(preferred: &[String], screens: &[String]) -> Option<String> {
    preferred
        .iter()
        .find(|name| screens.contains(name))
        .or_else(|| screens.first())
        .cloned()
}

/// `state.primary_output`: the primary output, what it would be without the
/// override (`automatic`), and the override itself (even when disconnected).
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Primary {
    pub name: Option<String>,
    pub automatic: Option<String>,
    #[serde(rename = "override")]
    pub override_: Option<String>,
}

/// The override wins while it is connected; otherwise the configured order.
pub fn primary(preferred: &[String], override_: Option<&str>, screens: &[String]) -> Primary {
    let automatic = resolve_primary(preferred, screens);
    let name = override_
        .filter(|name| screens.iter().any(|s| s == name))
        .map(str::to_string)
        .or_else(|| automatic.clone());
    Primary {
        name,
        automatic,
        override_: override_.map(str::to_string),
    }
}

/// Where the override is kept.
pub fn override_path() -> PathBuf {
    let state_home = std::env::var_os("XDG_STATE_HOME")
        .filter(|p| !p.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let home = std::env::var_os("HOME").unwrap_or_default();
            PathBuf::from(home).join(".local/state")
        });
    state_home.join("hf-shell").join("primary-output")
}

/// The saved override (one connector name), if any.
pub fn load_override(path: &Path) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    Some(text.trim().to_string()).filter(|name| !name.is_empty())
}

/// Save (or, for none, remove) the override. The new file replaces the old
/// one atomically (written next to it, then renamed).
pub async fn save_override(path: &Path, name: Option<&str>) -> std::io::Result<()> {
    match name {
        Some(name) => {
            if let Some(dir) = path.parent() {
                tokio::fs::create_dir_all(dir).await?;
            }
            let tmp = path.with_extension("tmp");
            tokio::fs::write(&tmp, format!("{name}\n")).await?;
            tokio::fs::rename(&tmp, path).await
        }
        None => match tokio::fs::remove_file(path).await {
            Err(err) if err.kind() != std::io::ErrorKind::NotFound => Err(err),
            _ => Ok(()),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_connected_override_wins() {
        let p = primary(&v(&["DP-1"]), Some("HDMI-A-1"), &v(&["DP-1", "HDMI-A-1"]));
        assert_eq!(p.name.as_deref(), Some("HDMI-A-1"));
        assert_eq!(p.automatic.as_deref(), Some("DP-1"));
    }

    #[test]
    fn a_disconnected_override_falls_back_but_is_kept() {
        let p = primary(&v(&["DP-1"]), Some("HDMI-A-1"), &v(&["DP-1"]));
        assert_eq!(p.name.as_deref(), Some("DP-1"));
        assert_eq!(p.override_.as_deref(), Some("HDMI-A-1"));
    }

    #[tokio::test]
    async fn the_override_round_trips_through_its_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("hf-shell/primary-output");
        assert_eq!(load_override(&path), None);
        save_override(&path, Some("DP-2")).await.unwrap();
        assert_eq!(load_override(&path).as_deref(), Some("DP-2"));
        save_override(&path, None).await.unwrap();
        assert_eq!(load_override(&path), None);
        save_override(&path, None).await.unwrap();
    }

    fn v(names: &[&str]) -> Vec<String> {
        names.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn config_order_beats_screen_order() {
        let primary = resolve_primary(&v(&["DP-1", "HDMI-A-1"]), &v(&["HDMI-A-1", "DP-1"]));
        assert_eq!(primary.as_deref(), Some("DP-1"));
    }

    #[test]
    fn skips_disconnected_preferences() {
        let primary = resolve_primary(&v(&["DP-9", "HDMI-A-1"]), &v(&["eDP-1", "HDMI-A-1"]));
        assert_eq!(primary.as_deref(), Some("HDMI-A-1"));
    }

    #[test]
    fn falls_back_to_first_screen() {
        assert_eq!(
            resolve_primary(&v(&["DP-9"]), &v(&["eDP-1", "DP-2"])).as_deref(),
            Some("eDP-1")
        );
        assert_eq!(
            resolve_primary(&[], &v(&["eDP-1", "DP-2"])).as_deref(),
            Some("eDP-1")
        );
    }

    #[test]
    fn no_screens_means_no_primary() {
        assert_eq!(resolve_primary(&v(&["DP-1"]), &[]), None);
    }
}
