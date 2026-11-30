import QtQuick
import QtQuick.Layouts
import qs.theme

// Panel chrome: bold title with an optional widget at the header's end,
// then the content, with padding. The background is drawn by PanelHost.
Item {
    id: panel

    property string title
    // Muted text after the title (e.g. a state or a section name).
    property string subtitle
    property alias headerEnd: headerEndHolder.data
    default property alias content: body.data
    property int padding: 20

    implicitWidth: layout.implicitWidth + 2 * padding
    implicitHeight: layout.implicitHeight + 2 * padding

    ColumnLayout {
        id: layout

        anchors.fill: parent
        anchors.margins: panel.padding
        spacing: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Text {
                Layout.fillWidth: true
                text: panel.title
                color: Theme.fg
                font.pixelSize: Theme.fontSize + 4
                font.bold: true
                elide: Text.ElideRight
            }

            Text {
                visible: panel.subtitle !== ""
                text: panel.subtitle
                color: Theme.muted
                font.pixelSize: Theme.fontSize
            }

            Row {
                id: headerEndHolder

                spacing: 4
            }
        }

        ColumnLayout {
            id: body

            Layout.fillWidth: true
            spacing: 12
        }
    }
}
