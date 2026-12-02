//! `config.toml` loading. The format and semantics are inherited from the AGS
//! implementation and must stay compatible (Home Manager/Stylix generate it):
//!
//! - Path: `$HF_SHELL_THEME_CONFIG`, else `$XDG_CONFIG_HOME/hf-shell/config.toml`.
//!   A missing file means defaults.
//! - `[colors]`: eleven colour roles, 6 or 8 hex digits (`RRGGBB[AA]`), `#`
//!   optional. Colour keys are also accepted at the top level. One invalid
//!   colour resets the whole theme (colours and opacity) to defaults.
//! - `[appearance] background_opacity`: number in 0..=1, default 1. Out of
//!   range or non-numeric values are ignored with a warning.
//! - `[outputs] primary`: connector names in priority order. Non-string
//!   entries are skipped.
//! - `[notifications.timeouts] low/normal/critical`: popup countdowns in
//!   seconds, 0 = until closed; defaults 6, 10, 0 (the AGS values). Other
//!   values are clamped to 0.1 s ..= 24 h, a negative or non-numeric one
//!   keeps that key's default; both with a warning.
//! - Unknown sections and keys are ignored.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};
use toml::Table;

/// Colour roles, in the order they are documented in README.md.
pub const COLOR_NAMES: [&str; 11] = [
    "bg",
    "surface",
    "on_surface",
    "border",
    "fg",
    "muted",
    "primary",
    "secondary",
    "danger",
    "warning",
    "on_accent",
];

/// Default palette (Doom One). Mirrored in `qml/theme/Theme.qml`, which uses
/// it only until the first `state.theme` snapshot arrives.
const DEFAULT_COLORS: [&str; 11] = [
    "#1c1e24", "#1c1f24", "#bbc2cf", "#3f444a", "#bbc2cf", "#7f8490", "#51afef", "#c678dd",
    "#ff6c6b", "#e5c07b", "#1c1f24",
];

pub const DEFAULT_BACKGROUND_OPACITY: f64 = 1.0;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Theme {
    /// Role → colour as written in CSS order (`#RRGGBB` or `#RRGGBBAA`).
    pub colors: BTreeMap<&'static str, String>,
    pub background_opacity: f64,
}

impl Default for Theme {
    fn default() -> Self {
        Self {
            colors: COLOR_NAMES
                .iter()
                .copied()
                .zip(DEFAULT_COLORS.iter().map(|c| c.to_string()))
                .collect(),
            background_opacity: DEFAULT_BACKGROUND_OPACITY,
        }
    }
}

