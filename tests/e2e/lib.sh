# shellcheck shell=bash
# Shared helpers for the headless e2e scripts (headless.sh, shot.sh), which
# source this file.
#
# Runs the real backend + Quickshell UI inside headless sway (wlroots headless
# backend, pixman renderer; Qt renders with Mesa llvmpipe), so it needs no
# display, GPU, D-Bus or user session. The dev shell (flake.nix) provides the
# tools and HF_E2E_EGL_VENDOR / HF_E2E_FONTCONFIG_FILE; everything else
# comes from this directory, so editing tests/e2e/ never needs a rebuild.

e2e_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
e2e_repo=$(cd "$e2e_dir/../.." && pwd)
HF_E2E_FIXTURES=$e2e_dir/fixtures
HF_E2E_VNC_CLICK=$e2e_dir/vnc-click.py
HF_E2E_FAKE_NIRI=$e2e_dir/fake-niri.py
HF_E2E_NM_MOCK=$e2e_dir/nm-mock.py
HF_E2E_BT_MOCK=$e2e_dir/bt-mock.py
HF_E2E_UPOWER_MOCK=$e2e_dir/upower-mock.py
HF_E2E_SNI_MOCK=$e2e_dir/sni-mock.py
bin=""
qml=""
keep=0
work=""
out=""
sway_pid=""
hf_pid=""

# Resolve the binary under test: --bin, or a fresh `cargo build` of the repo.
e2e_resolve_bin() {
  if [ -z "$bin" ]; then
    echo "building hf-shell…" >&2
    (cd "$e2e_repo" && cargo build --quiet)
    bin=$e2e_repo/target/debug/hf-shell
    qml=${qml:-$e2e_repo/qml}
  fi
  if [ -n "$qml" ]; then
    export HF_SHELL_QML_DIR=$qml
  fi
}

# Isolated $HOME, XDG dirs and runtime dir. Unix socket paths are limited to
# 108 bytes, so keep the work dir short.
e2e_setup_env() {
  work=$(mktemp -d "${HF_E2E_TMPDIR:-/tmp}/hfe.XXXXXX")
  out=$work/out
  mkdir -p "$out" "$work/home" "$work/run"
  chmod 700 "$work/run"

  if [ -z "${HF_E2E_EGL_VENDOR:-}" ] || [ -z "${HF_E2E_FONTCONFIG_FILE:-}" ] \
    || ! command -v sway >/dev/null; then
    echo "e2e: run inside the dev shell (nix develop): it provides sway," \
      "wayvnc, Mesa and the pinned fonts" >&2
    exit 1
  fi
  # Software OpenGL (llvmpipe) from the Nix store: sandboxes have no
  # /run/opengl-driver and no /dev/dri. Pinned fonts (DejaVu only, no
  # /etc/fonts) so screenshots are the same on any host.
  export __EGL_VENDOR_LIBRARY_FILENAMES=$HF_E2E_EGL_VENDOR
  export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
  export FONTCONFIG_FILE=$HF_E2E_FONTCONFIG_FILE

  unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY SWAYSOCK NIRI_SOCKET I3SOCK \
    HF_SHELL_SOCKET HF_SHELL_THEME_CONFIG DBUS_SESSION_BUS_ADDRESS
  export HOME=$work/home
  export XDG_RUNTIME_DIR=$work/run
  export XDG_CONFIG_HOME=$work/home/.config
  export XDG_CACHE_HOME=$work/home/.cache
  export XDG_STATE_HOME=$work/home/.local/state
  export LANG=C.UTF-8 TZ=${HF_E2E_TZ:-UTC}
  export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
  export HF_SHELL_LOG=${HF_SHELL_LOG:-info}
  # Desktop entries and icons come only from the fixtures (plus the
  # fallback icon themes the backend appends); HfTest is a fixture theme
  # whose icon only resolves when HF_SHELL_ICON_THEME reaches Quickshell.
  export XDG_DATA_HOME=$work/home/.local/share
  export XDG_DATA_DIRS=$HF_E2E_FIXTURES/data
  export HF_SHELL_ICON_THEME=HfTest
  # Test-only panel "kit" (PanelHost): exercises the panel framework and
  # shared controls without a real consumer. Unset outside e2e.
  export HF_SHELL_E2E_KIT_PANEL=$HF_E2E_FIXTURES/qml/KitPanel.qml

  config=$XDG_CONFIG_HOME/hf-shell/config.toml
  # shellcheck disable=SC2034 # not every tool uses it
  socket=$XDG_RUNTIME_DIR/hf-shell/hf-shell.sock
  mkdir -p "$(dirname "$config")"
}

