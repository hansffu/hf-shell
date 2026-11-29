import QtQuick
import Quickshell
import qs.services
import qs.theme

// Niri workspaces of one output as pills (no labels). Click focuses.
// Classes come from the backend: active (primary, tall), urgent (danger),
// empty (dimmed secondary).
Column {
    id: root

    required property string output

    spacing: 0

    // Delegates ever created (each records its number as `serial`), so
    // tests can tell an updated pill from a recreated one.
    property int created: 0

    function inspect(): var {
        const pills = [];
        for (let i = 0; i < repeater.count; i++) {
            const pill = repeater.itemAt(i);
            if (!pill)
                continue;
            const p = pill.mapToItem(null, pill.width / 2, pill.height / 2);
            pills.push({
                id: pill.modelData.id,
                active: pill.modelData.active,
                urgent: pill.modelData.urgent,
                empty: pill.modelData.empty,
                serial: pill.serial,
                width: pill.shape.width,
                height: pill.shape.height,
                top: Math.round(pill.mapToItem(null, 0, 0).y),
                bottom: Math.round(pill.mapToItem(null, 0, pill.height).y),
                color: String(pill.shape.color),
                x: Math.round(p.x),
                y: Math.round(p.y)
            });
        }
        return pills;
    }

    Repeater {
        id: repeater

        // Rows keyed by workspace id: a changed workspace updates its pill
        // in place (so height/colour animate) instead of recreating it.
        model: ScriptModel {
            values: Niri.workspacesFor(root.output)
            objectProp: "id"
        }

        // Margin box (AGS: 0.25rem around each pill), full bar width.
        Item {
            id: pill

            required property var modelData
            readonly property alias shape: shape
            property int serial: 0

            width: Theme.barWidth
            height: shape.height + 8

            Rectangle {
                id: shape

                readonly property bool hovered: mouse.containsMouse

                anchors.centerIn: parent
                // GTK stretched the button across the bar; 0.25rem margins.
                width: Theme.barWidth - 8
                height: pill.modelData.active ? 36 : 18
                radius: Theme.radius
                // AGS precedence: hover > urgent > empty > active > base.
                color: hovered ? (pill.modelData.active ? Theme.primaryHover : Theme.secondaryHover) : pill.modelData.urgent ? Theme.danger : pill.modelData.empty ? Theme.workspaceEmpty : pill.modelData.active ? Theme.primary : Theme.secondary

                Behavior on height {
                    NumberAnimation {
                        duration: 120
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on color {
                    ColorAnimation {
                        duration: 120
                    }
                }
            }

            Component.onCompleted: serial = ++root.created

            MouseArea {
                id: mouse

                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: Niri.focusWorkspace(pill.modelData.id)
            }
        }
    }
}
