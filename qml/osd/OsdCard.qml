import QtQuick
import QtQuick.Layouts
import qs.theme
import qs.widgets

// The OSD's content, laid out for the notch (one row): a symbolic icon and
// either a level bar (0..1, primary) with the percentage, or the label alone
// (label-only messages such as "Select screenshot region"). Draws no
// background: the notch shape behind it is the bar's.
Item {
    id: card

    // Osd.current: { kind, icon, label, value } or null.
    property var state: null
    readonly property bool hasLevel: state?.value !== null && state?.value !== undefined

    implicitWidth: Theme.notchWidth
    implicitHeight: Theme.notchDepth

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        spacing: 14

        SymbolicIcon {
            Layout.alignment: Qt.AlignVCenter
            name: card.state?.icon ?? ""
            size: 24
            color: Theme.fg
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            visible: card.hasLevel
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

        Text {
            Layout.fillWidth: !card.hasLevel
            Layout.minimumWidth: card.hasLevel ? 40 : 0
            Layout.alignment: Qt.AlignVCenter
            horizontalAlignment: card.hasLevel ? Text.AlignRight : Text.AlignLeft
            text: card.hasLevel ? Math.max(0, Math.round((card.state?.value ?? 0) * 100)) + "%" : card.state?.label ?? ""
            color: Theme.fg
            font.pixelSize: Theme.fontSize + 1
            font.bold: true
            elide: Text.ElideRight
        }
    }
}
