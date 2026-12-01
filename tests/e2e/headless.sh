#!/usr/bin/env bash
# tests/e2e/headless.sh: end-to-end scenario in headless sway. Run it from
# the dev shell, which provides the tools (see lib.sh).
set -euo pipefail
# shellcheck source=tests/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
#
# The scenario drives the shell through the CLI and asserts on CLI output and
# sampled pixels. At meaningful steps it calls `snapshot NAME`, which saves a
# screenshot for visual inspection: .shots/e2e/NAME.png and NAME-detail.png.
# The previous run's snapshots are moved to .shots/e2e-prev/ so the same
# step can be compared before and after a change.

usage() {
  cat <<'USAGE'
Usage: tests/e2e/headless.sh [--bin PATH] [--qml DIR] [--scale N] [--shots DIR | --no-shots] [--keep]
  --bin PATH   hf-shell binary to test (default: `cargo build` of this repo)
  --qml DIR    QML directory (default: ./qml when building from the repo,
               the binary's installed QML when --bin is given)
  --scale N    output scale, e.g. 1.5 or 2 for HiDPI (default 1)
  --shots DIR  where to write scenario screenshots (default: <repo>/.shots/e2e,
               or .shots/e2e-scale<N> for other scales); the previous run's
               screenshots are moved to DIR-prev
  --no-shots   skip screenshots
  --keep       keep the work directory (logs) even on success
Exit status: 0 when every check passed, 1 otherwise.
USAGE
}

shots=default
while [ $# -gt 0 ]; do
  case $1 in
    --bin) bin=$2; shift 2 ;;
    --qml) qml=$2; shift 2 ;;
    --scale) snap_scale=$2; shift 2 ;;
    --shots) shots=$2; shift 2 ;;
    --no-shots) shots=""; shift ;;
    --keep) keep=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done
if [ "$shots" = default ]; then
  shots=$e2e_repo/.shots/e2e
  [ "$snap_scale" = 1 ] || shots=$shots-scale$snap_scale
fi

pass=0
fail=0
trap 'rc=$?; [ "$rc" -ne 0 ] && fail=$((fail + 1)); e2e_cleanup "$([ "$fail" -gt 0 ] && echo 1 || echo 0)"' EXIT

e2e_resolve_bin
e2e_setup_env
if [ -n "$shots" ]; then
  snapshot_rotate "$shots"
  snap_dir=$shots
fi

# HF_E2E_TIMING=FILE: one line per check, "TIME <end> <seconds> <line> <ok|FAIL> <name>".
timing=${HF_E2E_TIMING:-}
if [ -n "$timing" ] && ! : >"$timing"; then
  echo "HF_E2E_TIMING: cannot write $timing" >&2
  exit 64
fi
check() { # name command...
  local name=$1 t0=$EPOCHREALTIME result=ok
  shift
  echo "== $name" >>"$out/checks.log"
  if "$@" >>"$out/checks.log" 2>&1; then
    echo "ok   $name"
    pass=$((pass + 1))
  else
    result=FAIL
    echo "FAIL $name"
    fail=$((fail + 1))
  fi
  if [ -n "$timing" ]; then
    echo "TIME $EPOCHREALTIME $(awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.2f", b - a }') ${BASH_LINENO[0]} $result $name" >>"$timing" || true
  fi
}

exits_with() { # code command...
  local want=$1 rc=0
  shift
  "$@" || rc=$?
  echo "exit status $rc (want $want)"
  [ "$rc" -eq "$want" ]
}

write_config() { # bg primary [opacity] [extra TOML]
  cat >"$config.tmp" <<EOF
[colors]
bg = "$1"
primary = "$2"

[appearance]
background_opacity = ${3:-1.0}

${4:-}
EOF
  mv "$config.tmp" "$config" # atomic, like Home Manager
}

use_fixture() { # name
  cp "$HF_E2E_FIXTURES/$1.toml" "$config.tmp"
  mv "$config.tmp" "$config"
}

ping_sees_output() { hf ui ping | grep -q 'HEADLESS-1'; }
# State as the UI itself reports it (`hf-shell ui inspect`), via a jq path.
ui_field_is() { # jq-path expected
  local got
  got=$(hf --json ui inspect | jq -r "$1")
  echo "ui $1 = $got (want $2)"
  [ "$got" = "$2" ]
}

# Colour of a pixel inside the bar, near the bottom (below everything drawn).
# Coordinates are logical, so this works at any scale.
logical_width=$(awk -v w="${snap_size%x*}" -v s="$snap_scale" 'BEGIN { printf "%d", w / s }')
logical_height=$(awk -v h="${snap_size#*x}" -v s="$snap_scale" 'BEGIN { printf "%d", h / s }')
pixel_at() { # x y (logical)
  grim -g "$1,$2 1x1" - | magick - -format '%[hex:p{0,0}]' info: | cut -c1-6
}
pixel_is() { # x y colour
  local got
  got=$(pixel_at "$1" "$2")
  echo "pixel $1,$2 $got (want $3)"
  [ "${got^^}" = "${3^^}" ]
}
# Inside the strip, left of the bottom buttons' icons; an active button's
# marker covers it, so probe with no bottom-group panel open.
bar_pixel() { pixel_at 2 $((logical_height - 20)); }
bar_pixel_is() {
  local got
  got=$(bar_pixel)
  echo "bar pixel $got (want $1)"
  [ "${got^^}" = "${1^^}" ]
}
# Like bar_pixel_is, allowing +-2 per channel (blending rounds differently).
bar_pixel_near() {
  local got
  got=$(bar_pixel)
  echo "bar pixel $got (want ~$1)"
  awk -v a="$got" -v b="$1" 'BEGIN {
    for (i = 1; i <= 5; i += 2) {
      d = strtonum("0x" substr(a, i, 2)) - strtonum("0x" substr(b, i, 2))
      if (d > 2 || d < -2) exit 1
    }
  }'
}

# Screenshots must not depend on the host's /etc/fonts.
font_family_is() { # pattern expected-family
  local got
  got=$(fc-match -f '%{family}' "$1")
  echo "fc-match $1 = $got (want $2)"
  [ "$got" = "$2" ]
}
check "fonts are hermetic: sans-serif is DejaVu Sans" font_family_is sans-serif "DejaVu Sans"
check "fonts are hermetic: monospace is DejaVu Sans Mono" font_family_is monospace "DejaVu Sans Mono"

# --- Start: realistic palette (Stylix OneDark, opacity 0.7) -----------------
wallpaper=5b4a8a
use_fixture stylix-onedark
e2e_start_sway "$snap_size" "$snap_scale" "#$wallpaper"
e2e_start_fake_niri || true
# A desktop entry whose absolute icon path has URL-reserved characters (the
# path is per run, so it can't be a static fixture).
reserved_icon="$work/icons/hash#icon 100%.svg"
mkdir -p "$work/icons" "$XDG_DATA_HOME/applications"
cp "$HF_E2E_FIXTURES/data/icons/hicolor/scalable/apps/hf-test-app.svg" "$reserved_icon"
printf '[Desktop Entry]\nType=Application\nName=HF Reserved\nExec=true\nIcon=%s\n' "$reserved_icon" \
  >"$XDG_DATA_HOME/applications/hf-reserved.desktop"
# A private system bus, without NetworkManager until the network section.
e2e_start_system_bus || true
e2e_start_session_bus || true
# Fake desktop apps the backend may launch (system.launch): only the second
# network-settings candidate is "installed".
mkdir -p "$work/bin"
export PATH="$work/bin:$PATH"
launched=$out/launched.log
printf '#!/bin/sh\necho "gnome-control-center $*" >>"%s"\n' "$launched" >"$work/bin/gnome-control-center"
chmod +x "$work/bin/gnome-control-center"
# PipeWire device profiles come from (fake) pw-dump, empty until the audio
# section; PipeWire itself appears before the UI restart.
pw_fakes_install
# A fake /sys/class/backlight, empty until the OSD section.
backlight=$work/backlight
mkdir -p "$backlight"
export HF_SHELL_BACKLIGHT_DIR=$backlight
e2e_start_shell || true

# --- Scenario ---------------------------------------------------------------
check "UI connects to the backend" ui_connected
check "ui ping reaches QML and sees HEADLESS-1" ping_sees_output
# 0.7 * 21242b + 0.3 * 5b4a8a = 322f47: the bar blends with what is behind it.
check "bar uses the configured palette and opacity" wait_for 10 bar_pixel_near 322f47
check "bar is 36 px wide (1.5x the AGS 24 px)" ui_field_is '.bars[0].width' 36
check "bar is drawn 36 px wide" pixel_is 35 $((logical_height - 20)) 322f47
check "...and no wider" pixel_is 36 $((logical_height - 20)) "$wallpaper"
snapshot 01-startup
check "second instance is refused (exit 1)" exits_with 1 timeout 5 "$bin" run

# --- Niri: workspaces and workspace apps (fake niri, fixtures) --------------
check "status shows niri connected" sh -c "'$bin' status | grep -q 'niri: connected'"
check "workspaces of HEADLESS-1, by idx" wait_for 5 ui_field_is '.bars[0].workspaces | map(.id) | join(",")' 1,2,3
check "workspace classes from niri: active, empty, plain" ui_field_is '.bars[0].workspaces | map([.active, .empty] | map(tostring) | join("/")) | join(" ")' 'true/false false/true false/false'
check "pills fill the bar less AGS margins (36 - 2*4 px)" ui_field_is '.bars[0].workspaces | map(.width) | join(",")' 28,28,28
check "active workspace pill is tall" wait_for 5 ui_field_is '.bars[0].workspaces | map(.height) | join(",")' 36,18,18
check "apps of the active workspace in layout order (floating last)" ui_field_is '.bars[0].apps | map(.id) | join(",")' 101,103,102,104
check "focused window is marked" ui_field_is '.bars[0].apps | map(select(.focused) | .id) | join(",")' 101
check "QS_ICON_THEME comes from HF_SHELL_ICON_THEME" ui_field_is .iconTheme HfTest
check "icons: desktop entry, themed NoDisplay entry, fallback" wait_for 5 ui_field_is '.bars[0].apps | map(.icon) | join(",")' hf-test-app,application-x-executable,hf-themed,hf-test-app
check "every app icon loaded" wait_for 5 ui_field_is '[.bars[0].apps[].iconLoaded] | all' true
check "pills report their delegate serial" ui_field_is '[.bars[0].workspaces[].serial | numbers] | length' 3
ws_serials=$(hf --json ui inspect | jq -r '.bars[0].workspaces | map(.serial) | tojson') || true
pill() { # workspace-id -> "x y" of its pill on HEADLESS-1
  hf --json ui inspect | jq -r ".bars[0].workspaces[] | select(.id == $1) | \"\\(.x) \\(.y)\""
}
app_xy() { # window-id -> "x y" of its app button on HEADLESS-1
  hf --json ui inspect | jq -r ".bars[0].apps[] | select(.id == $1) | \"\\(.x) \\(.y)\""
}
pixel_xy_is() { # "x y" colour
  # shellcheck disable=SC2086 # "x y"
  pixel_is $1 "$2"
}
primary=$(hf --json ui inspect | jq -r '.theme.primary | ltrimstr("#")')
check "active pill is drawn in the primary colour" wait_for 5 pixel_xy_is "$(pill 1)" "$primary"
check "desktop-entry icon is drawn" wait_for 5 pixel_xy_is "$(app_xy 101)" 00ff00
check "theme-only icon is drawn" pixel_xy_is "$(app_xy 102)" ff00ff
check "workspaces stay below the apps on short outputs" ui_field_is '([.bars[0].workspaces[].top] | min) >= ([.bars[0].apps[].bottom] | max)' true
snapshot 02-niri-workspaces

