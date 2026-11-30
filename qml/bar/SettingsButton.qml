import QtQuick
import qs.services
import qs.widgets

// Gear button: toggles the settings panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("settings", output)
    tooltip: "Settings"
    onClicked: PanelState.toggle("settings", output)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name });
    }

    SymbolicIcon {
        id: icon

        name: "emblem-system-symbolic"
        color: button.foreground
        fallback: "SET"
    }
}
