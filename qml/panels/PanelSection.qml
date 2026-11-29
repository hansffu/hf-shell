import QtQuick
import QtQuick.Layouts
import qs.theme

// A block inside a panel: optional small bold title above a raised box.
// The AGS stylesheet drew the box with an inset shadow (0.45rem blur at 38 %
// plus a 1px ring at 18 % of Theme.panelSectionShadow); approximated here with
// a ring and a soft inner band.
ColumnLayout {
    id: section

    property string title
    default property alias content: body.data

    Layout.fillWidth: true
    spacing: 4

    Text {
        visible: section.title !== ""
        text: section.title
        color: Theme.surfaceText
        font.pixelSize: Theme.fontSize - 1
        font.bold: true
    }

    Rectangle {
        Layout.fillWidth: true
        implicitWidth: body.implicitWidth + 32
        implicitHeight: body.implicitHeight + 32
        radius: 6
        color: Theme.panelRaisedBg
        border.width: 1
        border.color: Theme.withAlpha(Theme.panelSectionShadow, 0.18)

        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: 5
            color: "transparent"
            border.width: 3
            border.color: Theme.withAlpha(Theme.panelSectionShadow, 0.12)
        }

        ColumnLayout {
            id: body

            anchors.fill: parent
            anchors.margins: 16
            spacing: 8
        }
    }
}
