import QtQuick
import Quickshell
import qs.services
import qs.theme
import qs.widgets
import "../panels/PanelGeometry.js" as Geo

// The notification popups in one container joined to the frame's top-right
// corner (primary output): it hangs from the top edge and runs along the
// right edge, square into both, with a rounded outer (bottom-left) corner
// and concave tails into the top edge (left of it) and the right edge
// (below it). The geometry is PanelGeometry's canonical one mirrored onto
// the right edge (canonical "x from the bar" runs left from `originRight`,
// y = surface y from `originY`). The bar paints `outline` with the frame
// (one layer, one blur, the frame's shadow); this item holds the state,
// the animations and the cards.
//
// Container: drops out of the top edge at full size with the first popup
// (Theme.panelOpenMs) and slides back up behind it when the stack is empty
// (panelCloseMs), like the notch; while out, its height follows the cards.
// A stack taller than the hole is cut at the bottom (newest first stay).
//
// Cards (`rows`: the popups plus cards still leaving, kept in step with
// Notifications.popups as it changes, so every removal knows its kind at
// once): a new card drops in at the top from behind the edge and pushes the
// others down. A removed card plays its exit in its slot, then the gap
// closes (every card animates to its slot): a dismissal (close button, an
// action, the app) slides it off to the right under the edge; a timeout (or
// the oldest beyond five) rises and fades.
// The last card, timed out or cleared, goes up with the container instead;
// the last one dismissed slides out first, then the empty container goes.
// Leaving cards take no input and keep their last content. Countdowns live
// in Notifications, so a stack moving to another output keeps them; the
// old output's stack freezes its cards and leaves.
Item {
    id: stack

    // This bar is the primary output's (the popups show here).
    required property bool primary
    // The right edge it hangs on and the top edge (surface coordinates),
    // and the height it may use.
    required property real originRight
    required property real originY
    required property real holeHeight
    // Who draws it (the output), for the hover pauses it reports.
    required property string owner
    // The output's width: the cards grow with it (frame or not).
    required property real outputWidth
    // The frame shows without edges (`edge_width` 0).
    property bool edgeless: false

    readonly property int padding: 10
    readonly property int gap: 8
    readonly property int cardWidth: Theme.notificationWidthFor(outputWidth)
    readonly property int containerWidth: cardWidth + 2 * padding
    // Card moves (drop in, exits, closing gaps) and the timeout fade.
    readonly property int moveMs: 210
    readonly property int fadeMs: 150
    readonly property int riseBy: 28

    // The cards as drawn: the live popups here; a frozen copy once this bar
    // stops being the primary one (they leave with the container).
    property var kept: []
    onPrimaryChanged: {
        if (!primary)
            kept = Notifications.popups.slice();
        syncRows();
    }
    // Out while it has live cards or dismissed ones still sliding out
    // (from `rows`, which change together with the popups, so the container
    // never starts closing before a last card's slide); a clear doesn't wait
    // for a slide.
    // Set once `rows` is complete (syncRows, release), never mid-update.
    property bool shown: false
    property bool dismissRowShown: false
    function updateShown(): void {
        const live = rows.filter(r => leavingKinds[r.serial] === undefined).length;
        // Keep the row in place when the whole stack is leaving.
        if (primary && live > 0)
            dismissRowShown = live > 1;
        shown = primary && rows.some(r => leavingKinds[r.serial] === undefined || (leavingKinds[r.serial] === "dismiss" && !cleared));
    }
    // A clear happened since the last live card: the container leaves at once.
    property bool cleared: false
    // The cards drawn, in order: [{ serial, key }], the popups (or the
    // frozen copy) plus cards still leaving, each in its old place; and the
    // exit kind of each leaving one ("dismiss" | "timeout" |
    // "withContainer").
    property var rows: []
    property var leavingKinds: ({})
    readonly property int exiting: Object.keys(leavingKinds).length
    // Card heights per serial (reported by the cards): slots follow them.
    property var heights: ({})

    property string mode: ""
    // Where the running transition started, as a fraction of `hidden` (1 =
    // fully behind the edge): the cards are laid out after the popups
    // change, so the height (and with it `hidden`) can still change during
    // an open; in fractions it always starts hidden and ends in place.
    property real from: 0
    property real progress: 1
    // The container is out at rest: its height animates with the stack.
    property bool out: false
    // The last open and close (start fraction, start time) and the number
    // of closes started, for `ui inspect`.
    property var transitions: ({ open: null, close: null })
    property int closeCount: 0
    // The container finished going up, or came out again: cards that went
    // up with it can go.
    signal containerReset

    // Bumped when a card moves or resizes: input rects and targets follow
    // the animated positions.
    property int layoutRevision: 0
    // The bottom of the lowest card (card coordinates), at its drawn
    // (animated) place; the last non-zero one while the stack is empty (the
    // empty container leaving).
    readonly property real cardsBottom: {
        void layoutRevision;
        let bottom = 0;
        for (const item of cards.children) {
            if (item.isCard)
                bottom = Math.max(bottom, item.y + item.height);
        }
        return bottom;
    }
    property real lastBottom: 0
    onCardsBottomChanged: {
        if (cardsBottom > 0)
            lastBottom = cardsBottom;
        Qt.callLater(checkCut);
    }

    property real dismissRowHeight: dismissRowShown ? dismissAll.height + gap : 0
    Behavior on dismissRowHeight {
        enabled: stack.out && stack.shown
        NumberAnimation {
            id: dismissRowAnimation

            duration: stack.moveMs
            easing.type: Easing.OutCubic
        }
    }
    readonly property real targetHeight: Math.max(0, Math.min((cardsBottom > 0 ? cardsBottom : lastBottom) + 2 * padding + dismissRowHeight, holeHeight - Theme.panelTail))
    // Follows the card slots, which are animated already (drop in, gaps
    // closing), so the edge never lags behind a card; only a jump down (the
    // bottom card gone, nothing moves up) is animated. At once while not
    // out, and while a card's height animates (a replacement in place).
    property real shapeHeight: 0
    function resizing(): bool {
        for (const item of cards.children) {
            if (item.isCard && item.resizing)
                return true;
        }
        return false;
    }
    function followTarget(): void {
        if (!out || targetHeight >= shapeHeight - 2 || resizing()) {
            heightAnimation.stop();
            shapeHeight = targetHeight;
        } else if (!heightAnimation.running || heightAnimation.to !== targetHeight) {
            heightAnimation.to = targetHeight;
            heightAnimation.restart();
        }
    }
    onTargetHeightChanged: followTarget()
    onOutChanged: followTarget()
    NumberAnimation {
        id: heightAnimation

        target: stack
        property: "shapeHeight"
        duration: stack.moveMs
        easing.type: Easing.OutCubic
    }

    // Changes where the lowest card reached below the container's edge
    // while out (not capped): the edge must never cut through a card
    // (`ui inspect`).
    property int cutFrames: 0
    // Frames in which a card's content reached below its area (a card
    // growing after a replacement in place).
    property int spillFrames: 0
    function checkCut(): void {
        const cap = holeHeight - Theme.panelTail;
        if (out && cardsBottom + 2 * padding + dismissRowHeight <= cap && cardsBottom + padding + dismissRowHeight > shapeHeight + 0.5)
            cutFrames += 1;
    }
    onShapeHeightChanged: checkCut()

    // No frame edges: square into the screen's top and right edges.
    readonly property var placed: Geo.normalize(Geo.placed(0, shapeHeight, containerWidth, holeHeight, edgeless ? 0 : Theme.panelTail, Theme.panelRadius), holeHeight)
    // Fully behind the top edge, the tail below it included.
    readonly property real hidden: -(placed.bottom + placed.aB)
    readonly property real slide: fractionFor(shown) * hidden
    readonly property var drawn: active && shapeHeight > 0 ? placed : null
    readonly property bool active: mode !== "" || shown
    readonly property real slideTop: originY + slide
    readonly property string outline: Geo.outline(drawn, null, { mx: originRight, oy: slideTop })
    readonly property var blurParts: Geo.mirroredBlurParts(drawn, originRight, slideTop)

    // At rest: out, no card moving (exits, drop-ins, gaps closing), every
    // image resolved.
    readonly property bool settled: {
        if (!shown || mode !== "" || exiting > 0 || heightAnimation.running || dismissRowAnimation.running || shapeHeight !== targetHeight)
            return false;
        // Every card in its slot, nothing moving.
        void layoutRevision;
        for (const item of cards.children) {
            if (item.isCard && (item.moving || Math.abs(item.y - item.targetY) > 0.5 || item.card.imageLoading))
                return false;
        }
        return true;
    }

    // Fraction of `hidden` of mode m from `f` at progress p.
    function fractionAt(m: string, f: real, p: real): real {
        if (m === "open")
            return f * (1 - Geo.easeOutCubic(p));
        return f + (1 - f) * Geo.easeInCubic(p);
    }

    function fractionFor(visible: bool): real {
        if (mode !== "")
            return fractionAt(mode, from, progress);
        return visible ? 0 : 1;
    }

    function rectAt(offset: real): var {
        return {
            x: Math.round(originRight - placed.w),
            y: Math.round(originY + offset),
            width: Math.round(placed.w),
            height: Math.round(placed.bottom - placed.top),
            tails: [Math.round(placed.cT), Math.round(placed.aB)],
            corner: Math.round(placed.bB)
        };
    }

    function start(m: string): void {
        const wasDrawn = mode !== "" || m === "close";
        const now = fractionFor(m === "close");
        animation.stop();
        out = false;
        if (m === "close" && !wasDrawn) {
            mode = "";
            containerReset();
            return;
        }
        from = mode === "" && m === "open" ? 1 : now;
        mode = m;
        if (m === "close")
            closeCount += 1;
        const t = Object.assign({}, transitions);
        t[m] = { from: from, startedAt: Date.now() };
        transitions = t;
        progress = 0;
        animation.duration = m === "open" ? Theme.panelOpenMs : Theme.panelCloseMs;
        animation.start();
        if (m === "open")
            containerReset();
    }

    onShownChanged: {
        if (!shown)
            Notifications.clearHovers(owner);
        start(shown ? "open" : "close");
    }
    Component.onCompleted: {
        syncRows();
        shapeHeight = targetHeight;
        if (shown)
            start("open");
    }

    NumberAnimation {
        id: animation

        target: stack
        property: "progress"
        from: 0
        to: 1
        easing.type: Easing.Linear
        onFinished: {
            const closed = stack.mode === "close";
            stack.out = stack.mode === "open";
            stack.mode = "";
            if (closed) {
                if (!stack.primary)
                    stack.kept = [];
                stack.containerReset();
            }
        }
    }

    // The visible part of the container (surface coordinates): from the
    // top edge down to its sliding bottom.
    readonly property rect visibleRect: Qt.rect(originRight - containerWidth, originY, containerWidth, Math.max(0, slide + shapeHeight))

    // The live cards (not leaving), in order.
    function liveCards(): var {
        if (!shown)
            return [];
        void layoutRevision;
        const items = Array.from(cards.children).filter(item => item.isCard && !item.leaving);
        return rows.map(r => items.find(item => item.serial === r.serial)).filter(item => item);
    }

    // Where a card's slot starts (card coordinates): the cards above it and
    // their gaps.
    function slotTop(serial: int): real {
        let top = 0;
        for (const r of rows) {
            if (r.serial === serial)
                return top;
            top += (heights[r.serial] ?? 0) + gap;
        }
        return top;
    }

    function setHeight(serial: int, h: real): void {
        if (heights[serial] !== h)
            heights = Object.assign({}, heights, { [serial]: h });
    }

    // Keep `rows` in step with the popups: new ones on top, gone ones stay
    // in place as leaving cards (or go at once while nothing is drawn).
    function syncRows(): void {
        const source = primary ? Notifications.popups : kept;
        const next = source.map(p => ({ serial: p.serial, key: p.key }));
        const kinds = {};
        const last = source.length === 0;
        for (let i = 0; i < rows.length; i++) {
            const row = rows[i];
            if (next.some(r => r.serial === row.serial))
                continue;
            let kind = leavingKinds[row.serial];
            if (kind === undefined) {
                const why = Notifications.exitKinds[row.serial] ?? "dismiss";
                if (!active)
                    continue;
                kind = why === "clear" || (why === "timeout" && last && !Object.values(leavingKinds).includes("dismiss")) ? "withContainer" : why;
            }
            // After the nearest card above it that is still there.
            let at = 0;
            for (let j = i - 1; j >= 0; j--) {
                const k = next.findIndex(r => r.serial === rows[j].serial);
                if (k >= 0) {
                    at = k + 1;
                    break;
                }
            }
            next.splice(at, 0, row);
            kinds[row.serial] = kind;
            if (Notifications.exitKinds[row.serial] === "clear")
                cleared = true;
        }
        if (source.length > 0)
            cleared = false;
        leavingKinds = kinds;
        rows = next;
        // Heights of cards that went (dropped).
        const h = {};
        for (const r of next) {
            if (heights[r.serial] !== undefined)
                h[r.serial] = heights[r.serial];
        }
        if (Object.keys(h).length !== Object.keys(heights).length)
            heights = h;
        updateShown();
    }

    // A leaving card is done: it goes, the cards below close the gap.
    function release(serial: int): void {
        if (leavingKinds[serial] === undefined)
            return;
        const kinds = Object.assign({}, leavingKinds);
        delete kinds[serial];
        leavingKinds = kinds;
        rows = rows.filter(r => r.serial !== serial);
        const h = Object.assign({}, heights);
        delete h[serial];
        heights = h;
        updateShown();
    }

    onKeptChanged: syncRows()
    Connections {
        target: Notifications

        function onPopupsChanged(): void {
            stack.syncRows();
        }
        function onCleared(): void {
            stack.cleared = true;
            stack.updateShown();
        }
    }

    // A rect in stack coordinates cut to the visible container, or null.
    function visiblePart(x: real, y: real, w: real, h: real, topInset: real): var {
        const v = visibleRect;
        const left = Math.max(x, v.x), right = Math.min(x + w, v.x + v.width);
        const top = Math.max(y, v.y + topInset), bottom = Math.min(y + h, v.y + v.height);
        return right > left && bottom > top ? { x: Math.round(left), y: Math.round(top), width: Math.round(right - left), height: Math.round(bottom - top) } : null;
    }

    // Surface rects of the live cards, at their drawn (animated) places,
    // cut to the visible container.
    readonly property var cardRects: {
        void layoutRevision;
        void visibleRect;
        const rects = [];
        for (const item of liveCards()) {
            const p = item.mapToItem(stack, 0, 0);
            const r = visiblePart(p.x, p.y, item.width, item.height, cardViewport.topInset);
            if (r)
                rects.push(r);
        }
        return rects;
    }
    readonly property var dismissAllRect: dismissAll.visible && dismissAll.enabled
        && dismissAll.y >= 0 && dismissAll.y + dismissAll.height <= dismissViewport.height
        ? { x: visibleRect.x + dismissAll.x, y: visibleRect.y + dismissAll.y, width: dismissAll.width, height: dismissAll.height }
        : null

    // The last open/close (`ui inspect`): start fraction and time, and
    // geometry samples at fixed progress values, at the container's current
    // size (computed, not captured frames).
    function inspectTransitions(): var {
        const result = { closes: closeCount };
        for (const m of ["open", "close"]) {
            const t = transitions[m];
            result[m] = t ? { from: t.from, startedAt: t.startedAt, samples: [0.1, 0.25, 0.5, 0.75, 0.9].map(p => rectAt(fractionAt(m, t.from, p) * hidden)) } : null;
        }
        return result;
    }

    // For `ui inspect`: the container (null when not drawn).
    function inspect(): var {
        if (!drawn)
            return null;
        const button = dismissAllRect;
        return {
            mode: mode, progress: progress, settled: settled, rect: rectAt(slide),
            inputRects: cardRects.length + (button ? 1 : 0),
            dismissAll: button ? { x: Math.round(button.x + button.width / 2), y: Math.round(button.y + button.height / 2) } : null,
            cutFrames: cutFrames, spillFrames: spillFrames
        };
    }

    // The live cards that show, with the targets that can be clicked
    // (surface = screen coordinates; null when cut off).
    function inspectCards(): var {
        const cards = [];
        for (const item of liveCards()) {
            const card = item.card;
            if (!card.record)
                continue;
            const p = item.mapToItem(stack, 0, 0);
            if (!visiblePart(p.x, p.y, item.width, item.height, cardViewport.topInset))
                continue;
            const t = card.targets();
            const map = q => {
                const s = card.mapToItem(stack, q.x, q.y);
                return visiblePart(s.x, s.y, 1, 1, cardViewport.topInset) ? { x: Math.round(s.x), y: Math.round(s.y) } : null;
            };
            cards.push({
                key: card.record.key,
                serial: item.serial,
                id: card.record.id,
                summary: card.record.summary,
                meta: card.metaText,
                body: card.record.body,
                bodyTruncated: card.bodyTruncated,
                width: Math.round(card.width),
                fonts: card.fonts(),
                urgency: card.record.urgency,
                actions: card.actions.map(a => a.label || a.id),
                image: card.imageSource,
                imageLoaded: card.imageLoaded,
                timeout: card.timeout,
                remaining: Math.round(card.remaining),
                resizing: item.resizing,
                hovered: card.hovered,
                targets: { card: map(t.card), close: map(t.close), actions: t.actions.map(map) }
            });
        }
        return cards;
    }

    Item {
        id: dismissViewport

        x: stack.visibleRect.x
        y: stack.visibleRect.y
        width: stack.visibleRect.width
        // Clip the button as the row slides out of the top edge or shrinks.
        height: Math.min(stack.visibleRect.height, cardViewport.topInset)
        clip: true
        visible: stack.drawn !== null && height > 0

        Button {
            id: dismissAll

            // Place the trailing × over the cards' close buttons.
            x: parent.width - 2 * stack.padding - width
            y: stack.slide + stack.gap
            text: "Dismiss all"
            icon: "window-close-symbolic"
            border.width: 0
            LayoutMirroring.enabled: true
            LayoutMirroring.childrenInherit: true
            enabled: stack.primary && Notifications.popups.length > 1
            Accessible.role: Accessible.Button
            Accessible.name: text
            onClicked: Notifications.dismissAllPopups()
        }
    }

    // The cards slide with the container, cut below the dismiss row, at its
    // bottom and at the right edge (a dismissed card slides under it).
    Item {
        id: cardViewport

        readonly property real topInset: Math.max(0, stack.slide + stack.dismissRowHeight)
        x: stack.visibleRect.x
        y: stack.visibleRect.y + topInset
        width: stack.visibleRect.width
        height: Math.max(0, stack.visibleRect.height - topInset)
        clip: true
        visible: stack.drawn !== null

        Item {
            id: cards

            x: stack.padding
            y: stack.slide + stack.padding + stack.dismissRowHeight - cardViewport.topInset
            width: stack.cardWidth

            Repeater {
                model: ScriptModel {
                    values: stack.rows
                    objectProp: "serial"
                }

                delegate: Item {
                    id: slot

                    required property var modelData
                    readonly property int serial: modelData.serial
                    readonly property int key: modelData.key
                    readonly property bool isCard: true
                    readonly property alias card: card
                    // What the card shows: the record while its popup is
                    // live here, then frozen (a leaving card, or one handed
                    // over to the new primary output, keeps what it showed
                    // even if the record changes or goes).
                    readonly property bool current: stack.primary && Notifications.popups.some(p => p.serial === serial)
                    readonly property var liveRecord: Notifications.find(key)
                    property var lastRecord: null
                    // "dismiss" | "timeout" | "withContainer" while leaving.
                    readonly property string exitKind: stack.leavingKinds[serial] ?? ""
                    readonly property bool leaving: exitKind !== ""
                    property bool released: false
                    property real exitProgress: 0
                    property var exitSamples: []
                    readonly property real moved: Geo.easeOutCubic(exitProgress)
                    readonly property real dx: exitKind === "dismiss" ? moved * (width + stack.padding) : 0
                    readonly property real dy: exitKind === "timeout" ? -stack.riseBy * moved : 0
                    // Its slot, and whether it is still moving there.
                    readonly property real targetY: {
                        void stack.rows;
                        void stack.heights;
                        return stack.slotTop(serial);
                    }
                    readonly property bool resizing: resizeAnimation.running
                    readonly property bool moving: slotAnimation.running || resizing

                    // Replaced in place (new content): its height change
                    // is animated for a moment (a new card's own settling,
                    // e.g. an image loading, is not).
                    property bool replaced: false

                    width: stack.cardWidth
                    height: card.implicitHeight
                    Behavior on height {
                        enabled: slot.replaced && stack.out

                        NumberAnimation {
                            id: resizeAnimation

                            duration: stack.moveMs
                            easing.type: Easing.OutCubic
                        }
                    }
                    opacity: exitKind === "timeout" ? 1 - Math.min(1, exitProgress * stack.moveMs / stack.fadeMs) : 1
                    transform: Translate {
                        x: slot.dx
                        y: slot.dy
                    }

                    // Animated to its slot while the container is out (a
                    // card dropping in, gaps opening and closing), at once
                    // otherwise.
                    function moveToSlot(): void {
                        if (stack.out) {
                            slotAnimation.to = targetY;
                            slotAnimation.restart();
                        } else {
                            slotAnimation.stop();
                            y = targetY;
                        }
                    }
                    onTargetYChanged: moveToSlot()

                    onLiveRecordChanged: {
                        if (liveRecord && current) {
                            if (lastRecord && liveRecord.receivedAt !== lastRecord.receivedAt) {
                                replaced = true;
                                replacedTimer.restart();
                            }
                            lastRecord = liveRecord;
                        }
                    }
                    Timer {
                        id: replacedTimer

                        interval: 2 * stack.moveMs
                        onTriggered: slot.replaced = false
                    }
                    Component.onCompleted: {
                        lastRecord = liveRecord;
                        stack.setHeight(serial, height);
                        // A new card while the container is out drops in
                        // from behind the top edge.
                        y = stack.out ? -(height + stack.padding + stack.gap) : targetY;
                        moveToSlot();
                        if (leaving)
                            startExit();
                        stack.layoutRevision += 1;
                    }
                    onYChanged: stack.layoutRevision += 1
                    // The slots below move to where it ends (their own
                    // animation), not frame by frame.
                    onHeightChanged: {
                        if (card.spill() > 0.5)
                            stack.spillFrames += 1;
                        stack.layoutRevision += 1;
                    }
                    Connections {
                        target: card

                        function onImplicitHeightChanged(): void {
                            stack.setHeight(slot.serial, card.implicitHeight);
                        }
                    }
                    onDxChanged: stack.layoutRevision += 1
                    onLeavingChanged: {
                        if (leaving)
                            startExit();
                    }
                    Component.onDestruction: {
                        if (leaving && !released)
                            finishExit();
                        stack.layoutRevision += 1;
                    }

                    function startExit(): void {
                        if (exitKind !== "withContainer" && !exitAnimation.running)
                            exitAnimation.start();
                    }

                    // p 0.25 / 0.5 / 0.75 as the exit passes them, and its end.
                    onExitProgressChanged: {
                        const marks = [0.25, 0.5, 0.75, 1];
                        const next = marks[exitSamples.length] ?? 2;
                        if (exitProgress >= next)
                            exitSamples = exitSamples.concat([{ p: next, dx: Math.round(dx), dy: Math.round(dy), opacity: Math.round(opacity * 100) / 100 }]);
                    }

                    function finishExit(): void {
                        if (released)
                            return;
                        released = true;
                        // Logged first: the empty container leaves as soon
                        // as the last dismissal is done.
                        Notifications.logExit({ id: lastRecord?.id ?? -1, kind: exitKind, actions: card.actions.length, samples: exitSamples, endedAt: Date.now() });
                        stack.release(serial);
                    }

                    NumberAnimation {
                        id: slotAnimation

                        target: slot
                        property: "y"
                        duration: stack.moveMs
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        id: exitAnimation

                        target: slot
                        property: "exitProgress"
                        from: 0
                        to: 1
                        duration: stack.moveMs
                        onFinished: slot.finishExit()
                    }

                    // A card going up with the container goes once it is
                    // gone (or came out again).
                    Connections {
                        target: stack
                        enabled: slot.exitKind === "withContainer"

                        function onContainerReset(): void {
                            slot.finishExit();
                        }
                    }

                    NotificationCard {
                        id: card

                        readonly property real liveRemaining: Notifications.remaining[slot.serial] ?? 0
                        readonly property real liveTotal: Notifications.totals[slot.serial] ?? 0

                        width: stack.cardWidth
                        height: slot.height
                        flat: true
                        enabled: stack.shown && !slot.leaving
                        record: slot.lastRecord
                        // The popup's own total, frozen once it leaves.
                        timeout: liveTotal
                        onLiveTotalChanged: {
                            if (slot.current)
                                timeout = liveTotal;
                        }
                        remaining: liveRemaining
                        onLiveRemainingChanged: {
                            if (stack.shown && !slot.leaving)
                                remaining = liveRemaining;
                        }
                        onHoveredChanged: {
                            if (stack.shown && !slot.leaving)
                                Notifications.setHovered(slot.serial, stack.owner, hovered);
                        }
                        onCloseClicked: Notifications.dismissPopup(slot.key)
                        Component.onDestruction: Notifications.setHovered(slot.serial, stack.owner, false)
                    }
                }
            }
        }
    }
}
