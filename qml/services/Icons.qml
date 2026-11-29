pragma Singleton

import QtQuick
import Quickshell

// App icon lookup for niri windows (AGS DesktopIcons.ts):
// desktop entry for the app id (exact, lowercased or StartupWMClass via
// heuristicLookup; NoDisplay entries included) → its icon → the raw app id
// as an icon name → application-x-executable. Icon names resolve through
// the theme from QS_ICON_THEME (HF_SHELL_ICON_THEME, set by the backend).
Singleton {
    id: root

    readonly property string fallbackIcon: "application-x-executable"

    // { name, source }: the icon name that resolved and its image URL ("" if
    // nothing did, not even the fallback).
    function forApp(appId: string): var {
        // Desktop entries load asynchronously and can change: reading the
        // model makes calling bindings re-evaluate when it does.
        void DesktopEntries.applications.values;
        const entry = appId ? DesktopEntries.heuristicLookup(appId) : null;
        const candidates = [entry?.icon ?? "", appId, fallbackIcon];
        for (const name of candidates) {
            if (!name)
                continue;
            if (name.startsWith("/"))
                return { name: name, source: "file://" + name };
            const source = Quickshell.iconPath(name, true);
            if (source)
                return { name: name, source: source };
        }
        return { name: "", source: "" };
    }
}
