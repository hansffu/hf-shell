import QtQuick
import qs.services
import qs.theme

// Demo of backend-owned state: the value lives in Rust (src/services/counter.rs).
// Clicking only sends an event; the label updates when the backend pushes
// `state.counter`. Remove together with the counter service.
BarButton {
    opacity: Backend.connected ? 1 : 0.4
    onClicked: Backend.notify("counter.increment", null)

    Text {
        text: Backend.counter
        color: Theme.primary
        font.pixelSize: Theme.fontSize
    }
}