# shellcheck disable=SC2046 # "x y"
click $(pill 2) || true
check "clicking a pill asks niri to focus that workspace" wait_for 5 niri_got_action '.Action.FocusWorkspace.reference.Id == 2'
check "UI follows niri's focus change" wait_for 5 ui_field_is '.bars[0].workspaces | map(select(.active) | .id) | join(",")' 2
check "apps follow the active workspace (now empty)" ui_field_is '.bars[0].apps | length' 0
snapshot 03-niri-workspace-2
# shellcheck disable=SC2046 # "x y"
click $(pill 1) || true
check "clicking back restores workspace 1's apps" wait_for 5 ui_field_is '.bars[0].apps | length' 4
# shellcheck disable=SC2046 # "x y"
click $(app_xy 102) || true
check "clicking an app asks niri to focus the window" wait_for 5 niri_got_action '.Action.FocusWindow.id == 102'
check "UI marks the newly focused window" wait_for 5 ui_field_is '.bars[0].apps | map(select(.focused) | .id) | join(",")' 102

# shellcheck disable=SC2046 # "x y"
hover $(app_xy 101) 4 || true
check "hovering an app shows its title as tooltip" wait_for 5 ui_field_is '.bars[0].apps[0] | "\(.tooltipShown) \(.tooltip)"' 'true Test app'
check "untitled window's tooltip is its app id" ui_field_is '.bars[0].apps[1].tooltip' unknown.app
snapshot 04-app-tooltip "$(awk -v s="$snap_scale" 'BEGIN { printf "%dx%d+0+0", 220 * s, 160 * s }')"
kill "$hover_pid" 2>/dev/null || true; wait "$hover_pid" 2>/dev/null || true

# Auto-close: panels close on window opened, window focused and workspace
# focused, not on title changes, unfocused activation or focus to nothing.
win_json() { # id workspace title column [app-id] -> niri window JSON (tiled, row 1)
  jq -nc --argjson id "$1" --argjson ws "$2" --arg t "$3" --argjson col "$4" \
    --arg app "${5:-hf-test-app}" '{id: $id, title: $t, app_id: $app, pid: null, workspace_id: $ws, is_focused: false, is_floating: false,
    is_urgent: false, focus_timestamp: null, layout: {pos_in_scrolling_layout: [$col, 1], tile_size: [1, 1],
    window_size: [1, 1], tile_pos_in_workspace_view: null, window_offset_in_tile: [0, 0]}}'
}
hf panel open clock >/dev/null || true
check "panel open before niri events" wait_for 5 ui_field_is .panel.name clock
check "app buttons report their delegate serial" ui_field_is '[.bars[0].apps[].serial | numbers] | length' 4
app_serials=$(hf --json ui inspect | jq -r '.bars[0].apps | map(.serial) | tojson') || true
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 101 1 'Renamed' 1)}}"
check "title change reaches the UI" wait_for 5 ui_field_is '.bars[0].apps[0].tooltip' Renamed
check "...updating the app buttons in place" ui_field_is '.bars[0].apps | map(.serial) | tojson' "$app_serials"
niri_event '{"WorkspaceActivated":{"id":12,"focused":false}}'
check "unfocused activation reaches the UI" wait_for 5 ui_field_is '.niri.active | join(",")' 1,12
niri_event '{"WindowFocusChanged":{"id":null}}'
check "focus to no window reaches the UI" wait_for 5 ui_field_is '[.bars[0].apps[] | select(.focused)] | length' 0
check "...and none of them closed the panel" ui_field_is .panel.name clock
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 106 1 'Opened' 3)}}"
check "a newly opened window closes the panel" wait_for 5 ui_field_is .panel null
check "the new window shows up in the bar" ui_field_is '.bars[0].apps | map(.id) | join(",")' 101,103,102,106,104
hf panel open clock >/dev/null || true
check "panel reopens" wait_for 5 ui_field_is .panel.name clock
niri_event '{"WindowFocusChanged":{"id":103}}'
check "focusing a window closes the panel" wait_for 5 ui_field_is .panel null
hf panel open clock >/dev/null || true
check "panel reopens" wait_for 5 ui_field_is .panel.name clock
niri_event '{"WorkspaceActivated":{"id":3,"focused":true}}'
check "focusing a workspace closes the panel" wait_for 5 ui_field_is .panel null
niri_event '{"WorkspaceActivated":{"id":1,"focused":true}}'
check "back on workspace 1" wait_for 5 ui_field_is '.bars[0].workspaces | map(select(.active) | .id) | join(",")' 1
check "activations update the pills in place (so they animate)" ui_field_is '.bars[0].workspaces | map(.serial) | tojson' "$ws_serials"
niri_event '{"WorkspaceActivated":{"id":11,"focused":false}}'
check "HEADLESS-2 back on workspace 11" wait_for 5 ui_field_is '.niri.active | join(",")' 1,11

write_config 305020 ff8800
check "config change applies without restart" wait_for 5 bar_pixel_is 305020
write_config 305020 '#zzz'
check "invalid colour falls back to the default theme" wait_for 5 bar_pixel_is 1c1e24
snapshot 05-invalid-config-defaults
write_config 305020 ff8800
check "valid config is picked up again" wait_for 5 bar_pixel_is 305020

hf bar hide >/dev/null || true
check "bar hide removes the bar" wait_for 5 bar_pixel_is "$wallpaper"
snapshot 05b-bar-hidden
hf bar show >/dev/null || true
check "bar show brings it back" wait_for 5 bar_pixel_is 305020
check "bar --output with unknown output fails (exit 1)" exits_with 1 hf bar hide --output NOPE-1

