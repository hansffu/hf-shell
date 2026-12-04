import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.theme
import qs.widgets

// One notification (the owner sets its width), opaque, with a shadow and a
// hover tint; urgency on the left edge (low: none, normal: primary,
// critical: danger).
//
//   [icon]  app name ............ (time) [x]
//           title (≤ 2 lines)
//           body (≤ bodyLines: 6 in a popup, 4 in the centre)
//   [ action ] [ action ] [ action ]
//
// Icon: first candidate that loads; none: the text takes the width. App
// line: the app name, left out when it is already the title (no summary);
// the centre (`showTime`) adds when it came; without an app line the close
// button sits beside the title. Title: summary → app name → "Notification"
// (plain text); body plain text: tags stripped, entities decoded, hidden
// when empty. Actions in one row (up to three, when every label fits; else
// one per row), `default` left out: clicking the card invokes it. The
// owner decides what close does (`closeClicked`). `flat` (popups and
// centre): rounded, the urgency as a short bar inside the left edge, the
// countdown (if any) along the bottom; otherwise square with a border.
Item {
    id: card

    required property var record
    // Countdown (popups): total and remaining ms; 0 total = none.
    property real timeout: 0
    property real remaining: 0
    // Draw as unread (the centre's "opened while unread").
    property bool unread: false
    property bool flat: false
    property int bodyLines: 6
    property bool inSection: false
    // The centre: when it came, in the app line.
    property bool showTime: false
    readonly property bool hovered: hover.hovered
    readonly property var candidates: record ? Icons.notificationCandidates(record) : []
    property int imageIndex: 0
    readonly property string imageSource: candidates[imageIndex] ?? ""
    readonly property bool imageLoaded: image.status === Image.Ready
    readonly property bool imageLoading: image.status === Image.Loading
    readonly property var actions: (record?.actions ?? []).filter(a => a.id !== "default")
    readonly property color edge: record?.urgency === "critical" ? Theme.danger : record?.urgency === "low" ? "transparent" : Theme.primary
    readonly property bool hasEdge: edge !== Qt.color("transparent")
    readonly property string metaText: record && record.summary ? (record.appName ?? "") : ""
    readonly property string timeText: showTime && record ? Notifications.relativeTime(record.receivedAt, Notifications.now) : ""
    readonly property bool bodyTruncated: bodyText.truncated
    readonly property int padding: 16
    readonly property color metaColor: Theme.withAlpha(Theme.fg, 0.8)

    signal closeClicked

    onCandidatesChanged: imageIndex = 0

    implicitWidth: Theme.notificationWidth
    implicitHeight: content.implicitHeight + content.anchors.topMargin + content.anchors.bottomMargin

    // How far the drawn content reaches below its area (the card minus the
    // bottom margin, the countdown's room): never while the owner animates
    // the height (`ui inspect`, via the popups' spillFrames).
    function spill(): real {
        return Math.max(0, (contentArea.clip ? Math.min(content.y + content.height, contentArea.height) : content.y + content.height) - (height - content.anchors.bottomMargin));
    }

    // Pixel sizes as drawn (`ui inspect`).
    function fonts(): var {
        return { title: titleText.font.pixelSize, body: bodyText.font.pixelSize, meta: Theme.notificationMetaSize };
    }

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
        radius: background.radius
        offset.y: card.flat ? Theme.popupCardShadowOffsetY : 6
        blur: card.flat ? Theme.popupCardShadowBlur : 18
        spread: 0
        color: card.flat ? Theme.popupCardShadow : Qt.rgba(0, 0, 0, 0.38)
    }

    Rectangle {
        id: background

        anchors.fill: parent
        color: {
            // On a section box (the centre), which is surfaceRaised itself:
            // one step lighter.
            const lift = card.inSection ? 0.2 : 0;
            const fill = card.flat
                ? Theme.shade(Theme.surface, (card.hovered ? 1.4 : 1.2) + lift)
                : (card.hovered ? Theme.surfaceHover : Theme.bg);
            return Qt.rgba(fill.r, fill.g, fill.b, 1);
        }
        radius: card.flat ? 12 : 0
        border.width: card.flat ? 0 : 1
        border.color: Qt.rgba(0, 0, 0, 0.18)

        Rectangle {
            visible: card.hasEdge
            x: card.flat ? 4 : 0
            y: card.flat ? 10 : 0
            width: 4
            height: parent.height - 2 * y
            radius: card.flat ? 2 : 0
            color: card.edge
        }

        // Flat: the countdown along the bottom, aligned with the content.
        Rectangle {
            visible: card.flat && card.timeout > 0
            x: content.x
            y: parent.height - 7
            width: content.width
            height: 3
            radius: 1.5
            color: Theme.surfaceRaised

            Rectangle {
                width: parent.width * Math.max(0, Math.min(1, card.remaining / Math.max(1, card.timeout)))
                height: parent.height
                radius: 1.5
                color: card.record?.urgency === "low" ? Theme.muted : Theme.primary
            }
        }
    }

    HoverHandler {
        id: hover
    }

    FontMetrics {
        id: titleMetrics

        font: titleText.font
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

    // Top right: at the end of the app line, or beside the title's first
    // line when there is none.
    Rectangle {
        id: closeButton

        x: content.x + content.width - width
        // The app line and the title start at the top of the content.
        y: content.y + ((metaRow.visible ? metaRow.height : titleMetrics.height) - height) / 2
        z: 1
        implicitWidth: 24
        implicitHeight: 24
        radius: 12
        color: closeMouse.containsMouse ? Theme.shade(Theme.surface, 1.6) : "transparent"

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

    // The content's area: the card minus the bottom margin. Clipped, so
    // content that grew ahead of the card (a replacement in place, the
    // owner animating the height) is revealed as the card grows.
    Item {
        id: contentArea

        width: parent.width
        height: Math.max(0, parent.height - content.anchors.bottomMargin)
        clip: true

        ColumnLayout {
            id: content

            // Top-anchored: while the owner animates the height (a popup
            // replaced in place) the text keeps its layout.
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: card.padding
            // The same text column with or without the urgency bar.
            anchors.leftMargin: card.padding + 4
            // Room for the countdown along the bottom.
            anchors.bottomMargin: card.padding + (card.flat && card.timeout > 0 ? 4 : 0)
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                Image {
                    id: image

                    Layout.alignment: Qt.AlignTop
                    // No candidate loads (e.g. a theme without dialog-information):
                    // no gap for it.
                    visible: status !== Image.Error && source != ""
                    Layout.preferredWidth: Theme.notificationIconSize
                    Layout.preferredHeight: Theme.notificationIconSize
                    source: card.imageSource
                    // Device pixels: sharp at fractional scales.
                    sourceSize: Qt.size(Theme.notificationIconSize * Screen.devicePixelRatio, Theme.notificationIconSize * Screen.devicePixelRatio)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    asynchronous: true
                    // A candidate that doesn't load: try the next one.
                    onStatusChanged: {
                        if (status === Image.Error && card.imageIndex < card.candidates.length - 1)
                            card.imageIndex += 1;
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: 0

                    // The app line, with the close button at its end; without
                    // one, the close button goes beside the title.
                    RowLayout {
                        id: metaRow

                        Layout.fillWidth: true
                        Layout.bottomMargin: 2
                        visible: card.metaText !== "" || card.timeText !== ""
                        spacing: 8

                        Text {
                            Layout.fillWidth: true
                            text: card.metaText
                            textFormat: Text.PlainText
                            // Secondary, but readable: Stylix's muted (OneDark
                            // #565c64) is ~1.9:1 on the card; fg at 80 % ~4.3:1.
                            color: card.metaColor
                            font.pixelSize: Theme.notificationMetaSize
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        Text {
                            visible: text !== ""
                            text: card.timeText
                            color: card.metaColor
                            font.pixelSize: Theme.notificationMetaSize
                        }

                        // Room for the close button (drawn over the content, above).
                        Item {
                            implicitWidth: 24
                            implicitHeight: 24
                        }
                    }

                    Text {
                        id: titleText

                        Layout.fillWidth: true
                        text: card.record ? (card.record.summary || card.record.appName || "Notification") : ""
                        textFormat: Text.PlainText
                        Layout.rightMargin: metaRow.visible ? 0 : 32
                        color: card.unread ? Theme.primary : Theme.fg
                        font.pixelSize: Theme.notificationTitleSize
                        font.weight: Font.DemiBold
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }

                    Text {
                        id: bodyText

                        Layout.fillWidth: true
                        Layout.topMargin: 4
                        visible: text !== ""
                        text: card.record?.body ?? ""
                        textFormat: Text.PlainText
                        color: Theme.fg
                        font.pixelSize: Theme.notificationBodySize
                        lineHeightMode: Text.ProportionalHeight
                        lineHeight: 1.2
                        wrapMode: Text.Wrap
                        maximumLineCount: card.bodyLines
                        elide: Text.ElideRight
                    }
                }
            }

            // One row of equal buttons (up to three) when every label fits,
            // else one per row.
            GridLayout {
                id: actionGrid

                readonly property int count: card.actions.length
                readonly property real widest: {
                    let widest = 0;
                    for (let i = 0; i < actionRepeater.count; i++)
                        widest = Math.max(widest, actionRepeater.itemAt(i)?.implicitWidth ?? 0);
                    return widest;
                }
                readonly property bool fits: count <= 3 && widest <= (width - (count - 1) * columnSpacing) / Math.max(1, count)

                Layout.fillWidth: true
                visible: count > 0
                columns: fits ? Math.max(1, count) : 1
                columnSpacing: 6
                rowSpacing: 6

                Repeater {
                    id: actionRepeater

                    model: card.actions

                    Button {
                        required property var modelData

                        Layout.fillWidth: true
                        // Equal columns whatever the labels.
                        Layout.preferredWidth: 1
                        text: modelData.label || modelData.id
                        onClicked: Notifications.invoke(card.record.key, modelData.id)
                    }
                }
            }
        }
    }
}
