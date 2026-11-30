#!/usr/bin/env python3
"""A tray item for the e2e session's private session bus: python-dbusmock
serves org.kde.StatusNotifierItem plus a com.canonical.dbusmenu menu; this
script fills them in and registers the item with Quickshell's watcher.

    sni-mock.py N ping       succeed once mock N is on the bus
    sni-mock.py N setup      add item N's properties, methods and menu
    sni-mock.py N register   register item N with StatusNotifierWatcher

Item 1 is "HF Tray Test", item 2 "Another App" (bus names
org.kde.StatusNotifierItem-hf-N).

Menu: Open window, separator, More › (Nested action, Unavailable
(disabled)), Quit. Calls (Activate, Event, ...) land in the mock's log.
"""
import sys

import dbus

NUMBER = sys.argv[1]
NAME = f"org.kde.StatusNotifierItem-hf-{NUMBER}"
TITLE = {"1": "HF Tray Test", "2": "Another App"}[NUMBER]
ITEM = "/StatusNotifierItem"
MENU = "/MenuBar"
SNI = "org.kde.StatusNotifierItem"
DBUSMENU = "com.canonical.dbusmenu"
MOCK = "org.freedesktop.DBus.Mock"

# The menu tree (id, properties, children), rebuilt inside the mock.
TREE = """
def node(i, props, children=()):
    return (i, props, list(children))
tree = node(0, {'children-display': 'submenu'}, [
    node(1, {'label': 'Open window'}),
    node(2, {'type': 'separator'}),
    node(3, {'label': 'More', 'children-display': 'submenu'}, [
        node(4, {'label': 'Nested action'}),
        node(5, {'label': 'Unavailable', 'enabled': False}),
    ]),
    node(6, {'label': 'Quit'}),
])
def find(n, i):
    if n[0] == i:
        return n
    for c in n[2]:
        f = find(c, i)
        if f:
            return f
    return None
def wire(n):
    return dbus.Struct((dbus.Int32(n[0]), dbus.Dictionary(n[1], signature='sv'),
                        dbus.Array([dbus.Struct(wire(c), variant_level=1) for c in n[2]], signature='v')),
                       signature='ia{sv}av')
"""


def tree_code(body: str) -> str:
    """Mock method code with TREE's helpers in one namespace (dbusmock
    exec()s with separate locals, so the helpers couldn't see each other)."""
    return f"ns = {{'dbus': dbus}}\nexec({TREE!r}, ns)\nglobals().update(ns)\n{body}"


def bus():
    return dbus.SessionBus()


def main() -> None:
    cmd = sys.argv[2]
    if cmd == "ping":
        bus().get_object(NAME, ITEM).Introspect(dbus_interface="org.freedesktop.DBus.Introspectable")
    elif cmd == "setup":
        mock = dbus.Interface(bus().get_object(NAME, ITEM), MOCK)
        mock.AddProperties(SNI, {
            "Category": "ApplicationStatus",
            "Id": f"hf-tray-test-{NUMBER}",
            "Title": TITLE,
            "Status": "Active",
            "IconName": "hf-test-app",
            "IconThemePath": "",
            "IconPixmap": dbus.Array([], signature="(iiay)"),
            "OverlayIconName": "",
            "AttentionIconName": "",
            "ToolTip": dbus.Struct(("", dbus.Array([], signature="(iiay)"), TITLE, ""), signature="sa(iiay)ss"),
            "ItemIsMenu": False,
            "Menu": dbus.ObjectPath(MENU),
        })
        mock.AddMethods(SNI, [
            ("Activate", "ii", "", ""),
            ("SecondaryActivate", "ii", "", ""),
            ("ContextMenu", "ii", "", ""),
            ("Scroll", "is", "", ""),
        ])
        mock.AddObject(MENU, DBUSMENU, {
            "Version": dbus.UInt32(3),
            "Status": "normal",
            "TextDirection": "ltr",
            "IconThemePath": dbus.Array([], signature="s"),
        }, [
            ("GetLayout", "iias", "u(ia{sv}av)",
             tree_code("n = find(tree, args[0]) or tree\nret = (dbus.UInt32(1), wire(n))")),
            ("GetGroupProperties", "aias", "a(ia{sv})",
             tree_code("ret = [dbus.Struct((dbus.Int32(i), dbus.Dictionary(find(tree, i)[1], signature='sv')), signature='ia{sv}') for i in args[0] if find(tree, i)]")),
            ("GetProperty", "is", "v", "ret = ''"),
            ("Event", "isvu", "", ""),
            ("EventGroup", "a(isvu)", "ai", "ret = dbus.Array([], signature='i')"),
            ("AboutToShow", "i", "b", "ret = False"),
            ("AboutToShowGroup", "ai", "aiai", "ret = (dbus.Array([], signature='i'), dbus.Array([], signature='i'))"),
        ])
    elif cmd == "register":
        watcher = bus().get_object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
        watcher.RegisterStatusNotifierItem(NAME, dbus_interface="org.kde.StatusNotifierWatcher")
    else:
        sys.exit(f"unknown command {cmd}")


main()
