pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.Notifications
import Quickshell.Wayland

// The notification server (org.freedesktop.Notifications), the history and
// the popups, all UI state (AGS service/Notifications.ts). Nothing survives
// a UI process restart: the D-Bus server, its objects and ids go with the
// process (decided with the user). A QML hot reload keeps the objects
// (keepOnReload): they come back as read records, without popups.
//
// Records (`records`, newest first, at most 80) are plain snapshots:
// { key, id, obj, appName, appIcon, summary, body, desktopEntry, image,
//   urgency: "low"|"normal"|"critical", actions: [{ id, label }],
//   receivedAt, read, resolved }. `obj` is the live Notification while it
// is tracked; a closed one (`resolved`) keeps its record without actions.
// Every live object has a record: dropping a record (cap, clear) expires
// the object, so the app knows it is no longer shown.
Singleton {
    id: root

    readonly property int maxRecords: 80
    readonly property int maxPopups: 5
    // Popup countdowns (ms; 0 = until closed). The app's expire_timeout is
    // ignored, as in AGS.
    readonly property var timeouts: ({ low: 6000, normal: 10000, critical: 0 })

    property var records: []
    // Shown popups, newest first: [{ key, serial }]. A new serial is a new
    // popup (its countdown starts over).
    property var popups: []
    // Do not disturb: notifications are kept, but no popup shows.
    property bool dnd: false
    readonly property int unreadCount: records.filter(r => !r.read).length
    // Popup countdowns pause while the user is away (no input for 60 s).
    readonly property bool userIdle: idleMonitor.isIdle

    property int lastKey: 0
    property int lastSerial: 0

    function urgencyName(value: int): string {
        return value === NotificationUrgency.Low ? "low" : value === NotificationUrgency.Critical ? "critical" : "normal";
    }

    // Body text without markup (markup is not advertised, but apps send it).
    // Entities: the named ones below, &#N; (decimal) and &#xN; (hex); an
    // unknown, invalid or out-of-range one stays as it is.
    function plainText(text: string): string {
        const entities = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " " };
        const decode = (m, name, dec, hex) => {
            if (name !== undefined)
                return Object.prototype.hasOwnProperty.call(entities, name) ? entities[name] : m;
            const code = dec !== undefined ? parseInt(dec, 10) : parseInt(hex, 16);
            const valid = code > 0 && code <= 0x10FFFF && (code < 0xD800 || code > 0xDFFF);
            return valid ? String.fromCodePoint(code) : m;
        };
        return text.replace(/<[^>]*>/g, "").replace(/&(?:([a-z]+)|#([0-9]{1,8})|#[xX]([0-9a-fA-F]{1,7}));/g, decode).trim();
    }

    // The image as a URL: image data (Quickshell's own image URL), else the
    // raw image-path hint (Quickshell wraps a path in an icon URL, so it is
    // read from the hints): a file path or URL, or a theme icon name.
    function imageOf(n: var): string {
        if (n.image.startsWith("image://qsimage"))
            return n.image;
        const hint = String(n.hints["image-path"] ?? n.hints["image_path"] ?? "");
        return hint ? Icons.sourceFor(hint) : "";
    }

    function snapshot(n: var, key: int): var {
        return {
            key: key,
            id: n.id,
            obj: n,
            appName: n.appName,
            appIcon: n.appIcon,
            summary: n.summary,
            body: plainText(n.body),
            desktopEntry: n.desktopEntry,
            image: imageOf(n),
            urgency: urgencyName(n.urgency),
            actions: n.actions.map(a => ({ id: a.identifier, label: a.text })),
            receivedAt: Date.now(),
            read: false,
            resolved: false
        };
    }

    function find(key: int): var {
        return records.find(r => r.key === key) ?? null;
    }

    // Put a record on top; drop (and expire) what falls off the end.
    function putOnTop(record: var): void {
        const next = [record].concat(records.filter(r => r.key !== record.key));
        const dropped = next.slice(maxRecords);
        records = next.slice(0, maxRecords);
        popups = popups.filter(p => records.some(r => r.key === p.key));
        for (const r of dropped)
            r.obj?.expire();
    }

    function showPopup(key: int): void {
        if (dnd)
            return;
        lastSerial += 1;
        popups = [{ key: key, serial: lastSerial }].concat(popups.filter(p => p.key !== key)).slice(0, maxPopups);
    }

    function hidePopup(key: int): void {
        popups = popups.filter(p => p.key !== key);
    }

    // NotificationServer.notification: a new object (or, after a hot
    // reload, one from the previous generation).
    function receive(n: var): void {
        // Snapshot first: should it ever throw, the object stays untracked
        // and Quickshell closes it, instead of a live id without a record.
        const record = snapshot(n, lastKey + 1);
        lastKey += 1;
        n.tracked = true;
        record.read = n.lastGeneration;
        putOnTop(record);
        if (!n.lastGeneration)
            showPopup(record.key);
    }

    // Property changes of live objects (an app replacing its notification)
    // are coalesced into one update per object.
    property var pendingUpdates: []
    function changed(n: var): void {
        if (!pendingUpdates.includes(n))
            pendingUpdates.push(n);
        Qt.callLater(flushUpdates);
    }
    function flushUpdates(): void {
        const objects = pendingUpdates;
        pendingUpdates = [];
        for (const n of objects) {
            const old = records.find(r => r.obj === n && !r.resolved);
            if (!old)
                continue; // dropped meanwhile: a later replacement is a new object
            putOnTop(snapshot(n, old.key));
            showPopup(old.key);
        }
    }

    // The object closed (by its app, the user, an action, or expire()).
    function resolve(n: var): void {
        const old = records.find(r => r.obj === n);
        if (!old)
            return;
        records = records.map(r => r === old ? Object.assign({}, r, { obj: null, resolved: true, actions: [] }) : r);
        hidePopup(old.key);
    }

    function markRead(key: int): void {
        if (find(key)?.read === false)
            records = records.map(r => r.key === key ? Object.assign({}, r, { read: true }) : r);
    }

    function markAllRead(): void {
        if (unreadCount > 0)
            records = records.map(r => r.read ? r : Object.assign({}, r, { read: true }));
    }

    function hasDefaultAction(key: int): bool {
        return find(key)?.actions.some(a => a.id === "default") ?? false;
    }

    // Marks it read and invokes the action at the app, which closes a
    // non-resident notification (and with it the popup).
    function invoke(key: int, actionId: string): void {
        const record = find(key);
        const action = record?.obj?.actions.find(a => a.identifier === actionId);
        markRead(key);
        action?.invoke();
    }

    // A popup's close button: read, dismissed at the app; the record stays.
    function dismissPopup(key: int): void {
        markRead(key);
        hidePopup(key);
        find(key)?.obj?.dismiss();
    }

    // A popup ran out: only the popup goes (the app is not told, so its
    // actions stay usable from the centre).
    function expirePopup(serial: int): void {
        popups = popups.filter(p => p.serial !== serial);
    }

    // The centre's close button: dismissed at the app and deleted.
    function remove(key: int): void {
        const record = find(key);
        records = records.filter(r => r.key !== key);
        hidePopup(key);
        record?.obj?.dismiss();
    }

    // Clear history: every record and popup; live objects are expired.
    function clear(): void {
        const live = records.filter(r => r.obj).map(r => r.obj);
        records = [];
        popups = [];
        for (const n of live)
            n.expire();
    }

    function setDnd(enabled: bool): void {
        dnd = enabled;
    }

    // For `hf-shell ui inspect` (records only; the popups add their cards).
    function inspect(): var {
        return {
            dnd: dnd,
            unread: unreadCount,
            records: records.map(r => ({
                        key: r.key,
                        id: r.id,
                        summary: r.summary,
                        urgency: r.urgency,
                        read: r.read,
                        resolved: r.resolved,
                        actions: r.actions.map(a => a.label)
                    }))
        };
    }

    NotificationServer {
        id: server

        keepOnReload: true
        bodySupported: true
        actionsSupported: true
        imageSupported: true
        onNotification: n => root.receive(n)
    }

    // One watcher per tracked object: replacements and closing.
    Variants {
        model: server.trackedNotifications.values

        QtObject {
            id: watcher

            required property var modelData

            property Connections notification: Connections {
                target: watcher.modelData

                function onAppNameChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onAppIconChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onSummaryChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onBodyChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onUrgencyChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onImageChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onDesktopEntryChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onActionsChanged(): void {
                    root.changed(watcher.modelData);
                }
                function onClosed(reason: var): void {
                    root.resolve(watcher.modelData);
                }
            }

            // An action's label can change on its own (same identifier).
            property Variants actions: Variants {
                model: watcher.modelData.actions

                Connections {
                    required property var modelData

                    target: modelData

                    function onTextChanged(): void {
                        root.changed(watcher.modelData);
                    }
                }
            }
        }
    }

    IdleMonitor {
        id: idleMonitor

        timeout: 60
        respectInhibitors: false
    }
}
