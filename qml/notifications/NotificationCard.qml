import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import qs.services
import qs.theme
import qs.widgets

// One notification (AGS NotificationCard): 384 px, opaque Theme.bg with a
// shadow, hover tint; urgency on the left edge (low: none, normal: primary,
// critical: danger). Top row: countdown bar (popups with a timeout) and a
// close button. Image (32 px, first candidate that loads), title (summary →
// app name → "Notification") and body (plain text), at most 3 lines each;
// actions stacked below, `default` left out: clicking the card invokes it.
// The owner decides what close does (`closeClicked`).
Item {
    id: card

    required property var record
    // Countdown (popups): total and remaining ms; 0 total = none.
    property int timeout: 0
    property real remaining: 0
    // Draw as unread (the centre's "opened while unread").
    property bool unread: false
    readonly property bool hovered: hover.hovered
    readonly property var candidates: record ? Icons.notificationCandidates(record) : []
    property int imageIndex: 0
    readonly property string imageSource: candidates[imageIndex] ?? ""
    readonly property bool imageLoaded: image.status === Image.Ready
    readonly property bool imageLoading: image.status === Image.Loading
    readonly property var actions: (record?.actions ?? []).filter(a => a.id !== "default")
    readonly property color edge: record?.urgency === "critical" ? Theme.danger : record?.urgency === "low" ? "transparent" : Theme.primary

    signal closeClicked

    onCandidatesChanged: imageIndex = 0

    implicitWidth: 384
    implicitHeight: content.implicitHeight + 36

    // Targets in card coordinates, for `ui inspect` (the owner maps them).
    function targets(): var {
        const centre = item => item.mapToItem(card, item.width / 2, item.height / 2);
        return {
            card: centre(titleText),
            close: centre(closeButton),
            actions: actionRepeater.count > 0 ? Array.from({ length: actionRepeater.count }, (_, i) => centre(actionRepeater.itemAt(i))) : []
        };
    }

    RectangularShadow {
        anchors.fill: background
        offset.y: 6
        blur: 18
        spread: 0
        color: Qt.rgba(0, 0, 0, 0.38)
    }

    Rectangle {
        id: background

        anchors.fill: parent
        color: card.hovered ? Theme.surfaceHover : Theme.bg
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.18)

        Rectangle {
            visible: card.edge !== Qt.color("transparent")
            width: 4
            height: parent.height
            color: card.edge
        }
    }

    HoverHandler {
        id: hover
    }

    // Under the controls: a click anywhere else invokes the default action.
    MouseArea {
        anchors.fill: parent
        cursorShape: Notifications.hasDefaultAction(card.record?.key ?? -1) ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: {
            if (Notifications.hasDefaultAction(card.record.key))
                Notifications.invoke(card.record.key, "default");
        }
    }

    ColumnLayout {
        id: content

        anchors.fill: parent
        anchors.margins: 18
        anchors.leftMargin: 18 + (card.edge !== Qt.color("transparent") ? 4 : 0)
        spacing: 2

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Rectangle {
                id: track

                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                implicitHeight: 4
                radius: 2
                color: card.timeout > 0 ? Theme.surfaceRaised : "transparent"

                Rectangle {
                    visible: card.timeout > 0
                    width: parent.width * Math.max(0, Math.min(1, card.remaining / Math.max(1, card.timeout)))
                    height: parent.height
                    radius: 2
                    color: card.record?.urgency === "low" ? Theme.muted : Theme.primary
                }
            }

            Rectangle {
                id: closeButton

                implicitWidth: 24
                implicitHeight: 24
                radius: 12
                color: closeMouse.containsMouse ? Theme.surfaceRaised : "transparent"

                SymbolicIcon {
                    anchors.centerIn: parent
                    name: "window-close-symbolic"
                    fallback: "x"
                    size: 14
                    color: Theme.fg
                }

                MouseArea {
                    id: closeMouse

                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: card.closeClicked()
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Image {
                id: image

                Layout.alignment: Qt.AlignTop
                // No candidate loads (e.g. a theme without dialog-information):
                // no gap for it.
                visible: status !== Image.Error && source != ""
                Layout.preferredWidth: 32
                Layout.preferredHeight: 32
                source: card.imageSource
                sourceSize: Qt.size(32, 32)
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                // A candidate that doesn't load: try the next one.
                onStatusChanged: {
                    if (status === Image.Error && card.imageIndex < card.candidates.length - 1)
                        card.imageIndex += 1;
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4

                Text {
                    id: titleText

                    Layout.fillWidth: true
                    text: card.record ? (card.record.summary || card.record.appName || "Notification") : ""
                    textFormat: Text.PlainText
                    color: card.unread ? Theme.primary : Theme.fg
                    font.pixelSize: Theme.fontSize + 1
                    font.bold: true
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: card.record?.body ?? ""
                    textFormat: Text.PlainText
                    color: Theme.fg
                    font.pixelSize: Theme.fontSize
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: card.actions.length > 0
            spacing: 6

            Repeater {
                id: actionRepeater

                model: card.actions

                Button {
                    required property var modelData

                    Layout.fillWidth: true
                    text: modelData.label || modelData.id
                    onClicked: Notifications.invoke(card.record.key, modelData.id)
                }
            }
        }
    }
}
