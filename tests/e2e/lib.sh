# Shared helpers for the headless e2e tools (hf-shell-e2e, hf-shell-shot).
#
# Runs the real backend + Quickshell UI inside headless sway (wlroots headless
# backend, pixman renderer; Qt renders with Mesa llvmpipe), so it needs no
# display, GPU, D-Bus or user session. flake.nix concatenates this file with
# a tool script and provides the tools and the Mesa/fontconfig environment.

e2e_repo=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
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

  config=$XDG_CONFIG_HOME/hf-shell/config.toml
  # shellcheck disable=SC2034 # not every tool uses it
  socket=$XDG_RUNTIME_DIR/hf-shell/hf-shell.sock
  mkdir -p "$(dirname "$config")"
}

# Stop processes; keep artifacts when asked or when something failed.
e2e_cleanup() { # failed(0/1)
  for pid in $hf_pid $sway_pid; do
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
}

# Screenshots for visual inspection. Each snapshot writes <dir>/<name>.png
# (full output) and <dir>/<name>-detail.png (zoomed crop, default: the bar).
snap_dir=""
snap_size=1280x720
snap_scale=1
snap_zoom=3

snapshot() { # name [crop-geometry in physical pixels]
  [ -n "$snap_dir" ] || return 0
  local name=$1 crop=${2:-}
  mkdir -p "$snap_dir"
  if [ -z "$crop" ]; then
    crop=$(awk -v s="$snap_scale" -v h="${snap_size#*x}" 'BEGIN { printf "%dx%d+0+0", 64 * s, h }')
  fi
  # A state change reaches the screen one or more frames later (and
  # animations take longer): wait until the output is unchanged for 200 ms.
  local prev="" cur end=$((SECONDS + 5))
  while :; do
    cur=$(grim - | md5sum)
    [ "$cur" = "$prev" ] && break
    if [ "$SECONDS" -ge "$end" ]; then
      echo "snapshot $name: screen did not settle within 5 s" >&2
      break
    fi
    prev=$cur
    sleep 0.2
  done
  grim "$snap_dir/$name.png"
  magick "$snap_dir/$name.png" -crop "$crop" +repage -filter point \
    -resize "$((snap_zoom * 100))%" "$snap_dir/$name-detail.png"
}

# All detail crops of a run side by side, in step order: one image to read.
snapshot_overview() {
  [ -n "$snap_dir" ] || return 0
  local details=("$snap_dir"/*-detail.png)
  [ -e "${details[0]}" ] || return 0
  magick "${details[@]}" -bordercolor white -border 4 +append \
    -resize 'x1200>' "$snap_dir/overview.png"
}

# Keep the previous run's snapshots next to the new ones for comparison.
snapshot_rotate() { # dir
  if [ -d "$1" ]; then
    rm -rf "$1-prev"
    mv "$1" "$1-prev"
  fi
  mkdir -p "$1"
}

hf() { "$bin" "$@"; }
ui_connected() { hf status 2>/dev/null | grep -q 'UI: connected'; }
ui_pid() { pgrep -P "$hf_pid" | head -n1; }

# Start the backend (which starts the UI) and wait for the UI to connect.
e2e_start_shell() {
  "$bin" >"$out/hf-shell.log" 2>&1 &
  hf_pid=$!
  wait_for 20 ui_connected
}
