import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Screen toolkit: a click toggles its panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("screen", output)
    tooltip: "Screen toolkit"
    onClicked: PanelState.toggle("screen", output)

    function inspect(): var {
        return geometry();
    }

    SymbolicIcon {
        name: "applets-screenshooter-symbolic"
        fallback: "SCR"
        size: 16
        color: button.foreground
    }
}
