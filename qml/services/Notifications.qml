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
//   urgency: "low"|"normal"|"critical", expireTimeout, actions: [{ id, label }],
//   receivedAt, read, resolved }. `obj` is the live Notification while it
// is tracked; a closed one (`resolved`) keeps its record without actions.
// Every live object has a record: dropping a record (cap, clear) expires
// the object, so the app knows it is no longer shown.
Singleton {
    id: root

    readonly property int maxRecords: 80
    readonly property int maxPopups: 5
    // Default popup countdowns (ms; 0 = until closed).
    // From config.toml ([notifications.timeouts], pushed by the backend as
    // `state.notifications`); these defaults until the snapshot arrives.
    property var timeouts: ({ low: 6000, normal: 10000, critical: 0 })

    property var records: []
    // Shown popups, newest first: [{ key, serial }]. A new serial is a new
    // popup (its countdown starts over).
    property var popups: []
    // Popup countdowns, here rather than in the cards so the stack is one
    // whatever draws it (the primary output can change while it shows):
    // remaining ms per popup serial (absent: no countdown) and the hovered
    // cards (paused) as { serial, owner }: each drawer (owner) reports and
    // clears only its own, so one leaving can't unpause another's.
    property var remaining: ({})
    // The total each countdown started with (its bar's 100 %), fixed when
    // the popup showed: a config reload only changes later popups.
    property var totals: ({})
    property var hovers: []
    // Why a popup went, per serial: "dismiss" (the user or the app closed
    // it), "timeout" (ran out, or the oldest beyond maxPopups), "clear".
    // Set before `popups` changes, kept for the last serials.
    property var exitKinds: ({})
    // The last card exits as drawn (`ui inspect`).
    property var exitLog: []
    // Clear history: containers leave at once, even with a last card still
    // sliding out (no row left to carry "clear").
    signal cleared
    readonly property var hoveredSerials: hovers.map(h => h.serial)
    // Do not disturb: notifications are kept, but no popup shows.
    property bool dnd: false
    readonly property int unreadCount: records.filter(r => !r.read).length
    // Popup countdowns pause while the user is away (no input for 60 s).
    readonly property bool userIdle: idleMonitor.isIdle

    // Wall-clock time for "when it came" (the centre), one minute tick for
    // all cards while there are records.
    property double now: Date.now()

    property int lastKey: 0
    property int lastSerial: 0

    // "now", "5 min", "14:32" (within a day), else "4 Dec".
    function relativeTime(at: double, now: double): string {
        const minutes = Math.floor((now - at) / 60000);
        if (minutes < 1)
            return "now";
        if (minutes < 60)
            return minutes + " min";
        if (minutes < 24 * 60)
            return Qt.formatTime(new Date(at), "hh:mm");
        return Qt.formatDate(new Date(at), "d MMM");
    }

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
            // Quickshell 0.3 passes through the D-Bus value in milliseconds.
            expireTimeout: n.expireTimeout,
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
        setPopups(popups.filter(p => records.some(r => r.key === p.key)), "timeout");
        for (const r of dropped)
            r.obj?.expire();
    }

    // Set popups to `next`; those that went leave as `kind`.
    function setPopups(next: var, kind: string): void {
        const kinds = {};
        for (const k of Object.keys(exitKinds)) {
            if (Number(k) > lastSerial - 20)
                kinds[k] = exitKinds[k];
        }
        for (const p of popups) {
            if (!next.some(n => n.serial === p.serial))
                kinds[p.serial] = kind;
        }
        exitKinds = kinds;
        popups = next;
    }


    function logExit(entry: var): void {
        exitLog = exitLog.concat([entry]).slice(-10);
    }

    function showPopup(record: var): void {
        if (dnd)
            return;
        lastSerial += 1;
        // A new key: a shown popup's replacement updates in place.
        setPopups([{ key: record.key, serial: lastSerial }].concat(popups).slice(0, maxPopups), "timeout");
        restartCountdown(lastSerial, record);
    }

    function restartCountdown(serial: int, record: var): void {
        const timeout = record.expireTimeout < 0 ? timeouts[record.urgency] : record.expireTimeout;
        const r = Object.assign({}, remaining);
        const t = Object.assign({}, totals);
        if (timeout > 0) {
            r[serial] = timeout;
            t[serial] = timeout;
        } else {
            delete r[serial];
            delete t[serial];
        }
        remaining = r;
        totals = t;
    }

    // Drop the countdown state of popups that went.
    onPopupsChanged: {
        const serials = popups.map(p => String(p.serial));
        const keys = Object.keys(remaining);
        if (keys.some(k => !serials.includes(k))) {
            const next = {};
            for (const k of keys.filter(k => serials.includes(k)))
                next[k] = remaining[k];
            remaining = next;
        }
        if (Object.keys(totals).some(k => !serials.includes(k))) {
            const next = {};
            for (const k of Object.keys(totals).filter(k => serials.includes(k)))
                next[k] = totals[k];
            totals = next;
        }
        if (hovers.some(h => !serials.includes(String(h.serial))))
            hovers = hovers.filter(h => serials.includes(String(h.serial)));
    }

    // A live card's hover, reported by its drawer (pauses the countdown).
    function setHovered(serial: int, owner: string, hovered: bool): void {
        const others = hovers.filter(h => h.serial !== serial || h.owner !== owner);
        if (hovered && popups.some(p => p.serial === serial))
            hovers = others.concat([{ serial: serial, owner: owner }]);
        else if (others.length !== hovers.length)
            hovers = others;
    }

    // A drawer stops drawing live cards: its hovers go.
    function clearHovers(owner: string): void {
        if (hovers.some(h => h.owner === owner))
            hovers = hovers.filter(h => h.owner !== owner);
    }

    // One step of every running countdown; a popup at 0 runs out.
    function tick(ms: int): void {
        const next = {};
        const expired = [];
        for (const k of Object.keys(remaining)) {
            const left = hoveredSerials.includes(Number(k)) ? remaining[k] : Math.max(0, remaining[k] - ms);
            if (left === 0)
                expired.push(Number(k));
            else
                next[k] = left;
        }
        remaining = next;
        // One change for all that ran out in this step.
        if (expired.length > 0)
            setPopups(popups.filter(p => !expired.includes(p.serial)), "timeout");
    }

    function hidePopup(key: int): void {
        const next = popups.filter(p => p.key !== key);
        if (next.length !== popups.length)
            setPopups(next, "dismiss");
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
            showPopup(record);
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
            const record = snapshot(n, old.key);
            putOnTop(record);
            // A shown popup updates in place: same card, same place in the
            // stack, its countdown starts over (the user found a replacement
            // dropping in again "ugly", e.g. progress updates).
            const shown = popups.find(p => p.key === old.key);
            if (shown)
                restartCountdown(shown.serial, record);
            else
                showPopup(record);
        }
    }

    // The object closed (by its app, the user, an action, or expire()).
    function resolve(n: var): void {
        const old = records.find(r => r.obj === n);
        if (!old)
            return;
        // The popup first: its card leaves showing what it showed.
        hidePopup(old.key);
        records = records.map(r => r === old ? Object.assign({}, r, { obj: null, resolved: true, actions: [] }) : r);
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
        dismissPopups([key]);
    }

    function dismissAllPopups(): void {
        dismissPopups(popups.map(p => p.key));
    }

    function dismissPopups(keys: var): void {
        records = records.map(r => keys.includes(r.key) && !r.read ? Object.assign({}, r, { read: true }) : r);
        // Start the exits together, before the objects close and lose their actions.
        setPopups(popups.filter(p => !keys.includes(p.key)), "dismiss");
        for (const key of keys)
            find(key)?.obj?.dismiss();
    }

    // A popup ran out: only the popup goes (the app is not told, so its
    // actions stay usable from the centre).
    function expirePopup(serial: int): void {
        setPopups(popups.filter(p => p.serial !== serial), "timeout");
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
        setPopups([], "clear");
        cleared();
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
            timeouts: timeouts,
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
                function onExpireTimeoutChanged(): void {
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

    // One clock for all popups; paused while the user is away.
    Timer {
        interval: 100
        repeat: true
        running: !root.userIdle && Object.keys(root.remaining).some(k => !root.hoveredSerials.includes(Number(k)))
        onTriggered: root.tick(interval)
    }

    Timer {
        interval: 60000
        repeat: true
        running: root.records.length > 0
        onRunningChanged: root.now = Date.now()
        onTriggered: root.now = Date.now()
    }

    IdleMonitor {
        id: idleMonitor

        timeout: 60
        respectInhibitors: false
    }
}
