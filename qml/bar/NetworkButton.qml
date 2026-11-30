import QtQuick
import qs.services
import qs.widgets

// Network status (placeholder until the backend network service lands).
// Click toggles the network panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("network", output)
    tooltip: "Network status unavailable"
    onClicked: PanelState.toggle("network", output)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name, iconLoaded: icon.loaded, fallbackShown: icon.fallbackShown });
    }

    SymbolicIcon {
        id: icon

        name: "network-wireless-symbolic"
        color: button.foreground
        fallback: "NET"
    }
}
