"""Fake `niri msg` for the e2e.

- `niri msg -j workspaces|windows|outputs|focused-window`: asks the fake
  niri socket (fake-niri.py) and prints the reply's payload, as niri does.
- `niri msg action screenshot-window --id N … --path P`: logged to
  $HF_E2E_TOOLS_LOG; writes a PNG to P (niri renders the window itself).
"""
import json
import os
import socket
import subprocess
import sys

args = [a for a in sys.argv[1:] if a not in ("msg", "-j", "--json")]
if args[:2] == ["action", "screenshot-window"]:
    with open(os.environ["HF_E2E_TOOLS_LOG"], "a") as log:
        log.write("niri " + " ".join(args[1:]) + "\n")
    path = args[args.index("--path") + 1]
    subprocess.run(["magick", "-size", "400x300", "xc:#a3be8c", "png:" + path], check=True)
    sys.exit(0)
queries = {"workspaces": "Workspaces", "windows": "Windows", "outputs": "Outputs", "focused-window": "FocusedWindow"}
request = queries.get(args[0] if args else "")
if request is None:
    sys.exit(f"fake niri: unsupported: {sys.argv[1:]}")
path = os.environ.get("NIRI_SOCKET") or os.path.join(os.environ["XDG_RUNTIME_DIR"], "niri.wayland-1.e2e.sock")
with socket.socket(socket.AF_UNIX) as s:
    s.connect(path)
    s.sendall((json.dumps(request) + "\n").encode())
    reply = json.loads(s.makefile().readline())
print(json.dumps(reply["Ok"][request]))
