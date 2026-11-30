import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Battery indicator (PowerStatus): icon and percent, coloured by charge
// level; tooltip with the state and time left. No click action; hidden
// without a battery.
BarButton {
    id: button

    readonly property color levelColor: PowerStatus.level === "medium" ? Theme.warning : PowerStatus.level === "low" || PowerStatus.level === "critical" ? Theme.danger : Theme.fg

    clickable: false
    visible: PowerStatus.available
    tooltip: PowerStatus.tooltip
    color: PowerStatus.level === "critical" ? Theme.dangerBg : "transparent"

    function inspect(): var {
        const c = icon.mapToItem(null, icon.width / 2, icon.height / 2);
        return Object.assign(geometry(), {
            icon: icon.name,
            iconLoaded: icon.loaded,
            fallbackShown: icon.fallbackShown,
            iconCenter: { x: Math.floor(c.x), y: Math.floor(c.y) },
            label: label.text,
            level: PowerStatus.available ? PowerStatus.level : null,
            clickable: clickable
        });
    }

    Column {
        spacing: 1

        SymbolicIcon {
            id: icon

            anchors.horizontalCenter: parent.horizontalCenter
            name: PowerStatus.icon
            color: button.levelColor
            fallback: "BAT"
        }

        Text {
            id: label

            anchors.horizontalCenter: parent.horizontalCenter
            text: PowerStatus.label
            color: PowerStatus.level === "high" || PowerStatus.level === "charging" ? Theme.muted : button.levelColor
            font.pixelSize: Theme.fontSize - 2
        }
    }
}
