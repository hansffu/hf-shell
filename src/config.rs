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
//! - `[appearance] scale`: UI scale of the whole shell (the UI process's
//!   `QT_SCALE_FACTOR`), 0.5..=3, default 1. Out of range or non-numeric
//!   values are ignored with a warning; an invalid theme doesn't reset it.
//! - Sizes in shell logical px (before `scale`), whole px, each optional;
//!   out of range or non-numeric: the default, with a warning; an invalid
//!   theme doesn't reset them. `[appearance] font_size` 8..=32 (12),
//!   `bar_width` 28..=96 (40), `edge_width` 0..=32 (7; 0 = no edges);
//!   `[notifications] font_size` 8..=32 (14), `width` 280..=1200 (440),
//!   `max_width` width..=1200 (560; below `width`: `width`, with a warning),
//!   `icon_size` 16..=128 (48). They ride `state.theme` /
//!   `state.notifications`, so they apply without a UI restart.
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
pub const DEFAULT_SCALE: f64 = 1.0;
const SCALE_RANGE: std::ops::RangeInclusive<f64> = 0.5..=3.0;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Theme {
    /// Role → colour as written in CSS order (`#RRGGBB` or `#RRGGBBAA`).
    pub colors: BTreeMap<&'static str, String>,
    pub background_opacity: f64,
    /// `[appearance]` sizes (not reset by an invalid colour).
    pub sizes: Sizes,
}

/// `[appearance]` sizes in shell logical px (before `scale`).
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct Sizes {
    /// Base text size of the bar, panels and tooltips.
    pub font_size: u32,
    /// The bar (strip) and its strut.
    pub bar_width: u32,
    /// The frame's top/right/bottom edges and their struts; 0 = none.
    pub edge_width: u32,
}

impl Default for Sizes {
    fn default() -> Self {
        Self {
            font_size: 12,
            bar_width: 40,
            edge_width: 7,
        }
    }
}

/// `[notifications]` sizes in shell logical px (before `scale`).
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct NotificationSizes {
    /// Body text; the title is 2 px larger, the app line 2 px smaller.
    pub font_size: u32,
    /// Card width; it grows with wide outputs up to `max_width`.
    pub width: u32,
    pub max_width: u32,
    pub icon_size: u32,
}

impl Default for NotificationSizes {
    fn default() -> Self {
        Self {
            font_size: 14,
            width: 440,
            max_width: 560,
            icon_size: 48,
        }
    }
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
            sizes: Sizes::default(),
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
        json!({
            "colors": colors,
            "background_opacity": self.background_opacity,
            "sizes": self.sizes,
        })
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
    pub sizes: NotificationSizes,
}

impl Notifications {
    /// Payload for `state.notifications`.
    pub fn to_ui(&self) -> Value {
        json!(self)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Config {
    pub theme: Theme,
    pub outputs: Outputs,
    pub notifications: Notifications,
    /// `[appearance] scale`: the UI process's `QT_SCALE_FACTOR`.
    pub scale: f64,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            theme: Theme::default(),
            outputs: Outputs::default(),
            notifications: Notifications::default(),
            scale: DEFAULT_SCALE,
        }
    }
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

    let mut theme = match parse_theme(&table, &mut warnings) {
        Ok(theme) => theme,
        Err(err) => {
            warnings.push(format!("invalid theme, using default theme: {err}"));
            Theme::default()
        }
    };
    theme.sizes = parse_sizes(&table, &mut warnings);
    let outputs = parse_outputs(&table, &mut warnings);
    let notifications = parse_notifications(&table, &mut warnings);
    let scale = parse_scale(&table, &mut warnings);

