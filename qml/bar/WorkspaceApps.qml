import QtQuick
import Quickshell.Widgets
import qs.services
import qs.theme

// Windows of this output's active niri workspace, in layout order (column,
// row; floating last; computed by the backend). 18px app icons; click
// focuses the window; tooltip shows the title (else the app id).
Column {
    id: root

    required property string output

    spacing: 0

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

    Repeater {
        id: repeater

        model: Niri.appsFor(root.output)

        BarButton {
            id: app

            required property var modelData
            readonly property var icon: Icons.forApp(modelData.app_id)
            readonly property int iconStatus: image.status
            readonly property string tooltipText: modelData.title || modelData.app_id

            // AGS: focused app gets the hover tint, no border.
            border.width: 0
            color: modelData.focused || hovered ? Theme.surfaceHover : "transparent"
            onClicked: Niri.focusWindow(modelData.id)

            IconImage {
                id: image

                implicitSize: 18
                source: app.icon.source
                asynchronous: true
            }

            BarTooltip {
                target: app
                text: app.tooltipText
                shown: app.hovered
            }
        }
    }
}
