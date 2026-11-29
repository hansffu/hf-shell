import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.services
import qs.theme

// Windows of this output's active niri workspace, in layout order (column,
// row; floating last; computed by the backend). 18px app icons; click
// focuses the window; tooltip shows the title (else the app id). At most
// `maxHeight` tall; scrolls when the apps don't fit.
Flickable {
    id: root

    required property string output
    property real maxHeight: Infinity
    readonly property bool scrollable: contentHeight > height
    // Delegates ever created (each records its number as `serial`).
    property int created: 0

    implicitWidth: column.implicitWidth
    width: implicitWidth
    height: Math.min(column.implicitHeight, Math.max(0, maxHeight))
    contentWidth: width
    contentHeight: column.implicitHeight
    clip: true
    interactive: scrollable
    boundsBehavior: Flickable.StopAtBounds

    function region(): var {
        return {
            bottom: Math.round(mapToItem(null, 0, height).y),
            scrollable: scrollable
        };
    }

    function inspect(): var {
        const apps = [];
        for (let i = 0; i < repeater.count; i++) {
            const app = repeater.itemAt(i);
            if (!app)
                continue;
            const p = app.mapToItem(null, app.width / 2, app.height / 2);
            apps.push({
                id: app.modelData.id,
                appId: app.modelData.app_id,
                focused: app.modelData.focused,
                serial: app.serial,
                icon: app.icon.name,
                iconLoaded: app.iconStatus === Image.Ready,
                tooltip: app.tooltipText,
                tooltipShown: app.hovered && app.tooltipText !== "",
                bottom: Math.round(app.mapToItem(null, 0, app.height).y),
                x: Math.round(p.x),
                y: Math.round(p.y)
            });
        }
        return apps;
    }

    Column {
        id: column

        spacing: 0

        Repeater {
            id: repeater

            // Rows keyed by window id: a title change updates the button
            // in place instead of recreating it.
            model: ScriptModel {
                values: Niri.appsFor(root.output)
                objectProp: "id"
            }

            BarButton {
                id: app

                required property var modelData
                property int serial: 0
                readonly property var iconCandidates: Icons.candidatesFor(modelData.app_id)
                property int iconIndex: 0
                readonly property var icon: iconCandidates[Math.min(iconIndex, iconCandidates.length - 1)] ?? {
                    name: "",
                    source: ""
                }
                readonly property int iconStatus: image.status
                readonly property string tooltipText: modelData.title || modelData.app_id
                property string candidatesKey: ""

                // AGS: focused app gets the hover tint, no border.
                border.width: 0
                color: modelData.focused || hovered ? Theme.surfaceHover : "transparent"
                onClicked: Niri.focusWindow(modelData.id)
                Component.onCompleted: serial = ++root.created
                // Start over only when the candidates really changed (not on
                // every modelData update, e.g. a title change).
                onIconCandidatesChanged: {
                    const key = JSON.stringify(iconCandidates);
                    if (key !== candidatesKey) {
                        candidatesKey = key;
                        iconIndex = 0;
                    }
                }

                IconImage {
                    id: image

                    implicitSize: 18
                    source: app.icon.source
                    asynchronous: true
                    // E.g. a desktop entry's absolute icon path that doesn't
                    // exist: try the next candidate.
                    onStatusChanged: {
                        if (status === Image.Error && app.iconIndex < app.iconCandidates.length - 1)
                            app.iconIndex++;
                    }
                }

                BarTooltip {
                    target: app
                    text: app.tooltipText
                    shown: app.hovered
                }
            }
        }
    }
}