    (
        Config {
            theme,
            outputs,
            notifications,
            scale,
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

fn parse_scale(table: &Table, warnings: &mut Vec<String>) -> f64 {
    let Some(value) = table.get("appearance").and_then(|a| a.get("scale")) else {
        return DEFAULT_SCALE;
    };
    match value
        .as_float()
        .or_else(|| value.as_integer().map(|i| i as f64))
    {
        Some(scale) if SCALE_RANGE.contains(&scale) => scale,
        _ => {
            warnings.push(format!(
                "ignoring appearance.scale: expected a number between {} and {}",
                SCALE_RANGE.start(),
                SCALE_RANGE.end()
            ));
            DEFAULT_SCALE
        }
    }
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
    Notifications {
        timeouts,
        sizes: parse_notification_sizes(table, warnings),
    }
}

/// A size in whole px from `[section] key`: absent -> `default`; outside
/// `range` or not a number -> `default` with a warning.
fn size(
    table: &Table,
    section: &str,
    key: &str,
    range: std::ops::RangeInclusive<u32>,
    default: u32,
    warnings: &mut Vec<String>,
) -> u32 {
    let Some(value) = table.get(section).and_then(|s| s.get(key)) else {
        return default;
    };
    let number = value
        .as_float()
        .or_else(|| value.as_integer().map(|i| i as f64))
        .filter(|n| n.is_finite())
        .map(f64::round);
    match number {
        Some(n) if n >= f64::from(*range.start()) && n <= f64::from(*range.end()) => n as u32,
        _ => {
            warnings.push(format!(
                "ignoring {section}.{key}: expected a size between {} and {} px",
                range.start(),
                range.end()
            ));
            default
        }
    }
}

fn parse_sizes(table: &Table, warnings: &mut Vec<String>) -> Sizes {
    let d = Sizes::default();
    Sizes {
        font_size: size(
            table,
            "appearance",
            "font_size",
            8..=32,
            d.font_size,
            warnings,
        ),
        bar_width: size(
            table,
            "appearance",
            "bar_width",
            28..=96,
            d.bar_width,
            warnings,
        ),
        edge_width: size(
            table,
            "appearance",
            "edge_width",
            0..=32,
            d.edge_width,
            warnings,
        ),
    }
}

fn parse_notification_sizes(table: &Table, warnings: &mut Vec<String>) -> NotificationSizes {
    let d = NotificationSizes::default();
    let n = "notifications";
    let width = size(table, n, "width", 280..=1200, d.width, warnings);
    let mut max_width = size(table, n, "max_width", 280..=1200, d.max_width, warnings);
    let max_set = table.get(n).and_then(|s| s.get("max_width")).is_some();
    if max_width < width && max_set {
        warnings.push(format!(
            "notifications.max_width {max_width} is below width {width}, using {width}"
        ));
        max_width = width;
    }
    // Unset: never below the width.
    max_width = max_width.max(width);
    NotificationSizes {
        font_size: size(table, n, "font_size", 8..=32, d.font_size, warnings),
        width,
        max_width,
        icon_size: size(table, n, "icon_size", 16..=128, d.icon_size, warnings),
    }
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
    fn ui_scale_defaults_to_one() {
        assert_eq!(parse("").0.scale, 1.0);
    }

    #[test]
    fn ui_scale_in_range_is_applied() {
        assert_eq!(parse("[appearance]\nscale = 1.25\n").0.scale, 1.25);
        assert_eq!(parse("[appearance]\nscale = 2\n").0.scale, 2.0);
    }

    #[test]
    fn ui_scale_out_of_range_or_not_a_number_is_ignored() {
        for value in ["0.4", "3.5", "\"1.5\"", "0"] {
            let (config, warnings) = parse(&format!("[appearance]\nscale = {value}\n"));
            assert_eq!(config.scale, 1.0, "scale = {value}");
            assert_eq!(warnings.len(), 1, "scale = {value}");
        }
    }

    #[test]
    fn ui_scale_survives_an_invalid_theme() {
        let (config, _) = parse("[appearance]\nscale = 1.5\n[colors]\nbg = \"nope\"\n");
        assert_eq!(config.theme, Theme::default());
        assert_eq!(config.scale, 1.5);
    }

    #[test]
    fn sizes_default_to_the_built_in_metrics() {
        let config = parse("").0;
        assert_eq!(
            config.theme.sizes,
            Sizes {
                font_size: 12,
                bar_width: 40,
                edge_width: 7
            }
        );
        assert_eq!(
            config.notifications.sizes,
            NotificationSizes {
                font_size: 14,
                width: 440,
                max_width: 560,
                icon_size: 48
            }
        );
    }

    #[test]
    fn sizes_in_range_are_applied_and_rounded() {
        let (config, warnings) = parse(
            "[appearance]\nfont_size = 14\nbar_width = 56.4\nedge_width = 0\n\
             [notifications]\nfont_size = 16\nwidth = 480\nmax_width = 640\nicon_size = 64\n",
        );
        assert!(warnings.is_empty(), "{warnings:?}");
        assert_eq!(
            config.theme.sizes,
            Sizes {
                font_size: 14,
                bar_width: 56,
                edge_width: 0
            }
        );
        assert_eq!(
            config.notifications.sizes,
            NotificationSizes {
                font_size: 16,
                width: 480,
                max_width: 640,
                icon_size: 64
            }
        );
    }

    #[test]
    fn sizes_out_of_range_or_not_numbers_keep_their_defaults() {
        let (config, warnings) = parse(
            "[appearance]\nfont_size = 4\nbar_width = 200\nedge_width = -1\n\
             [notifications]\nfont_size = \"big\"\nwidth = 100\nicon_size = 0\n",
        );
        assert_eq!(config.theme.sizes, Sizes::default());
        assert_eq!(config.notifications.sizes, NotificationSizes::default());
        assert_eq!(warnings.len(), 6, "{warnings:?}");
    }

    #[test]
    fn notification_max_width_below_width_is_the_width() {
        let (config, warnings) = parse("[notifications]\nwidth = 500\nmax_width = 450\n");
        assert_eq!(config.notifications.sizes.width, 500);
        assert_eq!(config.notifications.sizes.max_width, 500);
        assert_eq!(warnings.len(), 1);
    }

    #[test]
    fn notification_width_above_the_default_max_raises_it_silently() {
        let (config, warnings) = parse("[notifications]\nwidth = 600\n");
        assert_eq!(config.notifications.sizes.max_width, 600);
        assert!(warnings.is_empty(), "{warnings:?}");
    }

    #[test]
    fn sizes_survive_an_invalid_theme() {
        let (config, _) = parse("[appearance]\nbar_width = 48\n[colors]\nbg = \"nope\"\n");
        assert_eq!(config.theme.colors, Theme::default().colors);
        assert_eq!(config.theme.sizes.bar_width, 48);
    }

    #[test]
    fn sizes_reach_the_ui_payloads() {
        let config = parse("[appearance]\nedge_width = 0\n").0;
        assert_eq!(
            config.theme.to_ui()["sizes"],
            json!({ "font_size": 12, "bar_width": 40, "edge_width": 0 })
        );
        assert_eq!(
            config.notifications.to_ui()["sizes"],
            json!({ "font_size": 14, "width": 440, "max_width": 560, "icon_size": 48 })
        );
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
            json!({
                "timeouts": { "low": 1500, "normal": 4000, "critical": 30000 },
                "sizes": { "font_size": 14, "width": 440, "max_width": 560, "icon_size": 48 }
            })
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
