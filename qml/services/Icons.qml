pragma Singleton

import QtQuick
import Quickshell

// App icon lookup for niri windows (AGS DesktopIcons.ts):
// desktop entry for the app id (a ".desktop" suffix stripped; exact,
// lowercased or StartupWMClass via heuristicLookup; NoDisplay entries
// included) → its icon → the raw app id as an icon name →
// application-x-executable. Icon names resolve through the theme from
// QS_ICON_THEME (HF_SHELL_ICON_THEME, set by the backend).
Singleton {
    id: root

    readonly property string fallbackIcon: "application-x-executable"

    // file:// URL of an absolute path: each segment percent-encoded, so
    // "#", "%" or spaces in file names don't break the URL.
    function fileUrl(path: string): string {
        return "file://" + path.split("/").map(encodeURIComponent).join("/");
    }

    // An image URL for an icon reference: an absolute path (as a file URL),
    // a URL as it is, else a theme icon name ("" when the theme has none).
    function sourceFor(icon: string): string {
        if (!icon)
            return "";
        if (icon.startsWith("/"))
            return fileUrl(icon);
        if (/^[a-z]+:/.test(icon))
            return icon;
        return Quickshell.iconPath(icon, true);
    }

    // The icon of an app's desktop entry (heuristic lookup), or "".
    function entryIcon(id: string): string {
        void DesktopEntries.applications.values;
        const desktopId = id.replace(/\.desktop$/i, "");
        return desktopId ? DesktopEntries.heuristicLookup(desktopId)?.icon ?? "" : "";
    }

    // Image URLs for a notification record, in preference order (AGS
    // NotificationCard): its image → app icon → desktop entry icon → the
    // app name's entry icon or icon → dialog-information.
    function notificationCandidates(record: var): var {
        const found = [];
        const add = source => {
            if (source && !found.includes(source))
                found.push(source);
        };
        add(record.image);
        if (record.appIcon)
            add(sourceFor(record.appIcon));
        add(sourceFor(entryIcon(record.desktopEntry)));
        add(sourceFor(entryIcon(record.appName)));
        if (record.appName)
            add(Quickshell.iconPath(record.appName, true));
        add(Quickshell.iconPath("dialog-information", true));
        return found;
    }

    // [{ name, source }] in preference order: every candidate that resolved
    // to an image URL. An absolute path is listed unchecked, so the image
    // moves on to the next candidate when it fails to load.
    function candidatesFor(appId: string): var {
        // Desktop entries load asynchronously and can change: reading the
        // model makes calling bindings re-evaluate when it does.
        void DesktopEntries.applications.values;
        const desktopId = appId.replace(/\.desktop$/i, "");
        const entry = desktopId ? DesktopEntries.heuristicLookup(desktopId) : null;
        const found = [];
        for (const name of [entry?.icon ?? "", appId, fallbackIcon]) {
            if (!name || found.some(c => c.name === name))
                continue;
            const source = name.startsWith("/") ? fileUrl(name) : Quickshell.iconPath(name, true);
            if (source)
                found.push({ name: name, source: source });
        }
        return found;
    }
}
