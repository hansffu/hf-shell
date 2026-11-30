import QtQuick
import qs.services
import qs.widgets

// Network status (NetworkStatus): icon by connection and signal, tooltip
// the status text. Click toggles the network panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("network", output)
    tooltip: NetworkStatus.status
    onClicked: PanelState.toggle("network", output)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name, iconLoaded: icon.loaded, fallbackShown: icon.fallbackShown });
    }

    SymbolicIcon {
        id: icon

        name: NetworkStatus.icon
        color: button.foreground
        fallback: "NET"
    }
}
