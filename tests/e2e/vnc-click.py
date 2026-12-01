"""The e2e "mouse": a pointer through wayvnc, kept for the whole run.

Usage: vnc-click.py SOCKET COMMANDS ACKS PARK_X PARK_Y

Headless sway has no input devices. One-shot tools (wlrctl) create a virtual
pointer, click and destroy it before the client has bound wl_pointer, so
clicks never arrive. wayvnc creates a virtual pointer per VNC client that
lives as long as the connection, so this minimal RFB client (no auth,
stdlib only) connects once, then reads one command per line from the
COMMANDS fifo and answers each with a line on the ACKS fifo ("ok" or
"error: ..."), once its events are sent. Coordinates are physical pixels of
the output. After every command but `move` the pointer is parked at
(PARK_X, PARK_Y), an empty spot, so nothing stays hovered.

  click X Y | right X Y | scroll up|down X Y | drag X1 Y1 X2 Y2
  move X Y (hover: stays there) | park
"""

import socket
import struct
import sys
import time


def connect(path: str) -> socket.socket:
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(5)
    s.connect(path)

    def recv(n: int) -> bytes:
        buf = b""
        while len(buf) < n:
            chunk = s.recv(n - len(buf))
            if not chunk:
                sys.exit("vnc-click: connection closed")
            buf += chunk
        return buf

    recv(12)  # ProtocolVersion
    s.sendall(b"RFB 003.008\n")
    types = recv(recv(1)[0])
    if 1 not in types:
        sys.exit(f"vnc-click: server requires authentication {list(types)}")
    s.sendall(b"\x01")  # security type None
    if struct.unpack(">I", recv(4))[0] != 0:
        sys.exit("vnc-click: security handshake failed")
    s.sendall(b"\x01")  # ClientInit: shared
    recv(4 + 16)  # ServerInit: size, pixel format
    recv(struct.unpack(">I", recv(4))[0])  # desktop name
    return s


def main() -> None:
    path, commands, acks = sys.argv[1:4]
    park = (int(sys.argv[4]), int(sys.argv[5]))
    s = connect(path)

    def pointer(buttons: int, x: int, y: int) -> None:
        s.sendall(struct.pack(">BBHH", 5, buttons, x, y))

    pointer(0, *park)
    time.sleep(0.1)  # let clients see the new pointer capability

    # The gaps keep the events in separate frames, like a real press (with
    # 20/10/10 ms, wheel steps and clicks got lost).
    def press(button: int, x: int, y: int) -> None:
        pointer(0, x, y)
        time.sleep(0.05)
        pointer(button, x, y)
        time.sleep(0.03)
        pointer(0, x, y)
        time.sleep(0.03)

    def run(words: list[str]) -> None:
        op, n = words[0], [int(w) for w in words[1:] if w.lstrip("-").isdigit()]
        if op == "click":
            press(1, *n)
        elif op == "right":
            press(4, *n)  # RFB button 3
        elif op == "scroll":
            press({"up": 8, "down": 16}[words[1]], *n)  # RFB buttons 4 / 5
        elif op == "drag":
            (x1, y1), (x2, y2) = n[0:2], n[2:4]
            pointer(0, x1, y1)
            time.sleep(0.05)
            pointer(1, x1, y1)
            time.sleep(0.03)
            for i in range(1, 11):
                pointer(1, x1 + (x2 - x1) * i // 10, y1 + (y2 - y1) * i // 10)
                time.sleep(0.02)
            pointer(0, x2, y2)
            time.sleep(0.03)
        elif op == "move":
            pointer(0, *n)
            return
        elif op != "park":
            raise ValueError(f"unknown command {op}")
        pointer(0, *park)

    with open(acks, "w", buffering=1) as ack, open(commands) as cmds:
        for line in cmds:
            try:
                run(line.split())
                ack.write("ok\n")
            except Exception as e:  # noqa: BLE001 (reported to the caller)
                ack.write(f"error: {e!r}\n")


main()
