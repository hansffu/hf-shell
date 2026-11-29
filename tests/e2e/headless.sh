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

check() { # name command...
  local name=$1
  shift
  echo "== $name" >>"$out/checks.log"
  if "$@" >>"$out/checks.log" 2>&1; then
    echo "ok   $name"
    pass=$((pass + 1))
  else
    echo "FAIL $name"
    fail=$((fail + 1))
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
bar_pixel() { pixel_at 10 $((logical_height - 20)); }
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
wait "$hover_pid" 2>/dev/null || true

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
# The animation itself, observed: the kit fixture animates 10x slower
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
hf panel open kit >/dev/null || true
check "rapid reopen: the old opening shrinks first, the new one waits" ui_field_is '.bars[0].panels | map("\(.closing)/\(.progress == 0)") | join(" ")' "true/false false/true"
check "...then only the newest remains" wait_for 5 ui_field_is '.bars[0].panels | length' 1
check "...open, and it is the current opening" wait_for 5 ui_field_is '.panelWindow.settled and .bars[0].panels[0].gen == .panel.gen' true
key Escape || true
check "...and it still takes the keyboard (Escape closes it)" wait_for 5 ui_field_is .panel null
check "...and leaves" wait_for 5 ui_field_is '.bars[0].panelCount' 0
check "...and the bar gives the keyboard back" ui_field_is '.bars[0].keyboardFocus' none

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

old_ui=$(ui_pid) || true
{ [ -n "$old_ui" ] && kill "$old_ui"; } 2>/dev/null || true
check "killed UI process exits" wait_for 5 sh -c "! kill -0 ${old_ui:-0}"
check "backend restarts the UI" wait_for 15 ui_connected
check "restarted UI gets niri state from the backend" wait_for 10 ui_field_is '.bars[0].apps | length' 4
check "restarted UI draws the bar" wait_for 10 bar_pixel_is 305020
check "restarted UI gets the primary output" wait_for 5 ui_field_is .primaryOutput HEADLESS-1
snapshot 09-after-ui-restart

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
  snapshot_overview || true
  echo "screenshots: $snap_dir (overview.png; previous run: $snap_dir-prev)"
fi
[ "$fail" -eq 0 ]
