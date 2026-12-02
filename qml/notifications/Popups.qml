import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.panels
import qs.services
import qs.theme

// Notification popups on the primary output: top-right, overlay layer, not
// exclusive, 1.5rem from the edges. Only the cards take input (not the
// gaps). A stack taller than the output is cut at the bottom, so the newest
// cards stay on screen (the centre has the rest). Created while there is
// something to show (shell.qml). The OSD is the frame's notch (osd/Notch).
PanelWindow {
    id: root

    // Room around the cards for their shadow; the window sits closer to the
    // edge by as much, so the cards keep the 1.5rem margin.
    readonly property int shadowRoom: 24

    screen: Quickshell.screens.find(s => s.name === Backend.primaryOutput) ?? Quickshell.screens[0] ?? null
    anchors {
        top: true
        right: true
    }
    margins {
        top: 24 - shadowRoom
        right: 24 - shadowRoom
    }
    exclusionMode: ExclusionMode.Ignore
    // At most the output's height less the margins.
    readonly property real maxStackHeight: Math.max(0, (screen?.height ?? 0) - 48)
    readonly property real stackHeight: Math.min(column.implicitHeight, maxStackHeight)
    implicitWidth: column.implicitWidth + 2 * shadowRoom
    implicitHeight: Math.max(1, stackHeight + 2 * shadowRoom)
    color: "transparent"
    // See Bar.qml: the format is fixed before the theme arrives.
    surfaceFormat.opaque: false
    // Window rects of the visible notification cards (cut to the stack).
    readonly property var cardRects: {
        const rects = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (!item)
                continue;
            const top = clip.y + item.y;
            const bottom = Math.min(top + item.height, clip.y + clip.height);
            if (bottom > top)
                rects.push({ x: Math.round(clip.x + item.x), y: Math.round(top), width: Math.round(item.width), height: Math.round(bottom - top) });
        }
        return rects;
    }
    // One region per possible popup (at most Notifications.maxPopups = 5);
    // none for the OSD, so an OSD-only window takes no input.
    mask: Region {
        RectRegion {
            rect: root.cardRects[0] ?? null
        }
        RectRegion {
            rect: root.cardRects[1] ?? null
        }
        RectRegion {
            rect: root.cardRects[2] ?? null
        }
        RectRegion {
            rect: root.cardRects[3] ?? null
        }
        RectRegion {
            rect: root.cardRects[4] ?? null
        }
    }

    // The namespace is part of the external contract (niri layer rules).
    WlrLayershell.namespace: "hf-shell-notifications"
    WlrLayershell.layer: WlrLayer.Overlay

    // The window on the screen (output-local, logical), for `ui inspect`.
    readonly property var rect: ({
            x: Math.round((screen?.width ?? 0) - margins.right - width),
            y: Math.round(margins.top),
            width: Math.round(width),
            height: Math.round(height)
        })

    // A point in the window as screen (output-local, logical) coordinates.
    function screenPoint(p: var): var {
        return { x: Math.round((screen?.width ?? 0) - margins.right - width + p.x), y: Math.round(margins.top + p.y) };
    }

    function inspect(): var {
        const cards = [];
        for (let i = 0; i < repeater.count; i++) {
            const item = repeater.itemAt(i);
            if (!item?.record)
                continue;
            const t = item.targets();
            const map = p => screenPoint(item.mapToItem(null, p.x, p.y));
            cards.push({
                key: item.record.key,
                id: item.record.id,
                summary: item.record.summary,
                body: item.record.body,
                urgency: item.record.urgency,
                actions: item.actions.map(a => a.label || a.id),
                image: item.imageSource,
                imageLoaded: item.imageLoaded,
                timeout: item.timeout,
                remaining: Math.round(item.remaining),
                hovered: item.hovered,
                targets: { card: map(t.card), close: map(t.close), actions: t.actions.map(map) }
            });
        }
        return cards;
    }

    // Every image resolved and the surface at its new size (for snapshots).
    readonly property bool settled: {
        if (height !== implicitHeight)
            return false;
        for (let i = 0; i < repeater.count; i++) {
            if (repeater.itemAt(i)?.imageLoading)
                return false;
        }
        return true;
    }

    Component.onCompleted: UiState.popupWindow = root
    Component.onDestruction: {
        if (UiState.popupWindow === root)
            UiState.popupWindow = null;
    }

    Item {
        id: clip

        x: root.shadowRoom
        y: root.shadowRoom
        width: column.implicitWidth
        height: root.stackHeight
        clip: column.implicitHeight > height

        Column {
            id: column

            spacing: 12

            Repeater {
                id: repeater

                model: ScriptModel {
                    values: Notifications.popups
                    objectProp: "serial"
                }

                NotificationCard {
                    id: popup

                    required property var modelData

                    record: Notifications.find(modelData.key)
                    timeout: record ? Notifications.timeouts[record.urgency] : 0
                    remaining: timeout
                    onCloseClicked: Notifications.dismissPopup(modelData.key)

                    // Counts down in steps; paused while hovered or the user is idle.
                    Timer {
                        interval: 100
                        repeat: true
                        running: popup.timeout > 0 && !popup.hovered && !Notifications.userIdle
                        onTriggered: {
                            popup.remaining = Math.max(0, popup.remaining - interval);
                            if (popup.remaining === 0)
                                Notifications.expirePopup(popup.modelData.serial);
                        }
                    }
                }
            }
        }
    }
}
