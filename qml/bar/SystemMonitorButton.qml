import QtQuick
import qs.services
import qs.theme
import qs.widgets

// System monitor (SystemMonitor): three stacked rows, CPU %, memory % and
// the CPU temperature, each in the danger colour over its threshold; a
// click toggles the system monitor panel on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("sysmon", output)
    tooltip: SystemMonitor.tooltip
    onClicked: PanelState.toggle("sysmon", output)

    function inspect(): var {
        return Object.assign(geometry(), {
            cpu: cpuRow.text,
            memory: memoryRow.text,
            temp: tempRow.text,
            danger: [cpuRow, memoryRow, tempRow].filter(row => row.danger).map(row => row.key),
            // Screen x of each row's icon centre (stays put as values change).
            iconX: [cpuRow, memoryRow, tempRow].map(row => Math.round(row.mapToItem(null, row.width / 2, 0).x))
        });
    }

    component MetricRow: Column {
        id: row

        required property string key
        required property string text
        required property bool danger
        property string icon
        property string fallback
        readonly property color tint: danger ? Theme.danger : button.active ? button.foreground : Theme.fg
        default property alias glyph: glyphHolder.data

        // Fixed width, so a value growing a digit doesn't move the icon.
        width: Theme.barWidth - 4
        spacing: 1

        Item {
            id: glyphHolder

            anchors.horizontalCenter: parent.horizontalCenter
            width: 16
            height: 16

            SymbolicIcon {
                visible: row.icon !== ""
                anchors.centerIn: parent
                name: row.icon
                fallback: row.fallback
                size: 16
                color: row.tint
            }
        }

        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: row.text
            color: row.danger ? Theme.danger : button.active ? button.foreground : Theme.muted
            font.pixelSize: Theme.fontSize - 2
        }
    }

    Column {
        spacing: 4

        MetricRow {
            id: cpuRow

            key: "cpu"
            text: SystemMonitor.percent(SystemMonitor.cpu)
            danger: SystemMonitor.cpuDanger
            icon: "power-profile-performance-symbolic"
            fallback: "CPU"
        }

        MetricRow {
            id: memoryRow

            key: "memory"
            text: SystemMonitor.percent(SystemMonitor.memoryUsage)
            danger: SystemMonitor.memoryDanger
            icon: "media-flash-symbolic"
            fallback: "MEM"
        }

        // Thermometer (AGS drew it too): a tube, a bulb and two ticks.
        MetricRow {
            id: tempRow

            key: "temp"
            text: SystemMonitor.formatTemp(SystemMonitor.temp)
            danger: SystemMonitor.tempDanger

            Rectangle {
                x: 6
                y: 1
                width: 3
                height: 10
                radius: 1.5
                color: tempRow.tint
            }
            Rectangle {
                x: 4
                y: 9
                width: 7
                height: 7
                radius: 3.5
                color: tempRow.tint
            }
            Rectangle {
                x: 10
                y: 2
                width: 3
                height: 1
                color: tempRow.tint
            }
            Rectangle {
                x: 10
                y: 5
                width: 2
                height: 1
                color: tempRow.tint
            }
        }
    }
}