# Stop processes; keep artifacts when asked or when something failed.
e2e_cleanup() { # failed(0/1)
  # shellcheck disable=SC2048 # each entry holds space-separated pids
  for pid in $hf_pid ${pointer_pids[*]} $notify_monitor_pid $niri_pid $nm_pid $bt_pid $upower_pid $sni_pids $pipewire_pids $system_bus_pid $session_bus_pid $sway_pid; do
    kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  if [ -z "$work" ]; then
    return
  fi
  if [ "$1" -ne 0 ] || [ "$keep" -eq 1 ]; then
    echo "artifacts: $out" >&2
  else
    rm -rf "$work"
  fi
}

wait_for() { # timeout-seconds command...
  local end=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$end" ]; then
      echo "timed out; last attempt:"
      "$@" 2>&1 || true # show what it saw
      return 1
    fi
    sleep 0.1
  done
}

# Start headless sway with one output. Wallpaper is a solid colour (needs
# swaybg) or empty for black, which pixel assertions rely on.
e2e_start_sway() { # WxH scale [wallpaper-colour]
  {
    echo "output HEADLESS-1 resolution $1 position 0 0 scale $2"
    if [ -n "${3:-}" ]; then
      echo "output HEADLESS-1 bg $3 solid_color"
    fi
    echo "default_border none"
  } >"$work/sway.conf"

  sway -c "$work/sway.conf" >"$out/sway.log" 2>&1 &
  sway_pid=$!
  if ! wait_for 10 test -S "$XDG_RUNTIME_DIR/wayland-1"; then
    echo "sway did not start (see $out/sway.log)" >&2
    return 1
  fi
  export WAYLAND_DISPLAY=wayland-1
  wait_for 5 sway_ipc_socket || return 1
  SWAYSOCK=$(sway_ipc_socket | head -n1)
  export SWAYSOCK
}
sway_ipc_socket() {
  local found=("$XDG_RUNTIME_DIR"/sway-ipc.*.sock)
  [ -S "${found[0]}" ] && echo "${found[0]}"
}

# Hotplug a second output (HEADLESS-2, right of HEADLESS-1) / unplug it.
# The hotplugged output (HEADLESS-2 the first time; sway numbers each new
# one, so a second hotplug is HEADLESS-3).
extra_output=""
e2e_add_output() { # WxH scale [wallpaper-colour]
  swaymsg -q create_output || return 1
  extra_output=$(swaymsg -t get_outputs | jq -r '[.[] | select(.name != "HEADLESS-1") | .name] | last') || return 1
  swaymsg -q output "$extra_output" resolution "$1" position 4000 0 scale "$2" || return 1
  if [ -n "${3:-}" ]; then
    swaymsg -q output "$extra_output" bg "$3" solid_color
  fi
}
e2e_remove_output() {
  pointer_stop "$extra_output"
  swaymsg -q output "$extra_output" unplug
}

# Screenshots for visual inspection. Each snapshot writes <dir>/<name>.png
# (full output) and <dir>/<name>-detail.png (zoomed crop, default: the bar).
snap_dir=""
snap_size=1280x720
snap_scale=1
snap_zoom=3

