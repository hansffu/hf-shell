#!/bin/sh
# Fake `pw-cli` (the backend's HF_SHELL_PW_CLI in the e2e scenario): logs
# its arguments and, for `set-param ID Profile '{ index: N, save: true }'`,
# reports the device's new active profile on the fake pw-dump stream, as
# PipeWire would. $HF_E2E_PW_CLI_DIR/pw-cli.delay-N (seconds) delays index
# N; an index listed in $HF_E2E_PW_CLI_DIR/pw-cli.fail is rejected.
set -eu
dir=${HF_E2E_PW_CLI_DIR:?}
echo "$*" >>"${HF_E2E_PW_CLI_LOG:?}"
if [ "${1:-}" = set-param ] && [ "${3:-}" = Profile ]; then
  index=$(printf '%s\n' "$4" | sed -E 's/.*index: *([0-9]+).*/\1/')
  if [ -f "$dir/pw-cli.delay-$index" ]; then
    sleep "$(cat "$dir/pw-cli.delay-$index")"
  fi
  if [ -f "$dir/pw-cli.fail" ] && grep -qx "$index" "$dir/pw-cli.fail"; then
    echo "done $* (rejected)" >>"$HF_E2E_PW_CLI_LOG"
    exit 1
  fi
  printf '[{ "id": %d, "info": { "params": { "Profile": [{ "index": %d }] } } }]\n' "$2" "$index" >>"${HF_E2E_PW_STREAM:?}"
  echo "done $*" >>"$HF_E2E_PW_CLI_LOG"
fi