# --- Panels -----------------------------------------------------------------
# Inside the panel (right of the bar, below its top edge) vs the wallpaper.
panel_x=42 # inside the panel padding, right of the bar
panel_y=120
panel_crop=$(awk -v s="$snap_scale" 'BEGIN { printf "%dx%d+0+0", 440 * s, 420 * s }')
this_month=$(date -u +%Y-%m)
next_month=$(date -u -d "$(date -u +%Y-%m-15) +1 month" +%Y-%m)
# Centre of a clickable element the open panel reports (`ui inspect`).
target() { # name -> "x y"
  hf --json ui inspect | jq -r ".panelContent.targets.$1 | \"\\(.x) \\(.y)\""
}
click_target() { # name
  local xy
  xy=$(target "$1") || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
clock_button_x=12
clock_button_y=18
# Desktop, right of any panel, inside the output at every scale.
desktop_x=$((logical_width * 7 / 8))
desktop_y=$((logical_height / 2))

check "UI reports its screens and the primary output" wait_for 5 ui_field_is .primaryOutput HEADLESS-1
check "status shows the primary output" sh -c "'$bin' status | grep -q 'primary output: HEADLESS-1'"

hf panel open clock >/dev/null || true
check "panel open: clock panel opens on the primary output" wait_for 5 ui_field_is '.panel.name + "@" + .panel.output' clock@HEADLESS-1
check "panel is drawn right of the bar" wait_for 5 pixel_is $panel_x $panel_y 305020
# Fixed-coordinate probes only once the slide-in has finished.
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
check "calendar shows the current month" ui_field_is .panelContent.month "$this_month"
# Shape (PanelHost): the panel is one surface with the bar. Concave "tails"
# join it to the bar and, where it touches one, to the screen edge; outer
# corners are rounded, the bar side is square.
pw() { hf --json ui inspect | jq -r ".panelWindow.$1 // 0"; } # 0 when missing
bx=$(hf --json ui inspect | jq -r '.bars[0].width') || true
check "clock panel sits at the top screen edge" ui_field_is .panelWindow.edge top
cw=$(pw contentWidth) || true
pb=$(($(pw contentTop) + $(pw contentHeight))) || true
tail=$(pw tail) || true
check "top-right tail joins the top screen edge" pixel_is $((bx + cw + 2)) 2 305020
check "...curving away from it" pixel_is $((bx + cw + 2)) $((tail - 2)) "$wallpaper"
check "bottom-left tail joins the bar" pixel_is $((bx + 2)) $((pb + 2)) 305020
check "...curving away from it" pixel_is $((bx + tail - 2)) $((pb + 2)) "$wallpaper"
check "outer corner is rounded" pixel_is $((bx + cw - 2)) $((pb - 2)) "$wallpaper"
# Open/close animation: the panel grows out of its anchor (the button's
# centre). Sampled from the geometry the panel draws with, at half progress.
anchor=$(pw anchorY) || true
check "growing: a top-edge panel keeps its top at the screen edge" ui_field_is '.panelWindow.growth.top' 0
check "...its bottom is halfway from the anchor" ui_field_is "(.panelWindow.growth.bottom - ($anchor + $pb) / 2) | fabs <= 1" true
check "...and it is half as wide" ui_field_is "(.panelWindow.growth.width - $cw / 2) | fabs <= 1" true
check "the bar side of the panel is square" pixel_is "$bx" $((pb - 1)) 305020
# Blur (ext-background-effect; sway lacks it, so only the requested shape is
# checked): the panel rect plus exactly the tails that are drawn.
check "blur region: panel rect + bottom-bar and top-edge tails" ui_field_is '[.panelWindow.blurParts.tails | to_entries[] | select(.value.square.width > 0) | .key] | join(",")' 1,2
check "...the panel rect is the content" ui_field_is '.panelWindow.blurParts.panel | "\(.y) \(.width) \(.height)"' "$(pw contentTop) $cw $(pw contentHeight)"
check "active bar button: edge marker in the primary colour" pixel_is 1 $clock_button_y ff8800
check "...and no box behind it" pixel_is 30 6 305020
snapshot 06-clock-panel-open "$panel_crop"
write_config 305020 ff8800 0.7
seam_is_seamless() { # y: one row across the seam, every physical pixel the same blend
  local strip colours colour
  strip=$work/seam.png
  # 3 logical px each side, captured in one frame at the output's scale, so
  # no physical column (a gap or a double blend) can be skipped.
  grim -g "$((bx - 3)),$1 6x1" "$strip" || return 1
  colours=$(magick "$strip" -format '%k' info:)
  colour=$(magick "$strip" -format '%[hex:p{0,0}]' info: | cut -c1-6)
  echo "seam strip: $colours colour(s), $colour; $(magick "$strip" -format '%w' info:) px wide"
  [ "$colours" -eq 1 ] && [ "${colour^^}" != 305020 ] && [ "${colour^^}" != "${wallpaper^^}" ]
}
check "translucent: bar and panel blend as one surface" wait_for 5 seam_is_seamless $((pb - 30))
snapshot 06b-clock-panel-translucent "$panel_crop"
write_config 305020 ff8800
check "opaque again" wait_for 5 bar_pixel_is 305020
click $((bx + 2)) $((pb + 4)) || true
check "a click on a tail goes through to the desktop (closes the panel)" wait_for 5 ui_field_is .panel null
hf panel open clock >/dev/null || true
check "clock panel reopens" wait_for 5 ui_field_is .panel.name clock
# Targets move while the panel slides in; wait until it rests at the bar.
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true

click_target nextMonth || true
check "click on next month advances the calendar" wait_for 5 ui_field_is .panelContent.month "$next_month"
snapshot 07-calendar-next-month "$panel_crop"

key Escape || true
check "Escape closes the panel" wait_for 5 ui_field_is .panel null
check "closed panel is gone from the screen" wait_for 5 pixel_is $panel_x $panel_y "$wallpaper"
check "...after its close animation the bar has no panel left" wait_for 5 ui_field_is '.bars[0].panelCount' 0
check "...and its surface is the strip again" wait_for 5 ui_field_is '.bars[0].surfaceWidth' "$bx"

# A panel without a bar button (the e2e kit fixture) centres on the screen:
# away from the edges it has tails into the bar above and below.
hf panel open kit >/dev/null || true
check "kit fixture panel opens (HF_SHELL_E2E_KIT_PANEL)" wait_for 5 ui_field_is .panel.name kit
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
check "...centred, touching no screen edge" ui_field_is .panelWindow.edge none
kt=$(pw contentTop) || true
kb=$((kt + $(pw contentHeight))) || true
kw=$(pw contentWidth) || true
check "...vertically centred" ui_field_is "($kt + $kb) / 2 | floor | . - ($logical_height / 2 | floor) | fabs <= 1" true
check "top tail joins the bar" wait_for 5 pixel_is $((bx + 2)) $((kt - 2)) 305020 # after the slide-in
check "...curving away from it" pixel_is $((bx + tail - 2)) $((kt - 2)) "$wallpaper"
check "bottom tail joins the bar" pixel_is $((bx + 2)) $((kb + 2)) 305020
check "...curving away from it" pixel_is $((bx + tail - 2)) $((kb + 2)) "$wallpaper"
check "top outer corner is rounded" pixel_is $((bx + kw - 2)) $((kt + 2)) "$wallpaper"
check "bottom outer corner is rounded" pixel_is $((bx + kw - 2)) $((kb - 2)) "$wallpaper"
check "blur region: tails into the bar above and below" ui_field_is '[.panelWindow.blurParts.tails | to_entries[] | select(.value.square.width > 0) | .key] | join(",")' 0,1
# shellcheck disable=SC2016 # jq variables, not shell
check "growing: a middle panel grows symmetrically out of its anchor" ui_field_is '.panelWindow as $w | ($w.growth.top + $w.growth.bottom) / 2 - $w.anchorY | fabs <= 1' true
check "...reaching halfway to its final edges" ui_field_is "(.panelWindow.growth.top - (.panelWindow.anchorY + $kt) / 2) | fabs <= 1" true
check "no tail into the screen edge" pixel_is $((bx + kw + 2)) $((kt + 2)) "$wallpaper"
snapshot 07a-middle-panel "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, 300 * s, (h / 2 - 150) * s }')"
# The animation itself, observed: the kit fixture animates 5x slower
# (animationScale), which gives a deterministic window to look into.
reserved_x() { swaymsg -t get_workspaces | jq -r '.[] | select(.focused) | .rect.x'; }
# Exclusive (not on-demand) keyboard while open: niri only focuses an
# on-demand surface on click, so Escape after a CLI/keybinding open failed.
check "the bar takes the keyboard exclusively while a panel is open" ui_field_is '.bars[0].keyboardFocus' exclusive
check "compositor reserves only the strip while the bar surface is wider" ui_field_is "(.bars[0].surfaceWidth > $bx) and ($(reserved_x) == $bx)" true
hf panel close >/dev/null || true
check "kit panel closes" wait_for 5 ui_field_is .panel null
check "...but stays drawn, shrinking into its anchor" ui_field_is '.bars[0].panels | map(select(.closing and .progress > 0 and .progress < 1)) | length' 1
check "...then it is gone" wait_for 5 ui_field_is '.bars[0].panelCount' 0
hf panel open kit >/dev/null || true
check "an opening panel grows: part way, not settled" wait_for 5 ui_field_is '(.panelWindow.settled | not) and .bars[0].panels[0].progress > 0 and .bars[0].panels[0].progress < 1' true
check "...drawn narrower than its content" ui_field_is '(.panelWindow.shape.width // 1e9) < .panelWindow.contentWidth' true
check "...and takes input only where it is drawn" ui_field_is '(.panelWindow.inputRect.width // 1e9) < .panelWindow.contentWidth' true
check "...then settles" wait_for 5 ui_field_is .panelWindow.settled true
hf panel close >/dev/null || true
# Reopen once the close is visibly under way (so there is a partial shape).
check "rapid reopen: the close is under way" wait_for 5 ui_field_is '.bars[0].transition | .mode == "close" and .progress > 0.05 and .progress < 0.5' true
hf panel open kit >/dev/null || true
# Switching between panels on one bar morphs the one drawn shape (the
# "blob", PanelHost) instead of closing and reopening. Spec (Theme): no blob
# at <= 70 px between the anchors, full blob at >= 516 px; at full blob the
# width narrows by 80 % half-way, edge tails melt into corners, bar tails stay.
transition_field() { hf --json ui inspect | jq -r ".panelWindow.transition.$1 // empty"; }
# The canonical geometry is never inverted: per side, corner + edge tail fit
# in half the height, the top/bottom line runs left to right, and the bar
# tails stay on screen ($sh: screen height).
# shellcheck disable=SC2016 # jq variables
geom_ok='(. as $g | ($g.bottom - $g.top) as $h | ($g.bT + $g.cT <= $h / 2 + 0.5) and ($g.bB + $g.cB <= $h / 2 + 0.5) and ($g.w - $g.bT + $g.cT >= $g.aT - 0.5) and ($g.w - $g.bB + $g.cB >= $g.aB - 0.5) and ($g.top - $g.aT >= -0.5) and ($g.bottom + $g.aB <= $sh + 0.5) and ([$g.aT, $g.bT, $g.cT, $g.aB, $g.bB, $g.cB, $g.w] | all(. >= 0)))'
# Every sampled frame of the current transition (p 0.1 .. 0.9) and the drawn one.
frames_ok=".panelWindow.screenHeight as \$sh | [.panelWindow.transition.samples[], .panelWindow.drawn] | all($geom_ok)"
check "rapid reopen: the shape turns around instead of collapsing first" ui_field_is '.panelWindow.transition | .mode == "switch" and .from.w > 0 and .from.w < .to.w' true
check "...from exactly where the closing shape was" ui_field_is '.panelWindow.transition | [.from.top - .retarget.recomputed.top, .from.bottom - .retarget.recomputed.bottom, .from.w - .retarget.recomputed.w] | map(fabs) | max <= 1' true
check "...then only the newest remains" wait_for 5 ui_field_is '.bars[0].panels | length' 1
check "...open, and it is the current opening" wait_for 5 ui_field_is '.panelWindow.settled and .bars[0].panels[0].gen == .panel.gen' true

# kit (centred) -> clock (top edge): moving up. The slow kit sets the pace
# while it is involved (animationScale of every opening in the transition).
kit_anchor=$(pw anchorY) || true
kit_w=$(pw contentWidth) || true
hf panel open clock >/dev/null || true
check "switch kit -> clock: one shape morphs (no close first)" ui_field_is '.panelWindow.transition.mode' switch
check "...painted as a single shape" ui_field_is '.bars[0].shapes' 1
clock_anchor=$(pw anchorY) || true
clock_w=$(pw contentWidth) || true
blob=$(transition_field blob) || true
check "...blob amount from the anchor distance (0 at 70 px, 1 at 516 px)" ui_field_is "(.panelWindow.transition.blob - ([0, ([1, (((${clock_anchor:-0} - ${kit_anchor:-0}) | fabs) - 70) / 446] | min)] | max)) | fabs < 0.01" true
check "...half-way: narrowed by 80 % of the blob" ui_field_is "(.panelWindow.transition.at.w - (${kit_w:-0} + ${clock_w:-0}) / 2 * (1 - 0.8 * ${blob:-0})) | fabs <= 1" true
check "...half-way: moving up, the top edge leads" ui_field_is '.panelWindow.transition | ((.from.top - .at.top) / (.from.top - .to.top)) > ((.from.bottom - .at.bottom) / (.from.bottom - .to.bottom))' true
check "...half-way: the top screen-edge tail melts into a rounded corner" ui_field_is ".panelWindow.transition.at | .cT < ${tail:-0} and .bT > 0" true
check "...half-way: the tail into the bar below stays" ui_field_is ".panelWindow.transition.at.aB == ${tail:-0}" true
check "...every sampled frame (early, half-way, late) is valid and on screen" ui_field_is "$frames_ok" true
frame_at() { # progress name: frame shot once the transition passes progress
  wait_for 5 ui_field_is ".panelWindow.transition.progress >= $1" true || return 1
  frame_shot "$2" "$panel_crop"
}
# In flight, in the squeeze plateau (width nearly constant): one captured
# row shows the panel colour inside the drawn shape and the wallpaper just
# outside it, within both settled widths (so a full-width shape would fail).
in_flight() {
  local j y w gap row inside outside
  j=$(hf --json ui inspect) || return 1
  echo "$j" | jq -e '.panelWindow.transition | .mode == "switch" and .progress >= 0.3 and .progress <= 0.7' >/dev/null || return 1
  y=$(echo "$j" | jq -r '.panelWindow.drawn | (.top + .bottom) / 2 | floor')
  w=$(echo "$j" | jq -r '.panelWindow.drawn.w | floor')
  gap=$(echo "$j" | jq -r '.panelWindow.transition | ([.from.w, .to.w] | min) - .now.w | floor')
  echo "y=$y drawn w=$w gap to the narrower settled width=$gap"
  [ "$gap" -ge 24 ] || return 1
  row=$(mktemp)
  grim -s 1 -g "$bx,$y $((w + gap / 2 + 1))x1" "$row" || return 1 # logical pixels
  inside=$(magick "$row" -format '%[hex:p{4,0}]' info: | cut -c1-6)
  outside=$(magick "$row" -format "%[hex:p{$((w + gap / 2)),0}]" info: | cut -c1-6)
  rm -f "$row"
  echo "inside $inside outside $outside"
  [ "${inside^^}" = 305020 ] && [ "${outside^^}" = "${wallpaper^^}" ]
}
frame_at 0.1 07f1-switch-up-early
check "...in flight: painted narrower than either settled panel" wait_for 5 in_flight
frame_at 0.45 07f-switch-up-midway
frame_at 0.9 07f2-switch-up-late
check "...settles on the clock panel alone" wait_for 10 ui_field_is '.panelWindow.settled and .panel.name == "clock" and (.bars[0].panels | length) == 1' true
hf panel open kit >/dev/null || true
check "switch back clock -> kit: moving down, the bottom edge leads" ui_field_is '.panelWindow.transition | .mode == "switch" and ((.from.bottom - .at.bottom) / (.from.bottom - .to.bottom)) > ((.from.top - .at.top) / (.from.top - .to.top))' true
check "...every sampled frame is valid; the bar tail can't grow above the screen" ui_field_is "$frames_ok" true
frame_at 0.1 07g1-switch-down-early
frame_at 0.45 07g-switch-down-midway
frame_at 0.9 07g2-switch-down-late
check "...settles on the kit" wait_for 10 ui_field_is '.panelWindow.settled and .panel.name == "kit" and (.bars[0].panels | length) == 1' true
key Escape || true
check "...and it still takes the keyboard (Escape closes it)" wait_for 5 ui_field_is .panel null
check "...and leaves" wait_for 5 ui_field_is '.bars[0].panelCount' 0
check "...and the bar gives the keyboard back" ui_field_is '.bars[0].keyboardFocus' none
check "...and goes back to the Top layer" ui_field_is '.bars[0].layer' top

click $clock_button_x $clock_button_y || true
check "click on the clock opens its panel" wait_for 5 ui_field_is .panel.name clock
check "reopened calendar is back at the current month" ui_field_is .panelContent.month "$this_month"
click $desktop_x $desktop_y || true
check "click outside closes the panel" wait_for 5 ui_field_is .panel null

hf panel toggle clock >/dev/null || true
check "panel toggle opens" wait_for 5 ui_field_is .panel.name clock
gen=$(hf --json ui inspect | jq -r .panel.gen)
hf panel open clock >/dev/null || true
check "opening the open panel again keeps it (same instance)" ui_field_is .panel.gen "$gen"
hf panel toggle clock >/dev/null || true
check "panel toggle closes" wait_for 5 ui_field_is .panel null

check "unknown panel fails (exit 1)" exits_with 1 hf panel open nope
check "unknown output fails (exit 1)" exits_with 1 hf panel open clock --output NOPE-1
hf bar hide >/dev/null || true
check "panel on a hidden bar fails (exit 1)" exits_with 1 hf panel open clock
hf bar show >/dev/null || true
hf panel open clock >/dev/null || true
check "panel reopens" wait_for 5 ui_field_is .panel.name clock
hf bar hide --output HEADLESS-1 >/dev/null || true
check "hiding the bar closes its panel" wait_for 5 ui_field_is .panel null
hf bar show >/dev/null || true
hf panel open clock >/dev/null || true
check "panel reopens after bar show" wait_for 5 ui_field_is .panel.name clock
hf panel close >/dev/null || true
check "panel close closes any panel" wait_for 5 ui_field_is .panel null

# --- Bluetooth and network buttons (bottom group) ---------------------------
# The bluetooth panel comes out of the bottom corner (bottom edge), the
# network panel right above it reaches the bottom edge too. Without BlueZ
# (no system bus in the e2e session) Bluetooth reports no adapter; the
# network status needs the backend service that isn't there yet.
fg=$(hf --json ui inspect | jq -r '.theme.fg // "" | ltrimstr("#")') || true
button_xy() { # name -> centre "x y"
  hf --json ui inspect | jq -r "(.bars[0].buttons.$1 // {x: 0, y: 0, width: 0, height: 0}) | \"\\(.x + .width / 2 | floor) \\(.y + .height / 2 | floor)\""
}
button_y() { button_xy "$1" | cut -d' ' -f2; }
check "bottom group: settings at the bottom of the bar" wait_for 5 ui_field_is '.bars[0] | (.buttons.settings.y + .buttons.settings.height) == (.height - 4)' true
check "...sound directly above it (no battery)" ui_field_is '.bars[0].buttons | .sound.y + .sound.height == .settings.y - 4' true
check "...bluetooth directly above it" ui_field_is '.bars[0].buttons | .bluetooth.y + .bluetooth.height == .sound.y - 4' true
check "...network directly above that" ui_field_is '.bars[0].buttons | .network.y + .network.height == .bluetooth.y - 4' true
check "sound: no PipeWire, so no output device" ui_field_is '.bars[0].buttons.sound | "\(.icon)|\(.label)|\(.tooltip)"' 'audio-volume-muted-symbolic||No output device'
hf panel open sound >/dev/null || true
check "...the sound panel says so" wait_for 5 ui_field_is '.panelContent.output | "\(.device)|\(.select.text)|\(.select.enabled)|\(.slider.enabled)|\(.empty)"' 'null|No devices|false|false|No devices'
hf panel close >/dev/null || true
check "...(closed)" wait_for 5 ui_field_is '.bars[0].panelCount' 0
check "...and below the workspaces" ui_field_is '.bars[0] | .buttons.network.y >= ([.workspaces[].bottom] | max)' true
check "power: no UPower, so no battery and no power button" ui_field_is '"\(.power.available)|\(.bars[0].buttons.power.visible)"' 'false|false'
check "symbolic icons: bluetooth drawn in the foreground colour" wait_for 5 pixel_xy_is "$(button_xy bluetooth)" "$fg"
check "symbolic icons: network drawn in the foreground colour" pixel_xy_is "$(button_xy network)" "$fg"
icon_corner() { # name -> "x y" inside the icon's transparent margin
  button_xy "$1" | awk '{ print $1 - 6, $2 - 6 }'
}
check "...and its transparent parts stay transparent" pixel_xy_is "$(icon_corner network)" 305020
check "...themed icons found, so no text fallback" ui_field_is '.bars[0].buttons | [.network, .bluetooth] | map("\(.iconLoaded)/\(.fallbackShown)") | join(" ")' 'true/false true/false'
check "bluetooth without an adapter: unavailable icon and tooltip" ui_field_is '.bars[0].buttons.bluetooth | "\(.icon) \(.tooltip)"' 'bluetooth-disabled-symbolic Bluetooth unavailable'
check "...and no connected count" ui_field_is '.bars[0].buttons.bluetooth.label' ''
check "network status not available yet: neutral icon and tooltip" ui_field_is '.bars[0].buttons.network | "\(.icon) \(.tooltip)"' 'network-wireless-symbolic Network status unavailable'
# shellcheck disable=SC2046 # "x y"
hover $(button_xy network) 2 || true
check "hovering a bottom button reaches it and sets its tooltip to show" wait_for 5 ui_field_is '.bars[0].buttons.network.tooltipShown' true
kill "$hover_pid" 2>/dev/null || true; wait "$hover_pid" 2>/dev/null || true

# shellcheck disable=SC2046 # "x y"
click $(button_xy bluetooth) || true
check "click on bluetooth opens its panel" wait_for 5 ui_field_is .panel.name bluetooth
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
check "bluetooth panel sits at the bottom screen edge" ui_field_is .panelWindow.edge bottom
check "...subtitle says the adapter is unavailable" ui_field_is .panelContent.subtitle 'Adapter unavailable'
check "...and so does the device list" ui_field_is '"\(.panelContent.empty)|\(.panelContent.rows | length)|\(.panelContent.power.enabled)"' 'Bluetooth is not available|0|false'
cw=$(pw contentWidth) || true
pt=$(pw contentTop) || true
lh=$(hf --json ui inspect | jq -r '.bars[0].height') || true
check "bottom-right tail joins the bottom screen edge" pixel_is $((bx + cw + 2)) $((lh - 2)) 305020
check "...curving away from it" pixel_is $((bx + cw + 2)) $((lh - tail + 2)) "$wallpaper"
check "top-left tail joins the bar" pixel_is $((bx + 2)) $((pt - 2)) 305020
check "...curving away from it" pixel_is $((bx + tail - 2)) $((pt - 2)) "$wallpaper"
check "top outer corner is rounded" pixel_is $((bx + cw - 2)) $((pt + 2)) "$wallpaper"
check "blur region: tails into the bar above and the bottom edge" ui_field_is '[.panelWindow.blurParts.tails | to_entries[] | select(.value.square.width > 0) | .key] | join(",")' 0,3
check "active bluetooth button: marker in the primary colour" pixel_is 1 "$(button_y bluetooth)" ff8800
check "...icon in the primary colour" pixel_xy_is "$(button_xy bluetooth)" ff8800
bt_gen=$(hf --json ui inspect | jq -r .panel.gen) || true
snapshot 07d-bluetooth-panel "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, 360 * s, (h - 360) * s }')"

# shellcheck disable=SC2046 # "x y"
click $(button_xy network) || true
check "one click on network switches to its panel" wait_for 5 ui_field_is .panel.name network
check "...a new opening" ui_field_is ".panel.gen > ${bt_gen:-1e9}" true
check "...which settles after the bluetooth panel has left" wait_for 5 ui_field_is '.panelWindow.settled and (.bars[0].panels | length) == 1' true
check "...centred on its button" ui_field_is "(.panelWindow.anchorY - $(button_y network)) | fabs <= 1" true
check "...without NetworkManager: saying so" ui_field_is .panelContent.empty "Network status unavailable"
check "marker moved to the network button" pixel_is 1 "$(button_y network)" ff8800
check "...and left the bluetooth button" pixel_is 1 "$(button_y bluetooth)" 305020
check "bluetooth icon back in the foreground colour" pixel_xy_is "$(button_xy bluetooth)" "$fg"
snapshot 07e-network-panel "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, 360 * s, (h - 360) * s }')"

# shellcheck disable=SC2046 # "x y"
click $(button_xy bluetooth) || true
check "and back: one click on bluetooth switches again" wait_for 5 ui_field_is .panel.name bluetooth
check "...and settles at the bottom edge" wait_for 5 ui_field_is '.panelWindow.settled and .panelWindow.edge == "bottom"' true
# shellcheck disable=SC2046 # "x y"
click $(button_xy bluetooth) || true
check "clicking the active button closes its panel" wait_for 5 ui_field_is .panel null
check "...and it leaves the bar" wait_for 5 ui_field_is '.bars[0].panelCount' 0

# --- Second output (hotplug) -------------------------------------------------
# A compact second output: the panel must fit (and scroll) on it.
e2e_add_output 800x300 "$snap_scale" "#$wallpaper" || true
check "hotplugged output gets a bar" wait_for 10 ui_field_is '.bars | length' 2
check "second bar shows HEADLESS-2's workspaces" wait_for 5 ui_field_is '.bars[1].workspaces | map(.id) | join(",")' 11,12
check "second bar shows HEADLESS-2's apps" ui_field_is '.bars[1].apps | map(.id) | join(",")' 201
# Icon edge cases (desktop lookup without a ".desktop" suffix, theme lookup
# by the raw app id, an absolute icon path that doesn't load) and enough
# windows to overflow the short output.
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 202 11 'Suffixed' 2 HF-Test-App.Desktop)}}"
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 203 11 'Raw id' 3 hf-raw-id)}}"
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 204 11 'Broken path' 4 hf-broken)}}"
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 215 11 'Reserved chars' 15 hf-reserved)}}"
for id in $(seq 205 214); do
  niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json "$id" 11 "Filler $id" $((id - 200)))}}"
