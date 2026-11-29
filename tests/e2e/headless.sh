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

write_config() { # bg primary [opacity]
  cat >"$config.tmp" <<EOF
[colors]
bg = "$1"
primary = "$2"

[appearance]
background_opacity = ${3:-1.0}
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
logical_height=$(awk -v h="${snap_size#*x}" -v s="$snap_scale" 'BEGIN { printf "%d", h / s }')
bar_pixel() {
  grim -g "10,$((logical_height - 20)) 1x1" - | magick - -format '%[hex:p{0,0}]' info: | cut -c1-6
}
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

old_ui=$(ui_pid) || true
{ [ -n "$old_ui" ] && kill "$old_ui"; } 2>/dev/null || true
check "killed UI process exits" wait_for 5 sh -c "! kill -0 ${old_ui:-0}"
check "backend restarts the UI" wait_for 15 ui_connected
check "backend state survives the UI restart" counter_is 1
check "restarted UI draws the bar" wait_for 10 bar_pixel_is 305020
snapshot 05-after-ui-restart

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
