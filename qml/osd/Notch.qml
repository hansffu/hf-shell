import QtQuick
import qs.services
import qs.theme
import "../panels/PanelGeometry.js" as Geo

// The OSD as a notch hanging from the frame's top edge (primary output).
//
// Its shape is the panel shape language turned to the edge: square into the
// edge, rounded bottom corners, concave tails into the edge. The geometry is
// PanelGeometry's canonical one, transposed: canonical "x from the bar" is
// the depth below the edge, "y" runs along it (from `originX`, over
// `length`). The bar paints `outline` together with the frame; this item
// holds the state, the animation and the content.
//
// Open slides the notch, at full size, down out of the edge as if it was
// hidden behind it (Theme.panelOpenMs); close slides it back up behind the
// edge (panelCloseMs). The part above the edge merges with the frame (same
// layer, same colour); the content is cut at the edge. A new OSD while it
// is out only changes the content; one while it slides back slides it out
// again from where it is. It keeps the last OSD while it slides back. No
// input.
Item {
    id: notch

    // The OSD belongs on this bar (primary output) and there is one.
    required property bool shown
    // Where the edge's free length starts (surface coordinates) and how long
    // it is; the notch is centred on it.
    required property real originX
    required property real originY
    required property real length

    // The OSD shown, kept while the notch slides back.
    property var osd: null
    // The frame shows without edges (`edge_width` 0).
    property bool edgeless: false
    property string mode: ""
    // Slide offset (px, <= 0) when the running transition started.
    property real from: 0
    property real progress: 1
    // The last open and close (`ui inspect`): start offset and geometry samples.
    property var transitions: ({ open: null, close: null })

    // The notch at full size, hanging from the edge; it only moves.
    readonly property var placed: {
        const left = Math.round((length - Theme.notchWidth) / 2);
        // No frame edge to hang from: square top, no tails.
        const tail = edgeless ? 0 : Theme.panelTail;
        return Geo.normalize(Geo.placed(left, left + Theme.notchWidth, Theme.notchDepth, length, tail, Theme.panelRadius), length);
    }
    // Fully behind the edge: moved up by its depth.
    readonly property real hidden: -placed.w
    readonly property real slide: slideFor(shown)
    readonly property var drawn: mode !== "" || shown ? placed : null
    readonly property bool active: drawn !== null
    readonly property bool settled: shown && mode === ""
    readonly property real slideTop: originY + slide
    // In surface coordinates (the canonical shape hung from the edge).
    readonly property string outline: Geo.outline(drawn, { ox: originX, oy: slideTop })
    readonly property var blurParts: Geo.hangingBlurParts(drawn, originX, slideTop)

    // Slide offset of mode m from `from` at progress p.
    function slideAt(m: string, f: real, p: real): real {
        if (m === "open")
            return f + (0 - f) * Geo.easeOutCubic(p);
        return f + (hidden - f) * Geo.easeInCubic(p);
    }

    // The offset drawn, as if `shown` were `visible` (start() samples what
    // was on screen before `shown` changed).
    function slideFor(visible: bool): real {
        if (mode !== "")
            return slideAt(mode, from, progress);
        return visible ? 0 : hidden;
    }

    function rectAt(offset: real): var {
        return {
            x: Math.round(originX + placed.top),
            y: Math.round(originY + offset),
            width: Math.round(placed.bottom - placed.top),
            height: Math.round(placed.w),
            tails: [Math.round(placed.aT), Math.round(placed.aB)],
            corners: [Math.round(placed.bT), Math.round(placed.bB)]
        };
    }

    function start(m: string): void {
        // What was on screen before `shown` changed.
        const wasDrawn = mode !== "" || m === "close";
        const now = slideFor(m === "close");
        animation.stop();
        if (m === "close" && !wasDrawn) {
            mode = "";
            return;
        }
        from = mode === "" && m === "open" ? hidden : now;
        mode = m;
        // Geometry samples of this transition at fixed progress values
        // (computed now, not captured frames).
        const t = Object.assign({}, transitions);
        t[m] = { from: Math.round(from), samples: [0.1, 0.25, 0.5, 0.75, 0.9].map(p => rectAt(slideAt(m, from, p))) };
        transitions = t;
        progress = 0;
        animation.duration = m === "open" ? Theme.panelOpenMs : Theme.panelCloseMs;
        animation.start();
    }

    onShownChanged: {
        if (shown)
            osd = Osd.current;
        start(shown ? "open" : "close");
    }
    Component.onCompleted: {
        if (shown) {
            osd = Osd.current;
            start("open");
        }
    }

    Connections {
        target: Osd

        function onCurrentChanged(): void {
            if (notch.shown && Osd.current !== null)
                notch.osd = Osd.current;
        }
    }

    NumberAnimation {
        id: animation

        target: notch
        property: "progress"
        from: 0
        to: 1
        easing.type: Easing.Linear
        onFinished: {
            if (notch.mode === "close")
                notch.osd = null;
            notch.mode = "";
        }
    }

    // For `ui inspect`: the drawn content rect in surface coordinates.
    function inspect(): var {
        if (!drawn)
            return null;
        return Object.assign({ mode: mode, progress: progress, settled: settled }, { drawn: rectAt(slide) });
    }

    // The content slides with the shape, cut at the edge (it never shows
    // over the frame).
    Item {
        x: notch.originX + notch.placed.top
        y: notch.originY
        width: notch.placed.bottom - notch.placed.top
        height: notch.placed.w
        clip: true
        visible: notch.drawn !== null

        OsdCard {
            y: notch.slide
            state: notch.osd
        }
    }
}