done
check "many windows on the short output are all listed" wait_for 5 ui_field_is '.bars[1].apps | length' 15
check "icons: .desktop suffix, raw app id, broken absolute path" wait_for 5 ui_field_is '[.bars[1].apps[] | select(.id >= 202 and .id <= 204) | .icon] | join(",")' hf-test-app,hf-raw-id,application-x-executable
check "...all loaded" wait_for 5 ui_field_is '[.bars[1].apps[] | select(.id >= 202 and .id <= 204) | .iconLoaded] | all' true
check "absolute icon path with # and % loads" wait_for 5 ui_field_is '.bars[1].apps[] | select(.id == 215) | "\(.iconLoaded) \(.icon)"' "true $reserved_icon"
check "apps scroll when they don't fit" ui_field_is '.bars[1].appsRegion.scrollable' true
check "...ending above the workspaces" ui_field_is '(.bars[1].appsRegion.bottom // 1e9) <= ([.bars[1].workspaces[].top] | min)' true
check "the last pill stays on screen" ui_field_is '([.bars[1].workspaces[].bottom // 1e9] | max) <= (.bars[1].height // 0)' true
# The bottom group (bluetooth, network) gives way on an output too short for
# it: the apps and workspaces keep their layout, nothing covers a pill.
check "...the apps keep at least one row" ui_field_is '(.bars[1].apps | map(.bottom) | min) <= .bars[1].appsRegion.bottom' true
check "...and no bottom button covers a workspace pill" ui_field_is '.bars[1] | ([.buttons.network, .buttons.bluetooth] | map(select(.visible != false) | .y) | min // 1e9) >= ([.workspaces[].bottom] | max)' true
snap_output=HEADLESS-2 snapshot 07b-short-output-many-apps "$(awk -v s="$snap_scale" 'BEGIN { printf "%dx%d+0+0", 64 * s, 300 }')"
check "primary stays on the first output" ui_field_is .primaryOutput HEADLESS-1
write_config 305020 ff8800 1.0 '[outputs]
primary = ["HEADLESS-2"]'
check "configured primary output wins" wait_for 5 ui_field_is .primaryOutput HEADLESS-2
hf panel open clock >/dev/null || true
check "panel opens on the primary output by default" wait_for 5 ui_field_is .panel.output HEADLESS-2
check "panel fits on a compact output" wait_for 5 ui_field_is '.panelWindow != null and .panelWindow.height <= .panelWindow.screenHeight' true
check "panel content scrolls when the output is too small" ui_field_is '.panelWindow.scrollable' true
check "a full-height panel touches both screen edges" ui_field_is .panelWindow.edge both
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
# HEADLESS-2 sits at x=4000 in the layout (e2e_add_output); 300 physical px
# tall, so its logical height depends on the scale.
h2=4000
cw2=$(pw contentWidth) || true
sh2=$(pw screenHeight) || true
check "full height: top-right tail joins the top edge" pixel_is $((h2 + bx + cw2 + 2)) 2 305020
check "...curving away from it" pixel_is $((h2 + bx + cw2 + 2)) $((tail - 2)) "$wallpaper"
check "full height: bottom-right tail joins the bottom edge" pixel_is $((h2 + bx + cw2 + 2)) $((sh2 - 2)) 305020
check "...curving away from it" pixel_is $((h2 + bx + cw2 + 2)) $((sh2 - tail + 2)) "$wallpaper"
snap_output=HEADLESS-2 snapshot 07c-full-height-panel "$(awk -v s="$snap_scale" 'BEGIN { printf "%dx%d+0+0", 440 * s, 300 }')"
hf panel open kit --output HEADLESS-2 >/dev/null || true
check "compact output: switch clock -> kit, every sampled frame valid and on screen" ui_field_is ".panelWindow.transition.mode == \"switch\" and ($frames_ok)" true
check "...settles on the kit" wait_for 10 ui_field_is '.panelWindow.settled and .panel.name == "kit"' true
click $desktop_x $desktop_y || true
check "click on another output closes the panel" wait_for 5 ui_field_is .panel null
hf bar hide --output HEADLESS-1 >/dev/null || true
hf panel open clock --output HEADLESS-2 >/dev/null || true
check "panel opens on HEADLESS-2 while HEADLESS-1's bar is hidden" wait_for 5 ui_field_is .panel.output HEADLESS-2
click 10 $desktop_y || true
check "click where a hidden bar would be closes the panel" wait_for 5 ui_field_is .panel null
hf bar show >/dev/null || true
hf panel open clock --output HEADLESS-2 >/dev/null || true
check "panel opens on HEADLESS-2 again" wait_for 5 ui_field_is .panel.output HEADLESS-2
e2e_remove_output || true
check "unplugged output's panel closes" wait_for 10 ui_field_is .panel null
check "unplugged output's bar goes away" wait_for 5 ui_field_is '.bars | length' 1
check "primary falls back to the remaining output" wait_for 5 ui_field_is .primaryOutput HEADLESS-1
write_config 305020 ff8800
snapshot 08-after-unplug