snapshot() { # name [crop-geometry in physical pixels] (output: $snap_output)
  [ -n "$snap_dir" ] || return 0
  local name=$1 crop=${2:-} output=${snap_output:-HEADLESS-1} raw prev="" cur end=$((SECONDS + 5))
  mkdir -p "$snap_dir" "$work/snap.raw"
  [ -n "$crop" ] || crop=$(snap_default_crop)
  # A state change reaches the screen one or more frames later (and
  # animations take longer): wait until the output is unchanged for 100 ms.
  # snap_settle=crop compares only the crop of each capture (for a capture
  # next to something that keeps changing, e.g. counting-down popups).
  # The capture that ended the wait is the snapshot: NAME.png and the source
  # of NAME-detail.png, both written at the end (snapshot_finish).
  raw=$work/snap.raw/$name
  while :; do
    grim -o "$output" -t ppm "$raw.ppm"
    if [ "${snap_settle:-output}" = crop ]; then
      cur=$(magick "$raw.ppm" -crop "$crop" +repage ppm:- | md5sum)
    else
      cur=$(md5sum <"$raw.ppm")
    fi
    [ "$cur" = "$prev" ] && break
    if [ "$SECONDS" -ge "$end" ]; then
      echo "snapshot $name: screen did not settle within 5 s" >&2
      break
    fi
    prev=$cur
    sleep 0.1
  done
  snap_details+=("$raw.ppm|$snap_dir/$name-detail.png|$crop|$snap_dir/$name.png")
}
snap_default_crop() { # the bar: 64 logical px wide, full height
  awk -v s="$snap_scale" -v h="${snap_size#*x}" 'BEGIN { printf "%dx%d+0+0", 64 * s, h }'
}
snap_details=() # "source|detail|crop|full png (empty: the source is that png)"
snap_overview=0 # snapshot_finish also writes overview.png (headless.sh)

# An in-flight frame (e.g. mid-animation): captured at once, without waiting
# for the screen to settle. Only the raw capture happens here (it must be
# quick); the detail crop is made at the end (snapshot_finish).
frame_shot() { # name [crop-geometry in physical pixels]
  [ -n "$snap_dir" ] || return 0
  local name=$1 crop=${2:-} output=${snap_output:-HEADLESS-1}
  mkdir -p "$snap_dir"
  [ -n "$crop" ] || crop=$(snap_default_crop)
  grim -o "$output" "$snap_dir/$name.png"
  snap_details+=("$snap_dir/$name.png|$snap_dir/$name-detail.png|$crop|")
}

