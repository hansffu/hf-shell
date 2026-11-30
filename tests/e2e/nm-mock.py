#!/usr/bin/env python3
"""Drive the mocked NetworkManager (python-dbusmock's networkmanager
template) on the e2e session's private system bus.

    nm-mock.py METHOD [JSON-ARG...]   call org.freedesktop.NetworkManager.Mock
    nm-mock.py ping                   succeed once the mock is on the bus
    nm-mock.py extend                 add what Quickshell uses and the
                                      template lacks (see EXTRA_*)
    nm-mock.py wifi-device NAME IFACE STATE
    nm-mock.py ethernet-device NAME IFACE STATE
                                      template device + the properties
                                      Quickshell reads that it lacks
    nm-mock.py ap DEV NAME SSID BSSID FREQ STRENGTH RSN-FLAGS
                                      access point (prints its path)
    nm-mock.py save DEV NAME SSID [nosecret]
                                      saved Wi-Fi connection (prints path);
                                      nosecret: activating it fails with
                                      NO_SECRETS
    nm-mock.py activate DEV AP CONN   make CONN on AP the device's active
                                      connection (connected)
    nm-mock.py set PATH IFACE NAME VALUE
                                      update a property (PropertiesChanged);
                                      VALUE is JSON, u:N (uint32) or y:N (byte)

Arguments are JSON (strings quoted); dbus-python converts them with the
method's introspected signature. Prints the result as JSON.
"""
import json
import os
import sys

import dbus

BUS_NAME = "org.freedesktop.NetworkManager"
MANAGER = "/org/freedesktop/NetworkManager"
MOCK_IFACE = "org.freedesktop.DBus.Mock"
NM_IFACE = "org.freedesktop.NetworkManager"

# Gaps of dbusmock's template that Quickshell 0.3 hits.
# Wi-Fi passwords: only this dummy secret works. The mock keeps just a
# per-connection boolean (psk_ok) and lib.sh redacts PSKs from its call log,
# so a submitted value is never written anywhere.
TEST_PSK = "hftestsecret"
ACTIVE_IFACE = NM_IFACE + ".Connection.Active"
CSETTINGS_IFACE = NM_IFACE + ".Settings.Connection"
# A wrong password: the activation fails the way NetworkManager reports it,
# and as Quickshell 0.3 reads it: the device goes FAILED (120) with reason
# NO_SECRETS (7), then the active connection deactivates (4) with reason
# DEVICE_DISCONNECTED (3), and later goes away. The connection stays
# "activating" for a moment first, so a client has loaded it.
FAIL_ACTIVATION = (
    "    import threading\n"
    "    a = objects[active]\n"
    f"    a.Set('{ACTIVE_IFACE}', 'State', dbus.UInt32(1))\n"
    "    def fail(a=a, active=active, dev=args[1], nm=self):\n"
    "        d = objects[dev]\n"
    f"        old = d.Get('{NM_IFACE}.Device', 'State')\n"
    f"        d.Set('{NM_IFACE}.Device', 'State', dbus.UInt32(120))\n"
    f"        d.EmitSignal('{NM_IFACE}.Device', 'StateChanged', 'uuu', [dbus.UInt32(120), old, dbus.UInt32(7)])\n"
    f"        a.Set('{ACTIVE_IFACE}', 'State', dbus.UInt32(4))\n"
    f"        a.EmitSignal('{ACTIVE_IFACE}', 'StateChanged', 'uu', [dbus.UInt32(4), dbus.UInt32(3)])\n"
    "        threading.Timer(0.3, lambda: nm.RemoveActiveConnection(dev, active)).start()\n"
    "    threading.Timer(0.3, fail).start()\n"
)
# Settings.Connection.Update as Quickshell uses it (a partial map with the
# PSK); the template's Update needs a full one.
CONNECTION_UPDATE = (
    "psk = str(args[0].get('802-11-wireless-security', {}).get('psk', ''))\n"
    f"self.psk_ok = psk == '{TEST_PSK}'\n"
    f"self.EmitSignal('{CSETTINGS_IFACE}', 'Updated', '', [])\n"
)
ADD_AND_ACTIVATE = (
    "import dbus\n"
    "psk = str(args[0].get('802-11-wireless-security', {}).get('psk', ''))\n"
    "conn, active = self.add_and_activate_connection(self, args[0], args[1], args[2])\n"
    f"objects[conn].AddMethod('{CSETTINGS_IFACE}', 'Update', 'a{{sa{{sv}}}}', '', {CONNECTION_UPDATE!r})\n"
    "secured = '802-11-wireless-security' in objects[conn].settings\n"
    f"objects[conn].psk_ok = not secured or psk == '{TEST_PSK}'\n"
    "if not objects[conn].psk_ok:\n" + FAIL_ACTIVATION +
    "ret = (conn, active)\n"
)
ACTIVATE = (
    "import dbus\n"
    "active = self.activate_connection(self, args[0], args[1], args[2])\n"
    "if not getattr(objects[args[0]], 'psk_ok', True):\n" + FAIL_ACTIVATION +
    "ret = active\n"
)
# The template saves only PSK networks; teach it 802.1X (enterprise).
TEMPLATE_PATCH = (
    "import sys\n"
    "for m in list(sys.modules.values()):\n"
    "    if hasattr(m, 'NM80211ApSecurityFlags'):\n"
    "        m.NM80211ApSecurityFlags.NAME_MAP[0x200] = {'key-mgmt': 'wpa-eap'}\n"
)
EXTRA_METHODS = [
    (MANAGER, MOCK_IFACE, "HfPatchTemplate", "", "", TEMPLATE_PATCH),
    (MANAGER, NM_IFACE, "GetAllDevices", "", "ao", 'ret = [k for k in objects.keys() if "/Devices/" in k]'),
    (MANAGER, NM_IFACE, "AddAndActivateConnection", "a{sa{sv}}oo", "oo", ADD_AND_ACTIVATE),
    (MANAGER, NM_IFACE, "ActivateConnection", "ooo", "o", ACTIVATE),
]
DEVICE_IFACE = NM_IFACE + ".Device"
WIRELESS_IFACE = DEVICE_IFACE + ".Wireless"
AP_IFACE = NM_IFACE + ".AccessPoint"
DEVICE_PROPERTIES = {
    DEVICE_IFACE: {
        "HwAddress": dbus.String("11:22:33:44:55:66"),
        "Autoconnect": dbus.Boolean(True),
        "InterfaceFlags": dbus.UInt32(0),
    },
}
WIRELESS_PROPERTIES = {
    WIRELESS_IFACE: {
        "LastScan": dbus.Int64(1),
        "ActiveAccessPoint": dbus.ObjectPath("/"),
    },
}
DEVICE_DISCONNECT = (
    f"active = self.Get('{DEVICE_IFACE}', 'ActiveConnection')\n"
    f"if active != '/':\n"
    f"    objects['{MANAGER}'].RemoveActiveConnection(self.path, active)\n"
)
EXTRA_PROPERTIES = [
    (MANAGER, NM_IFACE, "ConnectivityCheckAvailable", dbus.Boolean(False)),
    (MANAGER, NM_IFACE, "ConnectivityCheckEnabled", dbus.Boolean(False)),
]


