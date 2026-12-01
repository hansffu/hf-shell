#!/usr/bin/env bash
# tests/e2e/shot.sh: ad-hoc screenshot for exploration (trying a palette, a
# scale, a quick look). For reviewing UI changes, prefer the scenario
# snapshots of tests/e2e/headless.sh, which capture the same named states
# every run. Run it from the dev shell, which provides the tools.
set -euo pipefail
# shellcheck source=tests/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() {
  cat <<'USAGE'
Usage: tests/e2e/shot.sh [options]
  --bin PATH         hf-shell binary (default: `cargo build` of this repo)
  --qml DIR          QML directory (default: ./qml when building from the repo)
  --config FILE      config.toml to use (default: Stylix OneDark fixture,
                     background_opacity 0.7)
  --cmd "ARGS"       run `hf-shell ARGS` before the shot; repeatable, in order
  --size WxH         output resolution in physical pixels (default 1280x720)
  --scale N          output scale, e.g. 1.5 or 2 (default 1)
  --wallpaper COLOR  solid background (default #5b4a8a); "none" for black
  --crop GEOM        detail crop in physical pixels (default: the bar)
  --zoom N           magnification of the detail crop (default 3)
  --settle SECONDS   wait after startup and after each --cmd (default 1)
  --name NAME        file name (default "shot")
  --out DIR          output directory (default: <repo>/.shots)
  --keep             keep the work directory (logs) as well

Writes <out>/<name>.png and <out>/<name>-detail.png and prints their paths.
USAGE
}

config_file=$HF_E2E_FIXTURES/stylix-onedark.toml
cmds=()
wallpaper="#5b4a8a"
crop=""
settle=1
name=shot
snap_dir=$e2e_repo/.shots

while [ $# -gt 0 ]; do
  case $1 in
    --bin) bin=$2; shift 2 ;;
    --qml) qml=$2; shift 2 ;;
    --config) config_file=$2; shift 2 ;;
    --cmd) cmds+=("$2"); shift 2 ;;
    --size) snap_size=$2; shift 2 ;;
    --scale) snap_scale=$2; shift 2 ;;
    --wallpaper) wallpaper=$2; shift 2 ;;
    --crop) crop=$2; shift 2 ;;
    --zoom) snap_zoom=$2; shift 2 ;;
    --settle) settle=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --out) snap_dir=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done
[ "$wallpaper" = none ] && wallpaper=""

failed=1
trap 'e2e_cleanup "$failed"' EXIT

e2e_resolve_bin
e2e_setup_env
cp "$config_file" "$config"

e2e_start_sway "$snap_size" "$snap_scale" "$wallpaper"
if ! e2e_start_shell; then
  echo "the UI did not connect (see $out/hf-shell.log)" >&2
  exit 1
fi
sleep "$settle"

for cmd in "${cmds[@]}"; do
  echo "\$ hf-shell $cmd" >&2
  # shellcheck disable=SC2086 # split the command string into arguments
  hf $cmd >&2 || echo "(command failed)" >&2
  sleep "$settle"
done

snapshot "$name" "$crop"
snapshot_finish
failed=0
echo "$snap_dir/$name.png"
echo "$snap_dir/$name-detail.png"
