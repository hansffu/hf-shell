import QtQuick
import qs.theme

// Icon button that shows an on/off state (panel kit control), e.g. mute.
// `checked` is the state to show; a click emits clicked() and the owner
// changes the state it reflects. Checked, it is tinted with `checkedColor`
// (danger by default: the "muted" look).
Rectangle {
    id: root

    property bool checked: false
    property string icon: ""
    property string checkedIcon: icon
    property string iconFallback: ""
    property color checkedColor: Theme.danger
    readonly property color foreground: !enabled ? Theme.muted : checked ? checkedColor : Theme.fg

    signal clicked

    implicitWidth: 30
    implicitHeight: 26
    radius: 6
    color: checked ? Theme.withAlpha(checkedColor, mouse.containsMouse ? 0.24 : 0.16) : mouse.containsMouse && enabled ? Theme.surfaceHover : "transparent"
    border.width: 1
    border.color: checked && enabled ? checkedColor : Theme.border
    opacity: enabled ? 1 : 0.6

    SymbolicIcon {
        anchors.centerIn: parent
        name: root.checked ? root.checkedIcon : root.icon
        fallback: root.iconFallback
        size: 14
        color: root.foreground
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
