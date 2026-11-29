import QtQuick
import qs.theme

// A square-ish button on the bar. Hover: raised tint + border. Active (its
// panel is open): raised background, primary border; children can bind
// their colour to `foreground`.
Rectangle {
    id: button

    property bool active: false
    readonly property bool hovered: mouse.containsMouse
    readonly property color foreground: active ? Theme.primary : Theme.fg
    default property alias content: holder.data

    signal clicked

    implicitWidth: Theme.barWidth
    implicitHeight: Math.max(Theme.buttonHeight, holder.childrenRect.height + 8)
    radius: Theme.radius
    color: active ? Theme.surfaceRaised : hovered ? Theme.surfaceHover : "transparent"
    border.width: active || hovered ? 1 : 0
    border.color: active ? Theme.primary : Theme.border

    Item {
        id: holder

        anchors.centerIn: parent
        width: childrenRect.width
        height: childrenRect.height
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: button.clicked()
    }
}
