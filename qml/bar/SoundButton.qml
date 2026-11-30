import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Output volume (AudioStatus): speaker icon (muted when muted) and percent;
// tooltip "Volume NN%" / "Muted NN%". The wheel changes the volume by 5 %;
// a click toggles the sound panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("sound", output)
    tooltip: AudioStatus.tooltip
    scrollable: true
    onClicked: PanelState.toggle("sound", output)
    onScrolled: steps => AudioStatus.setVolume(AudioStatus.sink, AudioStatus.volume + 0.05 * steps)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name, iconLoaded: icon.loaded, fallbackShown: icon.fallbackShown, label: label.visible ? label.text : "" });
    }

    Column {
        spacing: 1

        SymbolicIcon {
            id: icon

            anchors.horizontalCenter: parent.horizontalCenter
            name: AudioStatus.icon
            color: button.foreground
            fallback: "VOL"
        }

        Text {
            id: label

            anchors.horizontalCenter: parent.horizontalCenter
            visible: AudioStatus.sink !== null
            text: AudioStatus.percent + "%"
            color: button.active ? button.foreground : Theme.muted
            font.pixelSize: Theme.fontSize - 2
        }
    }
}
