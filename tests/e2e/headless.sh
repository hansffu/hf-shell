# hf-shell-e2e: end-to-end scenario in headless sway.
# Requires lib.sh (concatenated in front by flake.nix).
#
# The scenario drives the shell through the CLI and asserts on CLI output and
# sampled pixels. At meaningful steps it calls `snapshot NAME`, which saves a
# screenshot for visual inspection: .shots/e2e/NAME.png and NAME-detail.png.
# The previous run's snapshots are moved to .shots/e2e-prev/ so the same
# step can be compared before and after a change.

usage() {
  cat <<'USAGE'
Usage: hf-shell-e2e [--bin PATH] [--qml DIR] [--scale N] [--shots DIR | --no-shots] [--keep]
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
counter_is() { [ "$(hf counter get)" = "$1" ]; }
# State as the UI itself reports it (`hf-shell ui inspect`), via a jq path.
ui_field_is() { # jq-path expected
  local got
  got=$(hf --json ui inspect | jq -r "$1")
  echo "ui $1 = $got (want $2)"
  [ "$got" = "$2" ]
}

# Colour of a pixel inside the bar, near the bottom (below clock and counter).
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
e2e_start_shell || true

# --- Scenario ---------------------------------------------------------------
check "UI connects to the backend" ui_connected
check "ui ping reaches QML and sees HEADLESS-1" ping_sees_output
# 0.7 * 21242b + 0.3 * 5b4a8a = 322f47: the bar blends with what is behind it.
check "bar uses the configured palette and opacity" wait_for 10 bar_pixel_near 322f47
snapshot 01-startup
check "second instance is refused (exit 1)" exits_with 1 timeout 5 "$bin" run

check "counter starts at 0" counter_is 0
hf counter increment >/dev/null || true
check "counter increment is owned by the backend" counter_is 1
check "UI shows the pushed counter value" wait_for 5 ui_field_is .counter 1
snapshot 02-counter-incremented

write_config 305020 ff8800
check "config change applies without restart" wait_for 5 bar_pixel_is 305020
write_config 305020 '#zzz'
check "invalid colour falls back to the default theme" wait_for 5 bar_pixel_is 1c1e24
snapshot 03-invalid-config-defaults
write_config 305020 ff8800
check "valid config is picked up again" wait_for 5 bar_pixel_is 305020

hf bar hide >/dev/null || true
check "bar hide removes the bar" wait_for 5 bar_pixel_is "$wallpaper"
snapshot 04-bar-hidden
hf bar show >/dev/null || true
check "bar show brings it back" wait_for 5 bar_pixel_is 305020
check "bar --output with unknown output fails (exit 1)" exits_with 1 hf bar hide --output NOPE-1

# --- Panels -----------------------------------------------------------------
# Inside the panel (right of the bar, below its top edge) vs the wallpaper.
panel_x=30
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
check "calendar shows the current month" ui_field_is .panelContent.month "$this_month"
snapshot 06-clock-panel-open "$panel_crop"

click_target nextMonth || true
check "click on next month advances the calendar" wait_for 5 ui_field_is .panelContent.month "$next_month"
snapshot 07-calendar-next-month "$panel_crop"

key Escape || true
check "Escape closes the panel" wait_for 5 ui_field_is .panel null
check "closed panel is gone from the screen" wait_for 5 pixel_is $panel_x $panel_y "$wallpaper"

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
check "primary stays on the first output" ui_field_is .primaryOutput HEADLESS-1
write_config 305020 ff8800 1.0 '[outputs]
primary = ["HEADLESS-2"]'
check "configured primary output wins" wait_for 5 ui_field_is .primaryOutput HEADLESS-2
hf panel open clock >/dev/null || true
check "panel opens on the primary output by default" wait_for 5 ui_field_is .panel.output HEADLESS-2
check "panel fits on a compact output" wait_for 5 ui_field_is '.panelWindow != null and .panelWindow.height <= .panelWindow.screenHeight' true
check "panel content scrolls when the output is too small" ui_field_is '.panelWindow.scrollable' true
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

old_ui=$(ui_pid) || true
{ [ -n "$old_ui" ] && kill "$old_ui"; } 2>/dev/null || true
check "killed UI process exits" wait_for 5 sh -c "! kill -0 ${old_ui:-0}"
check "backend restarts the UI" wait_for 15 ui_connected
check "backend state survives the UI restart" counter_is 1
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

# --- Summary ----------------------------------------------------------------
echo "$pass passed, $fail failed"
if [ -n "$snap_dir" ]; then
  snapshot_overview || true
  echo "screenshots: $snap_dir (overview.png; previous run: $snap_dir-prev)"
fi
[ "$fail" -eq 0 ]
