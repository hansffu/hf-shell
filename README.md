# just a bar ++ made for myself

A vertical desktop shell for [Niri](https://github.com/YaLTeR/niri). The UI is
[Quickshell](https://quickshell.org) (QML); a Rust backend owns configuration,
state and custom integrations, and doubles as a CLI for keybindings.

> **Migration in progress.** This branch replaces the AGS/Astal implementation
> (still on `main` and tagged `ags-final`). It currently ships the bar with a
> clock and its calendar panel, niri workspaces and workspace apps, network (Wi-Fi/Ethernet), bluetooth and sound panels, battery indicator, system tray, settings panel (primary monitor); see [TODO.org](TODO.org) for the backlog.

## Install

The flake exposes `packages.x86_64-linux.default` (also `.hf-shell`). It runs
on nixpkgs ≥ 26.05 (Quickshell ≥ 0.3.0), so `inputs.nixpkgs.follows` works.

```nix
inputs.hf-shell = {
  url = "github:hansffu/hf-shell";
  inputs.nixpkgs.follows = "nixpkgs";
};
# ...
home.packages = [ inputs.hf-shell.packages.x86_64-linux.default ];
```

Start it from Niri:

```nix
programs.niri.settings.spawn-at-startup = [ { command = [ "hf-shell" ]; } ];
```

## CLI

`hf-shell` with no arguments (or `hf-shell run`) starts the shell. Only one
instance runs per socket; a second start exits with "already running".
Every other subcommand talks to the running shell:

| Command | Effect |
| --- | --- |
| `hf-shell status` | Version, uptime, whether the UI and niri are connected, primary output, backlight device, config path |
| `hf-shell bar toggle\|show\|hide [--output DP-1]` | Show/hide the bar on all or one output |
| `hf-shell panel open\|toggle NAME [--output DP-1]` | Open/toggle a bar panel (`clock`, `notifications`, `bluetooth`, `network`, `sound`, `settings`, `sysmon`, `screen`); one panel is open at a time |
| `hf-shell panel close [NAME]` | Close the named panel, or whichever is open |
| `hf-shell ui ping` | Round-trip to the UI process |
| `hf-shell ui inspect` | State the UI currently holds and renders (JSON) |

Add `--json` for machine-readable output. Exit codes: `0` success, `1` error,
`2` shell not running or UI not connected.

Without `--output`, panels open on the primary output (see below). Opening a
panel on an unknown output or on a hidden bar fails with exit code 1.

Niri keybinding examples:

```nix
programs.niri.settings.binds."Mod+B".action.spawn = [ "hf-shell" "bar" "toggle" ];
programs.niri.settings.binds."Mod+C".action.spawn = [ "hf-shell" "panel" "toggle" "clock" ];
```

Panels close with Escape (they take the keyboard while open) or a click
anywhere outside them; clicking another bar button switches panels.

If the UI process crashes or is killed (e.g. `pkill quickshell`), the backend
restarts it with backoff and restores its state; killing `hf-shell` also stops
the UI.

## Notifications and OSD

hf-shell is the notification server (`org.freedesktop.Notifications`, via
Quickshell). Popups show at the top right of the primary output, newest
first (at most five), in one container that drops out of the frame's
top-right corner (part of the frame: same colour, blur and shadow; above
fullscreen windows while popups show). A positive app timeout is in
milliseconds (`notify-send -t 2000` shows a popup for 2 s), and zero keeps
the popup until closed. With no app timeout or `-1`, the configured urgency
defaults apply (low 6 s, normal 10 s, critical until closed).
A new card drops in at the top; a dismissed one slides off to the right, a
timed-out one rises and fades; the last one goes up with the container.
A card shows the app's name above the title (16 px), the body (14 px, up to
six lines in a popup, four in the centre, where the app line also says when
it came), and the actions side by side. Cards are 440 px wide, 11 % of the
output's width on wide outputs (at most 560 px, and never more than half the output); see `[notifications]` sizes
under Theming. Body markup is shown as
plain text; progress (`value`) and `transient` hints aren't used yet.

```toml
# Popup countdowns in seconds; 0 = until closed.
[notifications.timeouts]
low = 6
normal = 10
critical = 0
```

A negative or non-numeric value keeps that key's default (with a warning in
the log); changes apply to popups shown after the config reload. Hovering a popup, or being away
(no input for 60 s), pauses its countdown. Clicking a card runs the app's
default action; action buttons run theirs (which closes the notification
unless the app marked it resident).

