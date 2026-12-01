pragma Singleton

import QtQuick
import Quickshell

// Which bar panel is open (transient UI state). At most one panel is open,
// globally: `current` is `{ name, output, gen }` or null. `gen` grows on
// every (re)open, so windows created for one opening can tell that they have
// been replaced (see PanelHost) and never close their successor.
Singleton {
    id: root

    // E2E-only fixture panel "kit" (tests/e2e/fixtures/qml/KitPanel.qml),
    // registered only when HF_SHELL_E2E_KIT_PANEL names its content file.
    readonly property string kitFixture: Quickshell.env("HF_SHELL_E2E_KIT_PANEL") ?? ""
    // Panels that exist; PanelHost maps each name to its content component.
    readonly property var names: ["clock", "notifications", "bluetooth", "network", "sound", "settings", "tray", "sysmon", "screen"].concat(kitFixture ? ["kit"] : [])

    property var current: null
    property int lastGen: 0

    // The open panel's content item, if it offers `inspect()` (for `ui inspect`).
    property var content: null
    // The open panel's window (PanelHost), for `ui inspect`.
    property var window: null
    // The one open dropdown (widgets/Select), if any: opening another closes it.
    property var openSelect: null

    function isOpen(name: string, output: string): bool {
        return current !== null && current.name === name && current.output === output;
    }

    // Output used when a command names none: the backend's primary output if
    // the UI still has that screen (it may lag a hotplug), else the first screen.
    function defaultOutput(): string {
        const screens = Quickshell.screens.map(screen => screen.name);
        if (screens.includes(Backend.primaryOutput))
            return Backend.primaryOutput;
        if (screens.length === 0)
            throw new Error("no screens");
        return screens[0];
    }

    function open(name: string, output: string): void {
        if (!names.includes(name))
            throw new Error("unknown panel " + name);
        if (!Quickshell.screens.some(screen => screen.name === output))
            throw new Error("unknown output " + output);
        if (!UiState.barVisible(output))
            throw new Error("the bar on " + output + " is hidden");
        if (isOpen(name, output))
            return; // idempotent: keep the open instance
        lastGen += 1;
        current = { name: name, output: output, gen: lastGen };
    }

    function toggle(name: string, output: string): void {
        if (isOpen(name, output))
            close(name);
        else
            open(name, output);
    }

    // Close the named panel, or whatever is open when name is empty.
    function close(name: string): void {
        if (current !== null && (!name || current.name === name))
            current = null;
    }

    function closeAll(): void {
        current = null;
    }

    // Escape / outside click of the panel opened as `gen`.
    function dismiss(gen: int): void {
        if (current !== null && current.gen === gen)
            current = null;
    }

    // `ui.panel` from the CLI.
    function applyAction(params: var): var {
        const output = params.output ?? null;
        // The tray menu needs an item: it opens from a tray click only.
        if (params.name === "tray" && params.action !== "close")
            throw new Error("the tray menu opens from a tray item");
        switch (params.action) {
        case "open":
            open(params.name, output ?? defaultOutput());
            break;
        case "toggle":
            toggle(params.name, output ?? defaultOutput());
            break;
        case "close":
            if (params.name && !names.includes(params.name))
                throw new Error("unknown panel " + params.name);
            close(params.name ?? "");
            break;
        default:
            throw new Error("unknown panel action " + params.action);
        }
        return { panel: current };
    }

    // A panel only lives as long as its output and bar.
    function closeIfGone(): void {
        if (current === null)
            return;
        const screenExists = Quickshell.screens.some(screen => screen.name === current.output);
        if (!screenExists || !UiState.barVisible(current.output))
            current = null;
    }

    Connections {
        target: Quickshell

        function onScreensChanged(): void {
            root.closeIfGone();
        }
    }

    Connections {
        target: UiState

        function onHiddenBarsChanged(): void {
            root.closeIfGone();
        }
    }
}
