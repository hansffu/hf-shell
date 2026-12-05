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
  --scale N    output scale for a visual check, e.g. 1.6 (default 1; the
               assertions are only maintained at 1)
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
  snap_overview=1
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
${e2e_scale:+scale = $e2e_scale}
${e2e_appearance:-}

# Short low-urgency countdown: keeps the run quick (the default is 6 s).
[notifications.timeouts]
low = 2
normal = ${e2e_normal_timeout:-10}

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

# Like pixel_is, allowing +-2 per channel (blending rounds differently).
pixel_near() { # x y colour
  local got
  got=$(pixel_at "$1" "$2")
  echo "pixel $1,$2 $got (want ~$3)"
  awk -v a="$got" -v b="$3" 'BEGIN {
    for (i = 1; i <= 5; i += 2) {
      d = strtonum("0x" substr(a, i, 2)) - strtonum("0x" substr(b, i, 2))
      if (d > 2 || d < -2) exit 1
    }
  }'
}
# A pixel darker than a colour on every channel (a shadow over it).
pixel_darker() { # x y colour
  local got
  got=$(pixel_at "$1" "$2")
  echo "pixel $1,$2 $got (want darker than $3)"
  awk -v a="$got" -v b="$3" 'BEGIN {
    for (i = 1; i <= 5; i += 2)
      if (strtonum("0x" substr(a, i, 2)) >= strtonum("0x" substr(b, i, 2))) exit 1
  }'
}
# The focused workspace's usable area (what the struts leave): "x y w h".
workspace_rect() { swaymsg -t get_workspaces | jq -r '.[] | select(.focused) | .rect | "\(.x) \(.y) \(.width) \(.height)"'; }
workspace_rect_is() { # "x y w h"
  local got
  got=$(workspace_rect)
  echo "workspace rect $got (want $1)"
  [ "$got" = "$1" ]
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
# A private system bus, without NetworkManager until the network section.
e2e_start_system_bus || true
e2e_start_session_bus || true
# Fake desktop apps the backend may launch (system.launch): only the second
# network-settings candidate is "installed".
mkdir -p "$work/bin"
export PATH="$work/bin:$PATH"
launched=$out/launched.log
# It also logs the QT_SCALE_FACTOR it got: the session's (1.25, below), not
# the shell's own.
# shellcheck disable=SC2016 # expanded by the fake app
printf '#!/bin/sh\necho "gnome-control-center $*" >>"%s"\necho "QT_SCALE_FACTOR=${QT_SCALE_FACTOR-unset}" >>"%s.env"\n' "$launched" "$launched" >"$work/bin/gnome-control-center"
chmod +x "$work/bin/gnome-control-center"
# PipeWire device profiles come from (fake) pw-dump, empty until the audio
# section; PipeWire itself appears before the UI restart.
pw_fakes_install
# System monitor: fake /proc and /sys roots (HF_SHELL_PROC_DIR/_SYS_DIR). A
# CPU sensor (k10temp) and an NVMe one that must not count.
put() { printf '%s\n' "$2" >"$1.tmp" && mv "$1.tmp" "$1"; } # file content: atomic, as /proc reads are
sysmon_proc=$work/proc
sysmon_sys=$work/sys
mkdir -p "$sysmon_proc" "$sysmon_sys/class/hwmon/hwmon0" "$sysmon_sys/class/hwmon/hwmon1" "$sysmon_sys/class/thermal"
put "$sysmon_proc/stat" 'cpu  100 0 100 800 0 0 0 0 0 0'
put "$sysmon_proc/meminfo" "$(printf 'MemTotal:       16000000 kB\nMemFree:         1000000 kB\nMemAvailable:   12000000 kB')"
put "$sysmon_proc/loadavg" '0.52 0.41 0.30 2/345 12345'
put "$sysmon_proc/uptime" '93784.12 180000.00'
put "$sysmon_sys/class/hwmon/hwmon0/name" k10temp
put "$sysmon_sys/class/hwmon/hwmon0/temp1_label" Tctl
put "$sysmon_sys/class/hwmon/hwmon0/temp1_input" 45000
put "$sysmon_sys/class/hwmon/hwmon1/name" nvme
put "$sysmon_sys/class/hwmon/hwmon1/temp1_label" Composite
put "$sysmon_sys/class/hwmon/hwmon1/temp1_input" 80000
export HF_SHELL_PROC_DIR=$sysmon_proc HF_SHELL_SYS_DIR=$sysmon_sys
# Screen toolkit: the real script with fake capture tools and a fake
# `niri msg` (asks the fake niri) on the shell's PATH only (the checks use
# the real grim); they log to tools.log.
export HF_E2E_TOOLS_LOG=$out/tools.log
mkdir -p "$work/fakebin"
for tool in "$e2e_dir"/fake-tools/*; do
  name=$(basename "$tool" .py)
  if [ "$name" = "$(basename "$tool")" ]; then
    cp "$tool" "$work/fakebin/$name"
  else
    printf '#!/bin/sh\nexec python3 %s "$@"\n' "$tool" >"$work/fakebin/$name"
    chmod +x "$work/fakebin/$name"
  fi
done
# A fake /sys/class/backlight, empty until the OSD section.
backlight=$work/backlight
mkdir -p "$backlight"
export HF_SHELL_BACKLIGHT_DIR=$backlight
# A session-wide Qt scale (for Qt apps): the shell draws at its own scale
# (config, 1 here) and gives the apps it starts the session's value back.
QT_SCALE_FACTOR=1.25 PATH=$work/fakebin:$PATH e2e_start_shell || true

# --- Scenario ---------------------------------------------------------------
click_target_in() { # jq path to a {x, y} target inside panelContent
  local xy
  xy=$(hf --json ui inspect | jq -r ".panelContent | $1 | \"\\(.x) \\(.y)\"") || return 1
  # shellcheck disable=SC2086 # "x y"
  click $xy
}
check "UI connects to the backend" ui_connected
check "ui ping reaches QML and sees HEADLESS-1" ping_sees_output
# 0.7 * 21242b + 0.3 * 5b4a8a = 322f47: the bar blends with what is behind it.
check "bar uses the configured palette and opacity" wait_for 10 bar_pixel_near 322f47
strip_width=40
check "bar is $strip_width px wide" ui_field_is '.bars[0].width' "$strip_width"
check "bar is drawn $strip_width px wide" pixel_near $((strip_width - 1)) $((logical_height - 20)) 322f47
# The frame (M5b): the strip plus thin top/right/bottom edges around a hole
# with rounded inner corners, one surface; a soft shadow falls into the hole.
edge=7
hole_width=$((logical_width - strip_width - edge))
hole_height=$((logical_height - 2 * edge))
hole_cx=$((strip_width + hole_width / 2))
check "frame: inspect reports edge, radius and the hole" wait_for 5 ui_field_is '.bars[0].frame | "\(.edge) \(.radius) \(.hole.x) \(.hole.y) \(.hole.width) \(.hole.height)"' "$edge 12 $strip_width $edge $hole_width $hole_height"
check "frame: top edge drawn in the bar colour" pixel_near "$hole_cx" 3 322f47
check "...right edge" pixel_near $((logical_width - 3)) $((logical_height / 2)) 322f47
check "...bottom edge" pixel_near "$hole_cx" $((logical_height - 3)) 322f47
check "...the hole's inner corner is rounded (filled outside the arc)" pixel_near $((strip_width + 1)) $((edge + 1)) 322f47
check "...the shadow darkens the wallpaper just inside the top edge" pixel_darker "$hole_cx" $((edge + 3)) "$wallpaper"
check "...deep in the hole: the wallpaper" pixel_is "$hole_cx" $((logical_height / 2)) "$wallpaper"
check "struts reserve the strip and the edges (no more)" wait_for 5 workspace_rect_is "$strip_width $edge $hole_width $hole_height"
snapshot 01-startup "$(awk -v s="$snap_scale" -v w="$logical_width" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+0", w * s, h * s }')"
check "second instance is refused (exit 1)" exits_with 1 timeout 5 "$bin" run

# --- Niri: workspaces and workspace apps (fake niri, fixtures) --------------
check "status shows niri connected" sh -c "'$bin' status | grep -q 'niri: connected'"
check "workspaces of HEADLESS-1, by idx" wait_for 5 ui_field_is '.bars[0].workspaces | map(.id) | join(",")' 1,2,3
check "workspace classes from niri: active, empty, plain" ui_field_is '.bars[0].workspaces | map([.active, .empty] | map(tostring) | join("/")) | join(" ")' 'true/false false/true false/false'
check "active workspace pill is tall" wait_for 5 ui_field_is '.bars[0].workspaces | map(.height) | join(",")' 36,18,18
check "apps of the active workspace in layout order (floating last)" ui_field_is '.bars[0].apps | map(.id) | join(",")' 101,103,102,104
check "focused window is marked" ui_field_is '.bars[0].apps | map(select(.focused) | .id) | join(",")' 101
check "QS_ICON_THEME comes from HF_SHELL_ICON_THEME" ui_field_is .iconTheme HfTest
check "icons: desktop entry, themed NoDisplay entry, fallback" wait_for 5 ui_field_is '.bars[0].apps | map(.icon) | join(",")' hf-test-app,application-x-executable,hf-themed,hf-test-app
check "every app icon loaded" wait_for 5 ui_field_is '[.bars[0].apps[].iconLoaded] | all' true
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
snapshot 02-niri-workspaces

# shellcheck disable=SC2046 # "x y"
click $(pill 2) || true
check "clicking a pill asks niri to focus that workspace" wait_for 5 niri_got_action '.Action.FocusWorkspace.reference.Id == 2'
check "UI follows niri's focus change" wait_for 5 ui_field_is '.bars[0].workspaces | map(select(.active) | .id) | join(",")' 2
check "apps follow the active workspace (now empty)" ui_field_is '.bars[0].apps | length' 0
# shellcheck disable=SC2046 # "x y"
click $(pill 1) || true
check "clicking back restores workspace 1's apps" wait_for 5 ui_field_is '.bars[0].apps | length' 4
# shellcheck disable=SC2046 # "x y"
click $(app_xy 102) || true
check "clicking an app asks niri to focus the window" wait_for 5 niri_got_action '.Action.FocusWindow.id == 102'
check "UI marks the newly focused window" wait_for 5 ui_field_is '.bars[0].apps | map(select(.focused) | .id) | join(",")' 102

# shellcheck disable=SC2046 # "x y"
hover $(app_xy 101) || true
check "hovering an app shows its title as tooltip" wait_for 5 ui_field_is '.bars[0].apps[0] | "\(.tooltipShown) \(.tooltip)"' 'true Test app'
snapshot 04-app-tooltip "$(awk -v s="$snap_scale" 'BEGIN { printf "%dx%d+0+0", 220 * s, 160 * s }')"
unhover || true

# Auto-close: a niri event closes the open panel (which events do is
# unit-tested in services/niri.rs).
win_json() { # id workspace title column [app-id] -> niri window JSON (tiled, row 1)
  jq -nc --argjson id "$1" --argjson ws "$2" --arg t "$3" --argjson col "$4" \
    --arg app "${5:-hf-test-app}" '{id: $id, title: $t, app_id: $app, pid: null, workspace_id: $ws, is_focused: false, is_floating: false,
    is_urgent: false, focus_timestamp: null, layout: {pos_in_scrolling_layout: [$col, 1], tile_size: [1, 1],
    window_size: [1, 1], tile_pos_in_workspace_view: null, window_offset_in_tile: [0, 0]}}'
}
hf panel open clock >/dev/null || true
check "panel open before niri events" wait_for 5 ui_field_is .panel.name clock
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 101 1 'Renamed' 1)}}"
check "title change reaches the UI" wait_for 5 ui_field_is '.bars[0].apps[0].tooltip' Renamed
niri_event "{\"WindowOpenedOrChanged\":{\"window\":$(win_json 106 1 'Opened' 3)}}"
check "a newly opened window closes the panel" wait_for 5 ui_field_is .panel null
check "the new window shows up in the bar" ui_field_is '.bars[0].apps | map(.id) | join(",")' 101,103,102,106,104

write_config 305020 ff8800
check "config change applies without restart" wait_for 5 bar_pixel_is 305020

hf bar hide >/dev/null || true
check "bar hide removes the bar" wait_for 5 bar_pixel_is "$wallpaper"
check "...the frame's edges" pixel_is "$hole_cx" 3 "$wallpaper"
check "...and its struts" wait_for 5 workspace_rect_is "0 0 $logical_width $logical_height"
hf bar show >/dev/null || true
check "bar show brings it back" wait_for 5 bar_pixel_is 305020
check "...with its edges" wait_for 5 pixel_is "$hole_cx" 3 305020
check "...and struts" wait_for 5 workspace_rect_is "$strip_width $edge $hole_width $hole_height"

# --- Panels -----------------------------------------------------------------
# Inside the panel (right of the bar, below its top edge) vs the wallpaper.
panel_x=$((strip_width + 6)) # inside the panel padding, right of the bar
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
check "top-right tail joins the frame's top edge" pixel_is $((bx + cw + 2)) $((edge + 2)) 305020
check "bottom-left tail joins the bar" pixel_is $((bx + 2)) $((pb + 2)) 305020
check "outer corner is rounded" pixel_is $((bx + cw - 2)) $((pb - 2)) "$wallpaper"
# Blur (ext-background-effect; sway lacks it, so only the requested shape is
# checked): the panel rect plus exactly the tails that are drawn.
check "blur region: panel rect + bottom-bar and top-edge tails" ui_field_is '[.panelWindow.blurParts.tails | to_entries[] | select(.value.square.width > 0) | .key] | join(",")' 1,2
check "...the panel rect is the content" ui_field_is '.panelWindow.blurParts.panel | "\(.y) \(.width) \(.height)"' "$(pw contentTop) $cw $(pw contentHeight)"
check "active bar button: edge marker in the primary colour" pixel_is 1 $clock_button_y ff8800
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
# A theme colour with its own alpha (RRGGBBAA) blends once too: bg alpha
# 0.5 x opacity 0.7 = 0.35 over the wallpaper, in the plain strip and where
# the panel fills the hole's rounded corner (frame and panel overlap there).
write_config 30502080 ff8800 0.7
check "alpha theme: the strip blends once (0.35)" wait_for 5 bar_pixel_near 4c4c65
check "...and so does the panel in the hole's rounded corner" pixel_near $((strip_width + 1)) $((edge + 1)) 4c4c65
write_config 305020 ff8800
check "opaque again" wait_for 5 bar_pixel_is 305020
click $((bx + 2)) $((pb + 4)) || true
check "a click on a tail goes through to the desktop (closes the panel)" wait_for 5 ui_field_is .panel null
hf panel open clock >/dev/null || true
check "clock panel reopens" wait_for 5 ui_field_is .panel.name clock
# Targets move while the panel slides in; wait until it rests at the bar.
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true

click $panel_x $panel_y || true
check "a click on the panel's padding keeps it open" wait_for 5 ui_field_is '"\(.panel.name)|\(.panelWindow.settled)"' 'clock|true'
click_target nextMonth || true
check "click on next month advances the calendar" wait_for 5 ui_field_is .panelContent.month "$next_month"
snapshot 07-calendar-next-month "$panel_crop"

key Escape || true
check "Escape closes the panel" wait_for 5 ui_field_is .panel null
check "closed panel is gone from the screen" wait_for 5 pixel_is $((panel_x + 60)) $panel_y "$wallpaper" # clear of the strip's shadow
check "...after its close animation the bar has no panel left" wait_for 5 ui_field_is '.bars[0].panelCount' 0

# A panel without a bar button (the e2e kit fixture) centres on the screen:
# away from the edges it has tails into the bar above and below.
hf panel open kit >/dev/null || true
check "kit fixture panel opens (HF_SHELL_E2E_KIT_PANEL)" wait_for 5 ui_field_is .panel.name kit
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
check "...centred, touching no screen edge" ui_field_is .panelWindow.edge none
kt=$(pw contentTop) || true
check "top tail joins the bar" wait_for 5 pixel_is $((bx + 2)) $((kt - 2)) 305020 # after the slide-in
check "blur region: tails into the bar above and below" ui_field_is '[.panelWindow.blurParts.tails | to_entries[] | select(.value.square.width > 0) | .key] | join(",")' 0,1
snapshot 07a-middle-panel "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, 300 * s, (h / 2 - 150) * s }')"
reserved_x() { swaymsg -t get_workspaces | jq -r '.[] | select(.focused) | .rect.x'; }
# Exclusive (not on-demand) keyboard while open: niri only focuses an
# on-demand surface on click, so Escape after a CLI/keybinding open failed.
check "the bar takes the keyboard exclusively while a panel is open" ui_field_is '.bars[0].keyboardFocus' exclusive
check "compositor reserves only the strip while a panel is open" ui_field_is "$(reserved_x) == $bx" true
# Switching between panels on one bar morphs the one drawn shape (the
# "blob", PanelHost) instead of closing and reopening. The kit fixture
# animates 5x slower (animationScale), which gives a window to look into.
# The canonical geometry is never inverted: per side, corner + edge tail fit
# in half the height, the top/bottom line runs left to right, and the bar
# tails stay on screen ($sh: screen height).
# shellcheck disable=SC2016 # jq variables
geom_ok='(. as $g | ($g.bottom - $g.top) as $h | ($g.bT + $g.cT <= $h / 2 + 0.5) and ($g.bB + $g.cB <= $h / 2 + 0.5) and ($g.w - $g.bT + $g.cT >= $g.aT - 0.5) and ($g.w - $g.bB + $g.cB >= $g.aB - 0.5) and ($g.top - $g.aT >= -0.5) and ($g.bottom + $g.aB <= $sh + 0.5) and ([$g.aT, $g.bT, $g.cT, $g.aB, $g.bB, $g.cB, $g.w] | all(. >= 0)))'
# Every sampled frame of the current transition (p 0.1 .. 0.9) and the drawn one.
frames_ok=".panelWindow.screenHeight as \$sh | [.panelWindow.transition.samples[], .panelWindow.drawn] | all($geom_ok)"

# kit (centred) -> clock (top edge). The slow kit sets the pace while it is
# involved (animationScale of every opening in the transition).
hf panel open clock >/dev/null || true
check "switch kit -> clock: one shape morphs (no close first)" ui_field_is '.panelWindow.transition.mode' switch
check "...painted as a single shape" ui_field_is '.bars[0].shapes' 1
check "...every sampled frame (early, half-way, late) is valid and on screen" ui_field_is "$frames_ok" true
# In flight, in the squeeze plateau (width nearly constant): one captured
# row shows the panel colour inside the drawn shape and the wallpaper just
# outside it, within both settled widths (so a full-width shape would fail).
in_flight() {
  local j y w gap row inside outside
  j=$(hf --json ui inspect) || return 1
  echo "$j" | jq -e '.panelWindow.transition | .mode == "switch" and .progress >= 0.3 and .progress <= 0.7' >/dev/null || return 1
  y=$(echo "$j" | jq -r '.panelWindow | .originY + (.drawn.top + .drawn.bottom) / 2 | floor')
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
check "...in flight: painted narrower than either settled panel" wait_for 5 in_flight
check "...settles on the clock panel alone" wait_for 10 ui_field_is '.panelWindow.settled and .panel.name == "clock" and (.bars[0].panels | length) == 1' true
hf panel open kit >/dev/null || true
check "...every sampled frame is valid; the bar tail can't grow above the screen" ui_field_is "$frames_ok" true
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
hf panel open clock >/dev/null || true
check "panel reopens" wait_for 5 ui_field_is .panel.name clock
hf bar hide --output HEADLESS-1 >/dev/null || true
check "hiding the bar closes its panel" wait_for 5 ui_field_is .panel null
hf bar show >/dev/null || true
hf panel open clock >/dev/null || true
check "...(open)" wait_for 5 ui_field_is .panel.name clock
hf panel close >/dev/null || true
check "panel close closes any panel" wait_for 5 ui_field_is .panel null

# --- Bluetooth and network buttons (bottom group) ---------------------------
# The bluetooth panel comes out of the bottom corner (bottom edge), the
# network panel right above it reaches the bottom edge too. Without BlueZ
# (none on the private bus yet) Bluetooth reports no adapter.
fg=$(hf --json ui inspect | jq -r '.theme.fg // "" | ltrimstr("#")') || true
button_xy() { # name -> centre "x y"
  hf --json ui inspect | jq -r "(.bars[0].buttons.$1 // {x: 0, y: 0, width: 0, height: 0}) | \"\\(.x + .width / 2 | floor) \\(.y + .height / 2 | floor)\""
}
button_y() { button_xy "$1" | cut -d' ' -f2; }
check "bottom group: settings at the bottom of the bar" wait_for 5 ui_field_is '.bars[0] | (.buttons.settings.y + .buttons.settings.height) == (.height - 4)' true
check "...sound directly above it (no battery)" ui_field_is '.bars[0].buttons | .sound.y + .sound.height == .settings.y - 4' true
check "...bluetooth directly above it" ui_field_is '.bars[0].buttons | .bluetooth.y + .bluetooth.height == .sound.y - 4' true
check "...network directly above that" ui_field_is '.bars[0].buttons | .network.y + .network.height == .bluetooth.y - 4' true
check "power: no UPower, so no battery and no power button" ui_field_is '"\(.power.available)|\(.bars[0].buttons.power.visible)"' 'false|false'
check "symbolic icons: bluetooth drawn in the foreground colour" wait_for 5 pixel_xy_is "$(button_xy bluetooth)" "$fg"
icon_corner() { # name -> "x y" inside the icon's transparent margin
  button_xy "$1" | awk '{ print $1 - 6, $2 - 6 }'
}
check "...and its transparent parts stay transparent" pixel_xy_is "$(icon_corner network)" 305020
check "bluetooth without an adapter: unavailable icon and tooltip" ui_field_is '.bars[0].buttons.bluetooth | "\(.icon) \(.tooltip)"' 'bluetooth-disabled-symbolic Bluetooth unavailable'

# shellcheck disable=SC2046 # "x y"
click $(button_xy bluetooth) || true
check "click on bluetooth opens its panel" wait_for 5 ui_field_is .panel.name bluetooth
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
check "bluetooth panel sits at the bottom screen edge" ui_field_is .panelWindow.edge bottom
cw=$(pw contentWidth) || true
pt=$(pw contentTop) || true
lh=$(hf --json ui inspect | jq -r '.bars[0].height') || true
check "bottom-right tail joins the frame's bottom edge" pixel_is $((bx + cw + 2)) $((lh - edge - 2)) 305020
check "top-left tail joins the bar" pixel_is $((bx + 2)) $((pt - 2)) 305020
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
check "marker moved to the network button" pixel_is 1 "$(button_y network)" ff8800
check "...and left the bluetooth button" pixel_is 1 "$(button_y bluetooth)" 305020
snapshot 07e-network-panel "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 440 * s, 360 * s, (h - 360) * s }')"

# shellcheck disable=SC2046 # "x y"
click $(button_xy network) || true
check "clicking the active button closes its panel" wait_for 5 ui_field_is .panel null
check "...and the pointer moved off it (nothing stays hovered after a click)" wait_for 5 ui_field_is .bars[0].buttons.network.tooltipShown false
check "...and it leaves the bar" wait_for 5 ui_field_is '.bars[0].panelCount' 0

# --- Second output (hotplug) -------------------------------------------------
e2e_add_output 1280x720 "$snap_scale" "#$wallpaper" || true
check "hotplugged output gets a bar" wait_for 10 ui_field_is '.bars | length' 2
check "second bar shows HEADLESS-2's workspaces" wait_for 5 ui_field_is '.bars[1].workspaces | map(.id) | join(",")' 11,12
check "second bar shows HEADLESS-2's apps" ui_field_is '.bars[1].apps | map(.id) | join(",")' 201
check "primary stays on the first output" ui_field_is .primaryOutput HEADLESS-1
check "...the frame is drawn there too (right edge)" wait_for 5 pixel_is $((4000 + logical_width - 3)) $((logical_height / 2)) 305020
write_config 305020 ff8800 1.0 '[outputs]
primary = ["HEADLESS-2"]'
check "configured primary output wins" wait_for 5 ui_field_is .primaryOutput HEADLESS-2
hf panel open clock >/dev/null || true
check "panel opens on the primary output by default" wait_for 5 ui_field_is .panel.output HEADLESS-2
check "...and has slid in" wait_for 5 ui_field_is .panelWindow.settled true
snap_output=HEADLESS-2 snapshot 07c-second-output-panel "$panel_crop"
click $desktop_x $desktop_y || true
check "click on another output closes the panel" wait_for 5 ui_field_is .panel null
hf panel open clock --output HEADLESS-2 >/dev/null || true
check "panel opens on HEADLESS-2 again" wait_for 5 ui_field_is .panel.output HEADLESS-2
e2e_remove_output || true
check "unplugged output's panel closes" wait_for 10 ui_field_is .panel null
check "unplugged output's bar goes away" wait_for 5 ui_field_is '.bars | length' 1
check "primary falls back to the remaining output" wait_for 5 ui_field_is .primaryOutput HEADLESS-1
write_config 305020 ff8800
snapshot 08-after-unplug

# NetworkManager appears (mocked). Quickshell picks its network backend once
# per UI start, so the restarted UI below is the first to see it.
nm_mock_start || true
# BlueZ appears too (mocked): an adapter, three paired devices (two
# connected, one with a battery) and an unpaired one.
bt_mock_start || true
bt adapter hci0 laptop >/dev/null || true
bt_dev() { bt device hci0 "$1" "$2" | jq -r .; } # address alias
bt_xm4=$(bt_dev 11:22:33:44:55:01 WH-1000XM4) || true
bt_dev 11:22:33:44:55:02 "MX Keys" >/dev/null || true
bt_dev 11:22:33:44:55:03 "MX Master 3" >/dev/null || true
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

# A UI that goes away mid-recording takes the recording with it: Quickshell
# doesn't kill a Process's children then; the script watches its stdin.
hf panel open screen >/dev/null || true
check "(a screen recording runs before the UI restart)" wait_for 5 ui_field_is '.panel.name == "screen" and .panelWindow.settled' true
click_target_in .targets.start || true
check "...(recording)" wait_for 5 ui_field_is '.bars[0].buttons.captureStop.visible' true
old_ui=$(ui_pid) || true
# SIGKILL: Quickshell can't clean up (its Process destructor doesn't run).
{ [ -n "$old_ui" ] && kill -KILL "$old_ui"; } 2>/dev/null || true
check "killed UI process exits" wait_for 5 sh -c "! kill -0 ${old_ui:-0}"
check "...and its recording stops" wait_for 5 grep -q '^wf-recorder stopped by SIGINT' "$out/tools.log"
check "backend restarts the UI" wait_for 15 ui_connected
check "restarted UI gets niri state from the backend" wait_for 10 ui_field_is '.bars[0].apps | length' 5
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
check "...the Wi-Fi switch shows Wi-Fi on" wait_for 5 ui_field_is '.panelContent.wifiSwitch | "\(.visible) \(.checked) \(.enabled)"' 'true true true'
check "...panel settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 10a-network-panel "$net_crop"
nm set $nm_path $nm_iface WirelessEnabled false >/dev/null || true
check "Wi-Fi turned off: status" wait_for 5 ui_field_is .network.status 'Wi-Fi disabled'
check "...the list gives way to an empty state" wait_for 5 ui_field_is '.panelContent | "\(.rows | length)|\(.wifiEmpty)"' '0|Wi-Fi is off'
check "...the switch shows off" ui_field_is .panelContent.wifiSwitch.checked false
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
check "...with the session's QT_SCALE_FACTOR, not the shell's" grep -qx 'QT_SCALE_FACTOR=1.25' "$launched.env"
check "...and the panel closes" wait_for 5 ui_field_is .panel null
hf panel open network >/dev/null || true
check "...(network panel again)" wait_for 5 ui_field_is .panelWindow.settled true

# Passwords: a new secured network asks in its row. Only the mock's dummy
# secret works; ui inspect never shows what was typed.
test_psk=hftestsecret
row_click "Neighbour 5G" || true
check "Connect on a new secured network opens a password field in its row" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password | "\(.open) \(.length)"' 'true 0'
type_text "badSecret7" || true
check "typed text is not in ui inspect (only its length)" wait_for 5 ui_field_is '(tostring | contains("badSecret7") | not) and (.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.length) == 10' true
key Return || true
check "a wrong password says so, keeping the field (emptied) open" wait_for 10 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password | "\(.open) \(.length) \(.message)"' 'true 0 Wrong password'
type_text "$test_psk" || true
check "...the right password typed" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | .password.length' ${#test_psk}
key Return || true
check "retry with the right password: connected" wait_for 10 ui_field_is .network.status 'Neighbour 5G'
check "...the field is gone" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "Neighbour 5G") | "\(.status)|\(.password.open)"' 'Connected|false'
hf panel close >/dev/null || true
check "...(closed)" wait_for 5 ui_field_is .panel null

# --- Sound (Quickshell.Services.Pipewire; profiles from the backend) -------
sound_btn_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.sound | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "sound: PipeWire found, Speakers is the default output" wait_for 15 ui_field_is '.audio | "\(.ready)|\(.sink.label)|\(.source.label)"' 'true|Speakers|Microphone'
timeout 5 wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.40 || true
timeout 5 wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 || true
check "...bar: icon by volume, percent, tooltip" wait_for 5 ui_field_is '.bars[0].buttons.sound | "\(.icon)|\(.label)|\(.tooltip)"' 'audio-volume-medium-symbolic|40%|Volume 40%'
# shellcheck disable=SC2046 # "x y"
scroll_at up $(sound_btn_xy) || true
check "wheel up: +5 %" wait_for 5 ui_field_is .audio.sink.volume 45
check "...the volume OSD shows it on the primary output" wait_for 5 ui_field_is '"\(.osd.kind)|\(.osd.label)|\(.osd.percent)|\(.osd.output)"' 'volume|Volume 45%|45|HEADLESS-1'
check "...as a notch out of the top edge, centred on the hole" wait_for 5 ui_field_is ".bars[0].notch | .settled and .drawn.y == $edge and ((.drawn.x + .drawn.width / 2 - $hole_cx) | fabs) <= 1" true
# Open/close slide the whole notch out of / back behind the top edge: the
# geometry samples of the last open/close (computed when it started, at
# p 0.1 .. 0.9; not captured frames) keep the settled size, place along the
# edge and shape (tails, corners); only y moves, between hidden and settled.
# shellcheck disable=SC2016 # jq variables
notch_slide_ok() { # open|close
  ui_field_is ".bars[0].notchTransitions.$1.samples | .[0] as \$f | (length == 5) and all(.x == \$f.x and .width == 360 and .height == 54 and .tails == [28, 28] and .corners == [16, 16] and .y >= $edge - .height and .y <= $edge) and ([.[].y] | if \"$1\" == \"open\" then . == sort and .[0] < .[-1] else . == (sort | reverse) and .[0] > .[-1] end)" true
}
check "...it slid down out of the edge at full size, its shape intact" notch_slide_ok open
check "...drawn in the bar colour" pixel_is "$hole_cx" $((edge + 20)) 305020
check "...casting the frame's shadow just below it" pixel_darker "$hole_cx" $((edge + 54 + 3)) "$wallpaper"
check "...not farther down" pixel_is "$hole_cx" $((edge + 54 + 30)) "$wallpaper"
check "...above fullscreen windows while out (Overlay)" ui_field_is '.bars[0].layer' overlay
check "...and takes no input (clicks pass through to the app behind)" ui_field_is '.bars[0].frame.inputParts | join(",")' frame
snapshot 12g-volume-osd "$(awk -v s="$snap_scale" -v x="$hole_cx" 'BEGIN { printf "%dx%d+%d+0", 480 * s, 100 * s, (x - 240) * s }')"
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
snapshot 12c-sound-panel "$net_crop"
click_target_in .output.targets.mute || true
check "mute: the output mutes" wait_for 5 ui_field_is '.panelContent.output | "\(.muted)|\(.icon)"' 'true|audio-volume-muted-symbolic'
check "...OSD: Muted, empty level" wait_for 5 ui_field_is '.osd | "\(.label)|\(.icon)|\(.percent)"' 'Muted|audio-volume-muted-symbolic|0'
check "...bar: muted icon and tooltip" wait_for 5 ui_field_is '.bars[0].buttons.sound | "\(.icon)|\(.tooltip)"' 'audio-volume-muted-symbolic|Muted 40%'
click_target_in .output.targets.mute || true
check "...and unmutes" wait_for 5 ui_field_is .panelContent.output.muted false
xy50=$(hf --json ui inspect | jq -r '.panelContent.output.targets.slider50 | "\(.x) \(.y)"') || true
xy150=$(hf --json ui inspect | jq -r '.panelContent.output.targets.slider150 | "\(.x) \(.y)"') || true
# shellcheck disable=SC2086 # "x y x y"
drag $xy50 $xy150 || true
check "...dragging to the end sets 150 %" wait_for 5 ui_field_is .audio.sink.volume 150
check "...the bar shows it" wait_for 5 ui_field_is .bars[0].buttons.sound.label 150%
click_target_in .output.targets.select || true
check "device dropdown opens inline" wait_for 5 ui_field_is .panelContent.output.select.open true
check "...the panel grows with it" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 12d-sound-select-open "$net_crop"
key Escape || true
check "Escape closes the dropdown first" wait_for 5 ui_field_is .panelContent.output.select.open false
check "...and leaves the panel open" ui_field_is .panel.name sound
click_target_in .output.targets.profile || true
check "profile dropdown opens" wait_for 5 ui_field_is .panelContent.output.profile.open true
click_target_in '.output.targets.profileOptions[0]' || true
check "choosing a profile asks PipeWire (saved)" wait_for 5 grep -qx 'set-param 9001 Profile { index: 3, save: true }' "$HF_E2E_PW_CLI_LOG"
check "...and shows PipeWire's new active profile" wait_for 5 ui_field_is .panelContent.output.profile.text 'Analog Stereo Duplex'
click_target_in .output.targets.select || true
check "...(device dropdown open again)" wait_for 5 ui_field_is .panelContent.output.select.open true
osd_shown=$(hf --json ui inspect | jq .osdShown) || true
click_target_in '.output.targets.options[0]' || true
check "choosing Headphones makes it the default output" wait_for 5 ui_field_is '"\(.audio.sink.label)|\(.panelContent.output.select.text)|\(.panelContent.output.select.open)"' 'Headphones|Headphones|false'
check "...switching the default shows no OSD" ui_field_is .osdShown "$osd_shown"
key Escape || true
check "Escape (no dropdown open) closes the panel" wait_for 5 ui_field_is .panel null

# Headset profile in the bluetooth panel: WH-1000XM4 is connected and has a
# PipeWire device (9002) with its BlueZ address.
hf panel open bluetooth >/dev/null || true
check "bluetooth: a connected headset gets its headset profiles" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile | "\(.options | join("|"))#\(.text)#\(.enabled)"' 'Music: High Fidelity Playback (A2DP Sink)|Handsfree: Headset Head Unit (HSP/HFP)|Handsfree: Headset Head Unit (HSP/HFP, codec CVSD) (unavailable)#Music: High Fidelity Playback (A2DP Sink)#true'
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 12e-bluetooth-headset-profile "$net_crop"
bt_profile_xy() { hf --json ui inspect | jq -r ".panelContent.rows[] | select(.name == \"WH-1000XM4\") | .profile | $1 | \"\\(.x) \\(.y)\""; }
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy .target) || true
check "...its dropdown opens" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.open' true
check "...scrolled into view (the panel is taller than the screen)" wait_for 5 ui_field_is "[.panelContent.rows[] | select(.name == \"WH-1000XM4\") | .profile.optionTargets[].y] | max < $logical_height - 8" true
snapshot 12f-bluetooth-profile-open "$net_crop"
# shellcheck disable=SC2046 # "x y"
click $(bt_profile_xy '.optionTargets[1]') || true
check "choosing Handsfree asks PipeWire" wait_for 5 grep -qx 'set-param 9002 Profile { index: 2, save: true }' "$HF_E2E_PW_CLI_LOG"
check "...and shows it" wait_for 5 ui_field_is '.panelContent.rows[] | select(.name == "WH-1000XM4") | .profile.text' 'Handsfree: Headset Head Unit (HSP/HFP)'
hf panel close >/dev/null || true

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
click_target power || true
check "...and on again" wait_for 5 ui_field_is '.panelContent | "\(.subtitle)|\(.rows | length)"' 'Known devices|3'
printf '#!/bin/sh\necho "overskride $*" >>"%s"\n' "$launched" >"$work/bin/overskride"
chmod +x "$work/bin/overskride"
click_target manager || true
check "manager button: the first installed Bluetooth manager is launched" wait_for 5 sh -c "grep -qx 'overskride ' '$launched'"
check "...and the panel closes" wait_for 5 ui_field_is .panel null
hf panel open bluetooth >/dev/null || true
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
hover $(power_btn '"\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"') || true
check "hovering the indicator shows its tooltip" wait_for 5 ui_field_is .bars[0].buttons.power.tooltipShown true
snapshot 12a-power-medium "$(awk -v s="$snap_scale" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+%d", 120 * s, 200 * s, (h - 200) * s }')"
unhover || true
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
upower set IsPresent false || true
check "battery removed: the power button hides" wait_for 5 ui_field_is '"\(.power.available)|\(.bars[0].buttons.power.visible)"' 'false|false'

# --- Notifications, part 1: a low-urgency popup ---------------------------
# Posted here so its 2 s countdown runs out during the tray steps (the
# notification section checks that it went).
notify_monitor_start
popup_field_is() { ui_field_is ".notifications.popups | $1" "$2"; }
popup_click() { # jq path inside .notifications.popups to a {x, y} target [output]
  local xy
  xy=$(hf --json ui inspect | jq -r ".notifications.popups | $1 | \"\\(.x) \\(.y)\"") || return 1
  # shellcheck disable=SC2086 # "x y"
  click --output "${2:-HEADLESS-1}" $xy
}
# The popups' container: open/close slide the whole container down out of /
# back up behind the top edge (samples as for the notch): same size, place
# along the edge and shape; only y moves, between hidden and settled.
# shellcheck disable=SC2016 # jq variables
container_slide_ok() { # open|close
  ui_field_is ".bars[0].popupTransitions.$1.samples | .[0] as \$f | (length == 5) and all(.x == \$f.x and .width == 460 and .height == \$f.height and .tails == [28, 28] and .corner == 16 and .y >= $edge - .height - 28 and .y <= $edge) and ([.[].y] | if \"$1\" == \"open\" then . == sort and .[0] < .[-1] else . == (sort | reverse) and .[0] > .[-1] end)" true
}
container_pixel_is() { # jq expression for "x y" from the container rect, colour
  local xy
  xy=$(hf --json ui inspect | jq -er ".notifications.container.rect // empty | $1") || return 1
  # shellcheck disable=SC2086 # "x y"
  pixel_is $xy "$2"
}
container_pixel_darker() { # as container_pixel_is, darker than colour
  local xy
  xy=$(hf --json ui inspect | jq -er ".notifications.container.rect // empty | $1") || return 1
  # shellcheck disable=SC2086 # "x y"
  pixel_darker $xy "$2"
}
# Card exits (ui inspect: kind and samples of the drawn offset/opacity, taken
# from the running exit as it passes p 0.25/0.5/0.75 and at its end).
# shellcheck disable=SC2016 # jq variables
exit_is() { # id kind
  local cond
  case $2 in
  dismiss) cond='(.samples | length) >= 2 and ([.samples[].dx] | . == sort) and .samples[-1].dx >= 440 and all(.samples[]; .dy == 0 and .opacity == 1)' ;;
  timeout) cond='(.samples | length) >= 2 and ([.samples[].dy] | . == (sort | reverse)) and .samples[-1].dy == -28 and ([.samples[].opacity] | . == (sort | reverse)) and .samples[-1].opacity < 0.1 and all(.samples[]; .dx == 0)' ;;
  *) cond=true ;;
  esac
  ui_field_is ".notifications.exits | map(select(.id == $1)) | last | .kind == \"$2\" and $cond" true
}
check "no notifications: no popup container" ui_field_is .notifications.container null
low_id=$(notify_send "HF Low" "Low priority" "quiet" 0) || true
check "a notification pops up" wait_for 5 popup_field_is 'map(.summary) | join(",")' 'Low priority'
check "...in a container hanging from the primary frame's top-right corner" wait_for 5 ui_field_is ".notifications.container | .output == \"HEADLESS-1\" and .settled and .rect.y == $edge and .rect.x + .rect.width == $((logical_width - edge)) and .rect.width == 460 and .rect.tails == [28, 28] and .rect.corner == 16" true
check "...the frame above fullscreen windows while it shows (Overlay)" ui_field_is '.bars[0].layer' overlay
check "...it dropped out of the top edge at full size, its shape intact" container_slide_ok open
check "...counting down from the configured 2 s (low; default 6 s)" popup_field_is '.[0] | "\(.urgency)|\(.timeout)"' 'low|2000'
check "...the other timeouts keep their defaults" ui_field_is '.notifications.timeouts | "\(.normal)|\(.critical)"' '10000|0'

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
# The low popup keeps counting down on the right: settle on the menu only.
snap_settle=crop snapshot 13a-tray-menu "$net_crop"
click_target_in '.targets.entries[2]' || true
check "a submenu replaces the list" wait_for 5 ui_field_is '.panelContent | "\(.depth)|\(.entries | join(","))|\(.disabled | join(","))"' '2|Nested action,Unavailable|Unavailable'
click_target_in '.targets.entries[0]' || true
check "choosing an entry sends it to the app" wait_for 5 grep -q 'Event 4 "clicked"' "$out/sni-mock-1.log"
check "...and closes the menu" wait_for 5 ui_field_is .panel null

# --- Notifications (Quickshell.Services.Notifications on the session bus) --
app_icon=$HF_E2E_FIXTURES/data/icons/hicolor/scalable/apps/hf-test-app.svg
a_id=$(notify_send "HF Test" "<i>Build</i> finished" "<b>All</b> tests &amp; checks &#x2713; passed" 1 "['default', 'Open', 'rerun', 'Run again']" "'image-path': <'$app_icon'>") || true
check "newest first; summary as plain text, body without markup; no button for the default action" wait_for 5 popup_field_is '.[0] | "\(.summary)|\(.body)|\(.actions | join(","))"' '<i>Build</i> finished|All tests & checks ✓ passed|Run again'
check "...the app's name in a line above the title" popup_field_is '.[0].meta' 'HF Test'
check "...an absolute image-path hint loads as a file" wait_for 5 popup_field_is '.[0] | "\(.image | startswith("file:///"))|\(.imageLoaded)"' 'true|true'
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
a_serial=$(hf --json ui inspect | jq ".notifications.popups[] | select(.id == $a_id) | .serial") || true
notify_send "HF Test" "Build finished again" "2 runs" 1 "['default', 'Open', 'retry', 'Retry']" "'image-path': <'$app_icon'>" "$a_id" >/dev/null || true
# (The low popup may have run out by now: the checks below don't count it.)
check "a replacement updates its popup in place" wait_for 5 popup_field_is "map(select(.id == $a_id) | \"\\(.summary)|\\(.actions | join(\",\"))\") | join(\",\")" 'Build finished again|Retry'
check "...the same card: no exit, no new popup (user: animating in \"looks ugly\")" ui_field_is "(.notifications.popups[] | select(.id == $a_id) | .serial == ${a_serial:-0}) and (.notifications.exits | map(select(.id == $a_id)) | length == 0)" true
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
a_y=$(hf --json ui inspect | jq ".notifications.popups[] | select(.id == $a_id) | .targets.close.y") || true
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "critical: no countdown" wait_for 5 popup_field_is '.[0] | "\(.id)|\(.urgency)|\(.timeout)"' "$c_id|critical|0"
check "...a new card goes on top, the others are pushed down" wait_for 5 ui_field_is ".notifications | .settled and (.popups[] | select(.id == $a_id) | .targets.close.y) > ${a_y:-0}" true
check "...the container's edge never cut through a card meanwhile" ui_field_is '.notifications.container.cutFrames' 0
check "popup input covers the cards and Dismiss all" wait_for 5 ui_field_is ".notifications | .container.inputRects == ((.popups | length) + 1) and ([.popups[].id] | index($a_id) != null and index($c_id) != null)" true
check "...in the frame's input" ui_field_is '.bars[0].frame.inputParts | index("popups") != null' true
check "history: newest first, unread" ui_field_is '.notifications | "\(.unread)|\(.records | map(.summary) | join(","))"' '3|Disk almost full,Build finished again,Low priority'
check "...popups settled" wait_for 5 ui_field_is .notifications.settled true
frame_shot 14a-notification-popups "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 520 * s, 520 * s, (w - 520) * s }')"
check "the container is drawn in the bar colour (padding beside a card)" wait_for 5 container_pixel_is '"\(.x + 1) \(.y + .height / 2 | floor)"' 305020
check "...its tail into the top edge, left of it" wait_for 5 container_pixel_is '"\(.x - 3) \(.y + 2)"' 305020
check "...its tail into the right edge, below it" wait_for 5 container_pixel_is "\"$((logical_width - edge - 2)) \\(.y + .height + 3)\"" 305020
check "...the hole beyond the tails" wait_for 5 container_pixel_is '"\(.x - 40) \(.y + 40)"' "$wallpaper"
check "...casting the frame's shadow below it" wait_for 5 container_pixel_darker '"\(.x + 100) \(.y + .height + 3)"' "$wallpaper"
popup_click ".[] | select(.id == $a_id) | .targets.actions[0]" || true
check "an action button invokes the action at the app (the replacement's)" wait_for 5 notify_signal_seen ActionInvoked "$a_id" '"retry"'
check "...which closes it (not resident): popup gone, record kept without actions" wait_for 5 ui_field_is ".notifications | \"\(.popups | map(.id) | index($a_id))|\(.records[] | select(.id == $a_id) | \"\(.resolved)|\(.actions | length)\")\"" 'null|true|0'
check "...its card slid off with its action row (as it was shown)" wait_for 5 ui_field_is ".notifications.exits | map(select(.id == $a_id)) | last | .kind == \"dismiss\" and .actions == 1" true
d_id=$(notify_send "HF Test" "Click me" "" 1 "['default', 'Open']") || true
e_id=$(notify_send "HF Test" "Close me" "" 1) || true
check "...(two more)" wait_for 5 popup_field_is '.[0].id' "$e_id"
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
popup_click ".[] | select(.id == $d_id) | .targets.card" || true
check "clicking a card invokes its default action" wait_for 5 notify_signal_seen ActionInvoked "$d_id" '"default"'
popup_click ".[] | select(.id == $e_id) | .targets.close" || true
check "the close button dismisses it at the app (reason 2)" wait_for 5 notify_signal_seen NotificationClosed "$e_id" 'uint32 2'
check "...popup gone, record kept and read" wait_for 5 ui_field_is ".notifications | \"\(.popups | map(.id) | index($e_id))|\(.records[] | select(.id == $e_id) | .read)\"" 'null|true'
check "...it slid off to the side (dismissed)" wait_for 5 exit_is "$e_id" dismiss
check "...the gap it left closed: the top card sits at the container's top" wait_for 5 ui_field_is '.notifications | .settled and (.popups[0].targets.close.y - .container.rect.y) == 38' true

# Centre: the notification button opens it as a panel.
notif_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.notifications | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "notification button below the clock with an unread badge" ui_field_is '.bars[0].buttons | "\(.notifications.y > .clock.y)|\(.notifications.badge)"' 'true|2'
# shellcheck disable=SC2046 # "x y"
click $(notif_xy) || true
check "click opens the centre: unread by urgency, then history" wait_for 5 ui_field_is '.panelContent.sections | map("\(.title):\(.summaries | join("+"))") | join(",")' 'Critical:Disk almost full,Low:Low priority,History:Close me+Click me+Build finished again'
check "...each card names its app and when it came" ui_field_is '.panelContent.sections[0].metas[0]' 'HF Alarm|now'
check "...opening marks all read: no badge" wait_for 5 ui_field_is '"\(.notifications.unread)|\(.bars[0].buttons.notifications.badge)"' '0|'
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
# The popups keep counting down on the right: settle on the centre only.
snap_settle=crop snapshot 14b-notification-centre "$net_crop"
g_id=$(notify_send "HF Test" "While the centre is open" "" 1) || true
check "a popup while a panel is open on its output" wait_for 5 popup_field_is '.[0].id' "$g_id"
check "...(settled)" wait_for 5 ui_field_is .notifications.container.settled true
popup_click ".[] | select(.id == $g_id) | .targets.close" || true
check "...takes its own clicks (close button)" wait_for 5 notify_signal_seen NotificationClosed "$g_id" 'uint32 2'
check "...the panel stays open" ui_field_is .panel.name notifications
click_target_in .targets.dnd || true
check "do not disturb on" wait_for 5 ui_field_is '"\(.notifications.dnd)|\(.panelContent.dnd)|\(.bars[0].buttons.notifications.icon)"' 'true|true|notifications-disabled-symbolic'
q_id=$(notify_send "HF Test" "Quiet please" "" 1) || true
check "...a notification is kept (unread, in the open centre) but doesn't pop up" wait_for 5 ui_field_is '"\(.panelContent.sections[1].title):\(.panelContent.sections[1].summaries | join("+"))|\(.notifications.unread)|\(.notifications.popups | map(.summary) | index("Quiet please"))"' 'Normal:Quiet please|1|null'
click_target_in .targets.dnd || true
check "do not disturb off" wait_for 5 ui_field_is .notifications.dnd false
click_target_in "$(hf --json ui inspect | jq -r --arg id "$q_id" '.panelContent.targets.cards | to_entries[] | select(.key == $id) | ".targets.cards[\"\(.key)\"]"')" || true
check "a centre card's close button dismisses it at the app and deletes it" wait_for 5 notify_signal_seen NotificationClosed "$q_id" 'uint32 2'
check "...gone from the history" wait_for 5 ui_field_is ".notifications.records | map(.id) | index($q_id)" null
check "the low popup ran out after its 2 s: popup gone, record kept, not closed at the app" wait_for 5 ui_field_is ".notifications | \"\(.popups | map(.id) | index($low_id))|\(.records[] | select(.id == $low_id) | .resolved)\"" 'null|false'
click_target_in .targets.clear || true
check "clear history: no records, no popups, the empty state" wait_for 5 ui_field_is '"\(.notifications.records | length)|\(.notifications.popups | length)|\(.panelContent.empty)"' '0|0|true'
check "...the container went back into the edge" wait_for 5 ui_field_is '.notifications.container' null
check "...the last card went up with it" exit_is "$c_id" withContainer
check "...sliding back up behind it at full size, its shape intact" container_slide_ok close
check "...live ones are closed at the app as expired (reason 1)" wait_for 5 notify_signal_seen NotificationClosed "$c_id" 'uint32 1'
click_target_in .targets.close || true
check "the header's close button closes the centre" wait_for 5 ui_field_is .panel null
# The user's samples (temp/notification-examples.md): a long body, two
# actions, a title only, a multi-line body.
long_id=$(notify_send "Slack" "New message in #development" "I've pushed the changes we discussed earlier today. The integration tests are passing locally, but I'd like someone to review the database migration before we deploy to production." 1) || true
build_id=$(notify_send "Terminal" "Build failed" "$(printf 'error[E0308]: mismatched types\n  --> src/main.rs:42:13\nExpected String, found &str')" 1) || true
title_id=$(notify_send "" "Screenshot copied to clipboard" "" 1) || true
cal_id=$(notify_send "Calendar" "Sprint planning" "Your meeting is starting now." 1 "['join', 'Join meeting', 'snooze', 'Snooze']") || true
check "two actions side by side in one row" wait_for 5 popup_field_is ".[] | select(.id == ${cal_id:-0}) | .targets.actions | length == 2 and .[0].y == .[1].y and .[0].x < .[1].x" true
check "...a card without an app name has no app line" popup_field_is ".[] | select(.id == ${title_id:-0}) | .meta" ''
check "...a long body shows in full" popup_field_is ".[] | select(.id == ${long_id:-0}) | .bodyTruncated" false
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
# The progress sample's replacements (notify-send -r): the card keeps its
# place and its countdown starts over.
long_at=$(hf --json ui inspect | jq "[.notifications.popups[].id] | index(${long_id:-0})") || true
check "...(its countdown runs)" wait_for 5 popup_field_is ".[] | select(.id == ${long_id:-0}) | .remaining < 9000" true
notify_send "Slack" "New message in #development" "Updated: the migration is reviewed." 1 "[]" "" "${long_id:-0}" >/dev/null || true
check "a replaced card keeps its place in the stack" wait_for 5 popup_field_is "(map(.id) | index(${long_id:-0})) == ${long_at:-x} and (.[${long_at:-0}].body | startswith(\"Updated\"))" true
check "...its countdown starts over" popup_field_is ".[] | select(.id == ${long_id:-0}) | .remaining > 9000" true
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
# A short card under a newer one grows: its new content stays inside it.
notify_send "" "Screenshot copied to clipboard" "$(printf 'Saved to ~/Pictures/Screenshots.\nSize 2560x1440, 1.2 MB.\nAlso copied as PNG.')" 1 "['open', 'Open', 'folder', 'Show in folder']" "" "${title_id:-0}" >/dev/null || true
for _ in $(seq 40); do
  [ "$(hf --json ui inspect | jq ".notifications.popups[] | select(.id == ${title_id:-0}) | .resizing")" = true ] && break
done
frame_shot 14d-notification-growing "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 520 * s, 720 * s, (w - 520) * s }')"
check "a growing card's content stays inside it" wait_for 5 ui_field_is ".notifications | .settled and .container.spillFrames == 0 and (.popups[] | select(.id == ${title_id:-0}) | .actions | length == 2)" true
frame_shot 14e-notification-grown "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 520 * s, 720 * s, (w - 520) * s }')"
frame_shot 14c-notification-samples "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 520 * s, 720 * s, (w - 520) * s }')"
for sample_id in $long_id $build_id $title_id $cal_id; do
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.CloseNotification "$sample_id" >/dev/null || true
done
check "...(closed by their apps, the container went)" wait_for 10 ui_field_is '.notifications.container' null
# D-Bus expire_timeout, as sent by notify-send -t (milliseconds).
timed_id=$(notify_send "HF Test" "App timeout" "" 1 "[]" "" 0 2000) || true
check "an explicit 2000 ms starts a two-second countdown" wait_for 3 popup_field_is ".[] | select(.id == $timed_id) | .timeout" 2000
notify_send "HF Test" "App timeout" "" 1 "[]" "" "$timed_id" 0 >/dev/null || true
check "a timeout-only replacement with zero stops the countdown" wait_for 3 popup_field_is ".[] | select(.id == $timed_id) | .timeout == 0 and .remaining == 0" true
notify_send "HF Test" "App timeout" "" 1 "[]" "" "$timed_id" 2000 >/dev/null || true
check "a positive replacement starts the countdown again" wait_for 3 popup_field_is ".[] | select(.id == $timed_id) | .timeout == 2000 and .remaining > 0" true
check "the app timeout hides the popup and keeps the record live" wait_for 4 ui_field_is ".notifications | (.popups | map(.id) | index($timed_id)) == null and (.records[] | select(.id == $timed_id) | .resolved == false)" true
# Timeouts from a config reload apply to new popups; shown ones keep theirs.
n1_id=$(notify_send "HF Test" "Before the reload" "" 1) || true
check "a normal popup counts down from 10 s" wait_for 5 popup_field_is ".[] | select(.id == $n1_id) | .timeout" 10000
e2e_normal_timeout=0 write_config 305020 ff8800
check "reload: normal popups now stay until closed" wait_for 5 ui_field_is .notifications.timeouts.normal 0
check "...the shown one keeps its 10 s countdown" popup_field_is ".[] | select(.id == $n1_id) | .timeout > 0 and .remaining > 0 and .remaining < 10000" true
n2_id=$(notify_send "HF Test" "After the reload" "" 1) || true
check "...a new one has none" wait_for 5 popup_field_is ".[] | select(.id == $n2_id) | .timeout" 0
write_config 305020 ff8800
check "...(normal back to 10 s)" wait_for 5 ui_field_is .notifications.timeouts.normal 10000
check "...(settled)" wait_for 5 ui_field_is .notifications.settled true
check "the popup stack has a Dismiss all button" ui_field_is '.notifications.container.dismissAll != null' true
frame_shot 14f-dismiss-all-popups "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 520 * s, 300 * s, (w - 520) * s }')"
dismiss_all_xy=$(hf --json ui inspect | jq -er '.notifications.container.dismissAll | "\(.x) \(.y)"') || true
# shellcheck disable=SC2086 # "x y"
click $dismiss_all_xy || true
check "Dismiss all removes the popup stack" wait_for 4 ui_field_is '.notifications.container' null
check "...both popups are dismissed at their apps (reason 2)" notify_signal_seen NotificationClosed "$n1_id" 'uint32 2'
check "...including the popup without a countdown" notify_signal_seen NotificationClosed "$n2_id" 'uint32 2'
check "...their history remains, and an older notification is still live" ui_field_is ".notifications.records | (map(select(.id == $n1_id or .id == $n2_id)) | length == 2 and all(.[]; .read and .resolved)) and any(.[]; .id == $timed_id and (.resolved == false))" true
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "...(a critical popup again, for the primary output step)" wait_for 5 popup_field_is '.[0].id' "$c_id"
check "a single popup uses its own close button" ui_field_is '.notifications.container.dismissAll' null

# --- Brightness OSD (backend: fake /sys/class/backlight) -------------------
check "no backlight device; the volume OSDs went after 1.4 s" ui_field_is .osd null
check "...the notch went back into the edge" wait_for 5 ui_field_is '.bars[0].notch' null
check "...sliding back up behind the edge at full size, its shape intact" notch_slide_ok close
check "...starting from fully out" ui_field_is '.bars[0].notchTransitions.close.from' 0
check "...(the critical popup still shows)" ui_field_is '.notifications.popups | length' 1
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
check "...the notch settles" wait_for 5 ui_field_is '.bars[0].notch.settled' true
check "...the popups keep their top-right place next to it" ui_field_is '.notifications.container.rect | "\(.x + .width) \(.y)"' "$((logical_width - edge)) $edge"
snap_settle=crop snapshot 12h-brightness-notch-and-popup "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", 900 * s, 220 * s, (w - 900) * s }')"
hf bar hide >/dev/null || true
check "...(bar hidden)" wait_for 5 pixel_is $((logical_width - 3)) $((logical_height / 2)) "$wallpaper"
echo 40 >"$backlight/hf_panel/brightness"
check "with the bar hidden, the notch still shows (alone)" wait_for 5 ui_field_is '"\(.osd.percent)|\(.osd.output)|\(.bars[0].notch.settled)"' '40|HEADLESS-1|true'
check "...drawn from the top of the screen" ui_field_is '.bars[0].notch.drawn.y' 0
check "...in the bar colour" wait_for 5 pixel_is "$hole_cx" 20 305020
check "...without the frame (top edge beside it)" pixel_is 60 3 "$wallpaper"
check "...the popup container hangs alone from the screen's top-right corner" wait_for 5 ui_field_is ".notifications.container | .settled and .rect.y == 0 and .rect.x + .rect.width == $logical_width" true
check "...in the bar colour" wait_for 5 pixel_is $((logical_width - 3)) 3 305020
closes=$(hf --json ui inspect | jq '.bars[0].popupTransitions.closes') || true
popup_click ".[] | select(.id == $c_id) | .targets.close" || true
check "...its cards take clicks (close button)" wait_for 5 notify_signal_seen NotificationClosed "$c_id" 'uint32 2'
check "...the last card dismissed slides off to the side first" wait_for 5 exit_is "$c_id" dismiss
check "...then the empty container goes up: one close, after the slide" wait_for 5 ui_field_is "(.notifications.container == null) and .bars[0].popupTransitions.closes == ${closes:-0} + 1 and (.bars[0].popupTransitions.close.startedAt >= (.notifications.exits | map(select(.id == $c_id)) | last | .endedAt))" true
hf bar show >/dev/null || true
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "...(a critical popup again, for the primary output step)" wait_for 5 popup_field_is '.[0].id' "$c_id"
# Two popups running out in the same countdown step (posted at once), with
# the critical one staying: both rise and fade.
notify_send "HF Low" "Twin one" "" 0 >"$work/twin1.id" &
twin_pid=$!
notify_send "HF Low" "Twin two" "" 0 >"$work/twin2.id" || true
wait "$twin_pid" || true
twin1=$(cat "$work/twin1.id") || true
twin2=$(cat "$work/twin2.id") || true
check "two popups running out together" wait_for 5 ui_field_is ".notifications.popups | map(.id) | (index($twin1) == null and index($twin2) == null and index($c_id) != null)" true
twins_timed_out() { exit_is "$twin1" timeout && exit_is "$twin2" timeout; }
check "...both rose and faded (timed out)" wait_for 5 twins_timed_out
check "...(bar shown)" wait_for 5 pixel_is $((logical_width - 3)) $((logical_height / 2)) 305020

# --- System monitor (fake /proc and /sys) ------------------------------------
bar_button_xy() { hf --json ui inspect | jq -r ".bars[0].buttons.$1 | \"\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)\""; }
check "bottom group: screen toolkit, then the system monitor, above network" ui_field_is '.bars[0].buttons | .screen.y < .sysmon.y and .sysmon.y < .network.y' true
sysmon_icons=$(hf --json ui inspect | jq -c '.bars[0].buttons.sysmon | [.cpu, .iconX]') || true
check "system monitor: memory used and the CPU sensor only (not the hotter NVMe one)" ui_field_is '.bars[0].buttons.sysmon | "\(.memory)|\(.temp)|\(.danger | join(","))"' '25%|45°|'
put "$sysmon_proc/stat" 'cpu  1000 0 100 900 0 0 0 0 0 0'
put "$sysmon_proc/meminfo" "$(printf 'MemTotal:       16000000 kB\nMemFree:          500000 kB\nMemAvailable:    2000000 kB\nGPUReclaim:      2000000 kB')"
put "$sysmon_sys/class/hwmon/hwmon0/temp1_input" 75000
check "...CPU from /proc/stat deltas and memory excluding GPUReclaim; every row turns danger" wait_for 5 ui_field_is '.bars[0].buttons.sysmon | "\(.cpu)|\(.memory)|\(.temp)|\(.danger | join(","))"' '90%|75%|75°|cpu,memory,temp'
check "...the icons stay put when a value gains a digit (${sysmon_icons%%,[*})" ui_field_is '.bars[0].buttons.sysmon.iconX | tostring' "$(jq -c '.[1]' <<<"$sysmon_icons")"
# shellcheck disable=SC2046 # "x y"
click $(bar_button_xy sysmon) || true
check "click opens the system monitor panel" wait_for 5 ui_field_is '.panelContent | "\(.cpu)|\(.load)|\(.temp)|\(.memory)|\(.used)|\(.available)|\(.processes)|\(.uptime)"' '90%|0.52 0.41 0.30|75°|75% of 15.3 GiB|11.4 GiB|3.8 GiB|345|1d 2h'
check "...its graphs plot the shared history" ui_field_is '.panelContent.history | .cpu >= 3 and .memory >= 3 and .temp >= 3' true
check "...settled" wait_for 5 ui_field_is .panelWindow.settled true
snapshot 15b-system-monitor-panel "$net_crop"
hf panel close >/dev/null || true

# --- Screen toolkit (real script, fake tools, fake niri) ---------------------
# A window in the view of HEADLESS-1's workspace, active there.
niri_event '{"WindowOpenedOrChanged":{"window":{"id":120,"title":"Editor","app_id":"hf-test-app","pid":null,"workspace_id":1,"is_focused":true,"is_floating":false,"is_urgent":false,"focus_timestamp":null,"layout":{"pos_in_scrolling_layout":[1,1],"tile_size":[404.0,304.0],"window_size":[400,300],"tile_pos_in_workspace_view":[100.0,50.0],"window_offset_in_tile":[2.0,2.0]}}}}'
niri_event '{"WorkspaceActiveWindowChanged":{"workspace_id":1,"active_window_id":120}}'
open_screen_toolkit() {
  # shellcheck disable=SC2046 # "x y"
  click $(bar_button_xy screen) && wait_for 5 ui_field_is '.panel.name == "screen" and .panelWindow.settled' true
}
check "click opens the screen toolkit panel" open_screen_toolkit
snapshot 15c-screen-toolkit-panel "$net_crop"
click_target_in .targets.annotate || true
check "Annotate: closes the panel, the OSD says what to do" wait_for 5 ui_field_is '"\(.panel)|\(.osd.label)"' 'null|Select screenshot region'
check "...the selected region is captured and opened in satty" wait_for 5 grep -q '^satty --filename' "$out/tools.log"
check "...(that region)" grep -q '^grim -g 10,20 300x200 ' "$out/tools.log"
check "...(panel again)" open_screen_toolkit
click_target_in .targets.window || true
# Real niri gives no position for tiled windows (tile_pos_in_workspace_view
# is null): niri screenshots the window itself.
check "Window: niri screenshots the focused window (the panel has given focus back)" wait_for 5 grep -q "^niri screenshot-window --id 120 --write-to-disk true --path $XDG_RUNTIME_DIR/hf-shell-screen-toolkit/annotate-[0-9]*\.png$" "$out/tools.log"
check "...and it opens in satty" wait_for 5 sh -c "[ \$(grep -c '^satty --filename' '$out/tools.log') = 2 ]"
check "...(panel again)" open_screen_toolkit
check "capture areas: Region and Full (niri gives no rectangle for a tiled window)" ui_field_is '.panelContent.targets.scope | keys | join(",")' 'fullscreen,region'
click_target_in .targets.scope.fullscreen || true
check "capture area: Full" wait_for 5 ui_field_is .panelContent.capture.scope fullscreen
click_target_in .targets.start || true
check "Start: the recorder runs (MP4 of this output into ~/Videos)" wait_for 5 grep -q "^wf-recorder -o HEADLESS-1 -f $HOME/Videos/screen-recording-.*\.mp4" "$out/tools.log"
check "...the stop button appears" wait_for 5 ui_field_is '.bars[0].buttons.captureStop | .visible and (.tooltip | test("^Stop recording \\(0:0[0-9]\\)$"))' true
snapshot 15d-recording
# shellcheck disable=SC2046 # "x y"
click $(bar_button_xy captureStop) || true
check "Stop: the recorder gets SIGINT, the button goes" wait_for 5 ui_field_is '.bars[0].buttons.captureStop.visible' false
check "...(SIGINT)" sh -c "[ \"\$(grep -c '^wf-recorder stopped by SIGINT' '$out/tools.log')\" = 2 ]"
check "...and the file is announced" wait_for 5 sh -c "[ \"\$(grep -c '^notify-send Screen Toolkit Recording saved' '$out/tools.log')\" = 2 ]"
# The caller (the UI) going away while the region picker is open cancels
# the picker; no recorder starts. The script directly, its stdin a pipe
# from a stand-in caller.
picker_case() {
  local fifo=$work/caller.fifo pid slurps recorders
  slurps=$(grep -c '^slurp ' "$out/tools.log")
  recorders=$(grep -c '^wf-recorder -' "$out/tools.log")
  mkfifo "$fifo"
  HF_E2E_SLURP_HOLD=1 PATH=$work/fakebin:$PATH "$e2e_repo/scripts/screen-toolkit" record mp4 region <"$fifo" >/dev/null 2>&1 &
  pid=$!
  exec 7>"$fifo"
  wait_for 5 sh -c "[ \$(grep -c '^slurp ' '$out/tools.log') -gt $slurps ]" || { exec 7>&-; return 1; }
  exec 7>&- # the caller goes away
  wait_for 5 grep -q '^slurp cancelled' "$out/tools.log" || return 1
  wait_for 5 sh -c "! kill -0 $pid 2>/dev/null" || return 1
  [ "$(grep -c '^wf-recorder -' "$out/tools.log")" = "$recorders" ]
}
check "closing the caller's pipe cancels an open region picker, no recording" picker_case
check "...(panel again)" open_screen_toolkit
click_target_in .targets.pinRegion || true
check "Pin region: a pinned window shows the captured image" wait_for 5 ui_field_is '.screenToolkit.pins | length == 1 and (.[0].title | test("^Pinned: pin-.*\\.png$")) and .[0].loaded and .[0].output == "HEADLESS-1"' true
snapshot 15e-pinned-image "$(awk -v s="$snap_scale" -v w="$logical_width" -v h="$logical_height" 'BEGIN { printf "%dx%d+0+0", w * s, h * s }')"
# A click in the hole must reach the window below it, also under the frame's
# shadow: float the pin against the top edge (left of the notch, clear of the
# popups on the right) and click its close button.
check "...(the OSD is gone)" wait_for 5 ui_field_is '.bars[0].notch' null
swaymsg -q "[title=\"^Pinned: \"] floating enable, resize set 300 200, move position $strip_width $edge" || true
pin_close_xy() {
  local rect
  rect=$(swaymsg -t get_tree | jq -r '.. | objects | select(.name? // "" | test("^Pinned: ")) | "\(.rect.x + .window_rect.x) \(.rect.y + .window_rect.y)"' | head -1)
  hf --json ui inspect | jq -r --arg r "$rect" '.screenToolkit.pins[0].close | ($r | split(" ") | map(tonumber)) as $o | "\($o[0] + .x | floor) \($o[1] + .y | floor)"'
}
pin_close_in_corner() {
  local xy
  xy=$(pin_close_xy) || return 1
  echo "close button at $xy"
  # shellcheck disable=SC2086 # "x y"
  set -- $xy
  [ "$2" -le $((edge + 30)) ] && [ "$1" -le $((logical_width / 2 - 200)) ]
}
check "...its close button lies in the hole, under the shadow" wait_for 5 pin_close_in_corner
# shellcheck disable=SC2046 # "x y"
click $(pin_close_xy) || true
check "...a click in the hole reaches the window (closes the pin)" wait_for 5 ui_field_is '.screenToolkit.pins | length' 0

# --- Settings (primary output override, persisted by the backend) ----------
settings_xy() { hf --json ui inspect | jq -r '.bars[0].buttons.settings | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"'; }
check "settings button at the bottom, below power" ui_field_is '.bars[0].buttons | .settings.y >= .sound.y + .sound.height' true
# shellcheck disable=SC2046 # "x y"
click $(settings_xy) || true
check "click opens the settings panel" wait_for 5 ui_field_is .panel.name settings
check "...primary monitor: automatic by default" wait_for 5 ui_field_is .panelContent.primary.text 'Automatic (HEADLESS-1)'
e2e_add_output 1280x720 "$snap_scale" "#$wallpaper" || true
check "...(second output)" wait_for 10 ui_field_is '.bars | length' 2
second=$(hf --json ui inspect | jq -r '.bars[] | select(.output != "HEADLESS-1") | .output') || true
click_target_in .targets.primary || true
check "...the dropdown lists automatic and each output" wait_for 5 ui_field_is '.panelContent.primary.options | length' 3
snapshot 13b-settings-primary "$net_crop"
click_target_in "$(hf --json ui inspect | jq -r --arg o "($second)" '.panelContent.primary.options | map(endswith($o)) | index(true) | ".targets.options[\(.)]"')" || true
check "choosing the second output makes it primary" wait_for 5 ui_field_is '"\(.primaryOutput)|\(.primaryOverride)"' "$second|$second"
# The popup moves to the new primary output; its app closes it while the
# old output's container is still going up with its copy.
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
  --method org.freedesktop.Notifications.CloseNotification "$c_id" >/dev/null || true
check "a popup closed by its app right after moving to the new primary output" wait_for 5 notify_signal_seen NotificationClosed "$c_id" 'uint32 3'
check "...slides off there first, then that container goes up once" wait_for 5 ui_field_is "(.notifications.container == null) and ((.bars[] | select(.output == \"$second\") | .popupTransitions) as \$t | \$t.closes == 1 and \$t.close.startedAt >= (.notifications.exits | map(select(.id == $c_id)) | last | .endedAt)) and (.notifications.exits | map(select(.id == $c_id)) | last | .kind) == \"dismiss\"" true
check "...the tray moves with it" wait_for 5 ui_field_is '[.bars[] | select(.buttons.tray.shown) | .output] | join(",")' "$second"
c_id=$(notify_send "HF Alarm" "Disk almost full" "" 2) || true
check "...so do the notification popups" wait_for 5 ui_field_is '.notifications.container | "\(.output)|\(.settled)"' "$second|true"
popup_click ".[] | select(.id == $c_id) | .targets.close" "$second" || true
check "a popup on another output than the open panel takes its click (close button)" wait_for 5 notify_signal_seen NotificationClosed "$c_id" 'uint32 2'
check "...the panel stays open" ui_field_is .panel.name settings
check "...the choice is saved" wait_for 5 grep -qx "$second" "$XDG_STATE_HOME/hf-shell/primary-output"
e2e_remove_output || true
check "the chosen output unplugged: automatic again, the choice kept as disconnected" wait_for 10 ui_field_is '"\(.primaryOutput)|\(.panelContent.primary.text)"' "HEADLESS-1|$second (disconnected)"
click_target_in .targets.primary || true
check "...(open)" wait_for 5 ui_field_is .panelContent.primary.open true
click_target_in '.targets.options[0]' || true
check "back to automatic: the saved choice is removed" wait_for 5 sh -c "[ ! -e '$XDG_STATE_HOME/hf-shell/primary-output' ]"
check "...and the panel says so" wait_for 5 ui_field_is '"\(.primaryOverride)|\(.panelContent.primary.text)"' 'null|Automatic (HEADLESS-1)'
hf panel close >/dev/null || true

# --- Sizes ([appearance] bar/edge, [notifications] width: live) -----------
sized_ui=$(ui_pid) || true
e2e_appearance=$'bar_width = 56\nedge_width = 0' write_config 305020 ff8800 1.0 $'[notifications]\nwidth = 480\nfont_size = 16'
check "sizes apply live: no edges, a 56 px bar" wait_for 5 ui_field_is '.bars[0].frame | "\(.edge)|\(.hole.x)|\(.hole.y)|\(.radius)"' '0|56|0|0'
same_ui() { [ "$(ui_pid)" = "${sized_ui:-x}" ]; }
check "...in the same UI process" same_ui
check "...the struts reserve the bar only" wait_for 5 workspace_rect_is "56 0 $((logical_width - 56)) $logical_height"
check "...the strip is drawn 56 px wide" wait_for 5 pixel_is 52 $((logical_height / 2)) 305020
check "...wallpaper where the top edge was" pixel_is $((logical_width / 2)) 2 "$wallpaper"
check "...and where the right edge was" pixel_is $((logical_width - 2)) $((logical_height / 2)) "$wallpaper"
check "...bar buttons span the bar" ui_field_is '.bars[0].buttons.settings.width' 56
# Critical: no countdown, so it is still there for the notch's capture.
w_id=$(notify_send "HF Test" "Sized" "A wider card from the screen's corner" 2) || true
check "...the popup container hangs from the screen's top-right corner, 480 px cards" wait_for 5 ui_field_is ".notifications | .settled and .popups[0].id == ${w_id:-0} and .container.rect.y == 0 and .container.rect.x + .container.rect.width == $logical_width and .container.rect.width == 500" true
check "...its text at the configured size (body 16, title +2, app line -2)" ui_field_is '.notifications.popups[0].fonts | "\(.body)|\(.title)|\(.meta)"' '16|18|14'
check "...meeting both screen edges square (no tails into edges that aren't there)" ui_field_is '.notifications.container.rect.tails | tojson' '[0,0]'
hf panel open clock >/dev/null || true
check "...a panel at the top meets the screen square, its tail into the bar kept" wait_for 5 ui_field_is '.panelWindow | .settled and (.drawn | .top == 0 and .cT == 0 and .aB > 0)' true
snap_settle=crop snapshot 16b-sizes-no-edges "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", w * s, 360 * s, 0 }')"
hf panel close >/dev/null || true
echo 55 >"$backlight/hf_panel/brightness"
check "...the OSD notch hangs from the screen's top, square (no tails)" wait_for 5 ui_field_is '.bars[0].notch | .settled and .drawn.y == 0 and .drawn.tails == [0, 0]' true
# At once: the OSD goes after 1.4 s.
frame_shot 16c-no-edges-notch "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", w * s, 160 * s, 0 }')"
write_config 305020 ff8800
check "defaults again: struts 40 / 7, same UI process" wait_for 5 workspace_rect_is "$strip_width $edge $hole_width $hole_height"
check "...(same UI)" same_ui
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
  --method org.freedesktop.Notifications.CloseNotification "${w_id:-0}" >/dev/null || true
check "...(popup closed)" wait_for 10 ui_field_is '.notifications.container' null

# --- UI scale ([appearance] scale: the UI's QT_SCALE_FACTOR) ---------------
# Qt fixes the scale at startup, so a new one means a new UI process.
scaled_ui=$(ui_pid) || true
e2e_scale=1.5 write_config 305020 ff8800
ui_replaced() { local p; p=$(ui_pid) && [ "$p" != "${scaled_ui:-0}" ] && ui_connected; }
check "scale: the backend starts a new UI" wait_for 15 ui_replaced
workspace_x_is() { [ "$(workspace_rect | cut -d' ' -f1)" = "$1" ]; }
# 7 x 1.5 = 10.5: the struts reserve 10, the frame paints 10.5 (the half
# pixel antialiased over the hole's edge).
check "...the whole shell scales: the struts reserve 60 px (40 x 1.5) and 10 px edges" wait_for 10 workspace_rect_is "60 10 1210 700"
check "...and is drawn 60 px wide" wait_for 10 pixel_is 55 360 305020
s_id=$(notify_send "HF Test" "Scaled up" "The whole shell is 1.5 times larger" 2) || true
check "...popups too" wait_for 5 ui_field_is ".notifications | .settled and (.popups[0].id == ${s_id:-0})" true
# ui inspect reports the UI's own units: x 1.5 for the compositor's.
# shellcheck disable=SC2046 # "x y"
click $(notif_xy | awk '{ printf "%d %d", $1 * 1.5, $2 * 1.5 }') || true
check "...and takes input where it is drawn (a bar button click opens its panel)" wait_for 5 ui_field_is '"\(.panel.name)|\(.panelWindow.settled)"' 'notifications|true'
hf panel close >/dev/null || true
check "...(closed)" wait_for 5 ui_field_is .panel null
snapshot 16a-ui-scale "$(awk -v s="$snap_scale" -v w="$logical_width" 'BEGIN { printf "%dx%d+%d+0", w * s, 360 * s, 0 }')"
scaled_ui=$(ui_pid) || true
write_config 305020 ff8800
unscaled() { ui_replaced && workspace_x_is 40; }
check "scale back to 1: a new UI, the strip reserves 40 px again" wait_for 15 unscaled

# No output at all (Qt then makes a placeholder screen whose windows are
# never shown, so a card's slide never runs): a popup closed by its app
# holds its container only briefly; an output plugged back gets no empty
# container.
check "(no popups left)" wait_for 5 ui_field_is '.notifications.container' null
pointer_stop HEADLESS-1
swaymsg -q output HEADLESS-1 unplug || true
no_outputs() { [ "$(swaymsg -t get_outputs | jq length)" = 0 ]; }
check "no outputs" wait_for 10 no_outputs
n3_id=$(notify_send "HF Test" "Nobody sees me" "" 1) || true
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
  --method org.freedesktop.Notifications.CloseNotification "$n3_id" >/dev/null || true
check "...a popup closed by its app with no card drawn" wait_for 5 notify_signal_seen NotificationClosed "$n3_id" 'uint32 3'
check "...is gone" ui_field_is '.notifications.popups | length' 0
e2e_add_output 1280x720 "$snap_scale" "#$wallpaper" || true
check "...an output plugged back gets a bar without a popup container" wait_for 10 ui_field_is '"\(.bars | length)|\(.notifications.container)|\(.bars[0].layer)"' '1|null|top'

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
if [ -n "$snap_dir" ]; then
  check "screenshots: detail images and overview" snapshot_finish
  echo "screenshots: $snap_dir (overview.png; previous run: $snap_dir-prev)"
fi
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