The bell button (below the clock) shows the unread count and opens the
notification centre: unread notifications by urgency, then the history (the
last 80, kept after their popup or app closed them). The centre also has do
not disturb (notifications are kept but don't pop up) and "Clear history".

What is kept where:

- A popup that runs out only disappears; the app is not told, so its actions
  still work from the centre.
- The popup's close button dismisses it at the app; a centre card's close
  button also deletes it from the history.
- **Dismiss all** appears above a stack of two or more popups. It dismisses
  them at their apps and keeps their history entries as read.
- Clear history (and the 80-entry limit) closes still-open notifications at
  the app as *expired* (reason 1) instead of leaving them open unseen.
- History and do not disturb live in the UI: a UI restart (crash,
  `pkill quickshell`) loses them, along with the notifications themselves
  (apps see the server go away). A QML hot reload during development keeps
  them, as read history without popups.
- A replacement (`notify-send -r`, same id) updates a shown popup in
  place: same card and place in the stack, countdown restarted; without
  a popup it pops a new one. Either way it is unread again, at the top of
  the centre.
- Quickshell 0.3 limits: an app re-sending identical content (same
  replaces-id, nothing changed) neither re-pops nor moves to the top.
  Images sent as data (not a file) are only available while the
  notification is open; the history then shows the app icon.

The OSD shows volume and microphone changes of the default devices (not a
switch of the default) and screen brightness for 1.4 s, as a notch out of the
primary output's top edge (drawn in the frame's `hf-shell-bar` surface, also
while the bar is hidden; above fullscreen windows while it shows).
Brightness follows the first `/sys/class/backlight` device with a maximum,
via inotify and kernel uevents (a device that appears later is picked up).
Popups and OSD are drawn in the frame's `hf-shell-bar` surface; there is no
separate notification surface (the former `hf-shell-notifications`
namespace is gone, so drop any niri layer rule for it).

## System monitor

The bar's system monitor shows CPU %, memory % (MemTotal − MemAvailable) and
the CPU temperature, each in the danger colour above 70 % / 70 % / at 70 °.
Its panel adds the load average, used/available memory, processes, uptime
and 90-second graphs. One 1 s sampler for all bars reads `/proc` and the
CPU sensors (hwmon chips like `coretemp`/`k10temp`/`zenpower` or CPU-looking
labels, else CPU thermal zones; the hottest one), found once at UI start.

## Screen toolkit

The screen toolkit panel runs `scripts/screen-toolkit` (installed with its
tools on its PATH): screenshots to annotate in satty (region, full screen,
the focused window, screenshotted by niri itself: `niri msg action screenshot-window`, which also copies it to the clipboard), measure, pin a
region or an image as a window, colour picker, palette, OCR, QR/barcodes,
and Lens (**uploads the region to uguu.se** and opens Google Lens). Results
go to the clipboard and a notification. Screen capture (MP4/GIF; region or
full screen; manual or 10/30/60 s) records until the bar's stop
button; a UI restart ends a recording. Settings, as environment variables
of the shell:

| Variable | Default |
| --- | --- |
| `SCREEN_TOOLKIT_SCREENSHOT_DIR` | `~/Pictures/Screenshots` |
| `SCREEN_TOOLKIT_VIDEO_DIR` | `~/Videos` |
| `SCREEN_TOOLKIT_FILENAME_FORMAT` | `%Y-%m-%d_%H-%M-%S` |
| `SCREEN_TOOLKIT_OCR_LANG` | `eng` |

Pins are normal windows titled `Pinned: <file>`; a client can't ask niri
to float a window, so float them with a window rule:

```kdl
window-rule {
    match title="^Pinned: "
    open-floating true
}
```

## Niri

The bar shows, per output, niri's workspaces (pills, centred; click to focus)
and the windows of that output's active workspace (app icons in column/row
order, floating windows last; click to focus, hover for the title). Open
panels close when a window opens, a window gets focus, or a workspace is
focused.

The backend connects to `$NIRI_SOCKET` (or finds `niri.*.sock` in
`$XDG_RUNTIME_DIR`) using niri's `niri-ipc` crate, pinned to one niri release
(`Cargo.toml`); bump it together with niri. Events a newer niri adds are
skipped. Without niri the bar simply shows no workspaces, and the backend
reconnects when niri comes back.

