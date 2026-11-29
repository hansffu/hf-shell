import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import qs.services
import qs.theme

// The open panel of one bar, drawn inside the bar's own layer surface.
//
// The panel is part of the bar's surface, not a window of its own: niri
// computes background effects (blur, xray) per surface, so a separate panel
// surface got its own blur, sampled from whatever was behind it (a window),
// while the bar's came from the wallpaper, with a hard edge between them.
// One surface gives one effect. The bar widens while a panel is open (its
// exclusive zone stays the bar strip), takes the keyboard (Escape), and
// limits input and blur to the strip plus the panel's shape (`inputRect`,
// `blurParts`, in bar coordinates).
//
// Not an xdg popup either: a grabbing popup needs an input serial, so it
// can't be opened from the CLI or a keybinding. Outside clicks hit a
// transparent "scrim" window on every output while any panel is open; it
// leaves the bar strip free (another bar button switches panels with one
// click) and has a hole where the panel takes input.
//
// The panel and the scrims are created per opening (keyed by
// PanelState.current.gen): content state resets on every open, and an item
// of an older opening can only dismiss that opening.
Item {
    id: host

    required property ShellScreen screen
    // Bar button per panel name; the panel opens level with it.
    property var buttons: ({})

    readonly property var current: PanelState.current
    // Key ("name#gen") of the panel open on this bar, or "".
    readonly property string currentKey: current !== null && current.output === screen?.name ? current.name + "#" + current.gen : ""
    // The open panel on this bar (not one that is closing), or null.
    property Item panel: null
    // Panels still playing their close animation. A new opening on this
    // bar waits for them, so only one panel is drawn (and blurred) at a time.
    property int closingCount: 0
    // The panel that is drawn: one closing, else the open one.
    readonly property Item drawnPanel: {
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (item?.closing)
                return item;
        }
        return panel;
    }
    // Panels drawn, including ones playing their close animation.
    readonly property int panelCount: repeater.count
    // Extra width the bar needs for them.
    readonly property int panelWidth: {
        let w = 0;
        for (let i = 0; i < repeater.count; i++)
            w = Math.max(w, repeater.itemAt(i)?.implicitWidth ?? 0);
        return w;
    }

    // Panels outlive their opening so they can animate out: one entry per
    // drawn panel, `closing` once PanelState moved on.
    ListModel {
        id: openings
    }

    // For `ui inspect`.
    function inspectPanels(): var {
        const result = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (item)
                result.push({ key: item.key, gen: item.gen, closing: item.closing, progress: item.progress });
        }
        return result;
    }

    function countClosing(): void {
        let n = 0;
        for (let i = 0; i < openings.count; i++)
            n += openings.get(i).closing ? 1 : 0;
        closingCount = n;
    }

    function sync(): void {
        for (let i = 0; i < openings.count; i++) {
            if (openings.get(i).key !== currentKey)
                openings.setProperty(i, "closing", true);
        }
        countClosing();
        let found = false;
        for (let i = 0; i < openings.count; i++)
            found = found || openings.get(i).key === currentKey;
        if (currentKey !== "" && !found)
            openings.append({ key: currentKey, closing: false });
    }

    function finished(key: string): void {
        for (let i = 0; i < openings.count; i++) {
            if (openings.get(i).key === key) {
                openings.remove(i);
                countClosing();
                return;
            }
        }
    }

    onCurrentKeyChanged: sync()
    Component.onCompleted: sync()

    readonly property var components: ({
            clock: clockPanel,
            kit: PanelState.kitFixture ? kitPanel : null
        })

    Component {
        id: clockPanel

        ClockPanel {}
    }

    // E2E-only panel (HF_SHELL_E2E_KIT_PANEL): fixture content in the shared
    // chrome, without a bar button.
    Component {
        id: kitPanel

        Panel {
            property point origin
            readonly property real animationScale: fixture.item?.animationScale ?? 1

            title: "Kit"

            Loader {
                id: fixture

                source: PanelState.kitFixture
            }
        }
    }

    // Outside-click catcher.
    Variants {
        model: host.current !== null ? [host.current.gen] : []

        PanelWindow {
            id: scrim

            required property int modelData
            // The open panel when it is on this output: the scrim shares the
            // Overlay layer with the bar, so it leaves a hole where the panel
            // takes input.
            readonly property var panel: PanelState.window?.screen === host.screen ? PanelState.window : null

            screen: host.screen
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            // Leave the bar clickable; cover the strip when the bar is hidden.
            margins.left: UiState.barVisible(host.screen?.name ?? "") ? Theme.barWidth : 0
            exclusionMode: ExclusionMode.Ignore
            color: "transparent"
            surfaceFormat.opaque: false
            mask: Region {
                width: scrim.width
                height: scrim.height

                RectRegion {
                    intersection: Intersection.Subtract
                    rect: scrim.panel ? {
                        x: scrim.panel.inputRect.x - scrim.margins.left,
                        y: scrim.panel.inputRect.y,
                        width: scrim.panel.inputRect.width,
                        height: scrim.panel.inputRect.height
                    } : null
                }
            }

            // New namespace; no blur rule should match it.
            WlrLayershell.namespace: "hf-shell-scrim"
            // Same layer as the bar while a panel is open (Overlay: above
            // fullscreen windows too).
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: PanelState.dismiss(modelData)
            }
        }
    }

    // The panels, one per opening (see `openings`).
    //
    // Shape: one surface with the bar strip (same colour, square on the bar
    // side), rounded outer corners, and concave "tails" joining it to the bar
    // above/below or, where it touches the top/bottom screen edge, to that
    // edge right of the panel. It grows out of its anchor (the button's
    // centre) on open and shrinks back into it on close: the drawn rect,
    // tails, blur and content clip follow `progress`.
    Repeater {
        id: repeater

        model: openings

        Item {
            id: win

            required property string key
            required property bool closing
            readonly property string name: key.split("#")[0]
            readonly property int gen: parseInt(key.split("#")[1])
            readonly property ShellScreen screen: host.screen
            readonly property Item button: host.buttons[name] ?? null
            readonly property int screenHeight: host.height
            readonly property int tail: Theme.panelTail
            readonly property int radius: Theme.panelRadius
            readonly property int contentWidth: loader.implicitWidth
            readonly property int contentHeight: Math.min(loader.implicitHeight, screenHeight)
            // Content taller than the screen scrolls inside the panel.
            readonly property bool scrollable: loader.implicitHeight > screenHeight
            // Centred on its bar button (on the screen without one). Sampled
            // for placement when the panel is created (and again only if the
            // button's height changes): mapToItem() is not a live binding to
            // the button's scene position, so a bar relayout while the panel
            // is open does not move it.
            readonly property real anchorY: button ? button.mapToItem(null, 0, button.height / 2).y : screenHeight / 2
            // Top of the content in screen coordinates: centred on the anchor,
            // kept on screen, and snapped to an edge when a tail into the bar
            // would not fit between the panel and that edge.
            readonly property int contentTop: {
                let y = Math.round(anchorY - contentHeight / 2);
                y = Math.max(0, Math.min(y, screenHeight - contentHeight));
                if (y < tail)
                    return 0;
                if (y + contentHeight > screenHeight - tail)
                    return screenHeight - contentHeight;
                return y;
            }
            readonly property bool atTop: contentTop <= 0
            readonly property bool atBottom: contentTop + contentHeight >= screenHeight
            readonly property string edge: atTop && atBottom ? "both" : atTop ? "top" : atBottom ? "bottom" : "none"
            readonly property int padTop: atTop ? 0 : tail
            readonly property int padBottom: atBottom ? 0 : tail
            // Height of the finished shape, tails included.
            readonly property int shapeHeight: Math.min(padTop + contentHeight + padBottom, screenHeight - (contentTop - padTop))

            // 0 = collapsed into the anchor, 1 = open (eased by the animations).
            property real progress: 0
            // Content may slow the animation down (the e2e kit fixture does).
            readonly property real animationScale: loader.item?.animationScale ?? 1
            // Opens once no other panel on this bar is still closing.
            readonly property bool mayOpen: !closing && host.closingCount === 0
            // The open animation has finished (for `ui inspect`: targets are final).
            readonly property bool settled: progress === 1 && !closing
            // The drawn geometry at `progress`.
            readonly property var shape: geometryAt(progress)
            // Where the panel takes input, in bar coordinates: the drawn part
            // of the content rect (nothing while closing), so a click on a
            // part not drawn yet reaches the scrim.
            readonly property rect inputRect: {
                if (closing)
                    return Qt.rect(0, 0, 0, 0);
                const top = Math.max(contentTop, Math.round(shape.top));
                const bottom = Math.min(contentTop + contentHeight, Math.round(shape.bottom));
                return Qt.rect(host.x, top, Math.round(shape.width), Math.max(0, bottom - top));
            }

            // Drawn rect (screen y, x from the bar edge) and tail size at
            // progress p: the top and bottom move from the anchor to their
            // final place (an edge the panel touches stays put), the width
            // and the tails grow from nothing.
            function geometryAt(p: real): var {
                const lerp = (a, b) => a + (b - a) * p;
                const finalBottom = contentTop + contentHeight;
                return {
                    top: atTop ? 0 : lerp(anchorY, contentTop),
                    bottom: atBottom ? screenHeight : lerp(anchorY, finalBottom),
                    width: contentWidth * p,
                    tail: tail * p
                };
            }

            // Outline in panel coordinates = screen y (SVG; arc sweep 1 =
            // convex corner, 0 = concave tail).
            readonly property string outline: {
                const g = shape, w = g.width, t = g.tail, top = g.top, bottom = g.bottom;
                if (w <= 0 || bottom <= top)
                    return "";
                const r = Math.min(radius * progress, w / 2, (bottom - top) / 2);
                let d;
                if (atTop)
                    d = `M 0 0 L ${w + t} 0 A ${t} ${t} 0 0 0 ${w} ${t} `;
                else
                    d = `M ${t} ${top} L ${w - r} ${top} A ${r} ${r} 0 0 1 ${w} ${top + r} `;
                if (atBottom)
                    d += `L ${w} ${bottom - t} A ${t} ${t} 0 0 0 ${w + t} ${bottom} L 0 ${bottom} `;
                else
                    d += `L ${w} ${bottom - r} A ${r} ${r} 0 0 1 ${w - r} ${bottom} L ${t} ${bottom} A ${t} ${t} 0 0 0 0 ${bottom + t} `;
                if (atTop)
                    return d + "Z";
                return d + `L 0 ${top - t} A ${t} ${t} 0 0 0 ${t} ${top} Z`;
            }

            // Background blur with the drawn shape, in bar coordinates
            // (ext-background-effect: the bar requests the strip plus these).
            // Each tail is a t×t square minus the circle its curve follows;
            // absent tails are null.
            readonly property var blurParts: {
                const g = shape, w = Math.round(g.width), t = Math.round(g.tail);
                const top = Math.round(g.top), b = Math.round(g.bottom), ox = host.x;
                if (w <= 0 || b <= top)
                    return null;
                const tailPart = (on, sx, sy, cx, cy) => on && t > 0 ? {
                    square: { x: ox + sx, y: sy, width: t, height: t },
                    circle: { x: ox + cx - t, y: cy - t, width: 2 * t, height: 2 * t }
                } : { square: null, circle: null };
                return {
                    panel: { x: ox, y: top, width: w, height: b - top },
                    radius: Math.round(Math.min(radius * progress, w / 2, (b - top) / 2)),
                    tails: [
                        tailPart(!atTop, 0, top - t, t, top - t), // into the bar, above
                        tailPart(!atBottom, 0, b, t, b + t), // into the bar, below
                        tailPart(atTop, w, 0, w + t, t), // into the top edge
                        tailPart(atBottom, w, b - t, w + t, b - t) // into the bottom edge
                    ]
                };
            }

            implicitWidth: contentWidth + (atTop || atBottom ? tail : 0)
            implicitHeight: shapeHeight
            width: implicitWidth
            height: screenHeight
            focus: !closing
            Keys.onEscapePressed: PanelState.dismiss(gen)

            NumberAnimation {
                id: openAnimation

                target: win
                property: "progress"
                to: 1
                duration: Theme.panelOpenMs * win.animationScale
                easing.type: Easing.OutCubic
            }

            NumberAnimation {
                id: closeAnimation

                target: win
                property: "progress"
                to: 0
                duration: Theme.panelCloseMs * win.animationScale
                easing.type: Easing.InCubic
                onFinished: host.finished(win.key)
            }

            onClosingChanged: {
                if (!closing)
                    return;
                if (host.panel === win)
                    host.panel = null;
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
                openAnimation.stop();
                // Never drawn (it was waiting for another panel to close):
                // nothing to animate.
                if (progress === 0)
                    host.finished(win.key);
                else
                    closeAnimation.start();
            }
            onMayOpenChanged: {
                if (mayOpen && progress === 0 && !openAnimation.running)
                    openAnimation.start();
            }

            Shape {
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                visible: win.outline !== ""

                ShapePath {
                    fillColor: Theme.panelBg
                    strokeWidth: -1

                    PathSvg {
                        path: win.outline
                    }
                }
            }

            // The content sits at its final place, revealed by the growing
            // rect and fading in over the second half of the animation.
            Item {
                id: reveal

                y: win.shape.top
                width: win.shape.width
                height: Math.max(0, win.shape.bottom - win.shape.top)
                clip: true
                opacity: Math.max(0, win.progress * 2 - 1)
                // Interactive only while open and visible; Escape (on the
                // panel item) works from the first frame.
                enabled: !win.closing && opacity > 0

                Flickable {
                    y: win.contentTop - reveal.y
                    width: win.contentWidth
                    height: win.contentHeight
                    clip: true
                    contentWidth: loader.implicitWidth
                    contentHeight: loader.implicitHeight
                    interactive: win.scrollable
                    boundsBehavior: Flickable.StopAtBounds

                    Loader {
                        id: loader

                        sourceComponent: host.components[win.name] ?? null
                        onLoaded: {
                            // The bar's surface starts at the screen's origin,
                            // so scene coordinates (mapToItem(null, …), which
                            // include the scroll offset) are screen coordinates.
                            item.origin = Qt.point(0, 0);
                            if (!win.closing)
                                PanelState.content = item;
                        }
                    }
                }
            }

            Component.onCompleted: {
                host.panel = win;
                PanelState.window = win;
                win.forceActiveFocus();
                if (mayOpen)
                    openAnimation.start();
            }
            Component.onDestruction: {
                if (host.panel === win)
                    host.panel = null;
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
            }
        }
    }
}
