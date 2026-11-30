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
    // rfkill-blocked: Quickshell refuses to power it on.
    readonly property bool blocked: adapter?.state === BluetoothAdapterState.Blocked
    // Paired devices, by alias → name → address; reading each device's
    // properties here makes the bindings follow them.
    readonly property var paired: (adapter?.devices.values ?? []).filter(device => device.paired).sort((a, b) => sortKey(a).localeCompare(sortKey(b)))
    // Zero while off or blocked, even before BlueZ reports the devices gone.
    readonly property int connectedCount: powered && !blocked ? paired.filter(device => device.connected).length : 0

    readonly property string icon: powered ? "bluetooth-active-symbolic" : "bluetooth-disabled-symbolic"
    readonly property string tooltip: {
        if (!available)
            return "Bluetooth unavailable";
        if (blocked)
            return "Bluetooth blocked (rfkill)";
        return (powered ? "Bluetooth" : "Bluetooth disabled") + ": " + connectedLabel(connectedCount);
    }
    readonly property string subtitle: !available ? "Adapter unavailable" : blocked ? "Adapter blocked" : powered ? "Known devices" : "Adapter powered off"

    // What a device is called: its alias, else its advertised name, else
    // its address (BlueZ may report neither).
    function displayName(device: var): string {
        return device.name || device.deviceName || device.address;
    }

    function sortKey(device: var): string {
        return displayName(device).toLowerCase();
    }

    function setPowered(on: bool): void {
        if (adapter)
            adapter.enabled = on;
    }

    // For `ui inspect`.
    function inspect(): var {
        return {
            available: available,
            powered: powered,
            blocked: blocked,
            connected: connectedCount,
            devices: paired.map(device => ({
                        name: displayName(device),
                        address: device.address,
                        connected: device.connected,
                        state: BluetoothDeviceState.toString(device.state),
                        battery: device.batteryAvailable ? Math.round(device.battery * 100) : null
                    }))
        };
    }

    function connectedLabel(count: int): string {
        if (count === 0)
            return "No devices connected";
        return count === 1 ? "1 device connected" : count + " devices connected";
    }
}