e2e_stop_fake_niri
check "niri exiting is noticed" wait_for 5 sh -c "'$bin' status | grep -q 'niri: not connected'"
check "without niri the bar shows no workspaces" wait_for 5 ui_field_is '.bars[0].workspaces | length' 0
check "...and no apps" ui_field_is '.bars[0].apps | length' 0
snapshot 08b-niri-gone
e2e_start_fake_niri || true
check "backend reconnects when niri is back" wait_for 10 ui_field_is '.bars[0].workspaces | map(.id) | join(",")' 1,2,3

# NetworkManager appears (mocked). Quickshell picks its network backend once
# per UI start, so the restarted UI below is the first to see it.
nm_mock_start || true
# BlueZ appears too (mocked): an adapter, three paired devices (two
# connected, one with a battery) and an unpaired one.
bt_mock_start || true
bt adapter hci0 laptop >/dev/null || true
bt_dev() { bt device hci0 "$1" "$2" | jq -r .; } # address alias
bt_xm4=$(bt_dev 11:22:33:44:55:01 WH-1000XM4) || true
bt_keys=$(bt_dev 11:22:33:44:55:02 "MX Keys") || true
bt_mouse=$(bt_dev 11:22:33:44:55:03 "MX Master 3") || true
bt_dev 11:22:33:44:55:04 "Unpaired Phone" >/dev/null || true
for a in 01 02 03; do bt pair hci0 "11:22:33:44:55:$a" || true; done
bt connect hci0 11:22:33:44:55:01 || true
bt connect hci0 11:22:33:44:55:02 || true
bt battery "$bt_xm4" 80 || true
# PipeWire appears: Speakers (default, device 9001), Headphones, Microphone.
pipewire_start || true
# UPower appears (mocked): a battery at 45 %, discharging.
upower_mock_start || true
upower display 45 discharging 7500 0 || true
wifi_dev=$(nm wifi-device wifi0 wlan0 30 | jq -r .) || true
ap() { nm ap "$wifi_dev" "$@" | jq -r .; } # name ssid bssid MHz strength rsn-flags
wpa2=392 eap=648 # RSN flags: CCMP + PSK / 802.1X key management
ap_home=$(ap ap1 HomeNet 02:00:00:00:00:01 2412 80 $wpa2) || true
ap ap2 HomeNet 02:00:00:00:00:02 5180 60 $wpa2 >/dev/null || true
ap ap3 "Neighbour 5G" 02:00:00:00:00:03 5180 72 $wpa2 >/dev/null || true
ap ap4 CafeGuest 02:00:00:00:00:04 2412 45 0 >/dev/null || true
ap ap5 Printer-Direct 02:00:00:00:00:05 2412 20 $wpa2 >/dev/null || true
ap ap6 Office 02:00:00:00:00:06 2412 30 $eap >/dev/null || true

old_ui=$(ui_pid) || true
{ [ -n "$old_ui" ] && kill "$old_ui"; } 2>/dev/null || true
check "killed UI process exits" wait_for 5 sh -c "! kill -0 ${old_ui:-0}"
check "backend restarts the UI" wait_for 15 ui_connected
check "restarted UI gets niri state from the backend" wait_for 10 ui_field_is '.bars[0].apps | length' 4
check "restarted UI draws the bar" wait_for 10 bar_pixel_is 305020
check "restarted UI gets the primary output" wait_for 5 ui_field_is .primaryOutput HEADLESS-1
snapshot 09-after-ui-restart

# --- Network (Quickshell.Networking, mocked NetworkManager) ----------------
nm_path=/org/freedesktop/NetworkManager
nm_iface=org.freedesktop.NetworkManager
net_crop=$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, h * s, 0 }')
check "network: the restarted UI finds NetworkManager" wait_for 15 ui_field_is .network.available true
check "...and its Wi-Fi device" wait_for 15 ui_field_is .network.wifiDevice wlan0
check "...not connected: status, bar icon and tooltip" ui_field_is '"\(.network.status)|\(.bars[0].buttons.network.icon)|\(.bars[0].buttons.network.tooltip)"' 'Not connected|network-wireless-offline-symbolic|Not connected'
check "...no scanning while the network panel is closed" ui_field_is .network.scanning false
hf panel open network >/dev/null || true
check "network panel: scanning while open" wait_for 5 ui_field_is .network.scanning true
check "...subtitle is the status" wait_for 5 ui_field_is .panelContent.subtitle 'Not connected'
check "...one row per SSID, strongest first" wait_for 10 ui_field_is '[.panelContent.rows[].name] | join(",")' 'HomeNet,Neighbour 5G,CafeGuest,Office,Printer-Direct'
check "...row status: security" ui_field_is '[.panelContent.rows[].status] | join("|")' 'Secured|Secured|Open|Secured|Secured'
check "...signal percentage on the name line" ui_field_is '[.panelContent.rows[].strength] | join(",")' '80%,72%,45%,30%,20%'
check "...row icons follow the signal" ui_field_is '[.panelContent.rows[].icon | sub("network-wireless-signal-"; "") | sub("-symbolic"; "")] | join(",")' 'excellent,good,ok,weak,weak'
check "...the list scrolls after 3.5 rows" ui_field_is '.panelContent.list | .scrollable and .visibleRows == 3.5' true
check "...the Wi-Fi switch shows Wi-Fi on" wait_for 5 ui_field_is '.panelContent.wifiSwitch | "\(.visible) \(.checked) \(.enabled)"' 'true true true'
check "...no wired connection: no Ethernet section" ui_field_is .panelContent.ethernet null
check "...panel settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 10a-network-panel "$net_crop"
nm set $nm_path $nm_iface WirelessEnabled false >/dev/null || true
check "Wi-Fi turned off: status" wait_for 5 ui_field_is .network.status 'Wi-Fi disabled'
check "...the list gives way to an empty state" wait_for 5 ui_field_is '.panelContent | "\(.rows | length)|\(.wifiEmpty)"' '0|Wi-Fi is off'
check "...the switch shows off" ui_field_is .panelContent.wifiSwitch.checked false
nm set $nm_path $nm_iface WirelessHardwareEnabled false >/dev/null || true
check "hardware switch off: status" wait_for 5 ui_field_is .network.status 'Wi-Fi disabled by hardware switch'
check "...the switch is disabled" ui_field_is '.panelContent | "\(.wifiSwitch.enabled)|\(.wifiEmpty)"' 'false|Wi-Fi is blocked by a hardware switch'
nm set $nm_path $nm_iface WirelessHardwareEnabled true >/dev/null || true
nm set $nm_path $nm_iface WirelessEnabled true >/dev/null || true
check "Wi-Fi back on: the networks return" wait_for 10 ui_field_is '.panelContent.rows | length' 5
nm save "$wifi_dev" CafeGuest CafeGuest >/dev/null || true
check "a saved network says Known" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "CafeGuest") | .status' 'Open · Known'
home=$(nm save "$wifi_dev" HomeNet HomeNet | jq -r .) || true
nm activate "$wifi_dev" "$ap_home" "$home" >/dev/null || true
check "connected: the status is the SSID" wait_for 5 ui_field_is .network.status HomeNet
check "...the bar icon shows its signal" ui_field_is .bars[0].buttons.network.icon network-wireless-signal-excellent-symbolic
check "...the connected network is first and says Connected" ui_field_is '.panelContent.rows[0] | "\(.name)|\(.status)"' 'HomeNet|Connected'
check "...subtitle follows" ui_field_is .panelContent.subtitle HomeNet
nm ethernet-device eth0dev eth0 100 >/dev/null || true
check "wired device connected: Ethernet section says so" wait_for 5 ui_field_is .panelContent.ethernet 'Ethernet connected on eth0'
check "...Wi-Fi still names the status" ui_field_is .network.status HomeNet
check "...panel settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 10b-network-connected "$net_crop"

# Actions: each goes through NetworkManager (the mock) and comes back as
# state.
row_field() { # ssid jq-expr
  hf --json ui inspect | jq -r --arg n "$1" ".panelContent.rows[] | select(.name == \$n) | $2"
}
row_click() { # ssid: click its action button
  local xy
  xy=$(row_field "$1" '.button | "\(.x) \(.y)"') || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
check "row actions: Disconnect, Connect, and network settings for enterprise" ui_field_is '[.panelContent.rows[] | "\(.name)=\(.action)"] | join(",")' 'HomeNet=Disconnect,Neighbour 5G=Connect,CafeGuest=Connect,Office=Settings,Printer-Direct=Connect'
row_click HomeNet || true
check "Disconnect: HomeNet disconnects (Ethernet is the status now)" wait_for 5 ui_field_is .network.status 'Ethernet: eth0'
check "...its row is a known network again" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "HomeNet") | "\(.status)|\(.action)"' 'Secured · Known|Connect'
row_click CafeGuest || true
check "Connect a saved network: CafeGuest connects" wait_for 5 ui_field_is .network.status CafeGuest
check "...first in the list, Connected" wait_for 5 ui_field_is '.panelContent.rows[0] | "\(.name)|\(.status)|\(.action)"' 'CafeGuest|Connected|Disconnect'
check "the Wi-Fi switch works now" ui_field_is .panelContent.wifiSwitch.enabled true
click_target wifiSwitch || true
check "...turning Wi-Fi off" wait_for 5 ui_field_is .network.wifiEnabled false
click_target wifiSwitch || true
check "...and on again" wait_for 5 ui_field_is .network.wifiEnabled true
click_target settings || true
check "settings: the first installed settings app is launched" wait_for 5 sh -c "grep -qx 'gnome-control-center network' '$launched'"
check "...and the panel closes" wait_for 5 ui_field_is .panel null
rm -f "$work/bin/gnome-control-center"
hf panel open network >/dev/null || true
check "network panel again" wait_for 5 ui_field_is .panelWindow.settled true
click_target settings || true
check "settings with none installed: the panel stays open and says so" wait_for 5 ui_field_is '"\(.panel.name)|\(.panelContent.launchError)"' 'network|No network settings app found'

