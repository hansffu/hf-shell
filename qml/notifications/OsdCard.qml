import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import qs.theme
import qs.widgets

// The OSD (AGS OsdPopup): 384 px card like a notification's, a 32 px
// symbolic icon, the label and, unless label-only, a 0.5rem level bar
// (0..1, primary).
Item {
    id: card

    // Osd.current: { kind, icon, label, value } or null.
    property var state: null

    implicitWidth: 384
    implicitHeight: row.implicitHeight + 32

    RectangularShadow {
        anchors.fill: background
        offset.y: 6
        blur: 18
        color: Qt.rgba(0, 0, 0, 0.38)
    }

    Rectangle {
        id: background

        anchors.fill: parent
        color: Theme.bg
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.18)
    }

    RowLayout {
        id: row

        anchors.fill: parent
        anchors.margins: 16
        anchors.leftMargin: 18
        anchors.rightMargin: 18
        spacing: 12

        SymbolicIcon {
            Layout.alignment: Qt.AlignVCenter
            name: card.state?.icon ?? ""
            size: 32
            color: Theme.fg
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 12

            Text {
                Layout.fillWidth: true
                text: card.state?.label ?? ""
                color: Theme.fg
                font.pixelSize: Theme.fontSize + 1
                font.bold: true
                elide: Text.ElideRight
            }

            Rectangle {
                Layout.fillWidth: true
                visible: card.state?.value !== null && card.state?.value !== undefined
                implicitHeight: 8
                radius: 4
                color: Theme.surfaceRaised

                Rectangle {
                    width: parent.width * Math.max(0, Math.min(1, card.state?.value ?? 0))
                    height: parent.height
                    radius: 4
                    color: Theme.primary
                }
            }
        }
    }
}
