import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Shown while a screen recording runs: danger tint, elapsed time in the
// tooltip; a click stops (and saves) the recording.
BarButton {
    id: button

    visible: ScreenToolkit.recording
    tooltip: ScreenToolkit.stopTooltip
    color: hovered ? Theme.dangerBgHover : Theme.dangerBg
    onClicked: ScreenToolkit.stopRecording()

    function inspect(): var {
        return geometry();
    }

    SymbolicIcon {
        name: "media-playback-stop-symbolic"
        fallback: "■"
        size: 16
        color: Theme.danger
    }
}
