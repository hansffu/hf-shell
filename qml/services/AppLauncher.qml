pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Starts the first installed of several desktop apps (e.g. the network
// settings), detached from the shell. A short-lived `sh` only checks which
// one exists (`command -v`), so a missing app can be reported to the user.
Singleton {
    id: root

    // The launch being resolved: { candidates, what, callback }.
    property var pending: null

    // candidates: [[program, args...], ...] in order of preference; what: a
    // name for errors ("network settings"); callback(error): "" when started,
    // else a message for the user.
    function launch(candidates: var, what: string, callback: var): void {
        if (finder.running) {
            callback("Already starting " + (pending?.what ?? "an app"));
            return;
        }
        pending = { candidates: candidates, what: what, callback: callback };
        // Exit code 10 + index of the first installed candidate, 1 for none.
        // The e2e scenario slows the lookup down (HF_SHELL_E2E_LAUNCH_DELAY,
        // seconds) so it can finish after the user moved on.
        const delay = Quickshell.env("HF_SHELL_E2E_LAUNCH_DELAY") ?? "";
        const lookup = 'i=10; for p in "$@"; do command -v "$p" >/dev/null 2>&1 && exit $i; i=$((i + 1)); done; exit 1';
        finder.command = ["sh", "-c", (/^[0-9.]+$/.test(delay) ? "sleep " + delay + "; " : "") + lookup, "sh"].concat(candidates.map(c => c[0]));
        finder.running = true;
    }

    Process {
        id: finder

        onExited: exitCode => {
            const job = root.pending;
            root.pending = null;
            if (!job)
                return;
            const candidate = job.candidates[exitCode - 10];
            if (!candidate) {
                job.callback("No " + job.what + " app found");
                return;
            }
            Quickshell.execDetached(candidate);
            job.callback("");
        }
    }
}
