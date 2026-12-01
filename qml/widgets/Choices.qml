import QtQuick
import QtQuick.Layouts
import qs.theme

// A row of mutually exclusive choices (panel kit control): the current one
// is filled with the primary colour. Shows `current`; emits the user's pick.
RowLayout {
    id: root

    // [{ key, label }]
    property var model: []
    property var current: null

    signal activated(var key)

    // The choice's delegate, for e2e click targets.
    function itemFor(key: var): var {
        for (let i = 0; i < repeater.count; i++) {
            if (repeater.itemAt(i)?.modelData.key === key)
                return repeater.itemAt(i);
        }
        return null;
    }

    spacing: 4

    Repeater {
        id: repeater

        model: root.model

        Rectangle {
            required property var modelData
            readonly property bool selected: modelData.key === root.current

            Layout.fillWidth: true
            implicitWidth: label.implicitWidth + 20
            implicitHeight: 26
            radius: 6
            color: selected ? Theme.primary : mouse.containsMouse ? Theme.surfaceHover : "transparent"
            border.width: selected ? 0 : 1
            border.color: Theme.border

            Text {
                id: label

                anchors.centerIn: parent
                text: parent.modelData.label
                color: parent.selected ? Theme.accentText : Theme.fg
                font.pixelSize: Theme.fontSize
            }

            MouseArea {
                id: mouse

                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.activated(parent.modelData.key)
            }
        }
    }
}
