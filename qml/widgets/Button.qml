import QtQuick
import qs.theme

// Small outlined button (panel kit control): text and/or a symbolic icon.
// `accent` uses the primary colour (the main action of a row).
Rectangle {
    id: root

    property string text: ""
    property string icon: ""
    property string iconFallback: ""
    property bool accent: false
    readonly property color foreground: !enabled ? Theme.muted : accent ? Theme.primary : Theme.fg

    signal clicked

    implicitWidth: Math.max(implicitHeight, row.implicitWidth + 20)
    implicitHeight: 26
    radius: 6
    color: mouse.containsMouse && enabled ? Theme.surfaceHover : "transparent"
    border.width: 1
    border.color: accent && enabled ? Theme.primary : Theme.border
    opacity: enabled ? 1 : 0.6

    Row {
        id: row

        anchors.centerIn: parent
        spacing: 6

        SymbolicIcon {
            visible: root.icon !== ""
            anchors.verticalCenter: parent.verticalCenter
            name: root.icon
            fallback: root.iconFallback
            size: 14
            color: root.foreground
        }

        Text {
            visible: root.text !== ""
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            color: root.foreground
            font.pixelSize: Theme.fontSize
        }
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
