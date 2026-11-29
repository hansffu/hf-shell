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
    // The open panel on this bar, or null.
    readonly property Item panel: repeater.count > 0 ? repeater.itemAt(0) : null
    // Extra width the bar needs for it.
    readonly property int panelWidth: panel?.implicitWidth ?? 0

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

            title: "Kit"

            Loader {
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
            // Top layer with the bar, so it leaves a hole where the panel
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
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: PanelState.dismiss(modelData)
            }
        }
    }

    // The panel itself, keyed "name#gen".
    //
    // Shape: one surface with the bar strip (same colour, square on the bar
    // side), rounded outer corners, and concave "tails" joining it to the bar
    // above/below or, where it touches the top/bottom screen edge, to that
    // edge right of the panel.
    Repeater {
        id: repeater

        model: host.current !== null && host.current.output === host.screen?.name ? [host.current.name + "#" + host.current.gen] : []

        Item {
            id: win

            required property string modelData
            readonly property string name: modelData.split("#")[0]
            readonly property int gen: parseInt(modelData.split("#")[1])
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
            // The slide-in has finished (for `ui inspect`: targets are final).
            readonly property bool settled: frame.x === 0
            // Where the panel takes input, in bar coordinates (static: not
            // moved by the slide).
            readonly property rect inputRect: Qt.rect(host.x + x, contentTop, contentWidth, contentHeight)

            // Outline in panel coordinates (SVG; arc sweep 1 = convex
            // corner, 0 = concave tail).
            readonly property string outline: {
                const w = contentWidth, t = tail, r = Math.min(radius, contentWidth / 2, contentHeight / 2);
                const top = padTop, bottom = padTop + contentHeight;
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
                return d + `L 0 0 A ${t} ${t} 0 0 0 ${t} ${top} Z`;
            }

            // Background blur with the panel's exact shape, in bar
            // coordinates (ext-background-effect: the bar requests the strip
            // plus these). Each tail is a t×t square minus the circle its
            // curve follows; absent tails are empty. Shifted with the
            // slide-in so the blur never runs ahead of the painted panel.
            readonly property var blurParts: {
                const w = contentWidth, t = tail, b = padTop + contentHeight;
                const ox = host.x + x + Math.round(frame.x), oy = y;
                const none = null;
                const tailPart = (on, sx, sy, cx, cy) => on ? {
                    square: { x: ox + sx, y: oy + sy, width: t, height: t },
                    circle: { x: ox + cx - t, y: oy + cy - t, width: 2 * t, height: 2 * t }
                } : { square: none, circle: none };
                return {
                    panel: { x: ox, y: oy + padTop, width: w, height: contentHeight },
                    tails: [
                        tailPart(!atTop, 0, 0, t, 0), // into the bar, above
                        tailPart(!atBottom, 0, b, t, b + t), // into the bar, below
                        tailPart(atTop, w, 0, w + t, t), // into the top edge
                        tailPart(atBottom, w, b - t, w + t, b - t) // into the bottom edge
                    ]
                };
            }

            y: contentTop - padTop
            implicitWidth: contentWidth + (atTop || atBottom ? tail : 0)
            implicitHeight: Math.min(padTop + contentHeight + padBottom, screenHeight - y)
            width: implicitWidth
            height: implicitHeight
            clip: true

            Item {
                id: frame

                width: win.width
                height: win.height
                focus: true
                Keys.onEscapePressed: PanelState.dismiss(win.gen)

                // Slide out of the bar on every open.
                NumberAnimation on x {
                    from: -win.implicitWidth
                    to: 0
                    duration: 140
                    easing.type: Easing.OutCubic
                }

                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer

                    ShapePath {
                        fillColor: Theme.panelBg
                        strokeWidth: -1

                        PathSvg {
                            path: win.outline
                        }
                    }
                }

                Flickable {
                    y: win.padTop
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
                            // include the slide and scroll offsets) are screen
                            // coordinates.
                            item.origin = Qt.point(0, 0);
                            PanelState.content = item;
                        }
                    }
                }
            }

            Component.onCompleted: {
                frame.forceActiveFocus();
                PanelState.window = win;
            }
            Component.onDestruction: {
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
            }
        }
    }
}
