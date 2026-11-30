pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Bluetooth

// Bluetooth state for the bar button and its panel (Quickshell.Bluetooth,
// BlueZ over D-Bus). Without BlueZ there is no default adapter.
Singleton {
    id: root

    readonly property BluetoothAdapter adapter: Bluetooth.defaultAdapter
    readonly property bool available: adapter !== null
    readonly property bool powered: adapter?.enabled ?? false
    // Paired devices; reading each device's properties here makes the
    // bindings follow them.
    readonly property var paired: (adapter?.devices.values ?? []).filter(device => device.paired)
    readonly property int connectedCount: paired.filter(device => device.connected).length

    readonly property string icon: powered ? "bluetooth-active-symbolic" : "bluetooth-disabled-symbolic"
    readonly property string tooltip: {
        if (!available)
            return "Bluetooth unavailable";
        return (powered ? "Bluetooth" : "Bluetooth disabled") + ": " + connectedLabel(connectedCount);
    }
    readonly property string subtitle: !available ? "Adapter unavailable" : powered ? "Known devices" : "Adapter powered off"

    function connectedLabel(count: int): string {
        if (count === 0)
            return "No devices connected";
        return count === 1 ? "1 device connected" : count + " devices connected";
    }
}
