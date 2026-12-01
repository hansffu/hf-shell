import QtQuick
import QtQuick.Layouts
import qs.theme
import qs.widgets

// Placeholder for an empty (or unavailable) list: a muted icon over a line
// of text, centred.
ColumnLayout {
    id: root

    property string icon
    property string text
    property int iconSize: 28

    Layout.fillWidth: true
    spacing: 6

    SymbolicIcon {
        Layout.alignment: Qt.AlignHCenter
        visible: root.icon !== "" && loaded
        name: root.icon
        size: root.iconSize
        color: Theme.muted
    }

    Text {
        Layout.fillWidth: true
        text: root.text
        color: Theme.muted
        font.pixelSize: Theme.fontSize
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
    }
}
