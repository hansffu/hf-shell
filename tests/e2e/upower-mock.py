#!/usr/bin/env python3
"""Drive the mocked UPower (python-dbusmock's upower template) on the e2e
session's private system bus. Quickshell.Services.UPower reads the display
device (the composite battery).

    upower-mock.py ping                  succeed once the mock is on the bus
    upower-mock.py display PERCENT STATE TO_EMPTY TO_FULL [PRESENT [ICON]]
                                         configure the display device as a
                                         battery; STATE: charging,
                                         discharging, full; times in seconds
    upower-mock.py set NAME VALUE        update one display-device property
                                         (PropertiesChanged); VALUE is JSON,
                                         or u:N for an unsigned int
"""
import json
import os
import sys

import dbus

BUS_NAME = "org.freedesktop.UPower"
MOCK_IFACE = "org.freedesktop.DBus.Mock"
DISPLAY = "/org/freedesktop/UPower/devices/DisplayDevice"
DEVICE_IFACE = "org.freedesktop.UPower.Device"
BATTERY = 2
STATES = {"charging": 1, "discharging": 2, "full": 4}


def value(text: str):
    if text.startswith("u:"):
        return dbus.UInt32(int(text[2:]))
    v = json.loads(text)
    if isinstance(v, bool):
        return dbus.Boolean(v)
    if isinstance(v, int):
        return dbus.Int64(v)
    if isinstance(v, float):
        return dbus.Double(v)
    return v


def main() -> int:
    bus = dbus.bus.BusConnection(os.environ["DBUS_SYSTEM_BUS_ADDRESS"])
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "ping":
        return 0 if bus.name_has_owner(BUS_NAME) else 1
    mock = dbus.Interface(bus.get_object(BUS_NAME, "/org/freedesktop/UPower"), MOCK_IFACE)
    if cmd == "display":
        percent, state, to_empty, to_full = float(args[0]), STATES[args[1]], int(args[2]), int(args[3])
        present = args[4] != "false" if len(args) > 4 else True
        icon = args[5] if len(args) > 5 else "battery-good-symbolic"
        # type, state, percentage, energy, energy_full, energy_rate,
        # time_to_empty, time_to_full, is_present, icon_name, warning_level
        mock.SetupDisplayDevice(BATTERY, state, percent, percent / 2, 50.0, 10.0, to_empty, to_full, present, icon, 1)
    elif cmd == "set":
        mock.SetDeviceProperties(DISPLAY, {args[0]: value(args[1])})
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
