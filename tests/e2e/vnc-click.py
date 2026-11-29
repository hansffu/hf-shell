"""Left-click at points through wayvnc (the e2e "mouse").

Usage: vnc-click.py SOCKET X Y [X Y ...]   (physical pixels of the output)
       vnc-click.py --hover SECONDS SOCKET X Y   (move there, stay, no click)

Headless sway has no input devices. One-shot tools (wlrctl) create a virtual
pointer, click and destroy it before the client has bound wl_pointer, so
clicks never arrive. wayvnc creates a virtual pointer per VNC client that
lives as long as the connection, so this minimal RFB client (no auth,
stdlib only) connects, waits for clients to bind the pointer, then clicks.
"""

import socket
import struct
import sys
import time


def main() -> None:
    args = sys.argv[1:]
    hover = None
    if args[:1] == ["--hover"]:
        hover = float(args[1])
        args = args[2:]
    path = args[0]
    coords = [int(c) for c in args[1:]]
    if not coords or len(coords) % 2:
        sys.exit("usage: vnc-click.py SOCKET X Y [X Y ...]")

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

    def pointer(buttons: int, x: int, y: int) -> None:
        s.sendall(struct.pack(">BBHH", 5, buttons, x, y))

    time.sleep(0.3)  # let clients see the new pointer capability
    if hover is not None:
        pointer(0, coords[0], coords[1])
        time.sleep(hover)
        s.close()
        return
    for x, y in zip(coords[::2], coords[1::2]):
        pointer(0, x, y)
        time.sleep(0.1)
        pointer(1, x, y)
        time.sleep(0.05)
        pointer(0, x, y)
        time.sleep(0.2)
    s.close()


main()
