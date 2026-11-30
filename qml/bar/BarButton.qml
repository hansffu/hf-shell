import QtQuick
import qs.theme

// A square-ish button on the bar. Hover: raised tint + border. Active (its
// panel is open): no box, since the panel itself grows out of the bar next
// to it; the foreground turns primary and a marker sits on the screen edge.
// Children can bind their colour to `foreground`. `tooltip` shows on hover.
// A non-`clickable` one (an indicator) keeps the tooltip but has no hover
// box or pointer cursor.
Rectangle {
    id: button

    property bool active: false
    property bool clickable: true
    // Wheel steps arrive as scrolled(+1 up / -1 down): one per mouse-wheel
    // notch (120 units of angle delta). Touchpads send many small deltas,
    // which add up to steps; natural scrolling is turned back into the
    // physical direction, so "up" always means up.
    property bool scrollable: false
    property real wheelRemainder: 0
    property string tooltip: ""
    readonly property bool hovered: mouse.containsMouse
    readonly property color foreground: active ? Theme.primary : Theme.fg
    default property alias content: holder.data

    signal clicked
    // Right click (e.g. a tray item's menu); only when `secondaryClickable`.
    signal secondaryClicked
    property bool secondaryClickable: false
    signal scrolled(int steps)

    // Bar-relative rect (screen coordinates: the bar starts at the screen's
    // origin) and tooltip, for `ui inspect`.
    function geometry(): var {
        const p = mapToItem(null, 0, 0);
        return { x: Math.round(p.x), y: Math.round(p.y), width: width, height: height, visible: visible, tooltip: tooltip, tooltipShown: hovered && tooltip !== "" };
    }

    implicitWidth: Theme.barWidth
    implicitHeight: Math.max(Theme.buttonHeight, holder.childrenRect.height + 8)
    radius: Theme.radius
    color: hovered && !active && clickable ? Theme.surfaceHover : "transparent"
    border.width: hovered && !active && clickable ? 1 : 0
    border.color: Theme.border

    // Active marker on the screen edge (the bar's outer side).
    Rectangle {
        visible: button.active
        x: 0
        anchors.verticalCenter: parent.verticalCenter
        width: 3
        height: Math.round(button.height * 0.75)
        radius: 1.5
        color: Theme.primary
    }

    Item {
        id: holder

        anchors.centerIn: parent
        width: childrenRect.width
        height: childrenRect.height
    }

    BarTooltip {
        target: button
        text: button.tooltip
        shown: button.hovered
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: button.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
        acceptedButtons: button.secondaryClickable ? Qt.LeftButton | Qt.RightButton : Qt.LeftButton
        onClicked: mouse => {
            if (mouse.button === Qt.RightButton)
                button.secondaryClicked();
            else if (button.clickable)
                button.clicked();
        }
        onWheel: wheel => {
            wheel.accepted = button.scrollable;
            if (!button.scrollable)
                return;
            button.wheelRemainder += wheel.inverted ? -wheel.angleDelta.y : wheel.angleDelta.y;
            const steps = Math.trunc(button.wheelRemainder / 120);
            if (steps !== 0) {
                button.wheelRemainder -= steps * 120;
                button.scrolled(steps);
            }
        }
        onExited: button.wheelRemainder = 0
    }
}
