import QtQuick
import QtQuick.Layouts
import qs.services
import qs.theme

// Bluetooth panel. The device list (rows, connect/disconnect, profiles)
// comes with the BlueZ test fixture; until then the section says what the
// adapter reports, and never claims "No paired devices" unless it has none.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    readonly property string devicesText: {
        if (!BluetoothStatus.available)
            return "Bluetooth is not available";
        if (!BluetoothStatus.powered)
            return "Bluetooth is powered off";
        const n = BluetoothStatus.paired.length;
        if (n === 0)
            return "No paired devices";
        return "Device list not implemented yet (" + n + " paired)";
    }

    title: "Bluetooth"
    subtitle: BluetoothStatus.subtitle

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        return { subtitle: subtitle, devices: devicesText, connected: BluetoothStatus.connectedCount };
    }

    Text {
        visible: BluetoothStatus.available
        text: BluetoothStatus.connectedLabel(BluetoothStatus.connectedCount)
        color: Theme.muted
        font.pixelSize: Theme.fontSize
    }

    PanelSection {
        Layout.preferredWidth: 296
        title: "Devices"

        EmptyState {
            icon: BluetoothStatus.available ? "bluetooth-disabled-symbolic" : "dialog-warning-symbolic"
            text: root.devicesText
        }
    }
}