# Passwords: a new secured network asks in its row. Only the mock's dummy
# secret works; ui inspect never shows what was typed.
test_psk=hftestsecret
row_click "Neighbour 5G" || true
check "Connect on a new secured network opens a password field in its row" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password | "\(.open) \(.length)"' 'true 0'
check "...without asking NetworkManager yet" sh -c "! grep -q 'AddAndActivateConnection' '$out/nm-mock.log'"
key Escape || true
check "Escape closes the field first" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.open' false
check "...and the panel stays open" ui_field_is .panel.name network
row_click "Neighbour 5G" || true
check "...reopened" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.open' true
type_text "badSecret7" || true
check "typed text is not in ui inspect (only its length)" wait_for 5 ui_field_is '(tostring | contains("badSecret7") | not) and (.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.length) == 10' true
key Return || true
check "a wrong password says so, keeping the field (emptied) open" wait_for 10 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password | "\(.open) \(.length) \(.message)"' 'true 0 Wrong password'
snapshot 10c-network-wrong-password "$net_crop"
check "...the password never reaches the mock's log" sh -c "! grep -q 'badSecret7' '$out/nm-mock.log'"
type_text "$test_psk" || true
check "...the right password typed" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.length' ${#test_psk}
key Return || true
check "retry with the right password: connected" wait_for 10 ui_field_is .network.status 'Neighbour 5G'
check "...the field is gone" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | "\(.status)|\(.password.open)"' 'Connected|false'
check "...and neither password was logged" sh -c "! grep -q -e 'badSecret7' -e '$test_psk' '$out/nm-mock.log'"
hf panel close >/dev/null || true
hf panel open network >/dev/null || true
check "...network panel again" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 10d-network-after-passwords "$net_crop"
hf panel open clock >/dev/null || true
check "switching to another panel stops scanning" wait_for 5 ui_field_is .network.scanning false
hf panel close >/dev/null || true
check "...and it closes" wait_for 5 ui_field_is .panel null

# --- Sound (Quickshell.Services.Pipewire; profiles from the backend) -------
sound_btn_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.sound | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "sound: PipeWire found, Speakers is the default output" wait_for 15 ui_field_is '.audio | "\(.ready)|\(.sink.label)|\(.source.label)"' 'true|Speakers|Microphone'
timeout 5 wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.40 || true
timeout 5 wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 || true
check "...bar: icon by volume, percent, tooltip" wait_for 5 ui_field_is '.bars[0].buttons.sound | "\(.icon)|\(.label)|\(.tooltip)"' 'audio-volume-medium-symbolic|40%|Volume 40%'
# shellcheck disable=SC2046 # "x y"
scroll_at up $(sound_btn_xy) || true
check "wheel up: +5 %" wait_for 5 ui_field_is .audio.sink.volume 45
check "...the volume OSD shows it on the primary output" wait_for 5 ui_field_is '"\(.osd.kind)|\(.osd.label)|\(.osd.percent)|\(.notifications.window.output)"' 'volume|Volume 45%|45|HEADLESS-1'
check "...settled" wait_for 5 ui_field_is .notifications.settled true
check "...and takes no input (clicks pass through to the app behind)" ui_field_is .notifications.window.inputRects 0
frame_shot 12g-volume-osd "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 440 * s, 140 * s, (w - 440) * s }')"
# shellcheck disable=SC2046 # "x y"
scroll_at down $(sound_btn_xy) || true
# shellcheck disable=SC2046 # "x y"
scroll_at down $(sound_btn_xy) || true
check "wheel down twice: -10 %" wait_for 5 ui_field_is .audio.sink.volume 35
timeout 5 wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.40 || true
pw_dump_emit "$HF_E2E_FIXTURES/pipewire/devices.json"
check "device profiles reach the UI from the backend" wait_for 10 ui_field_is .audio.devices 2
# shellcheck disable=SC2046 # "x y"
click $(sound_btn_xy) || true
check "click opens the sound panel" wait_for 5 ui_field_is .panel.name sound
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
check "output: default device, percent, not muted" wait_for 5 ui_field_is '.panelContent.output | "\(.device)|\(.percent)|\(.muted)|\(.icon)"' 'Speakers|40%|false|audio-speakers-symbolic'
check "...device dropdown: sinks by name, the default selected" ui_field_is '.panelContent.output.select | "\(.options | join(","))|\(.text)|\(.open)"' 'Headphones,Speakers|Speakers|false'
check "...profile dropdown (device 9001): available profiles by priority, the active one selected" ui_field_is '.panelContent.output.profile | "\(.options | join(","))|\(.text)"' 'Analog Stereo Duplex,Analog Stereo Output,Off|Analog Stereo Output'
check "...slider at the volume" ui_field_is .panelContent.output.slider.value 40
check "input: a virtual source (Quickshell 0.3 can't control it): named, controls disabled" ui_field_is '.panelContent.input | "\(.device)|\(.percent)|\(.slider.enabled)|\(.muteEnabled)"' 'Microphone|null|false|false'
check "input: the microphone, no profiles (no device)" ui_field_is '.panelContent.input | "\(.device)|\(.select.options | join(","))|\(.profile)"' 'Microphone|Microphone|null'
snapshot 12c-sound-panel "$net_crop"
click_target_in() { # jq path to a {x, y} target inside panelContent
  local xy
  xy=$(hf --json ui inspect | jq -r ".panelContent | $1 | \"\\(.x) \\(.y)\"") || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
click_target_in .output.targets.mute || true
check "mute: the output mutes" wait_for 5 ui_field_is '.panelContent.output | "\(.muted)|\(.icon)"' 'true|audio-volume-muted-symbolic'
check "...OSD: Muted, empty level" wait_for 5 ui_field_is '.osd | "\(.label)|\(.icon)|\(.percent)"' 'Muted|audio-volume-muted-symbolic|0'
check "...bar: muted icon and tooltip" wait_for 5 ui_field_is '.bars[0].buttons.sound | "\(.icon)|\(.tooltip)"' 'audio-volume-muted-symbolic|Muted 40%'
click_target_in .output.targets.mute || true
check "...and unmutes" wait_for 5 ui_field_is .panelContent.output.muted false
click_target_in .output.targets.slider100 || true
check "slider: a click at 100 % sets the volume" wait_for 5 ui_field_is .audio.sink.volume 100
xy50=$(hf --json ui inspect | jq -r '.panelContent.output.targets.slider50 | "\(.x) \(.y)"') || true
xy150=$(hf --json ui inspect | jq -r '.panelContent.output.targets.slider150 | "\(.x) \(.y)"') || true
# shellcheck disable=SC2086 # "x y x y"
drag $xy50 $xy150 || true
check "...dragging to the end sets 150 %" wait_for 5 ui_field_is .audio.sink.volume 150
check "...the bar shows it" wait_for 5 ui_field_is .bars[0].buttons.sound.label 150%
click_target_in .output.targets.slider50 || true
check "...back to 50 %" wait_for 5 ui_field_is .audio.sink.volume 50
click_target_in .output.targets.select || true
check "device dropdown opens inline" wait_for 5 ui_field_is .panelContent.output.select.open true
check "...the panel grows with it" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 12d-sound-select-open "$net_crop"
key Escape || true
check "Escape closes the dropdown first" wait_for 5 ui_field_is .panelContent.output.select.open false
check "...and leaves the panel open" ui_field_is .panel.name sound
click_target_in .output.targets.select || true
check "...(open again)" wait_for 5 ui_field_is .panelContent.output.select.open true
osd_shown=$(hf --json ui inspect | jq .osdShown) || true
click_target_in '.output.targets.options[0]' || true
check "choosing Headphones makes it the default output" wait_for 5 ui_field_is '"\(.audio.sink.label)|\(.panelContent.output.select.text)|\(.panelContent.output.select.open)"' 'Headphones|Headphones|false'
check "...Headphones has no device: no profile row" ui_field_is .panelContent.output.profile null
check "...switching the default shows no OSD" ui_field_is .osdShown "$osd_shown"
click_target_in .output.targets.select || true
check "...(open again)" wait_for 5 ui_field_is .panelContent.output.select.open true
click_target_in '.output.targets.options[1]' || true
check "...and back to Speakers" wait_for 5 ui_field_is .audio.sink.label Speakers
check "...(profile row back)" wait_for 5 ui_field_is '.panelContent.output.profile.text' 'Analog Stereo Output'
click_target_in .output.targets.profile || true
check "profile dropdown opens" wait_for 5 ui_field_is .panelContent.output.profile.open true
click_target_in '.output.targets.profileOptions[0]' || true
check "choosing a profile asks PipeWire (saved)" wait_for 5 grep -qx 'set-param 9001 Profile { index: 3, save: true }' "$HF_E2E_PW_CLI_LOG"
check "...and shows PipeWire's new active profile" wait_for 5 ui_field_is .panelContent.output.profile.text 'Analog Stereo Duplex'
# One dropdown at a time; Escape closes the open one, then the panel.
# (Input first: opening scrolls it into view on a short screen; the output
# dropdown is above it.)
click_target_in .input.targets.select || true
check "input dropdown open" wait_for 5 ui_field_is .panelContent.input.select.open true
click_target_in .output.targets.select || true
check "opening the output dropdown closes the input one" wait_for 5 ui_field_is '"\(.panelContent.output.select.open)|\(.panelContent.input.select.open)"' 'true|false'
key Escape || true
check "Escape closes the output dropdown" wait_for 5 ui_field_is .panelContent.output.select.open false
check "...the panel stays" ui_field_is .panel.name sound
key Escape || true
check "Escape (no dropdown open) closes the panel" wait_for 5 ui_field_is .panel null

# Headset profile in the bluetooth panel: WH-1000XM4 is connected and has a
# PipeWire device (9002) with its BlueZ address.
hf panel open bluetooth >/dev/null || true
check "bluetooth: a connected headset gets its headset profiles" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile | "\(.options | join("|"))#\(.text)#\(.enabled)"' 'Music: High Fidelity Playback (A2DP Sink)|Handsfree: Headset Head Unit (HSP/HFP)|Handsfree: Headset Head Unit (HSP/HFP, codec CVSD) (unavailable)#Music: High Fidelity Playback (A2DP Sink)#true'
check "...a connected device without a PipeWire device: disabled, no audio profile" ui_field_is '.panelContent.rows[] | select(.name == "MX Keys") | .profile | "\(.text)|\(.enabled)"' 'No audio profile|false'
check "...disconnected devices: no profile row" ui_field_is '.panelContent.rows[] | select(.name == "MX Master 3") | .profile' null
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 12e-bluetooth-headset-profile "$net_crop"
bt_profile_xy() { hf --json ui inspect | jq -r ".panelContent.rows[] | select(.name == \"WH-1000XM4\") | .profile | $1 | \"\\(.x) \\(.y)\""; }
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy .target) || true
check "...its dropdown opens" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.open' true
check "...the unavailable profile is shown disabled" ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.disabled | join("|")' 'Handsfree: Headset Head Unit (HSP/HFP, codec CVSD) (unavailable)'
check "...scrolled into view (the panel is taller than a short screen)" wait_for 5 ui_field_is "[.panelContent.rows[] | select(.name == \"WH-1000XM4\") | .profile.optionTargets[].y] | max < $logical_height - 8" true
snapshot 12f-bluetooth-profile-open "$net_crop"
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy '.optionTargets[2]') || true
check "clicking the disabled profile closes the dropdown..." wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.open' false
check "...and asks PipeWire nothing" sh -c "! grep -q 'set-param 9002' '$HF_E2E_PW_CLI_LOG'"
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy .target) || true
check "...(open again)" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.open' true
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy '.optionTargets[1]') || true
check "choosing Handsfree asks PipeWire" wait_for 5 grep -qx 'set-param 9002 Profile { index: 2, save: true }' "$HF_E2E_PW_CLI_LOG"
check "...and shows it" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.text' 'Handsfree: Headset Head Unit (HSP/HFP)'
hf panel close >/dev/null || true
check "...(closed)" wait_for 5 ui_field_is .panel null

