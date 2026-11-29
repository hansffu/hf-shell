import QtQuick
import Quickshell
import qs.theme

// Tooltip right of a bar item, shown while `shown` (e.g. the item is
// hovered). A non-grabbing popup, so it needs no input serial and never
// takes focus. Only exists while shown.
LazyLoader {
    id: root

    required property Item target
    property string text: ""
    property bool shown: false

    active: shown && text !== ""

    PopupWindow {
        anchor.item: root.target
        anchor.edges: Edges.Right
        anchor.gravity: Edges.Right
        anchor.margins.left: 4
        visible: true
        color: "transparent"
        surfaceFormat.opaque: false
        implicitWidth: label.implicitWidth + 12
        implicitHeight: label.implicitHeight + 8

        Rectangle {
            anchors.fill: parent
            radius: Theme.radius
            color: Theme.surfaceRaised
            border.width: 1
            border.color: Theme.border

            Text {
                id: label

                anchors.centerIn: parent
                text: root.text
                color: Theme.fg
                font.pixelSize: Theme.fontSize
            }
        }
    }
}
