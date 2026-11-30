"""Left-click at points through wayvnc (the e2e "mouse").

Usage: vnc-click.py SOCKET X Y [X Y ...]   (physical pixels of the output)
       vnc-click.py --hover SECONDS SOCKET X Y   (move there, stay, no click)
       vnc-click.py --scroll up|down SOCKET X Y  (one wheel step there)
       vnc-click.py --drag SOCKET X1 Y1 X2 Y2    (press, move, release)
       vnc-click.py --right SOCKET X Y           (right click)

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
    hover = scroll = None
    drag = False
    button = 1
    if args[:1] == ["--right"]:
        button = 4  # RFB button 3
        args = args[1:]
    elif args[:1] == ["--hover"]:
        hover = float(args[1])
        args = args[2:]
    elif args[:1] == ["--scroll"]:
        scroll = {"up": 8, "down": 16}[args[1]]  # RFB buttons 4 / 5
        args = args[2:]
    elif args[:1] == ["--drag"]:
        drag = True
        args = args[1:]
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

    time.sleep(0.1)  # let clients see the new pointer capability
    if hover is not None:
        pointer(0, coords[0], coords[1])
        time.sleep(hover)
        s.close()
        return
    if scroll is not None:
        pointer(0, coords[0], coords[1])
        time.sleep(0.1)
        pointer(scroll, coords[0], coords[1])
        time.sleep(0.05)
        pointer(0, coords[0], coords[1])
        time.sleep(0.05)
        s.close()
        return
    if drag:
        (x1, y1), (x2, y2) = coords[0:2], coords[2:4]
        pointer(0, x1, y1)
        time.sleep(0.1)
        pointer(1, x1, y1)
        time.sleep(0.05)
        for i in range(1, 11):
            pointer(1, x1 + (x2 - x1) * i // 10, y1 + (y2 - y1) * i // 10)
            time.sleep(0.02)
        pointer(0, x2, y2)
        time.sleep(0.05)
        s.close()
        return
    for x, y in zip(coords[::2], coords[1::2]):
        pointer(0, x, y)
        time.sleep(0.1)
        pointer(button, x, y)
        time.sleep(0.05)
        pointer(0, x, y)
        time.sleep(0.05)
    s.close()


main()