def main() -> int:
    bus = dbus.bus.BusConnection(os.environ["DBUS_SYSTEM_BUS_ADDRESS"])
    if sys.argv[1] == "ping":
        return 0 if bus.name_has_owner(BUS_NAME) else 1
    if sys.argv[1] == "extend":
        for path, iface, name, in_sig, out_sig, code in EXTRA_METHODS:
            dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).AddMethod(iface, name, in_sig, out_sig, code)
        for path, iface, name, value in EXTRA_PROPERTIES:
            dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE).AddProperty(iface, name, value)
        dbus.Interface(bus.get_object(BUS_NAME, MANAGER), MOCK_IFACE).HfPatchTemplate()
        return 0
    mock = dbus.Interface(bus.get_object(BUS_NAME, MANAGER), MOCK_IFACE)
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "ap":
        dev, name, ssid, bssid, freq, strength, rsn = args
        path = mock.AddAccessPoint(dev, name, ssid, bssid, 2, int(freq), 54000, int(strength), int(rsn))
        # The template copies the flags into WpaFlags too, and its
        # AddWiFiConnection only understands WpaFlags == KEY_MGMT_PSK: keep
        # just the key management there (RsnFlags keep the full set).
        if int(rsn):
            ap = dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE)
            ap.UpdateProperties(AP_IFACE, {"WpaFlags": dbus.UInt32(int(rsn) & 0x300)})
        print(json.dumps(str(path)))
        return 0
    if cmd == "save":
        dev, name, ssid = args[:3]
        path = mock.AddWiFiConnection(dev, name, ssid, "")
        conn = dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE)
        conn.AddMethod(CSETTINGS_IFACE, "Update", "a{sa{sv}}", "", CONNECTION_UPDATE)
        if args[3:] == ["nosecret"]:
            conn.AddMethod(MOCK_IFACE, "HfNoSecret", "", "", "self.psk_ok = False")
            conn.HfNoSecret()
        print(json.dumps(str(path)))
        return 0
    if cmd == "activate":
        dev, ap, conn = args
        active = mock.AddActiveConnection([dev], conn, ap, conn.rsplit("/", 1)[1], 2)
        mock.SetDeviceActive(dev, active)
        # Properties.Set (UpdateProperties can't wrap an object path).
        device = dbus.Interface(bus.get_object(BUS_NAME, dev), "org.freedesktop.DBus.Properties")
        device.Set(WIRELESS_IFACE, "ActiveAccessPoint", dbus.ObjectPath(ap, variant_level=1))
        print(json.dumps(str(active)))
        return 0
    if cmd == "set":
        path, iface, name, value = args
        if value.startswith("u:"):
            typed = dbus.UInt32(int(value[2:]))
        elif value.startswith("y:"):
            typed = dbus.Byte(int(value[2:]))
        else:
            typed = json.loads(value)
        obj = dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE)
        obj.UpdateProperties(iface, {name: typed})
        return 0
    if sys.argv[1] in ("wifi-device", "ethernet-device"):
        name, iface, state = sys.argv[2], sys.argv[3], int(sys.argv[4])
        add = mock.AddWiFiDevice if sys.argv[1] == "wifi-device" else mock.AddEthernetDevice
        path = add(name, iface, state)
        extra = dict(DEVICE_PROPERTIES)
        if sys.argv[1] == "wifi-device":
            extra.update(WIRELESS_PROPERTIES)
        device = dbus.Interface(bus.get_object(BUS_NAME, path), MOCK_IFACE)
        for prop_iface, props in extra.items():
            device.AddProperties(prop_iface, props)
        # Quickshell disconnects a network with Device.Disconnect().
        device.AddMethod(DEVICE_IFACE, "Disconnect", "", "", DEVICE_DISCONNECT)
        print(json.dumps(str(path)))
        return 0
    result = getattr(mock, sys.argv[1])(*[json.loads(a) for a in sys.argv[2:]])
    print(json.dumps(result if result is not None else None, default=str))
    return 0


if __name__ == "__main__":
    sys.exit(main())
