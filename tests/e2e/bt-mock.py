#!/usr/bin/env python3
"""Drive the mocked BlueZ (python-dbusmock's bluez5 template) on the e2e
session's private system bus.

    bt-mock.py ping                       succeed once the mock is on the bus
    bt-mock.py adapter NAME ALIAS         add an adapter (prints its path)
    bt-mock.py device ADAPTER ADDR ALIAS  add a device (prints its path)
    bt-mock.py pair ADAPTER ADDR          mark a device paired
    bt-mock.py connect ADAPTER ADDR       mark a device connected
    bt-mock.py battery PATH PERCENT       give a device a Battery1 interface
    bt-mock.py set PATH IFACE NAME VALUE  update a property (PropertiesChanged);
                                          VALUE is JSON, or y:N for a byte
"""
import json
import os
import sys

import dbus

BUS_NAME = "org.bluez"
MOCK_IFACE = "org.freedesktop.DBus.Mock"
BLUEZ_MOCK_IFACE = "org.bluez.Mock"
BATTERY_IFACE = "org.bluez.Battery1"
DEVICE_IFACE = "org.bluez.Device1"
ADAPTER_IFACE = "org.bluez.Adapter1"
# The template's Device1.Connect/Disconnect check Python attributes that its
# Mock PairDevice/ConnectDevice don't update: copy them from the properties.
SYNC = (
    f"self.connected = bool(self.props['{DEVICE_IFACE}']['Connected'])\n"
    f"self.paired = bool(self.props['{DEVICE_IFACE}']['Paired'])\n"
)


def device_path(adapter: str, address: str) -> str:
    return f"/org/bluez/{adapter}/dev_" + address.replace(":", "_").upper()


def sync(bus, path: str) -> None:
    dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).HfSync()


def main() -> int:
    bus = dbus.bus.BusConnection(os.environ["DBUS_SYSTEM_BUS_ADDRESS"])
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "ping":
        return 0 if bus.name_has_owner(BUS_NAME) else 1
    bluez = dbus.Interface(bus.get_object(BUS_NAME, "/"), BLUEZ_MOCK_IFACE)
    if cmd == "adapter":
        path = bluez.AddAdapter(*args)
        # BlueZ >= 5.66; Quickshell reads "off-blocked" as Blocked (rfkill).
        dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).AddProperty(ADAPTER_IFACE, "PowerState", "on")
        print(json.dumps(str(path)))
    elif cmd == "device":
        path = bluez.AddDevice(*args)
        dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).AddMethod(MOCK_IFACE, "HfSync", "", "", SYNC)
        print(json.dumps(str(path)))
    elif cmd == "pair":
        bluez.PairDevice(*args)
        sync(bus, device_path(*args))
    elif cmd == "connect":
        bluez.ConnectDevice(*args)
        sync(bus, device_path(*args))
    elif cmd == "battery":
        path, percent = args
        props = {"Percentage": dbus.Byte(int(percent))}
        dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).AddProperties(BATTERY_IFACE, props)
        root = dbus.Interface(bus.get_object(BUS_NAME, "/"), MOCK_IFACE)
        root.EmitSignal(
            "org.freedesktop.DBus.ObjectManager", "InterfacesAdded", "oa{sa{sv}}",
            [dbus.ObjectPath(path), {BATTERY_IFACE: props}],
        )
    elif cmd == "set":
        path, iface, name, value = args
        typed = dbus.Byte(int(value[2:])) if value.startswith("y:") else json.loads(value)
        dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).UpdateProperties(iface, {name: typed})
        if iface == DEVICE_IFACE:
            sync(bus, path)
    else:
        print(f"unknown command {cmd}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