App icons come from the window's desktop entry (matched by app id,
case-insensitively or via `StartupWMClass`; hidden entries count), else an
icon named like the app id, else `application-x-executable`, looked up in
`HF_SHELL_ICON_THEME`. The package adds Adwaita and hicolor as fallback icon
directories; note that Qt (unlike GTK) only falls back to them through the
theme's `Inherits=` chain.

## Theming

`hf-shell` loads bundled defaults, then watches `$XDG_CONFIG_HOME/hf-shell/config.toml` for runtime overrides. Set `HF_SHELL_THEME_CONFIG` to point at another TOML file.

Use `[colors]` for the theme palette and `[appearance]` for background opacity, the UI scale and sizes.

```toml
[colors]
bg = "#1c1e24"
surface = "#1c1f24"
on_surface = "#bbc2cf"
border = "#3f444a"
fg = "#bbc2cf"
muted = "#7f8490"
primary = "#51afef"
secondary = "#c678dd"
danger = "#ff6c6b"
warning = "#e5c07b"
on_accent = "#1c1f24"

[appearance]
background_opacity = 0.8
scale = 1.25

# Sizes (all optional; the defaults shown)
font_size = 12   # bar, panels, tooltips (8-32)
bar_width = 40   # the bar (28-96)
edge_width = 7   # the frame's top/right/bottom border (0-32; 0 = none)

[notifications]
font_size = 14   # body; title +2, app line -2 (8-32)
width = 440      # card width (280-1200) ...
max_width = 560  # ... growing to 11 % of a wide output, up to this (width-1200)
icon_size = 48   # (16-128)
```

