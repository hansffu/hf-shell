import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Bluetooth status; the number of connected devices below the icon. Click
// toggles the bluetooth panel on this output.
BarButton {
    id: button

    required property string output
    readonly property string label: BluetoothStatus.powered && BluetoothStatus.connectedCount > 0 ? String(BluetoothStatus.connectedCount) : ""

    active: PanelState.isOpen("bluetooth", output)
    tooltip: BluetoothStatus.tooltip
    onClicked: PanelState.toggle("bluetooth", output)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name, iconLoaded: icon.loaded, fallbackShown: icon.fallbackShown, label: label });
    }

    Column {
        spacing: 1

        SymbolicIcon {
            id: icon

            anchors.horizontalCenter: parent.horizontalCenter
            name: BluetoothStatus.icon
            color: button.foreground
            fallback: "BT"
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: button.label !== ""
            text: button.label
            color: button.foreground
            font.pixelSize: Theme.fontSize - 2
        }
    }
}
