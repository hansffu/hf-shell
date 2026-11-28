import QtQuick
import qs.services
import qs.theme

// Demo of backend-owned state: the value lives in Rust (src/services/counter.rs).
// Clicking only sends an event; the label updates when the backend pushes
// `state.counter`. Remove together with the counter service.
Rectangle {
    id: button

    width: Theme.barWidth
    height: Theme.buttonHeight
    radius: Theme.radius
    color: mouse.containsMouse ? Theme.surfaceHover : "transparent"
    border.width: mouse.containsMouse ? 1 : 0
    border.color: Theme.border
    opacity: Backend.connected ? 1 : 0.4

    Text {
        anchors.centerIn: parent
        text: Backend.counter
        color: Theme.primary
        font.pixelSize: Theme.fontSize
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: Backend.notify("counter.increment", null)
    }
}
