import QtQuick
import Quickshell
import qs.theme

// Hours over minutes. SystemClock wakes once per minute; no polling.
Text {
    SystemClock {
        id: clock

        precision: SystemClock.Minutes
    }

    text: Qt.formatDateTime(clock.date, "HH\nmm")
    color: Theme.fg
    font.pixelSize: Theme.fontSize
    horizontalAlignment: Text.AlignHCenter
    lineHeight: 0.9
}
