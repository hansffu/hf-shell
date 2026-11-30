#!/bin/sh
# Fake `pw-dump --monitor` for the backend's audio device service (installed
# as $work/bin/pw-dump by the e2e scenario): prints the stream file, then
# follows it. The scenario appends JSON arrays to it (pw_dump_emit) as
# PipeWire's devices change; the fake pw-cli does too when a profile is set.
# (/bin/sh: the sandbox has no /usr/bin/env.)
exec tail -n +1 -F "${HF_E2E_PW_STREAM:?}" 2>/dev/null
