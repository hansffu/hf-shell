#!/bin/sh
# Fake `pw-cli` (the backend's HF_SHELL_PW_CLI in the e2e scenario): logs
# its arguments and, for `set-param ID Profile '{ index: N, save: true }'`,
# reports the device's new active profile on the fake pw-dump stream, as
# PipeWire would.
set -eu
echo "$*" >>"${HF_E2E_PW_CLI_LOG:?}"
if [ "${1:-}" = set-param ] && [ "${3:-}" = Profile ]; then
  index=$(printf '%s\n' "$4" | sed -E 's/.*index: *([0-9]+).*/\1/')
  printf '[{ "id": %d, "info": { "params": { "Profile": [{ "index": %d }] } } }]\n' "$2" "$index" >>"${HF_E2E_PW_STREAM:?}"
fi
