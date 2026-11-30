import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Bluetooth
import qs.services
import qs.theme
import qs.widgets

// Bluetooth panel (Quickshell.Bluetooth): adapter state, power switch, a
// Bluetooth manager launcher and the paired devices with connect/disconnect.
// Connected headsets get a profile dropdown (PipeWire device profiles from
// the backend, matched by BlueZ address).
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    // Shown when no Bluetooth manager could be started.
    property string launchError: ""
    // This opening is the open panel (not one fading out).
    readonly property bool live: PanelState.content === root

    readonly property string emptyText: {
        if (!BluetoothStatus.available)
            return "Bluetooth is not available";
        if (BluetoothStatus.blocked)
            return "Bluetooth is blocked (rfkill)";
        if (!BluetoothStatus.powered)
            return "Bluetooth is powered off";
        if (BluetoothStatus.paired.length === 0)
            return "No paired devices";
        return "";
    }

    title: "Bluetooth"
    subtitle: BluetoothStatus.subtitle

    function rowStatus(device: var): string {
        if (device.state === BluetoothDeviceState.Connecting)
            return "Connecting…";
        if (device.state === BluetoothDeviceState.Disconnecting)
            return "Disconnecting…";
        if (!device.connected)
            return "Disconnected";
        return device.batteryAvailable ? "Connected, " + Math.round(device.battery * 100) + "% battery" : "Connected";
    }

    // The first installed Bluetooth manager (as the AGS shell looked for
    // it); the panel closes once the launch is requested (execDetached gives
    // no confirmation that the app started).
    function openManager(): void {
        launchError = "";
        const gen = PanelState.current?.gen ?? -1;
        AppLauncher.launch([["blueman-manager"], ["overskride"], ["blueberry"], ["gnome-control-center", "bluetooth"], ["systemsettings", "kcm_bluetooth"]], "Bluetooth manager", error => {
            if (!root.live)
                return;
            if (error)
                root.launchError = error;
            else
                PanelState.dismiss(gen);
        });
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const rows = [];
        for (let i = 0; i < devices.count; i++) {
            const row = devices.itemAt(i);
            if (row && row.visible)
                rows.push({
                    name: BluetoothStatus.displayName(row.modelData),
                    status: rowStatus(row.modelData),
                    action: row.actionText,
                    button: center(row.button),
                    profile: row.modelData.connected ? Object.assign(row.profileSelect.inspect(), {
                        target: center(row.profileSelect),
                        optionTargets: row.profileSelect.open ? row.profileSelect.options.map((_, i) => center(row.profileSelect.optionItem(i))) : []
                    }) : null
                });
        }
        return {
            subtitle: subtitle,
            count: count.visible ? count.text : null,
            power: { checked: power.checked, enabled: power.enabled },
            empty: emptyText || null,
            rows: rows,
            launchError: launchError || null,
            targets: { power: center(power), manager: center(manager) }
        };
    }

    RowLayout {
        Layout.preferredWidth: 296
        spacing: 10

        Text {
            id: count

            Layout.fillWidth: true
            visible: BluetoothStatus.available
            text: BluetoothStatus.connectedLabel(BluetoothStatus.connectedCount)
            color: Theme.muted
            font.pixelSize: Theme.fontSize
        }

        Item {
            visible: !count.visible
            Layout.fillWidth: true
        }

        Text {
            text: "Power"
            color: Theme.fg
            font.pixelSize: Theme.fontSize
        }

        Switch {
            id: power

            checked: BluetoothStatus.powered
            enabled: BluetoothStatus.available && !BluetoothStatus.blocked
            onToggled: BluetoothStatus.setPowered(!BluetoothStatus.powered)
        }

        Button {
            id: manager

            icon: "preferences-system-symbolic"
            iconFallback: "Manager"
            onClicked: root.openManager()
        }
    }

    Text {
        visible: root.launchError !== ""
        Layout.preferredWidth: 296
        text: root.launchError
        color: Theme.danger
        font.pixelSize: Theme.fontSize
        horizontalAlignment: Text.AlignRight
        wrapMode: Text.Wrap
    }

    PanelSection {
        Layout.preferredWidth: 296
        title: "Devices"

        EmptyState {
            visible: root.emptyText !== ""
            icon: BluetoothStatus.available ? "bluetooth-disabled-symbolic" : "dialog-warning-symbolic"
            text: root.emptyText
        }

        Repeater {
            id: devices

            // The device objects themselves, so updates keep their rows.
            model: ScriptModel {
                values: root.emptyText === "" ? BluetoothStatus.paired : []
            }

            delegate: ColumnLayout {
                id: row

                required property var modelData
                property alias button: action
                property alias profileSelect: profiles
                readonly property string actionText: modelData.connected ? "Disconnect" : "Connect"
                // Quickshell sets Connecting/Disconnecting as it sends the
                // request and restores the state (logging the error) when it
                // fails, so the state alone keeps it to one request at a time.
                readonly property bool changing: modelData.state === BluetoothDeviceState.Connecting || modelData.state === BluetoothDeviceState.Disconnecting
                // Its PipeWire device (backend: matched by BlueZ address).
                readonly property var audioDevice: modelData.connected ? AudioStatus.bluetoothDevice(modelData.address) : null
                readonly property var headsetProfiles: audioDevice?.headset_profiles ?? []

                function run(): void {
                    if (changing)
                        return;
                    if (modelData.connected)
                        modelData.disconnect();
                    else
                        modelData.connect();
                }

                Layout.fillWidth: true
                spacing: 4

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    spacing: 10

                    SymbolicIcon {
                        name: row.modelData.connected ? "bluetooth-active-symbolic" : "bluetooth-symbolic"
                        fallback: "BT"
                        color: row.modelData.connected ? Theme.primary : Theme.muted
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            Layout.fillWidth: true
                            text: BluetoothStatus.displayName(row.modelData)
                            color: Theme.fg
                            font.pixelSize: Theme.fontSize
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.rowStatus(row.modelData)
                            color: row.modelData.connected ? Theme.primary : Theme.muted
                            font.pixelSize: Theme.fontSize - 1
                            elide: Text.ElideRight
                        }
                    }

                    Button {
                        id: action

                        text: row.actionText
                        accent: text === "Connect"
                        enabled: !row.changing
                        onClicked: row.run()
                    }
                }

                // Headset profile (AGS): connected devices only; disabled
                // without a PipeWire device or headset profiles.
                ColumnLayout {
                    visible: row.modelData.connected
                    Layout.fillWidth: true
                    Layout.leftMargin: 26
                    spacing: 4

                    Text {
                        text: "Headset profile"
                        color: Theme.muted
                        font.pixelSize: Theme.fontSize - 1
                    }

                    // Keyed by device and profile (see SoundPanel);
                    // unavailable profiles are shown disabled.
                    Select {
                        id: profiles

                        Layout.fillWidth: true
                        enabled: row.headsetProfiles.length > 0
                        model: row.headsetProfiles.map(profile => ({ key: row.audioDevice.id + ":" + profile.index, label: profile.label, enabled: profile.available }))
                        currentKey: row.audioDevice ? row.audioDevice.id + ":" + row.audioDevice.active : null
                        placeholder: row.audioDevice ? "No headset profiles" : "No audio profile"
                        onActivated: key => AudioStatus.setProfileByKey(key)
                    }
                }
            }
        }
    }
}