# --- Bluetooth (Quickshell.Bluetooth, mocked BlueZ) -------------------------
check "bluetooth: the adapter is found" wait_for 15 ui_field_is .bluetooth.available true
check "...bar: active icon, connected count and tooltip" wait_for 10 ui_field_is '.bars[0].buttons.bluetooth | "\(.icon)|\(.label)|\(.tooltip)"' 'bluetooth-active-symbolic|2|Bluetooth: 2 devices connected'
hf panel open bluetooth >/dev/null || true
check "bluetooth panel: subtitle and toolbar" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.count)|\(.power.checked)|\(.power.enabled)"' 'Known devices|2 devices connected|true|true'
check "...paired devices only, by name" ui_field_is '[.panelContent.rows[].name] | join(",")' 'MX Keys,MX Master 3,WH-1000XM4'
check "...row status, battery when known" ui_field_is '[.panelContent.rows[].status] | join("|")' 'Connected|Disconnected|Connected, 80% battery'
check "...row actions" ui_field_is '[.panelContent.rows[].action] | join(",")' 'Disconnect,Connect,Disconnect'
check "...panel settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 11a-bluetooth-panel "$net_crop"
bt_row_click() { # name: click its action button
  local xy
  xy=$(hf --json ui inspect | jq -r --arg n "$1" '.panelContent.rows[] | select(.name == $n) | .button | "\(.x) \(.y)"') || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
bt_row_click "MX Keys" || true
check "Disconnect: MX Keys disconnects" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "MX Keys") | "\(.status)|\(.action)"' 'Disconnected|Connect'
check "...the bar count follows" wait_for 5 ui_field_is '.bars[0].buttons.bluetooth.label' 1
bt_row_click "MX Master 3" || true
check "Connect: MX Master 3 connects" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "MX Master 3") | .status' Connected
click_target power || true
check "power switch off: the adapter powers off" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.empty)|\(.rows | length)|\(.power.checked)"' 'Adapter powered off|Bluetooth is powered off|0|false'
check "...bar: disabled icon, no count, tooltip" wait_for 5 ui_field_is '.bars[0].buttons.bluetooth | "\(.icon)|\(.label)|\(.tooltip)"' 'bluetooth-disabled-symbolic||Bluetooth disabled: No devices connected'
check "...no connections counted while off (even before BlueZ reports them gone)" ui_field_is .panelContent.count 'No devices connected'
click_target power || true
check "...and on again" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.rows | length)"' 'Known devices|3'
bt set /org/bluez/hci0 org.bluez.Adapter1 Powered false || true
bt set /org/bluez/hci0 org.bluez.Adapter1 PowerState '"off-blocked"' || true
check "blocked by rfkill: said so, and the switch can't turn it on" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.empty)|\(.power.enabled)"' 'Adapter blocked|Bluetooth is blocked (rfkill)|false'
check "...bar tooltip too" ui_field_is '.bars[0].buttons.bluetooth | "\(.icon)|\(.tooltip)"' 'bluetooth-disabled-symbolic|Bluetooth blocked (rfkill)'
bt set /org/bluez/hci0 org.bluez.Adapter1 PowerState '"on"' || true
bt set /org/bluez/hci0 org.bluez.Adapter1 Powered true || true
check "...unblocked and on again" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.power.enabled)"' 'Known devices|true'
bt_dev 11:22:33:44:55:05 "" >/dev/null || true
bt pair hci0 11:22:33:44:55:05 || true
check "a paired device without a name shows its address" wait_for 5 ui_field_is '.panelContent.rows[0].name' '11:22:33:44:55:05'
printf '#!/bin/sh\necho "overskride $*" >>"%s"\n' "$launched" >"$work/bin/overskride"
chmod +x "$work/bin/overskride"
click_target manager || true
check "manager button: the first installed Bluetooth manager is launched" wait_for 5 sh -c "grep -qx 'overskride ' '$launched'"
check "...and the panel closes" wait_for 5 ui_field_is .panel null
for dev in "$bt_xm4" "$bt_keys" "$bt_mouse" /org/bluez/hci0/dev_11_22_33_44_55_05; do bt set "$dev" org.bluez.Device1 Paired false || true; done
hf panel open bluetooth >/dev/null || true
check "no paired devices: empty state" wait_for 5 ui_field_is '.panelContent | "\(.empty)|\(.rows | length)"' 'No paired devices|0'
hf panel close >/dev/null || true

# --- Power (Quickshell.Services.UPower, mocked UPower) ---------------------
power_btn() { hf --json ui inspect | jq -r ".bars[0].buttons.power | $1"; }
check "power: the battery is found" wait_for 15 ui_field_is .power.available true
check "...bar: icon and percent below the battery button" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.visible)|\(.icon)|\(.label)|\(.level)"' 'true|battery-good-symbolic|45%|medium'
check "...tooltip: percent, state, time remaining" ui_field_is .bars[0].buttons.power.tooltip "$(printf 'Battery 45%%\nOn battery\nTime remaining: 2h 5m')"
check "...in the bottom group, below bluetooth" ui_field_is '.bars[0].buttons | .power.y >= .bluetooth.y + .bluetooth.height' true
check "...medium: icon in the warning colour" wait_for 5 pixel_xy_is "$(power_btn '"\(.iconCenter.x) \(.iconCenter.y)"')" "$(hf --json ui inspect | jq -r '.theme.warning | ltrimstr("#")')"
power_y=$(power_btn '.y + .height / 2 | floor') || true
check "...not clickable (no hover box, no pointer cursor)" ui_field_is .bars[0].buttons.power.clickable false
# shellcheck disable=SC2046 # "x y"
click $(power_btn '"\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"') || true
check "...a click opens nothing" ui_field_is .panel null
# shellcheck disable=SC2046 # "x y"
hover $(power_btn '"\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"') 3 || true
check "hovering the indicator shows its tooltip" wait_for 5 ui_field_is .bars[0].buttons.power.tooltipShown true
snapshot 12a-power-medium "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 120 * s, 200 * s, (h - 200) * s }')"
kill "$hover_pid" 2>/dev/null || true; wait "$hover_pid" 2>/dev/null || true
upower set Percentage 15.0 || true
check "low (<= 20 %): danger level" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.label)|\(.level)"' '15%|low'
upower set Percentage 8.0 || true
check "critical (<= 10 %): danger level with a danger background" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.label)|\(.level)"' '8%|critical'
danger_tinted() { # x y: the danger background (16 % #ff6c6b over the #305020 bar) is drawn here
  local got
  got=$(pixel_at "$1" "$2")
  echo "pixel $1,$2 $got (want the red channel well above the bar's 30)"
  [ $((16#${got:0:2})) -ge $((16#30 + 24)) ]
}
check "...background drawn behind the button" danger_tinted 4 "${power_y:-0}"
snapshot 12b-power-critical "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 120 * s, 200 * s, (h - 200) * s }')"
upower set State u:1 || true
upower set TimeToFull 3600 || true
check "charging: own level whatever the percent, tooltip time until full" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.level)|\(.tooltip)"' "$(printf 'charging|Battery 8%%\nCharging\nTime until full: 1h')"
upower set TimeToFull 0 || true
check "...no time known: no time line" wait_for 5 ui_field_is .bars[0].buttons.power.tooltip "$(printf 'Battery 8%%\nCharging')"
upower set State u:2 || true
upower set Percentage 80.0 || true
upower set TimeToEmpty 300 || true
check "high (> 50 %), minutes only" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.level)|\(.tooltip)"' "$(printf 'high|Battery 80%%\nOn battery\nTime remaining: 5m')"
upower set TimeToEmpty 7199 || true
check "...minutes rounded before splitting: 7199 s is 2h" wait_for 5 ui_field_is .bars[0].buttons.power.tooltip "$(printf 'Battery 80%%\nOn battery\nTime remaining: 2h')"
upower set State u:4 || true
upower set Percentage 100.0 || true
check "fully charged on AC: said so, no time estimate" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.level)|\(.tooltip)"' "$(printf 'high|Battery 100%%\nFully charged')"
upower set State u:5 || true
upower set Percentage 60.0 || true
check "waiting to charge (charge limit): plugged in, level by capacity" wait_for 5 ui_field_is '.bars[0].buttons.power | "\(.level)|\(.tooltip)"' "$(printf 'high|Battery 60%%\nPlugged in, not charging')"
upower set Percentage 40.0 || true
check "...a low capacity keeps its colour while charging is paused" wait_for 5 ui_field_is '.bars[0].buttons.power.level' medium
upower set IsPresent false || true
check "battery removed: the power button hides" wait_for 5 ui_field_is '"\(.power.available)|\(.bars[0].buttons.power.visible)"' 'false|false'

# --- Tray (Quickshell.Services.SystemTray, mocked item) ---------------------
check "no tray items: no tray" ui_field_is .bars[0].buttons.tray.shown false
sni_mock_start 1 || true
check "tray: a registered item shows on the primary bar, labelled by its tooltip" wait_for 10 ui_field_is '.bars[0].buttons.tray | "\(.shown)|\([.items[].label] | join(","))"' 'true|HF Tray Test'
tray_xy() { # [label]
  hf --json ui inspect | jq -r --arg l "${1:-HF Tray Test}" '.bars[0].buttons.tray.items[] | select(.label == $l) | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'
}
# shellcheck disable=SC2046 # "x y"
click $(tray_xy) || true
check "left click activates the item" wait_for 5 grep -q 'Activate' "$out/sni-mock-1.log"
check "...and opens no panel" ui_field_is .panel null
# shellcheck disable=SC2046 # "x y"
click --right $(tray_xy) || true
check "right click opens its menu as a panel" wait_for 5 ui_field_is '.panel.name' tray
check "...with the item's entries" wait_for 5 ui_field_is '.panelContent | "\(.title)|\(.entries | join(","))"' 'HF Tray Test|Open window,-,More,Quit'
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 13a-tray-menu "$net_crop"
click_target_in '.targets.entries[2]' || true
check "a submenu replaces the list" wait_for 5 ui_field_is '.panelContent | "\(.depth)|\(.entries | join(","))|\(.disabled | join(","))"' '2|Nested action,Unavailable|Unavailable'
key Escape || true
check "Escape goes back first" wait_for 5 ui_field_is '"\(.panel.name)|\(.panelContent.depth)"' 'tray|1'
key Escape || true
check "...then closes the menu" wait_for 5 ui_field_is .panel null
# shellcheck disable=SC2046 # "x y"
click --right $(tray_xy) || true
check "menu again" wait_for 5 ui_field_is .panelWindow.settled true
click_target_in '.targets.entries[2]' || true
check "...(submenu)" wait_for 5 ui_field_is .panelContent.depth 2
click_target_in '.targets.entries[0]' || true
check "choosing an entry sends it to the app and closes the menu" wait_for 5 grep -q 'Event 4 "clicked"' "$out/sni-mock-1.log"
check "...the menu closes" wait_for 5 ui_field_is .panel null
check "the CLI can't open the tray menu (it needs an item)" exits_with 1 hf panel open tray
sni_mock_start 2 || true
check "a second item: sorted by label" wait_for 10 ui_field_is '[.bars[0].buttons.tray.items[].label] | join(",")' 'Another App,HF Tray Test'
# shellcheck disable=SC2046 # "x y"
click --right $(tray_xy) || true
check "...(first item's menu)" wait_for 5 ui_field_is .panelWindow.settled true
click_target_in '.targets.entries[2]' || true
check "...(in its submenu)" wait_for 5 ui_field_is .panelContent.depth 2
# shellcheck disable=SC2046 # "x y"
click --right $(tray_xy "Another App") || true
check "right click on another item while a submenu is open: that item's menu, from the top" wait_for 5 ui_field_is '.panelContent | "\(.title)|\(.depth)|\(.entries | join(","))"' 'Another App|1|Open window,-,More,Quit'
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
click_target_in '.targets.entries[0]' || true
check "...its entries go to that app" wait_for 5 grep -q 'Event 1 "clicked"' "$out/sni-mock-2.log"
check "...not the first one" sh -c "! grep -q 'Event 1 \"clicked\"' '$out/sni-mock-1.log'"