# At the end: NAME.png and the detail images (zoomed crops) and, with
# snap_overview=1, overview.png: all detail images side by side in step
# order (one image to read). Made in parallel from the captures; the
# overview's tiles are scaled so the tallest detail is 1200 px.
snapshot_finish() {
  [ -n "$snap_dir" ] && [ "${#snap_details[@]}" -gt 0 ] || return 0
  local entry src dst crop png max=0 pids=() failed=0 pid tiles=() tile_dir=$work/snap.tiles tile=()
  if [ "$snap_overview" = 1 ]; then
    # The tallest crop (scenario crops are WxH+X+Y) sets the tiles' scale.
    for entry in "${snap_details[@]}"; do
      IFS='|' read -r src dst crop png <<<"$entry"
      [[ $crop =~ ^[0-9]+x([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -gt "$max" ] && max=${BASH_REMATCH[1]}
    done
    [ "$max" -gt 0 ] || max=1200
    mkdir -p "$tile_dir"
  fi
  for entry in "${snap_details[@]}"; do
    IFS='|' read -r src dst crop png <<<"$entry"
    if [ "$snap_overview" = 1 ]; then
      tiles+=("$tile_dir/$(basename "$dst")")
      tile=(-resize "$(awk -v z="$snap_zoom" -v m="$max" 'BEGIN { f = 1200 / (z * m); if (f > 1) f = 1; printf "%.4f", z * f * 100 }')%"
        -bordercolor white -border 4 -write "${tiles[-1]}")
    fi
    {
      magick "$src" -crop "$crop" +repage \
        \( +clone -filter point -resize "$((snap_zoom * 100))%" -write "$dst" +delete \) \
        "${tile[@]}" null: &&
        { [ -z "$png" ] || magick "$src" "$png"; }
    } &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=1
  done
  if [ "$failed" -eq 0 ] && [ "$snap_overview" = 1 ]; then
    mapfile -t tiles < <(printf '%s\n' "${tiles[@]}" | sort)
    magick "${tiles[@]}" +append "$snap_dir/overview.png" || failed=1
  fi
  rm -rf "$work/snap.raw" "$tile_dir"
  snap_details=()
  if [ "$failed" -ne 0 ]; then
    echo "snapshot: writing the images failed" >&2
    return 1
  fi
}

# Keep the previous run's snapshots next to the new ones for comparison.
snapshot_rotate() { # dir
  if [ -d "$1" ]; then
    rm -rf "$1-prev"
    mv "$1" "$1-prev"
  fi
  mkdir -p "$1"
}

# --- Input --------------------------------------------------------------------
# Headless sway has no input devices; tests synthesize them.

# Press a key (xkb keysym name, e.g. Escape). The delay lets clients bind the
# short-lived virtual keyboard before the key arrives.
key() { wtype -s 100 -k "$1"; }
# The pause lets the client take the new virtual keymap before the first
# key (else that key is lost).
type_text() { wtype -s 150 -d 30 "$1"; }

# The pointer: per output, wayvnc plus one vnc-click.py "bridge" connected
# for the whole run (a new VNC client would need its new virtual pointer
# bound by the clients first, see vnc-click.py). Commands go through a fifo;
# each waits for the bridge's answer (5 s at most), so a click has happened
# when it returns. Started on first use, in the scenario's own shell (the
# fds must outlive the call: never start one inside $(...)).
declare -A pointer_cmd=() pointer_ack=() pointer_pids=() pointer_dead=()
pointer_start() { # output
  local o=$1 sock=$work/vnc-$1.sock size cmd ack
  if [ "$BASHPID" != "$$" ]; then
    echo "pointer_start: called in a subshell" >&2
    return 1
  fi
  wayvnc --unix-socket --output="$o" --socket="$work/vncctl-$o.sock" \
    "$sock" >"$out/wayvnc-$o.log" 2>&1 &
  pointer_pids[$o]=$!
  wait_for 5 test -S "$sock" || return 1
  # Park in the output's bottom-right corner: empty desktop.
  size=$(swaymsg -t get_outputs | jq -r --arg o "$o" '.[] | select(.name == $o) | "\(.current_mode.width - 10) \(.current_mode.height - 10)"')
  rm -f "$work/pointer-$o.cmd" "$work/pointer-$o.ack"
  mkfifo "$work/pointer-$o.cmd" "$work/pointer-$o.ack"
  # Read-write opens don't block on a fifo, whatever the bridge does.
  exec {cmd}<>"$work/pointer-$o.cmd" {ack}<>"$work/pointer-$o.ack"
  pointer_cmd[$o]=$cmd
  pointer_ack[$o]=$ack
  # shellcheck disable=SC2086 # "x y"
  python3 "$HF_E2E_VNC_CLICK" "$sock" "$work/pointer-$o.cmd" "$work/pointer-$o.ack" $size \
    >>"$out/pointer-$o.log" 2>&1 &
  pointer_pids[$o]="${pointer_pids[$o]} $!"
  pointer_send "$o" park
}
pointer_stop() { # output
  local o=$1 cmd ack
  [ -n "${pointer_cmd[$o]:-}" ] || return 0
  # KILL: a stalled bridge may be stopped, and the run must not wait for it.
  # shellcheck disable=SC2086 # pids
  kill -KILL ${pointer_pids[$o]} 2>/dev/null || true
  cmd=${pointer_cmd[$o]} ack=${pointer_ack[$o]}
  exec {cmd}>&- {ack}<&-
  unset "pointer_cmd[$o]" "pointer_ack[$o]" "pointer_pids[$o]"
}
pointer_send() { # output command words... (physical pixels)
  local o=$1 reply
  shift
  if [ -n "${pointer_dead[$o]:-}" ]; then
    echo "pointer $o: gone after an earlier failure; '$*' not sent" >&2
    return 1
  fi
  if [ -z "${pointer_cmd[$o]:-}" ]; then
    pointer_start "$o" || { pointer_fail "$o" "could not start"; return 1; }
  fi
  # Anything but a prompt "ok" ends this output's bridge for the run: a late
  # answer must never be taken for the next command's.
  if ! { echo "$*" >&"${pointer_cmd[$o]}"; } 2>/dev/null; then
    pointer_fail "$o" "could not send '$*'"
    return 1
  fi
  if ! read -r -t 5 -u "${pointer_ack[$o]}" reply; then
    pointer_fail "$o" "no answer to '$*' within 5 s"
    return 1
  fi
  if [ "$reply" != ok ]; then
    pointer_fail "$o" "'$*': $reply"
    return 1
  fi
}
pointer_fail() { # output message
  # Counted as a failed check (the scenario's $fail), whatever the caller does.
  echo "FAIL pointer $1: $2 (see $out/pointer-$1.log); no more input on $1"
  fail=$((${fail:-0} + 1))
  pointer_stop "$1"
  pointer_dead[$1]=1
}
# Logical -> physical pixels of the output.
phys() { for v in "$@"; do awk -v v="$v" -v s="$snap_scale" 'BEGIN { printf "%d ", v * s }'; done; }

# Click at logical coordinates on an output (default HEADLESS-1).
click() { # [--right] [--output NAME] x y
  local output=HEADLESS-1 op=click
  if [ "$1" = --right ]; then
    op=right
    shift
  fi
  if [ "$1" = --output ]; then
    output=$2
    shift 2
  fi
  # shellcheck disable=SC2046 # two numbers
  pointer_send "$output" "$op" $(phys "$1" "$2")
}

# One wheel step (up|down) at logical coordinates on HEADLESS-1.
scroll_at() { # up|down x y
  # shellcheck disable=SC2046 # two numbers
  pointer_send HEADLESS-1 scroll "$1" $(phys "$2" "$3")
}
# Press at (x1, y1), move to (x2, y2), release (logical, HEADLESS-1).
drag() { # x1 y1 x2 y2
  # shellcheck disable=SC2046 # four numbers
  pointer_send HEADLESS-1 drag $(phys "$@")
}
# Hover: the pointer stays at logical coordinates on HEADLESS-1 until
# unhover (or the next click) parks it.
hover() { # x y
  # shellcheck disable=SC2046 # two numbers
  pointer_send HEADLESS-1 move $(phys "$1" "$2")
}
unhover() { pointer_send HEADLESS-1 park; }

# --- Fake niri ----------------------------------------------------------------
# The compositor is sway, so niri's IPC is faked (fake-niri.py): it serves
# the fixture state, applies focus actions, and logs them. The socket name
# follows niri's, so the backend finds it by scanning $XDG_RUNTIME_DIR.
niri_pid=""
niri_socket=""
niri_actions=""
e2e_start_fake_niri() { # [state.json]
  niri_socket=$XDG_RUNTIME_DIR/niri.wayland-1.e2e.sock
  niri_actions=$out/niri-actions.log
  rm -f "$niri_socket" "$work/niri.ctl"
  mkfifo "$work/niri.ctl"
  python3 "$HF_E2E_FAKE_NIRI" "$niri_socket" "${1:-$HF_E2E_FIXTURES/niri-state.json}" \
    "$work/niri.ctl" "$niri_actions" >>"$out/fake-niri.log" 2>&1 &
  niri_pid=$!
  wait_for 5 test -S "$niri_socket"
}
e2e_stop_fake_niri() {
  [ -n "$niri_pid" ] && kill "$niri_pid" 2>/dev/null
  wait "$niri_pid" 2>/dev/null || true
  niri_pid=""
  rm -f "$niri_socket"
}
# Emit one niri event (JSON) from the fake.
niri_event() { echo "$1" >"$work/niri.ctl"; }
# The fake received this action (jq expression over each logged request).
niri_got_action() { [ -f "$niri_actions" ] && jq -e -s "any(.[]; $1)" "$niri_actions"; }

# A private "system" bus for the session (exported to the backend and UI)
# and, on it, a mocked NetworkManager (python-dbusmock's networkmanager
# template) driven by nm-mock.py. Without the mock there is no
# NetworkManager on the bus.
system_bus_pid=""
e2e_start_system_bus() {
  local sock=$work/system_bus
  dbus-daemon --config-file="$HF_E2E_FIXTURES/private-bus.conf" --nofork --address="unix:path=$sock" >>"$out/system-bus.log" 2>&1 &
  system_bus_pid=$!
  export DBUS_SYSTEM_BUS_ADDRESS=unix:path=$sock
  wait_for 5 test -S "$sock"
}
# A private session bus too (the tray: Quickshell's StatusNotifierWatcher).
session_bus_pid=""
e2e_start_session_bus() {
  local sock=$work/session_bus
  dbus-daemon --config-file="$HF_E2E_FIXTURES/private-bus.conf" --nofork --address="unix:path=$sock" >>"$out/session-bus.log" 2>&1 &
  session_bus_pid=$!
  export DBUS_SESSION_BUS_ADDRESS=unix:path=$sock
  wait_for 5 test -S "$sock"
}
# A tray item (sni-mock.py) registered with the UI's watcher: register it
# after the last UI (re)start, which starts a new, empty watcher.
# Item N logs its calls to $out/sni-mock-N.log.
sni_pids=""
sni_mock_start() { # N
  python3 -m dbusmock --session "org.kde.StatusNotifierItem-hf-$1" /StatusNotifierItem org.kde.StatusNotifierItem >>"$out/sni-mock-$1.log" 2>&1 &
  sni_pids="$sni_pids $!"
  wait_for 5 sni "$1" ping && sni "$1" setup && wait_for 5 sni "$1" register
}
sni() { python3 "$HF_E2E_SNI_MOCK" "$@" 2>/dev/null; }
nm_pid=""
nm_mock_start() {
  # The call log redacts quoted "psk" values, which keeps the dummy test
  # passwords out of it (a fixture measure, not a general secret filter).
  python3 -m dbusmock --system --template networkmanager \
    > >(sed -E 's/("psk": )"[^"]*"/\1"<redacted>"/g' >>"$out/nm-mock.log") 2>&1 &
  nm_pid=$!
  wait_for 5 nm ping && nm extend
}
nm_mock_stop() {
  [ -n "$nm_pid" ] && kill "$nm_pid" 2>/dev/null
  wait "$nm_pid" 2>/dev/null || true
  nm_pid=""
}
nm() { python3 "$HF_E2E_NM_MOCK" "$@"; } # METHOD [JSON-ARG...]
# Mocked BlueZ (python-dbusmock's bluez5 template), driven by bt-mock.py.
bt_pid=""
bt_mock_start() {
  python3 -m dbusmock --system --template bluez5 >>"$out/bt-mock.log" 2>&1 &
  bt_pid=$!
  wait_for 5 bt ping
}
bt() { python3 "$HF_E2E_BT_MOCK" "$@"; }
# A private PipeWire daemon (null sinks/sources, fixtures/pipewire) with
# WirePlumber picking the defaults, for Quickshell.Services.Pipewire. Device
# profiles reach the backend through fake pw-dump/pw-cli (pw_fakes_install).
pipewire_pids=""
pipewire_start() {
  local conf=$HF_E2E_FIXTURES/pipewire
  mkdir -p "$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d"
  cp "$conf/wireplumber.conf" "$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/hf-e2e.conf"
  pipewire -c "$conf/pipewire.conf" >>"$out/pipewire.log" 2>&1 &
  pipewire_pids=$!
  wait_for 5 test -S "$XDG_RUNTIME_DIR/pipewire-0" || return 1
  wireplumber >>"$out/wireplumber.log" 2>&1 &
  pipewire_pids="$pipewire_pids $!"
}
# The real pw-dump/pw-cli would show this daemon's (device-less) graph;
# the fakes (the backend's HF_SHELL_PW_DUMP/_CLI overrides) report
# fixtures/pipewire/devices.json and log profile changes.
pw_fakes_install() {
  export HF_E2E_PW_STREAM=$work/pw-dump.stream HF_E2E_PW_CLI_LOG=$out/pw-cli.log
  export HF_SHELL_PW_DUMP=$e2e_dir/fake-pw-dump.sh HF_SHELL_PW_CLI=$e2e_dir/fake-pw-cli.sh
  : >"$HF_E2E_PW_STREAM"
  : >"$HF_E2E_PW_CLI_LOG"
}
pw_dump_emit() { jq -c . "$@" >>"$HF_E2E_PW_STREAM"; } # FILE...: append JSON arrays

# Mocked UPower (python-dbusmock's upower template), driven by upower-mock.py.
upower_pid=""
upower_mock_start() {
  python3 -m dbusmock --system --template upower >>"$out/upower-mock.log" 2>&1 &
  upower_pid=$!
  wait_for 5 upower ping
}
upower() { python3 "$HF_E2E_UPOWER_MOCK" "$@"; }

# Notifications to the UI's server on the private session bus. Prints the id.
notify_send() { # app summary body urgency(0-2) [actions] [extra hints] [replaces-id] [timeout-ms]
  gdbus call --session --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.Notify \
    "$1" "${7:-0}" "" "$2" "$3" "${5:-[]}" "{'urgency': <byte $4>${6:+, $6}}" "int32 ${8:--1}" |
    sed -E 's/^\(uint32 ([0-9]+),\)$/\1/'
}
# The server's signals (ActionInvoked, NotificationClosed) as dbus-monitor
# prints them, in $out/notify-signals.log.
notify_monitor_pid=""
notify_monitor_start() {
  dbus-monitor --session "type='signal',interface='org.freedesktop.Notifications'" \
    >"$out/notify-signals.log" 2>&1 &
  notify_monitor_pid=$!
}
# The server sent signal MEMBER whose first argument is ID (and whose second,
# when given, is ARG: an action key or a close reason).
notify_signal_seen() { # member id [arg]
  awk -v m="member=$1" -v id="uint32 $2" -v arg="${3:-}" '
    index($0, m) { want = 1; n = 0; next }
    want && n == 0 { n = 1; if (index($0, id) == 0) want = 0; else if (arg == "") found = 1; next }
    want && n == 1 { if (index($0, arg)) found = 1; want = 0 }
    END { exit !found }' "$out/notify-signals.log"
}

hf() { "$bin" "$@"; }
ui_connected() { hf status 2>/dev/null | grep -q 'UI: connected'; }
ui_pid() { pgrep -P "$hf_pid" -f '^[^ ]*/quickshell ' | head -n1; } # not the pw-dump monitor

# Start the backend (which starts the UI) and wait for the UI to connect.
e2e_start_shell() {
  "$bin" >"$out/hf-shell.log" 2>&1 &
  hf_pid=$!
  wait_for 20 ui_connected
}
