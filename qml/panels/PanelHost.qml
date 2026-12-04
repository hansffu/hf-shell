import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.services
import qs.theme
import "PanelGeometry.js" as Geo

// The open panel of one bar, drawn inside the bar's own layer surface.
//
// The panel is part of the bar's surface, not a window of its own: niri
// computes background effects (blur, xray) per surface, so a separate panel
// surface got its own blur, sampled from whatever was behind it (a window),
// while the bar's came from the wallpaper, with a hard edge between them.
// One surface gives one effect. The bar (the whole-output frame surface)
// takes the keyboard while a panel is drawn (Escape), and
// limits input and blur to the frame plus the panel's shape (`inputRect`,
// `blurParts`, in surface coordinates). The host covers the frame's hole
// (below the top edge, above the bottom one), so a panel at a screen edge
// joins the frame's edge.
//
// Not an xdg popup either: a grabbing popup needs an input serial, so it
// can't be opened from the CLI or a keybinding. While a panel is open, the
// bar takes input on its whole output and dismisses on a click outside the
// panel and the strip (another bar button switches panels with one click);
// the other outputs get a transparent "scrim" window that leaves their
// strip free.
//
// One shape is drawn per bar (`drawn`, PanelGeometry's canonical geometry)
// and the host animates it: open grows it out of the button (the anchor),
// close shrinks it back, and switching to another panel morphs it in one
// continuous motion (a "blob" stretching toward the new button; how much
// blob depends on the distance, see Theme.panelBlob*). Content is created
// per opening (keyed by PanelState.current.gen): state resets on every
// open, an item of an older opening can only dismiss that opening, and
// outgoing content fades out inside the same shape.
Item {
    id: host

    required property ShellScreen screen
    // Bar button per panel name; the panel opens level with it.
    property var buttons: ({})

    readonly property var current: PanelState.current
    // Key ("name#gen") of the panel open on this bar, or "".
    readonly property string currentKey: current !== null && current.output === screen?.name ? current.name + "#" + current.gen : ""
    // The open panel on this bar (the transition's target), or null.
    property Item panel: null
    // Openings present: the open one and outgoing ones still fading out.
    readonly property int panelCount: repeater.count
    // Something is drawn: a shape (even with no content left, e.g. closing
    // in a switch's content gap) or an opening. The bar stays on Overlay.
    readonly property bool active: drawn !== null || panelCount > 0

    // The running (or last) transition: mode "open" | "close" | "switch"
    // ("" at rest), canonical geometries from/to, blob factor, and
    // `progress` 0..1 (linear; each mode applies its own easing).
    property string mode: ""
    property var from: null
    // Close target (collapsed); open/switch follow the open panel's live
    // placement (its content may still be laying out).
    property var closeTo: null
    readonly property var to: mode === "close" ? closeTo : panel?.placed ?? closeTo
    property real blobFactor: 0
    property real progress: 1
    property int transitionId: 0
    // The last retarget: progress of the interrupted transition, the
    // geometry drawn then, and that transition's geometry recomputed at that
    // progress (`ui inspect`: the new transition must start from it).
    property var retarget: null
    // The opening a close shrinks into.
    property Item leaving: null

    // The drawn shape (normalized canonical geometry), or null.
    readonly property var drawn: {
        if (mode !== "")
            return Geo.normalize(geometryAt(progress), height);
        return panel ? Geo.normalize(panel.placed, height) : null;
    }
    readonly property string outline: Geo.outline(drawn)
    readonly property var blurParts: Geo.blurParts(drawn, x, y)
    readonly property bool settled: panel !== null && mode === ""
    // Where the open panel takes input, in surface (= screen) coordinates
    // (the bar and the scrim use it): the drawn rect
    // clipped to its content (nothing while closing). A click there on
    // content that is still invisible is absorbed, not a dismissal.
    readonly property rect inputRect: {
        if (!panel || !drawn)
            return Qt.rect(0, 0, 0, 0);
        const top = Math.max(panel.contentTop, Math.round(drawn.top));
        const bottom = Math.min(panel.contentTop + panel.contentHeight, Math.round(drawn.bottom));
        return Qt.rect(x, y + top, Math.round(Math.min(drawn.w, panel.contentWidth)), Math.max(0, bottom - top));
    }
    // Extra width the bar needs: the drawn shape stays within the larger
    // transition endpoint (squeeze and melting tails only shrink it), so
    // this does not depend on which openings still exist.
    readonly property int panelWidth: Math.ceil(Math.max(Geo.extent(drawn), mode !== "" ? Math.max(Geo.extent(from), Geo.extent(to)) : 0))

    readonly property var blobSettings: ({
            stretch: Theme.panelBlobStretch,
            curve: Theme.panelBlobCurve,
            squeeze: Theme.panelBlobSqueeze,
            plateau: Theme.panelBlobPlateau,
            radius: Theme.panelBlobRadius
        })

    function geometryFor(m: string, a: var, b: var, f: real, p: real): var {
        if (m === "open")
            return Geo.mix(a, b, Geo.easeOutCubic(p));
        if (m === "close")
            return Geo.mix(a, b, Geo.easeInCubic(p));
        return Geo.blob(a, b, p, f, blobSettings);
    }

    function geometryAt(p: real): var {
        return geometryFor(mode, from, to, blobFactor, p);
    }

    // 0 at or below Theme.panelBlobNear px between the anchors (a plain
    // morph), 1 at or beyond Theme.panelBlobFar, linear in between.
    function blobFor(distance: real): real {
        const near = Theme.panelBlobNear, far = Theme.panelBlobFar;
        return far <= near ? 1 : Geo.clamp01((distance - near) / (far - near));
    }

    // Content opacity of an opening in the current transition: the old
    // content fades out early, the new one in late, each from what it showed
    // when the transition started (`fadeFrom`).
    function opacityOf(item: Item): real {
        const p = progress;
        if (item === panel) {
            if (mode === "open")
                return Math.max(item.fadeFrom, Geo.easeOutCubic(p) * 2 - 1);
            if (mode === "switch")
                return Math.max(item.fadeFrom, Geo.clamp01((p - 0.55) / 0.45));
            return 1;
        }
        if (mode === "close")
            return Math.min(item.fadeFrom, Math.max(0, (1 - Geo.easeInCubic(p)) * 2 - 1));
        if (mode === "switch")
            return item.fadeFrom * Math.max(0, 1 - p / 0.35);
        return 0;
    }

    // Start a transition toward `target` (an opening) or, with null, close.
    function transitionTo(target: Item): void {
        // Sample what is on screen before anything changes.
        const now = drawn;
        const items = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (item)
                items.push(item);
        }
        for (const item of items)
            item.fadeFrom = item.contentOpacity;
        retarget = mode !== "" ? {
            progress: progress,
            geometry: now,
            recomputed: Geo.normalize(geometryAt(progress), height)
        } : null;
        animation.stop();

        const source = panel;
        if (target === null) {
            if (!now) {
                mode = "";
                panel = null;
                cleanup();
                return;
            }
            leaving = source ?? leaving;
            from = now;
            closeTo = Geo.collapsed(leaving ? leaving.placed : now, leaving ? leaving.anchorY : (now.top + now.bottom) / 2, height);
            mode = "close";
            panel = null;
        } else if (!now || now.w < 1) {
            from = now ?? Geo.collapsed(target.placed, target.anchorY, height);
            mode = "open";
            panel = target;
        } else {
            const origin = source ?? leaving;
            from = now;
            blobFactor = blobFor(origin ? Math.abs(target.anchorY - origin.anchorY) : 0);
            mode = "switch";
            panel = target;
        }
        // Outgoing content that is no longer visible goes at once (after
        // this call: it may run while the repeater creates a delegate).
        Qt.callLater(dropInvisible);
        let scale = 1;
        for (let i = 0; i < repeater.count; i++)
            scale = Math.max(scale, repeater.itemAt(i)?.animationScale ?? 1);
        const base = mode === "open" ? Theme.panelOpenMs : mode === "close" ? Theme.panelCloseMs : Theme.panelSwitchMs;
        transitionId += 1;
        animation.transitionId = transitionId;
        animation.duration = base * scale;
        progress = 0;
        animation.start();
    }

    function transitionDone(id: int): void {
        if (id !== transitionId)
            return; // a stale finish of an interrupted transition
        if (mode === "close")
            leaving = null;
        mode = "";
        cleanup();
    }

    function dropInvisible(): void {
        const keys = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (item && item !== panel && item.closing && item.fadeFrom <= 0)
                keys.push(item.key);
        }
        for (const key of keys)
            finished(key);
    }

    // Drop every opening that is not the open panel.
    function cleanup(): void {
        const keys = [];
        for (let i = 0; i < openings.count; i++) {
            if (!panel || openings.get(i).key !== panel.key)
                keys.push(openings.get(i).key);
        }
        for (const key of keys)
            finished(key);
    }

    NumberAnimation {
        id: animation

        property int transitionId: 0

        target: host
        property: "progress"
        from: 0
        to: 1
        easing.type: Easing.Linear
        onFinished: host.transitionDone(transitionId)
    }

    // Openings outlive PanelState so their content can fade out: one entry
    // per opening, `closing` once PanelState moved on.
    ListModel {
        id: openings
    }

    // For `ui inspect`.
    function inspectPanels(): var {
        const result = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (item)
                result.push({
                    key: item.key,
                    gen: item.gen,
                    closing: item.closing,
                    progress: item.progress,
                    opacity: item.contentOpacity,
                    fadeFrom: item.fadeFrom,
                    draft: item.content?.hasDraft?.() ?? null
                });
        }
        return result;
    }

    function inspectTransition(): var {
        return {
            mode: mode,
            blob: blobFactor,
            progress: progress,
            from: from,
            to: to,
            now: drawn,
            // While a transition runs: its geometry half-way, and frames
            // sampled from early to late.
            at: mode !== "" ? Geo.normalize(geometryAt(0.5), height) : null,
            samples: mode !== "" ? [0.1, 0.25, 0.5, 0.75, 0.9].map(p => Geo.normalize(geometryAt(p), height)) : [],
            retarget: retarget
        };
    }

    function sync(): void {
        for (let i = 0; i < openings.count; i++) {
            if (openings.get(i).key !== currentKey)
                openings.setProperty(i, "closing", true);
        }
        let found = false;
        for (let i = 0; i < openings.count; i++)
            found = found || openings.get(i).key === currentKey;
        if (currentKey !== "" && !found)
            openings.append({ key: currentKey, closing: false }); // its item starts the transition
        else if (currentKey === "" && (panel !== null || mode !== ""))
            transitionTo(null);
    }

    function finished(key: string): void {
        for (let i = 0; i < openings.count; i++) {
            if (openings.get(i).key === key) {
                openings.remove(i);
                return;
            }
        }
    }

    onCurrentKeyChanged: sync()
    Component.onCompleted: sync()

    readonly property var components: ({
            clock: clockPanel,
            notifications: notificationsPanel,
            bluetooth: bluetoothPanel,
            network: networkPanel,
            sound: soundPanel,
            settings: settingsPanel,
            tray: trayPanel,
            sysmon: sysmonPanel,
            screen: screenPanel,
            kit: PanelState.kitFixture ? kitPanel : null
        })

    Component {
        id: clockPanel

        ClockPanel {}
    }

    Component {
        id: notificationsPanel

        NotificationsPanel {}
    }

    Component {
        id: bluetoothPanel

        BluetoothPanel {}
    }

    Component {
        id: networkPanel

        NetworkPanel {}
    }

    Component {
        id: soundPanel

        SoundPanel {}
    }

    Component {
        id: settingsPanel

        SettingsPanel {}
    }

    Component {
        id: trayPanel

        TrayPanel {}
    }

    Component {
        id: sysmonPanel

        SystemMonitorPanel {}
    }

    Component {
        id: screenPanel

        ScreenToolkitPanel {}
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

    // A panel is open on this bar: the bar takes input on the whole output
    // (Bar.qml), so a click outside the panel dismisses it there.
    readonly property bool catchesOutside: currentKey !== "" && UiState.barVisible(screen?.name ?? "")
    // The bar catches them itself while it shows notification popups (the
    // cards must stay above the catcher), with the panel on another output.
    property bool popupsCatchOutside: false

    // Outside-click catcher on the other outputs (and this one while its bar
    // is hidden). On the panel's own output the bar surface itself catches
    // outside clicks: an input hole in a separate surface above the bar
    // only reached the compositor with the scrim's next frame, so it went
    // stale when the panel changed size.
    Variants {
        model: host.current !== null && !host.catchesOutside && !host.popupsCatchOutside ? [host.current.gen] : []

        PanelWindow {
            id: scrim

            required property int modelData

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

    // The one shape is painted by the bar (Bar.qml, `outline` in this
    // item's coordinates), together with the frame, as one translucent layer.

    // Content, one per opening (see `openings`).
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
            // The panels' "screen" is the frame's hole: tails into the screen
            // edge join the frame's top/bottom edge. Geometry is in host
            // coordinates (y from the hole's top, `originY` on screen).
            readonly property int screenHeight: host.height
            readonly property int originY: host.y
            readonly property int tail: Theme.panelTail
            readonly property int contentWidth: loader.implicitWidth
            readonly property int contentHeight: Math.min(loader.implicitHeight, screenHeight)
            // Content taller than the screen scrolls inside the panel.
            readonly property bool scrollable: loader.implicitHeight > screenHeight
            // Centred on its bar button (on the screen without one). Sampled
            // for placement when the panel is created (and again only if the
            // button's height changes): mapToItem() is not a live binding to
            // the button's scene position, so a bar relayout while the panel
            // is open does not move it.
            readonly property real anchorY: button ? button.mapToItem(host, 0, button.height / 2).y : screenHeight / 2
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
            // Height of the finished shape, tails included.
            readonly property int shapeHeight: Math.min((atTop ? 0 : tail) + contentHeight + (atBottom ? 0 : tail), screenHeight - (contentTop - (atTop ? 0 : tail)))
            // The shape at rest.
            // No frame edges: a panel meets the screen's top/bottom square.
            readonly property var placed: Geo.placed(contentTop, contentTop + contentHeight, contentWidth, screenHeight, tail, Theme.panelRadius, Theme.frameEdge > 0 ? tail : 0)

            // The content item (for `ui inspect`).
            readonly property var content: loader.item
            // Content may slow the animations down (the e2e kit fixture does).
            readonly property real animationScale: loader.item?.animationScale ?? 1
            // Content opacity when the current transition started.
            property real fadeFrom: 0
            readonly property real contentOpacity: host.opacityOf(win)
            // 0..1 through the transition it takes part in (1 at rest).
            readonly property real progress: host.mode !== "" && (win === host.panel || closing) ? host.progress : 1
            // For `ui inspect` (PanelState.window is the open opening).
            readonly property bool settled: win === host.panel && host.settled
            readonly property rect inputRect: win === host.panel ? host.inputRect : Qt.rect(0, 0, 0, 0)
            readonly property var blurParts: host.blurParts
            readonly property var shape: host.drawn ? {
                top: host.drawn.top,
                bottom: host.drawn.bottom,
                width: host.drawn.w,
                tail: Math.max(host.drawn.aT, host.drawn.aB, host.drawn.cT, host.drawn.cB)
            } : null

            // This panel's opening geometry at (linear) progress p.
            function geometryAt(p: real): var {
                const g = Geo.mix(Geo.collapsed(placed, anchorY, screenHeight), placed, p);
                return { top: g.top, bottom: g.bottom, width: g.w, tail: tail * p };
            }

            width: host.panelWidth
            height: screenHeight
            focus: !closing
            Keys.onEscapePressed: PanelState.dismiss(gen)

            onClosingChanged: {
                if (!closing)
                    return;
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
            }

            // The content sits at its final place, clipped to the drawn rect
            // and faded by the transition.
            Item {
                id: reveal

                y: host.drawn ? host.drawn.top : 0
                width: host.drawn ? host.drawn.w : 0
                height: host.drawn ? Math.max(0, host.drawn.bottom - host.drawn.top) : 0
                clip: true
                opacity: win.contentOpacity
                // Interactive only while it is the open panel and visible;
                // Escape (on the panel item) works from the first frame.
                enabled: win === host.panel && opacity > 0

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
                if (closing)
                    return;
                PanelState.window = win;
                win.forceActiveFocus();
                host.transitionTo(win);
            }
            Component.onDestruction: {
                if (host.panel === win)
                    host.panel = null;
                if (host.leaving === win)
                    host.leaving = null;
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
            }
        }
    }
}
