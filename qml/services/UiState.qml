pragma Singleton

import QtQuick
import Quickshell

// Transient UI state that CLI commands can drive. Owned by the UI, not the
// backend: it resets when the UI restarts, by design.
Singleton {
    id: root

    // Connector names of outputs whose bar is hidden.
    property var hiddenBars: []
    // Per output, the bar's inspectable widgets ({ workspaces, apps }),
    // registered by Bar. Read by `ui inspect` only (not a binding source).
    property var barWidgets: ({})
    // The notification popup window while it exists (for `ui inspect`).
    property var popupWindow: null

    function barVisible(output: string): bool {
        return !hiddenBars.includes(output);
    }

    // action: "toggle" | "show" | "hide"; output: connector name or null (all).
    function applyBarAction(action: string, output: var): var {
        const all = Quickshell.screens.map(screen => screen.name);
        const targets = output ? [output] : all;
        if (output && !all.includes(output))
            throw new Error("unknown output " + output);

        let hide;
        if (action === "hide")
            hide = true;
        else if (action === "show")
            hide = false;
        else if (action === "toggle")
            // Toggle as a group: hide if any target is visible.
            hide = targets.some(name => barVisible(name));
        else
            throw new Error("unknown bar action " + action);

        const others = hiddenBars.filter(name => !targets.includes(name));
        hiddenBars = hide ? others.concat(targets) : others;
        return { hidden: hiddenBars.filter(name => all.includes(name)), screens: all };
    }
}