# --- Notifications (Quickshell.Services.Notifications on the session bus) --
notify_monitor_start
popup_field_is() { ui_field_is ".notifications.popups | $1" "$2"; }
popup_click() { # jq path inside .notifications.popups to a {x, y} target
  local xy
  xy=$(hf --json ui inspect | jq -r ".notifications.popups | $1 | \"\\(.x) \\(.y)\"") || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
check "no notifications: no popup window" ui_field_is .notifications.window null
low_id=$(notify_send "HF Low" "Low priority" "quiet" 0) || true
check "a notification pops up" wait_for 5 popup_field_is 'map(.summary) | join(",")' 'Low priority'
check "...in its own overlay window on the primary output" ui_field_is '.notifications.window | "\(.output)|\(.layer)|\(.namespace)"' 'HEADLESS-1|overlay|hf-shell-notifications'
check "...counting down from 6 s (low)" popup_field_is '.[0] | "\(.urgency)|\(.timeout)"' 'low|6000'
app_icon=$HF_E2E_FIXTURES/data/icons/hicolor/scalable/apps/hf-test-app.svg
a_id=$(notify_send "HF Test" "<i>Build</i> finished" "<b>All</b> tests &amp; checks &#x2713; passed &#1114112; &#12ab; &constructor;" 1 "['default', 'Open', 'rerun', 'Run again']" "'image-path': <'$app_icon'>") || true
check "newest first; summary as plain text, body without markup; no button for the default action" wait_for 5 popup_field_is '.[0] | "\(.summary)|\(.body)|\(.actions | join(","))"' '<i>Build</i> finished|All tests & checks ✓ passed &#1114112; &#12ab; &constructor;|Run again'
check "...an absolute image-path hint loads as a file" wait_for 5 popup_field_is '.[0] | "\(.image | startswith("file:///"))|\(.imageLoaded)"' 'true|true'
notify_send "HF Test" "Build finished again" "2 runs" 1 "['default', 'Open', 'rerun', 'Run again']" "'image-path': <'$app_icon'>" "$a_id" >/dev/null || true
check "a replacement updates its popup in place" wait_for 5 popup_field_is 'map("\(.id):\(.summary)") | join(",")' "$a_id:Build finished again,$low_id:Low priority"
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "critical: no countdown" wait_for 5 popup_field_is '.[0] | "\(.id)|\(.urgency)|\(.timeout)"' "$c_id|critical|0"
check "input only on the cards: one region per popup, not the gaps" ui_field_is '"\(.notifications.window.inputRects)|\(.notifications.popups | length)"' '3|3'
check "history: newest first, unread" ui_field_is '.notifications | "\(.unread)|\(.records | map(.summary) | join(","))"' '3|Disk almost full,Build finished again,Low priority'
check "...popups settled" wait_for 5 ui_field_is .notifications.settled true
frame_shot 14a-notification-popups "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 440 * s, 460 * s, (w - 440) * s }')"
hover_xy=$(hf --json ui inspect | jq -r --arg id "$a_id" '.notifications.popups[] | select(.id == ($id | tonumber)) | "\(.targets.card.x) \(.targets.card.y)"') || true
# shellcheck disable=SC2086 # "x y"
hover $hover_xy 1 || true
check "hovering a popup pauses its countdown" wait_for 5 popup_field_is ".[] | select(.id == $a_id) | .hovered" true
before=$(hf --json ui inspect | jq ".notifications.popups[] | select(.id == $a_id) | .remaining") || true
check "...(hover ends)" wait_for 5 popup_field_is ".[] | select(.id == $a_id) | .hovered" false
check "...nothing counted while hovered" popup_field_is ".[] | select(.id == $a_id) | ($before - .remaining) < 600" true
popup_click ".[] | select(.id == $a_id) | .targets.actions[0]" || true
check "an action button invokes the action at the app" wait_for 5 notify_signal_seen ActionInvoked "$a_id" '"rerun"'
check "...which closes it (not resident): popup gone, record kept without actions" wait_for 5 ui_field_is ".notifications | \"\(.popups | map(.id) | index($a_id))|\(.records[] | select(.id == $a_id) | \"\(.resolved)|\(.actions | length)\")\"" 'null|true|0'
d_id=$(notify_send "HF Test" "Click me" "" 1 "['default', 'Open']") || true
e_id=$(notify_send "HF Test" "Close me" "" 1) || true
check "...(two more)" wait_for 5 popup_field_is '.[0].id' "$e_id"
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
popup_click ".[] | select(.id == $d_id) | .targets.card" || true
check "clicking a card invokes its default action" wait_for 5 notify_signal_seen ActionInvoked "$d_id" '"default"'
popup_click ".[] | select(.id == $e_id) | .targets.close" || true
check "the close button dismisses it at the app (reason 2)" wait_for 5 notify_signal_seen NotificationClosed "$e_id" 'uint32 2'
check "...popup gone, record kept and read" wait_for 5 ui_field_is ".notifications | \"\(.popups | map(.id) | index($e_id))|\(.records[] | select(.id == $e_id) | .read)\"" 'null|true'

# Centre: the notification button opens it as a panel.
notif_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.notifications | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "notification button below the clock with an unread badge" ui_field_is '.bars[0].buttons | "\(.notifications.y > .clock.y)|\(.notifications.badge)"' 'true|2'
# shellcheck disable=SC2046 # "x y"
click $(notif_xy) || true
check "click opens the centre: unread by urgency, then history" wait_for 5 ui_field_is '.panelContent.sections | map("\(.title):\(.summaries | join("+"))") | join(",")' 'Critical:Disk almost full,Low:Low priority,History:Close me+Click me+Build finished again'
check "...header actions are named for accessibility" ui_field_is '.panelContent.headerActions | join(",")' 'Do not disturb,Clear history,Close'
check "...opening marks all read: no badge" wait_for 5 ui_field_is '"\(.notifications.unread)|\(.bars[0].buttons.notifications.badge)"' '0|'
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 14b-notification-centre "$net_crop"
click_target_in .targets.dnd || true
check "do not disturb on" wait_for 5 ui_field_is '"\(.notifications.dnd)|\(.panelContent.dnd)|\(.bars[0].buttons.notifications.icon)"' 'true|true|notifications-disabled-symbolic'
q_id=$(notify_send "HF Test" "Quiet please" "" 1) || true
check "...a notification is kept (unread, in the open centre) but doesn't pop up" wait_for 5 ui_field_is '"\(.panelContent.sections[1].title):\(.panelContent.sections[1].summaries | join("+"))|\(.notifications.unread)|\(.notifications.popups | map(.summary) | index("Quiet please"))"' 'Normal:Quiet please|1|null'
click_target_in .targets.dnd || true
check "do not disturb off" wait_for 5 ui_field_is .notifications.dnd false
click_target_in "$(hf --json ui inspect | jq -r --arg id "$q_id" '.panelContent.targets.cards | to_entries[] | select(.key == $id) | ".targets.cards[\"\(.key)\"]"')" || true
check "a centre card's close button dismisses it at the app and deletes it" wait_for 5 notify_signal_seen NotificationClosed "$q_id" 'uint32 2'
check "...gone from the history" wait_for 5 ui_field_is ".notifications.records | map(.id) | index($q_id)" null
check "the low popup ran out after 6 s: popup gone, record kept, not closed at the app" wait_for 8 ui_field_is ".notifications | \"\(.popups | map(.id) | index($low_id))|\(.records[] | select(.id == $low_id) | .resolved)\"" 'null|false'
click_target_in .targets.clear || true
check "clear history: no records, no popups, the empty state" wait_for 5 ui_field_is '"\(.notifications.records | length)|\(.notifications.window)|\(.panelContent.empty)"' '0|null|true'
check "...live ones are closed at the app as expired (reason 1)" wait_for 5 notify_signal_seen NotificationClosed "$c_id" 'uint32 1'
click_target_in .targets.close || true
check "the header's close button closes the centre" wait_for 5 ui_field_is .panel null
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "...(a critical popup again, for the primary output step)" wait_for 5 popup_field_is '.[0].id' "$c_id"

# --- Brightness OSD (backend: fake /sys/class/backlight) -------------------
check "no backlight device; the volume OSDs went after 1.4 s" ui_field_is .osd null
# Devices appear complete, as in sysfs: built aside, then moved in.
mkdir -p "$work/staging/hf_backlight" "$work/staging/hf_panel"
echo 0 >"$work/staging/hf_backlight/max_brightness"
echo 100 >"$work/staging/hf_panel/max_brightness"
echo 50 >"$work/staging/hf_panel/brightness"
mv "$work/staging/hf_backlight" "$work/staging/hf_panel" "$backlight/"
check "a new backlight device is found (the first with a maximum)" wait_for 5 sh -c "'$bin' status | grep -qx 'backlight: hf_panel'"
check "...its first reading shows no OSD" ui_field_is .osd null
echo 70 >"$backlight/hf_panel/brightness"
check "a brightness change shows the OSD" wait_for 5 ui_field_is '.osd | "\(.kind)|\(.label)|\(.percent)"' 'brightness|Brightness 70%|70'

# --- Settings (primary output override, persisted by the backend) ----------
settings_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.settings | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "settings button at the bottom, below power" ui_field_is '.bars[0].buttons | .settings.y >= .sound.y + .sound.height' true
# shellcheck disable=SC2046 # "x y"
click $(settings_xy) || true
check "click opens the settings panel" wait_for 5 ui_field_is .panel.name settings
check "...primary monitor: automatic by default" wait_for 5 ui_field_is .panelContent.primary.text 'Automatic (HEADLESS-1)'
e2e_add_output 800x300 "$snap_scale" "#$wallpaper" || true
check "...(second output)" wait_for 10 ui_field_is '.bars | length' 2
second=$(hf --json ui inspect | jq -r '.bars[] | select(.output != "HEADLESS-1") | .output') || true
click_target_in .targets.primary || true
check "...the dropdown lists automatic and each output" wait_for 5 ui_field_is '.panelContent.primary.options | length' 3
snapshot 13b-settings-primary "$net_crop"
click_target_in "$(hf --json ui inspect | jq -r --arg o "($second)" '.panelContent.primary.options | map(endswith($o)) | index(true) | ".targets.options[\(.)]"')" || true
check "choosing the second output makes it primary" wait_for 5 ui_field_is '"\(.primaryOutput)|\(.primaryOverride)"' "$second|$second"
check "...the tray moves with it" wait_for 5 ui_field_is '[.bars[] | select(.buttons.tray.shown) | .output] | join(",")' "$second"
check "...so do the notification popups" wait_for 5 ui_field_is '.notifications.window.output' "$second"
check "...the choice is saved" wait_for 5 grep -qx "$second" "$XDG_STATE_HOME/hf-shell/primary-output"
e2e_remove_output || true
check "the chosen output unplugged: automatic again, the choice kept as disconnected" wait_for 10 ui_field_is '"\(.primaryOutput)|\(.panelContent.primary.text)"' "HEADLESS-1|$second (disconnected)"
click_target_in .targets.primary || true
check "...(open)" wait_for 5 ui_field_is .panelContent.primary.open true
click_target_in '.targets.options[0]' || true
check "back to automatic: the saved choice is removed" wait_for 5 sh -c "[ ! -e '$XDG_STATE_HOME/hf-shell/primary-output' ]"
check "...and the panel says so" wait_for 5 ui_field_is '"\(.primaryOverride)|\(.panelContent.primary.text)"' 'null|Automatic (HEADLESS-1)'
hf panel close >/dev/null || true

new_ui=$(ui_pid) || true
kill -TERM "$hf_pid"
rc=0
wait "$hf_pid" || rc=$?
hf_pid=""
check "backend exits cleanly on SIGTERM" test "$rc" -eq 0
check "UI exits with the backend" wait_for 5 sh -c "! kill -0 ${new_ui:-0}"
check "socket is removed on shutdown" test ! -e "$socket"
check "CLI reports not running (exit 2)" exits_with 2 hf status

qml_errors() { ! grep -E 'ReferenceError|TypeError|Unable to assign|is not a type|Cannot assign' "$out/hf-shell.log"; }
check "no QML binding/type errors in the UI log" qml_errors

# --- Summary ----------------------------------------------------------------
echo "$pass passed, $fail failed"
if [ -n "$snap_dir" ]; then
  frame_details || true
  snapshot_overview || true
  echo "screenshots: $snap_dir (overview.png; previous run: $snap_dir-prev)"
fi
[ "$fail" -eq 0 ]
