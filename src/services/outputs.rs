//! Primary output resolution. The UI reports which screens exist
//! (`ui.screens`); the backend decides which one is "primary" (the output
//! that gets notification popups, the OSD and the tray) and publishes it as
//! `state.primary_output`.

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

#[cfg(test)]
mod tests {
    use super::*;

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
