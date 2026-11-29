import QtQuick
import Quickshell
import qs.services
import qs.theme

// Hours over minutes; click toggles the calendar panel on this output.
// SystemClock wakes once per minute; no polling.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("clock", output)
    onClicked: PanelState.toggle("clock", output)

    SystemClock {
        id: clock

        precision: SystemClock.Minutes
    }

    Text {
        text: Qt.formatDateTime(clock.date, "HH\nmm")
        color: button.foreground
        font.pixelSize: Theme.fontSize
        horizontalAlignment: Text.AlignHCenter
        lineHeight: 0.9
    }
}
