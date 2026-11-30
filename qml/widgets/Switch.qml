import QtQuick
import qs.theme

// On/off switch (panel kit control). `checked` is the state to show; a
// click emits toggled() and the owner changes the state it reflects.
// Disabled (enabled: false) it is dimmed and ignores clicks.
Item {
    id: root

    property bool checked: false

    signal toggled

    implicitWidth: 32
    implicitHeight: 18
    opacity: enabled ? 1 : 0.45

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: root.checked ? Theme.primary : Theme.border

        Rectangle {
            width: parent.height - 4
            height: width
            radius: width / 2
            y: 2
            x: root.checked ? parent.width - width - 2 : 2
            color: root.checked ? Theme.accentText : Theme.fg

            Behavior on x {
                NumberAnimation {
                    duration: 120
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: root.enabled
        cursorShape: Qt.PointingHandCursor
        onClicked: root.toggled()
    }
}
