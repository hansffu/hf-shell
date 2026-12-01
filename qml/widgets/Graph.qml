import QtQuick
import qs.theme

// A history graph (AGS system monitor): values 0..1, oldest first, across
// the width; gridlines at 25/50/75 %, a filled area under a 2 px line.
// Hovering shows a crosshair, a dot and "label value" at the top.
Rectangle {
    id: root

    property var values: []
    property color lineColor: Theme.primary
    property string label
    // Formats one value for the hover text.
    property var format: value => Math.round(value * 100) + "%"
    readonly property int padding: 8
    // Hovered sample index, or -1.
    property int hoverIndex: -1
    readonly property var shown: values.length > 0 ? values : [0]
    readonly property string hoverText: hoverIndex >= 0 ? label + " " + format(shown[Math.min(hoverIndex, shown.length - 1)]) : ""

    implicitWidth: 280
    implicitHeight: 82
    radius: 6
    color: Theme.graphBg

    function xAt(index: int): real {
        return shown.length === 1 ? padding : padding + (width - 2 * padding) * index / (shown.length - 1);
    }
    function yAt(value: real): real {
        return padding + (height - 2 * padding) * (1 - value);
    }

    onValuesChanged: canvas.requestPaint()
    onHoverIndexChanged: canvas.requestPaint()
    onLineColorChanged: canvas.requestPaint()

    Canvas {
        id: canvas

        anchors.fill: parent
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d");
            const p = root.padding;
            const v = root.shown;
            ctx.reset();
            ctx.lineWidth = 1;
            ctx.strokeStyle = Theme.withAlpha(Theme.fg, 0.08);
            for (const r of [0.25, 0.5, 0.75]) {
                const y = Math.round(p + (height - 2 * p) * r) + 0.5;
                ctx.beginPath();
                ctx.moveTo(p, y);
                ctx.lineTo(width - p, y);
                ctx.stroke();
            }
            if (v.length === 1) {
                ctx.fillStyle = root.lineColor;
                ctx.beginPath();
                ctx.arc(p, root.yAt(v[0]), 2, 0, 2 * Math.PI);
                ctx.fill();
                return;
            }
            ctx.beginPath();
            ctx.moveTo(p, height - p);
            for (let i = 0; i < v.length; i++)
                ctx.lineTo(root.xAt(i), root.yAt(v[i]));
            ctx.lineTo(width - p, height - p);
            ctx.closePath();
            ctx.fillStyle = Theme.withAlpha(root.lineColor, 0.18);
            ctx.fill();
            ctx.beginPath();
            for (let i = 0; i < v.length; i++) {
                if (i === 0)
                    ctx.moveTo(root.xAt(i), root.yAt(v[i]));
                else
                    ctx.lineTo(root.xAt(i), root.yAt(v[i]));
            }
            ctx.lineWidth = 2;
            ctx.lineJoin = "round";
            ctx.strokeStyle = root.lineColor;
            ctx.stroke();
            if (root.hoverIndex < 0)
                return;
            const i = Math.min(root.hoverIndex, v.length - 1);
            const x = root.xAt(i);
            ctx.lineWidth = 1;
            ctx.strokeStyle = Theme.withAlpha(Theme.fg, 0.24);
            ctx.beginPath();
            ctx.moveTo(x, p);
            ctx.lineTo(x, height - p);
            ctx.stroke();
            ctx.fillStyle = root.lineColor;
            ctx.beginPath();
            ctx.arc(x, root.yAt(v[i]), 3, 0, 2 * Math.PI);
            ctx.fill();
        }
    }

    Text {
        visible: root.hoverIndex >= 0
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 4
        text: root.hoverText
        color: Theme.fg
        font.pixelSize: Theme.fontSize - 1
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onPositionChanged: mouse => {
            const ratio = Math.max(0, Math.min(1, (mouse.x - root.padding) / Math.max(1, root.width - 2 * root.padding)));
            root.hoverIndex = root.shown.length === 1 ? 0 : Math.round(ratio * (root.shown.length - 1));
        }
        onExited: root.hoverIndex = -1
    }
}