impl Theme {
    /// Payload for `state.theme`. Colours are converted to Qt's notation
    /// (`#AARRGGBB` for colours with alpha) so QML can assign them directly.
    pub fn to_ui(&self) -> Value {
        let colors: BTreeMap<_, _> = self
            .colors
            .iter()
            .map(|(name, color)| (*name, qt_color(color)))
            .collect();
        json!({ "colors": colors, "background_opacity": self.background_opacity })
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Outputs {
    /// Preferred primary outputs by connector name, highest priority first.
    pub primary: Vec<String>,
}

/// Popup countdowns per urgency, in milliseconds (0 = until closed).
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Timeouts {
    pub low: u64,
    pub normal: u64,
    pub critical: u64,
}

impl Default for Timeouts {
    fn default() -> Self {
        Self {
            low: 6000,
            normal: 10000,
            critical: 0,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Notifications {
    pub timeouts: Timeouts,
}

impl Notifications {
    /// Payload for `state.notifications`.
    pub fn to_ui(&self) -> Value {
        json!(self)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Config {
    pub theme: Theme,
    pub outputs: Outputs,
    pub notifications: Notifications,
}

pub fn config_path() -> PathBuf {
    if let Some(path) = std::env::var_os("HF_SHELL_THEME_CONFIG").filter(|p| !p.is_empty()) {
        return PathBuf::from(path);
    }
    let config_home = std::env::var_os("XDG_CONFIG_HOME")
        .filter(|p| !p.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let home = std::env::var_os("HOME").unwrap_or_default();
            PathBuf::from(home).join(".config")
        });
    config_home.join("hf-shell").join("config.toml")
}

/// Load the config, logging (not failing) on problems. Never blocks for long:
/// it is a single small file read.
pub fn load(path: &Path) -> Config {
    let contents = match std::fs::read_to_string(path) {
        Ok(contents) => contents,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            tracing::info!(path = %path.display(), "no config file, using defaults");
            return Config::default();
        }
        Err(err) => {
            tracing::warn!(path = %path.display(), %err, "failed to read config, using defaults");
            return Config::default();
        }
    };
    let (config, warnings) = parse(&contents);
    for warning in warnings {
        tracing::warn!(path = %path.display(), "{warning}");
    }
    config
}

/// Parse config contents. Returns the resolved config and human-readable
/// warnings for everything that was ignored or reset.
pub fn parse(contents: &str) -> (Config, Vec<String>) {
    let mut warnings = Vec::new();
    let table: Table = match contents.parse() {
        Ok(table) => table,
        Err(err) => {
            warnings.push(format!("invalid TOML, using defaults: {err}"));
            return (Config::default(), warnings);
        }
    };

    let theme = match parse_theme(&table, &mut warnings) {
        Ok(theme) => theme,
        Err(err) => {
            warnings.push(format!("invalid theme, using default theme: {err}"));
            Theme::default()
        }
    };
    let outputs = parse_outputs(&table, &mut warnings);
    let notifications = parse_notifications(&table, &mut warnings);

    (
        Config {
            theme,
            outputs,
            notifications,
        },
        warnings,
    )
}

fn parse_theme(table: &Table, warnings: &mut Vec<String>) -> Result<Theme, String> {
    let mut theme = Theme::default();

    // Top-level colour keys first, then `[colors]`, so the section wins.
    let colors_section = table.get("colors").and_then(|v| v.as_table());
    let sources = [Some(table), colors_section];
    for source in sources.into_iter().flatten() {
        for (key, value) in source {
            let Some(&name) = COLOR_NAMES.iter().find(|n| **n == key) else {
                continue;
            };
            let raw = value
                .as_str()
                .ok_or_else(|| format!("colors.{key}: expected a string"))?;
            theme.colors.insert(
                name,
                normalize_color(raw).map_err(|e| format!("colors.{key}: {e}"))?,
            );
        }
    }

    if let Some(value) = table
        .get("appearance")
        .and_then(|a| a.get("background_opacity"))
    {
        let opacity = value
            .as_float()
            .or_else(|| value.as_integer().map(|i| i as f64));
        match opacity {
            Some(o) if (0.0..=1.0).contains(&o) => theme.background_opacity = o,
            _ => warnings.push(
                "ignoring appearance.background_opacity: expected a number between 0 and 1".into(),
            ),
        }
    }

    Ok(theme)
}

fn parse_outputs(table: &Table, warnings: &mut Vec<String>) -> Outputs {
    let Some(value) = table.get("outputs").and_then(|o| o.get("primary")) else {
        return Outputs::default();
    };
    let Some(array) = value.as_array() else {
        warnings.push("ignoring outputs.primary: expected an array of strings".into());
        return Outputs::default();
    };
    Outputs {
        primary: array
            .iter()
            .filter_map(|v| v.as_str().map(str::to_owned))
            .collect(),
    }
}

/// Positive popup timeouts are kept in this range (seconds): at least one
/// countdown step, at most a day (0 is "until closed").
const MIN_TIMEOUT_SECONDS: f64 = 0.1;
const MAX_TIMEOUT_SECONDS: f64 = 86_400.0;

fn parse_notifications(table: &Table, warnings: &mut Vec<String>) -> Notifications {
    let mut timeouts = Timeouts::default();
    let section = table
        .get("notifications")
        .and_then(|n| n.get("timeouts"))
        .and_then(|t| t.as_table());
    if let Some(section) = section {
        for (key, slot) in [
            ("low", &mut timeouts.low),
            ("normal", &mut timeouts.normal),
            ("critical", &mut timeouts.critical),
        ] {
            let Some(value) = section.get(key) else {
                continue;
            };
            let seconds = value
                .as_float()
                .or_else(|| value.as_integer().map(|i| i as f64));
            match seconds {
                Some(0.0) => *slot = 0,
                Some(s) if s > 0.0 && s.is_finite() => {
                    let clamped = s.clamp(MIN_TIMEOUT_SECONDS, MAX_TIMEOUT_SECONDS);
                    if clamped != s {
                        warnings.push(format!(
                            "notifications.timeouts.{key}: {s} s is outside {MIN_TIMEOUT_SECONDS}..={MAX_TIMEOUT_SECONDS} s, using {clamped} s"
                        ));
                    }
                    *slot = (clamped * 1000.0).round() as u64;
                }
                _ => warnings.push(format!(
                    "ignoring notifications.timeouts.{key}: expected seconds (a number >= 0)"
                )),
            }
        }
    }
    Notifications { timeouts }
}

/// Accept `RRGGBB`, `RRGGBBAA`, with or without `#`; return `#`-prefixed form.
pub fn normalize_color(value: &str) -> Result<String, String> {
    let hex = value.trim().strip_prefix('#').unwrap_or(value.trim());
    if (hex.len() == 6 || hex.len() == 8) && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        Ok(format!("#{hex}"))
    } else {
        Err(format!("expected a 6 or 8 digit hex color, got {value:?}"))
    }
}

/// `#RRGGBBAA` (CSS) → `#AARRGGBB` (Qt). Six-digit colours are unchanged.
fn qt_color(color: &str) -> String {
    match color.len() {
        9 => format!("#{}{}", &color[7..9], &color[1..7]),
        _ => color.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn theme(contents: &str) -> Theme {
        parse(contents).0.theme
    }

    #[test]
    fn empty_file_is_defaults() {
        let (config, warnings) = parse("");
        assert_eq!(config, Config::default());
        assert!(warnings.is_empty());
    }

    #[test]
    fn stylix_colors_without_hash() {
        let t = theme("[colors]\nbg = \"21242b\"\nprimary = \"61afef\"\n");
        assert_eq!(t.colors["bg"], "#21242b");
        assert_eq!(t.colors["primary"], "#61afef");
        assert_eq!(t.colors["fg"], "#bbc2cf", "unset roles keep defaults");
    }

    #[test]
    fn eight_digit_colors_convert_to_qt_order() {
        let t = theme("[colors]\nbg = \"#11223380\"\n");
        assert_eq!(t.colors["bg"], "#11223380");
        assert_eq!(t.to_ui()["colors"]["bg"], "#80112233");
    }

    #[test]
    fn top_level_colors_are_accepted() {
        let t = theme("fg = \"#ffffff\"\n");
        assert_eq!(t.colors["fg"], "#ffffff");
    }

    #[test]
    fn invalid_color_resets_whole_theme() {
        let (config, warnings) = parse(
            "[colors]\nbg = \"#123\"\nfg = \"#ffffff\"\n[appearance]\nbackground_opacity = 0.5\n",
        );
        assert_eq!(config.theme, Theme::default());
        assert_eq!(warnings.len(), 1);
    }

    #[test]
    fn opacity_in_range_is_applied() {
        assert_eq!(
            theme("[appearance]\nbackground_opacity = 0.7\n").background_opacity,
            0.7
        );
        assert_eq!(
            theme("[appearance]\nbackground_opacity = 0\n").background_opacity,
            0.0
        );
    }

    #[test]
    fn opacity_out_of_range_is_ignored() {
        let (config, warnings) =
            parse("[appearance]\nbackground_opacity = 1.5\n[colors]\nbg = \"000000\"\n");
        assert_eq!(config.theme.background_opacity, 1.0);
        assert_eq!(
            config.theme.colors["bg"], "#000000",
            "other settings still apply"
        );
        assert_eq!(warnings.len(), 1);
    }

    #[test]
    fn primary_outputs_in_order() {
        let (config, _) = parse("[outputs]\nprimary = [\"DP-1\", \"HDMI-A-1\", 3]\n");
        assert_eq!(config.outputs.primary, vec!["DP-1", "HDMI-A-1"]);
    }

    #[test]
    fn popup_timeouts_default_to_ags_values() {
        let (config, _) = parse("");
        assert_eq!(
            config.notifications.timeouts,
            Timeouts {
                low: 6000,
                normal: 10000,
                critical: 0
            }
        );
    }

    #[test]
    fn popup_timeouts_in_seconds() {
        let (config, warnings) =
            parse("[notifications.timeouts]\nlow = 1.5\nnormal = 4\ncritical = 30\n");
        assert_eq!(
            config.notifications.timeouts,
            Timeouts {
                low: 1500,
                normal: 4000,
                critical: 30000
            }
        );
        assert!(warnings.is_empty());
        assert_eq!(
            config.notifications.to_ui(),
            json!({ "timeouts": { "low": 1500, "normal": 4000, "critical": 30000 } })
        );
    }

    #[test]
    fn invalid_popup_timeout_keeps_its_default() {
        let (config, warnings) = parse(
            "[notifications.timeouts]\nlow = -1\nnormal = \"5\"\ncritical = 0\n[colors]\nbg = \"000000\"\n",
        );
        assert_eq!(config.notifications.timeouts.low, 6000);
        assert_eq!(config.notifications.timeouts.normal, 10000);
        assert_eq!(config.notifications.timeouts.critical, 0);
        assert_eq!(
            config.theme.colors["bg"], "#000000",
            "other settings still apply"
        );
        assert_eq!(warnings.len(), 2);
    }

    #[test]
    fn popup_timeouts_are_clamped_to_their_range() {
        let (config, warnings) =
            parse("[notifications.timeouts]\nlow = 0.0001\nnormal = 100000\ncritical = 86400\n");
        let t = config.notifications.timeouts;
        assert_eq!(t.low, 100, "a positive value never means until-closed");
        assert_eq!(t.normal, 86_400_000, "capped at 24 h");
        assert_eq!(t.critical, 86_400_000, "24 h itself is fine");
        assert_eq!(warnings.len(), 2);
    }

    #[test]
    fn zero_popup_timeout_means_until_closed() {
        let (config, warnings) = parse("[notifications.timeouts]\nlow = 0\n");
        assert_eq!(config.notifications.timeouts.low, 0);
        assert!(warnings.is_empty());
    }

    #[test]
    fn unknown_keys_are_ignored() {
        let (config, warnings) = parse("[colors]\nnope = \"zz\"\n[other]\nx = 1\n");
        assert_eq!(config, Config::default());
        assert!(warnings.is_empty());
    }

    #[test]
    fn invalid_toml_is_defaults() {
        let (config, warnings) = parse("[colors\n");
        assert_eq!(config, Config::default());
        assert_eq!(warnings.len(), 1);
    }

    #[test]
    fn missing_file_is_defaults() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(load(&dir.path().join("config.toml")), Config::default());
    }
}
