"""A scripted stand-in for niri's IPC socket (the e2e compositor is sway).

Usage: fake-niri.py SOCKET STATE.json CONTROL-FIFO ACTION-LOG

- Event-stream clients (`"EventStream"`) get `{"Ok":"Handled"}`, the current
  state (WorkspacesChanged, WindowsChanged), then every later event.
- Lines written to CONTROL-FIFO are niri events (JSON). Each is applied to
  the fake's own state and broadcast, so reconnecting clients see it too.
- `"Workspaces"`, `"Windows"`, `"Outputs"` and `"FocusedWindow"` are answered from the fake's
  state (outputs: the state file's "outputs"), as `niri msg -j` needs.
- Action requests are answered `{"Ok":"Handled"}`, appended to ACTION-LOG,
  and applied the way niri would (FocusWorkspace, FocusWindow), emitting the
  resulting events. That makes clicks in the UI round-trip visibly.

Only the events hf-shell uses are modelled. Stdlib only.
"""

import json
import os
import socket
import sys
import threading

sock_path, state_path, fifo_path, log_path = sys.argv[1:5]

with open(state_path) as f:
    initial = json.load(f)
workspaces = {ws["id"]: ws for ws in initial["workspaces"]}
windows = {win["id"]: win for win in initial["windows"]}
outputs = initial.get("outputs", {})
streams = []
lock = threading.Lock()


def apply(event):
    (name, body), = event.items()
    if name == "WorkspacesChanged":
        workspaces.clear()
        workspaces.update({ws["id"]: ws for ws in body["workspaces"]})
    elif name == "WindowsChanged":
        windows.clear()
        windows.update({win["id"]: win for win in body["windows"]})
    elif name == "WorkspaceActivated":
        target = workspaces.get(body["id"])
        if target is None:
            return
        for ws in workspaces.values():
            if ws["output"] == target["output"]:
                ws["is_active"] = ws["id"] == body["id"]
            if body["focused"]:
                ws["is_focused"] = ws["id"] == body["id"]
    elif name == "WorkspaceUrgencyChanged":
        if body["id"] in workspaces:
            workspaces[body["id"]]["is_urgent"] = body["urgent"]
    elif name == "WindowOpenedOrChanged":
        win = body["window"]
        windows[win["id"]] = win
        if win.get("is_focused"):
            for other in windows.values():
                other["is_focused"] = other["id"] == win["id"]
    elif name == "WindowClosed":
        windows.pop(body["id"], None)
    elif name == "WindowFocusChanged":
        for win in windows.values():
            win["is_focused"] = win["id"] == body["id"]
    elif name == "WorkspaceActiveWindowChanged":
        if body["workspace_id"] in workspaces:
            workspaces[body["workspace_id"]]["active_window_id"] = body["active_window_id"]


def emit(event):
    """Apply and broadcast one event. Caller holds the lock."""
    apply(event)
    line = (json.dumps(event) + "\n").encode()
    for conn in list(streams):
        try:
            conn.sendall(line)
        except OSError:
            streams.remove(conn)


def handle_action(action):
    (name, body), = action.items()
    if name == "FocusWorkspace":
        ref = body["reference"]
        if "Id" in ref:
            emit({"WorkspaceActivated": {"id": ref["Id"], "focused": True}})
    elif name == "FocusWindow":
        win = windows.get(body["id"])
        if win is None:
            return
        ws = workspaces.get(win.get("workspace_id"))
        if ws is not None and not ws["is_focused"]:
            emit({"WorkspaceActivated": {"id": ws["id"], "focused": True}})
        emit({"WindowFocusChanged": {"id": body["id"]}})


def serve_client(conn):
    reader = conn.makefile("rb")
    line = reader.readline()
    if not line:
        conn.close()
        return
    request = json.loads(line)
    with lock:
        queries = {
            "Workspaces": lambda: list(workspaces.values()),
            "Windows": lambda: list(windows.values()),
            "Outputs": lambda: outputs,
            "FocusedWindow": lambda: next((w for w in windows.values() if w.get("is_focused")), None),
        }
        if isinstance(request, str) and request in queries:
            reply = {"Ok": {request: queries[request]()}}
            conn.sendall((json.dumps(reply) + "\n").encode())
            conn.close()
            return
    conn.sendall(b'{"Ok":"Handled"}\n')
    with lock:
        if request == "EventStream":
            for event in (
                {"WorkspacesChanged": {"workspaces": list(workspaces.values())}},
                {"WindowsChanged": {"windows": list(windows.values())}},
            ):
                conn.sendall((json.dumps(event) + "\n").encode())
            streams.append(conn)
            return  # keep the connection open; niri stops reading here
        with open(log_path, "a") as log:
            log.write(json.dumps(request, sort_keys=True) + "\n")
        if "Action" in request:
            handle_action(request["Action"])
    conn.close()


def control():
    # O_RDWR keeps the FIFO open between writers (no EOF after each echo).
    fd = os.open(fifo_path, os.O_RDWR)
    with os.fdopen(fd, "rb") as fifo:
        for line in fifo:
            line = line.strip()
            if line:
                with lock:
                    emit(json.loads(line))


threading.Thread(target=control, daemon=True).start()
server = socket.socket(socket.AF_UNIX)
server.bind(sock_path)
server.listen()
while True:
    conn, _ = server.accept()
    threading.Thread(target=serve_client, args=(conn,), daemon=True).start()
