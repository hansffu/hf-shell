"""Fake wf-recorder: logs its arguments, writes a non-empty target file and records
until SIGINT/SIGTERM (an explicit handler, so an inherited ignored SIGINT
doesn't matter), then logs the signal and exits 0."""
import os
import signal
import sys
import time

log = os.environ["HF_E2E_TOOLS_LOG"]
with open(log, "a") as f:
    f.write("wf-recorder " + " ".join(sys.argv[1:]) + "\n")
args = sys.argv[1:]
if "-f" in args:
    with open(args[args.index("-f") + 1], "w") as f:
        f.write("fake video\n")


def stop(signum, _frame):
    with open(log, "a") as f:
        f.write(f"wf-recorder stopped by {signal.Signals(signum).name}\n")
    sys.exit(0)


signal.signal(signal.SIGINT, stop)
signal.signal(signal.SIGTERM, stop)
while True:
    time.sleep(60)
