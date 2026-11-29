pragma Singleton

import QtQuick
import Quickshell

// Niri state pushed by the backend (src/services/niri*.rs). The backend
// computes the ported AGS rules (classes, app order); this only selects per
// screen. Properties are assigned by Backend's notification handlers.
Singleton {
    id: root

    // state.niri.workspaces
    property bool connected: false
    property var workspaces: []
    // state.niri.apps
    property var apps: ({ focused_output: null, outputs: {} })

    // Workspaces of this output; all of them if niri doesn't know the
    // output (AGS: unknown connector shows every workspace).
    function workspacesFor(output: string): var {
        const own = workspaces.filter(ws => ws.output === output);
        return own.length > 0 || knowsOutput(output) ? own : workspaces;
    }

    // Windows of this output's active workspace, already ordered. A screen
    // niri doesn't name follows the focused output.
    function appsFor(output: string): var {
        const outputs = apps.outputs ?? {};
        if (outputs[output] !== undefined)
            return outputs[output];
        if (knowsOutput(output))
            return [];
        return outputs[apps.focused_output ?? ""] ?? [];
    }

    function knowsOutput(output: string): bool {
        return workspaces.some(ws => ws.output === output);
    }

    function focusWorkspace(id: int): void {
        Backend.notify("niri.focus_workspace", { id: id });
    }

    function focusWindow(id: int): void {
        Backend.notify("niri.focus_window", { id: id });
    }
}