Sizes are logical px of the output (niri's scale applies), before `scale`. A value out of range or not a number keeps its default (with a warning in the log). Size changes apply at once; only `scale` restarts the UI. With `edge_width = 0` there is no border: the frame is just the bar (square hole corners, one strut), and the OSD, the popups and panels meet the screen's edges square (no tails into an edge that isn't there; a panel keeps its tails into the bar).

Colours are 6 or 8 hex digits (`RRGGBB` or `RRGGBBAA`); the `#` is optional. If any colour is invalid the whole theme falls back to the defaults and a warning is logged.

`background_opacity` ranges from 0 to 1 and defaults to 1. It sets the alpha multiplier for the bar, panels, and tray menus. Panel sections use a lighter tint and softer inset shadows when the panel is translucent. The bar is part of a frame around each screen: a 40 logical px strip on the left plus 7 px edges at the top, right and bottom (`bar_width`, `edge_width`), around a hole with 12 px rounded inner corners and a soft shadow into the hole. The frame is one full-output layer surface (`hf-shell-bar`, not exclusive); four invisible 1 px surfaces with namespace `hf-shell-strut` reserve the strip and the edges (windows get the hole), so no niri `struts` setting is needed. The frame asks the compositor to blur behind it (ext-background-effect, niri ≥ 26.04): the frame minus the hole, plus the exact shapes of an open panel and the OSD notch, which are drawn inside the same surface (curved joins included), so they always share one blur. Configure it with a niri layer rule matching `^hf-shell-bar$`: `background-effect { blur false }` turns it off, `xray`, `noise` and `saturation` apply to frame, panels and notch alike. Don't match `hf-shell-strut` with a blur or shadow rule (nothing is drawn there). While a panel is open, the bar's surface takes the clicks outside it on its output, and a transparent full-screen surface with namespace `hf-shell-scrim` catches them on the other outputs; don't blur it. With niri's own window gaps and `geometry-corner-radius`, pick values that look right next to the 12 px hole.

`scale` (0.5 to 3, default 1) sizes the whole shell on top of the output's own scale: bar, frame edges, panels, popups and the OSD, the strut sizes included: `bar_width` and `edge_width` (40 and 7 px by default) are compositor logical px at scale 1 and become bar_width × scale and edge_width × scale (a fraction is dropped for the struts: at 1.5 they reserve 60 and 10 px while the frame paints 10.5). It is the UI process's `QT_SCALE_FACTOR` (an inherited one is replaced; apps the shell starts get the session's own value back, or none), so changing it restarts the UI, which drops the notification history and do not disturb like any UI restart. `hf-shell ui inspect` reports positions in the UI's own (scaled) units.

For Stylix/Home Manager, generate the color roles from `config.lib.stylix.colors` and set the opacity in the same file.

```nix
{ config, pkgs, ... }:

let
  c = config.lib.stylix.colors;
  toToml = pkgs.formats.toml { };
in {
  xdg.configFile."hf-shell/config.toml".source = toToml.generate "config.toml" {
    colors = {
      bg = c.base00;
      surface = c.base01;
      on_surface = c.base05;
      border = c.base03;
      fg = c.base05;
      muted = c.base04;
      primary = c.base0D;
      secondary = c.base0E;
      danger = c.base08;
      warning = c.base0A;
      on_accent = c.base00;
    };
    appearance.background_opacity = 0.8;
  };
}
```

Component states are derived from the base roles: for example, active workspace uses `primary`, occupied workspace uses `secondary`, empty workspace uses transparent `secondary`, and hover colors are shaded from their base roles.

## Primary output

Notification popups, the OSD, and the system tray go on one "primary" output. List preferred outputs by connector name in priority order; the first one that is connected wins:

```toml
[outputs]
primary = ["DP-1", "HDMI-A-1"]
```

Find connector names with `niri msg outputs`. If none of the listed outputs is connected (or the list is empty), the first output is used. Changes to the file apply without restarting the shell.

The settings panel (gear button) can pick the primary monitor instead; that choice wins while the output is connected and is kept in `$XDG_STATE_HOME/hf-shell/primary-output` ("Automatic" removes it and goes back to the list above).

`hf-shell status` shows the resolved primary output. Panels opened from the CLI without `--output` use it, and so do the tray, the notification popups and the OSD (they move when it changes).

## Environment

| Variable | Purpose |
| --- | --- |
| `HF_SHELL_THEME_CONFIG` | Config file path (default `$XDG_CONFIG_HOME/hf-shell/config.toml`) |
| `HF_SHELL_ICON_THEME` | Icon theme for app icons (default `Papirus-Dark`; passed to Quickshell as `QS_ICON_THEME`) |
| `NIRI_SOCKET` | niri IPC socket (set by niri; otherwise found in `$XDG_RUNTIME_DIR`) |
| `HF_SHELL_SOCKET` | Control socket (default `$XDG_RUNTIME_DIR/hf-shell/hf-shell.sock`); a different socket gives an independent instance |
| `HF_SHELL_LOG` | Backend log filter, e.g. `debug` or `hf_shell::server=debug` (default `info`) |
| `HF_SHELL_QML_DIR` | Run QML from this directory instead of the installed copy (development; enables hot reload) |
| `HF_SHELL_QUICKSHELL` | Quickshell binary to run |
| `HF_SHELL_PROC_DIR`, `HF_SHELL_SYS_DIR` | `/proc` and `/sys` for the system monitor (tests) |
| `HF_SHELL_SCREEN_TOOLKIT` | Screen toolkit script (default: `scripts/screen-toolkit` next to the QML directory) |
| `HF_SHELL_BACKLIGHT_DIR` | Backlight class directory for the brightness OSD (default `/sys/class/backlight`; tests) |

## Development

```sh
nix develop
cargo test
cargo run                 # runs the QML from ./qml with hot reload
nix build                 # packaged build (also runs the tests)
```

End-to-end test (no display needed, works in sandboxed shells):

```sh
nix develop                           # provides sway, wayvnc, Mesa, pinned fonts, …
tests/e2e/headless.sh                 # builds ./ and tests it in headless sway
tests/e2e/headless.sh --bin ./result/bin/hf-shell   # test a packaged build instead
tests/e2e/headless.sh --scale 1.6     # look at it scaled (visual check, not a test)
tests/e2e/headless.sh --keep          # keep logs as well
tests/e2e/shot.sh --config my.toml    # ad-hoc screenshot (exploration)
```

The scripts run straight from the working tree; the dev shell only provides the tools, so editing `tests/e2e/` needs no rebuild.

It runs the real backend and Quickshell UI in headless sway with software OpenGL, fakes niri's IPC socket (`tests/e2e/fake-niri.py`, fixture state in `tests/e2e/fixtures/`), drives a scenario through the CLI, asserts on UI state (`hf-shell ui inspect`) and screen pixels, and saves a named screenshot at each scenario step in `.shots/e2e/` (plus `overview.png`; the previous run is kept in `.shots/e2e-prev/`). See `tests/e2e/headless.sh`.

`cargo run` uses `./qml` directly, so QML edits reload live; Rust changes need a restart. To try a build next to a running shell, give it its own socket: `HF_SHELL_SOCKET=/tmp/hf-dev.sock cargo run` (both bars will reserve space).

Architecture and conventions are described in [AGENTS.md](AGENTS.md).
