import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.theme
import qs.widgets

// A pinned image (screen toolkit): a normal, resizable window showing the
// image scaled to fit, under a header with its file name and a close button.
FloatingWindow {
    id: root

    required property string path
    readonly property bool loaded: image.status === Image.Ready

    readonly property string name: path.split("/").filter(part => part !== "").pop() ?? "image"

    // A fixed prefix, so a niri window rule can float pins
    // (`match title="^Pinned: "`): a client can't ask for that itself.
    title: "Pinned: " + name
    implicitWidth: 420
    implicitHeight: 280
    minimumSize: Qt.size(240, 160)
    color: Theme.bg
    visible: true

    // Centre of the close button in window coordinates (`ui inspect`).
    function closeTarget(): var {
        const p = closeButton.mapToItem(null, closeButton.width / 2, closeButton.height / 2);
        return { x: Math.round(p.x), y: Math.round(p.y) };
    }

    // Closed by the compositor (or our button): forget it.
    onClosed: ScreenToolkit.closePin(root)

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.margins: 6
            spacing: 6

            Text {
                Layout.fillWidth: true
                text: root.name
                color: Theme.fg
                font.pixelSize: Theme.fontSize
                elide: Text.ElideMiddle
            }

            Button {
                id: closeButton

                icon: "window-close-symbolic"
                iconFallback: "X"
                onClicked: ScreenToolkit.closePin(root)
            }
        }

        Image {
            id: image

            Layout.fillWidth: true
            Layout.fillHeight: true
            source: "file://" + root.path
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            cache: false
        }
    }
}
