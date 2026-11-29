import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.theme

// Month calendar. Opens on the current month (state resets on every open,
// because PanelHost creates the content per opening).
Panel {
    id: root

    // Where the panel window sits on its screen (set by PanelHost); used to
    // report click targets in screen coordinates.
    property point origin

    property int year
    property int month

    title: Qt.locale().standaloneMonthName(month) + " " + year

    function shiftMonth(delta: int): void {
        const d = new Date(year, month + delta, 1);
        year = d.getFullYear();
        month = d.getMonth();
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        return {
            month: year + "-" + String(month + 1).padStart(2, "0"),
            targets: { prevMonth: center(prev), nextMonth: center(next) }
        };
    }

    Component.onCompleted: {
        year = clock.date.getFullYear();
        month = clock.date.getMonth();
    }

    SystemClock {
        id: clock

        // "Today" only changes on an hour boundary (midnight).
        precision: SystemClock.Hours
    }

    component NavButton: Rectangle {
        id: nav

        property string label
        signal clicked

        implicitWidth: 24
        implicitHeight: 24
        radius: Theme.radius
        color: navMouse.containsMouse ? Theme.surfaceHover : "transparent"

        Text {
            anchors.centerIn: parent
            text: nav.label
            color: Theme.fg
            font.pixelSize: Theme.fontSize + 4
        }

        MouseArea {
            id: navMouse

            anchors.fill: parent
            hoverEnabled: true
            onClicked: nav.clicked()
        }
    }

    headerEnd: [
        NavButton {
            id: prev

            label: "‹"
            onClicked: root.shiftMonth(-1)
        },
        NavButton {
            id: next

            label: "›"
            onClicked: root.shiftMonth(1)
        }
    ]

    PanelSection {
        DayOfWeekRow {
            Layout.fillWidth: true
            locale: grid.locale
            delegate: Text {
                required property string shortName

                text: shortName
                color: Theme.muted
                font.pixelSize: Theme.fontSize
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
            }
        }

        MonthGrid {
            id: grid

            Layout.fillWidth: true
            year: root.year
            month: root.month
            spacing: 2
            delegate: Rectangle {
                required property var model

                readonly property bool isToday: model.day === clock.date.getDate() && model.month === clock.date.getMonth() && model.year === clock.date.getFullYear()
                readonly property bool inMonth: model.month === grid.month

                implicitWidth: 32
                implicitHeight: 28
                radius: Theme.radius
                color: isToday ? Theme.primary : "transparent"

                Text {
                    anchors.centerIn: parent
                    text: model.day
                    color: parent.isToday ? Theme.accentText : parent.inMonth ? Theme.fg : Theme.muted
                    font.pixelSize: Theme.fontSize
                    font.bold: parent.isToday
                }
            }
        }
    }
}
