import QtQuick
import QtQuick.Layouts
import qs.services
import qs.theme
import qs.widgets

// System monitor panel (SystemMonitor): CPU usage and load with a graph,
// the CPU temperature with a graph (0–100 °), memory with a graph, and
// processes and uptime. The histories are the shared ones, so the graphs
// are full as soon as the panel opens.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    title: "System Monitor"
    subtitle: "Live"

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        return {
            cpu: cpuValue.value,
            load: loadValue.value,
            temp: tempValue.value,
            memory: memoryValue.value,
            used: usedValue.value,
            available: availableValue.value,
            processes: processesValue.value,
            uptime: uptimeValue.value,
            history: {
                cpu: cpuGraph.values.length,
                temp: tempGraph.values.length,
                memory: memoryGraph.values.length
            }
        };
    }

    component Metric: RowLayout {
        required property string label
        required property string value

        Layout.fillWidth: true
        spacing: 8

        Text {
            Layout.fillWidth: true
            text: parent.label
            color: Theme.muted
            font.pixelSize: Theme.fontSize
        }

        Text {
            text: parent.value
            color: Theme.fg
            font.pixelSize: Theme.fontSize
        }
    }

    PanelSection {
        title: "CPU"

        Metric {
            id: cpuValue

            label: "Usage"
            value: SystemMonitor.percent(SystemMonitor.cpu)
        }
        Metric {
            id: loadValue

            label: "Load average"
            value: SystemMonitor.load
        }
        Graph {
            id: cpuGraph

            values: SystemMonitor.cpuHistory
            lineColor: Theme.primary
            label: "CPU"
        }
    }

    PanelSection {
        title: "CPU Temperature"

        Metric {
            id: tempValue

            label: "Package"
            value: SystemMonitor.formatTemp(SystemMonitor.temp)
        }
        Graph {
            id: tempGraph

            visible: SystemMonitor.temp !== null || values.length > 0
            values: SystemMonitor.tempHistory
            lineColor: Theme.warning
            label: "CPU temp"
            format: value => Math.round(value * 100) + "°"
        }
        EmptyState {
            visible: !tempGraph.visible
            text: "No temperature sensor"
        }
    }

    PanelSection {
        title: "Memory"

        Metric {
            id: memoryValue

            label: "Usage"
            value: SystemMonitor.percent(SystemMonitor.memoryUsage) + " of " + SystemMonitor.formatKib(SystemMonitor.memoryTotal)
        }
        Metric {
            id: usedValue

            label: "Used"
            value: SystemMonitor.formatKib(SystemMonitor.memoryUsed)
        }
        Metric {
            id: availableValue

            label: "Available"
            value: SystemMonitor.formatKib(SystemMonitor.memoryAvailable)
        }
        Graph {
            id: memoryGraph

            values: SystemMonitor.memoryHistory
            lineColor: Theme.secondary
            label: "Memory"
        }
    }

    PanelSection {
        title: "System"

        Metric {
            id: processesValue

            label: "Processes"
            value: String(SystemMonitor.processes)
        }
        Metric {
            id: uptimeValue

            label: "Uptime"
            value: SystemMonitor.uptime
        }
    }
}
