pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Networking

// Network state for the bar button and its panel (Quickshell.Networking:
// NetworkManager over D-Bus). Quickshell picks its backend once when the UI
// starts: without NetworkManager then, `available` stays false for this UI
// instance.
Singleton {
    id: root

    readonly property bool available: Networking.backend === NetworkBackendType.NetworkManager
    readonly property var devices: available ? Networking.devices.values : []
    readonly property var wifiDevices: devices.filter(device => device.type === DeviceType.Wifi)
    // The Wi-Fi device shown: a connected one, else the first.
    readonly property var wifi: wifiDevices.find(device => device.connected) ?? wifiDevices[0] ?? null
    readonly property var wired: devices.find(device => device.type === DeviceType.Wired && device.connected) ?? null
    readonly property bool wifiEnabled: Networking.wifiEnabled
    readonly property bool wifiHardwareEnabled: Networking.wifiHardwareEnabled
    // Visible networks of the Wi-Fi device: connected first, then by signal,
    // then by name. Reading each network's properties here makes the order
    // follow them.
    readonly property var networks: (wifi?.networks.values ?? []).slice().sort((a, b) => {
        if (a.connected !== b.connected)
            return a.connected ? -1 : 1;
        if (a.signalStrength !== b.signalStrength)
            return b.signalStrength - a.signalStrength;
        return a.name.localeCompare(b.name);
    })
    readonly property var activeNetwork: networks.find(network => network.connected) ?? null

    readonly property string status: {
        if (!available)
            return "Network status unavailable";
        if (activeNetwork)
            return activeNetwork.name;
        if (wired)
            return "Ethernet: " + wired.name;
        if (!wifi)
            return "Wi-Fi unavailable";
        if (!wifiHardwareEnabled)
            return "Wi-Fi disabled by hardware switch";
        if (!wifiEnabled)
            return "Wi-Fi disabled";
        return "Not connected";
    }
    readonly property string icon: {
        if (!available)
            return "network-wireless-symbolic";
        if (activeNetwork)
            return "network-wireless-signal-" + strengthName(activeNetwork.signalStrength) + "-symbolic";
        if (wired)
            return "network-wired-symbolic";
        return "network-wireless-offline-symbolic";
    }

    // Scan only while the network panel is the open one (not while its
    // content is still fading out after a switch).
    readonly property bool scanWanted: PanelState.current?.name === "network"

    Binding {
        target: root.wifi
        property: "scannerEnabled"
        value: root.scanWanted
        when: root.wifi !== null
    }

    function setWifiEnabled(on: bool): void {
        Networking.wifiEnabled = on;
    }

    // Can the panel connect to it: saved, open, or a PSK network (asks for
    // the password); enterprise, WEP and unknown types go to the settings app.
    function canConnect(network: var): bool {
        return network.known || isOpen(network) || isPsk(network);
    }

    // Security types Quickshell's connectWithPsk() supports (v0.3.0 docs).
    function isPsk(network: var): bool {
        return [WifiSecurityType.WpaPsk, WifiSecurityType.Wpa2Psk, WifiSecurityType.Sae].includes(network.security);
    }

    function isOpen(network: var): bool {
        return network.security === WifiSecurityType.Open || network.security === WifiSecurityType.Owe;
    }

    function strengthName(strength: real): string {
        if (strength >= 0.8)
            return "excellent";
        if (strength >= 0.6)
            return "good";
        if (strength >= 0.4)
            return "ok";
        if (strength >= 0.2)
            return "weak";
        return "none";
    }

    function securityName(network: var): string {
        return WifiSecurityType.toString(network.security);
    }

    // For `ui inspect`.
    function inspect(): var {
        return {
            available: available,
            status: status,
            icon: icon,
            wifiDevice: wifi?.name ?? null,
            wired: wired?.name ?? null,
            wifiEnabled: wifiEnabled,
            wifiHardwareEnabled: wifiHardwareEnabled,
            scanning: wifi?.scannerEnabled ?? false,
            networks: networks.map(network => ({
                        name: network.name,
                        strength: Math.round(network.signalStrength * 100),
                        security: securityName(network),
                        known: network.known,
                        connected: network.connected
                    }))
        };
    }
}
