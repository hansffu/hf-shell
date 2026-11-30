import QtQuick
import qs.theme

// Horizontal slider (panel kit control). `value` is the state to show; a
// press or drag emits moved(value) (snapped to `step`, within from..to) and
// the owner changes the state it reflects. While dragging, the handle
// follows the pointer rather than waiting for the state to come back.
Item {
    id: root

    property real from: 0
    property real to: 1
    property real step: 0.01
    property real value: 0
    readonly property bool pressed: mouse.pressed
    property real dragValue: 0
    readonly property real shown: pressed ? dragValue : Math.max(from, Math.min(to, value))
    readonly property real position: to > from ? (shown - from) / (to - from) : 0

    signal moved(real value)

    // Screen-independent x of a value inside the item (for e2e targets).
    function xFor(v: real): real {
        return track.x + (to > from ? (v - from) / (to - from) : 0) * track.width;
    }

    function valueAt(x: real): real {
        const p = Math.max(0, Math.min(1, (x - track.x) / track.width));
        const v = from + p * (to - from);
        return Math.round(v / step) * step;
    }

    implicitWidth: 200
    implicitHeight: 20
    opacity: enabled ? 1 : 0.45

    Rectangle {
        id: track

        x: handle.width / 2
        width: parent.width - handle.width
        anchors.verticalCenter: parent.verticalCenter
        height: 4
        radius: 2
        color: Theme.border

        Rectangle {
            width: root.position * parent.width
            height: parent.height
            radius: parent.radius
            color: Theme.primary
        }
    }

    Rectangle {
        id: handle

        width: 14
        height: 14
        radius: 7
        anchors.verticalCenter: parent.verticalCenter
        x: track.x + root.position * track.width - width / 2
        color: Theme.fg
        border.width: root.pressed ? 2 : 0
        border.color: Theme.primary
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        enabled: root.enabled
        cursorShape: Qt.PointingHandCursor
        preventStealing: true
        function update(x: real): void {
            const v = root.valueAt(x);
            if (Math.abs(v - root.dragValue) < root.step / 2 && pressed)
                return;
            root.dragValue = v;
            root.moved(v);
        }
        onPressed: event => {
            root.dragValue = root.valueAt(event.x);
            root.moved(root.dragValue);
        }
        onPositionChanged: event => update(event.x)
    }
}
