pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs.screen
import qs.theme

// Screen toolkit (AGS service/ScreenToolkit.tsx): runs scripts/screen-toolkit
// for screenshots, analysis, pins and recordings. Every action first closes
// the panels and waits until they have left the screen (they would be in the
// capture), then shows a label OSD, except for actions that capture right
// away (full screen, window), where the OSD would be in the capture.
//
// Recording is UI state: the script records in the foreground as a child of
// this Process (it prints "recording" once the recorder runs); Stop sends it
// SIGINT. A UI restart ends a recording (accepted): the script watches its
// stdin pipe from this Process. Pins are floating windows
// on the output the action came from.
Singleton {
    id: root

    // HF_SHELL_SCREEN_TOOLKIT overrides; the package installs the script next
    // to the QML directory, as in the repo.
    readonly property string script: Quickshell.env("HF_SHELL_SCREEN_TOOLKIT") || Quickshell.shellDir + "/../scripts/screen-toolkit"

    // Recording: "idle" | "selecting" | "recording".
    readonly property string recordState: !recorder.running ? "idle" : recorder.started ? "recording" : "selecting"
    readonly property bool recording: recordState === "recording"
    property real recordStartedAt: 0
    // Seconds since the recording started; ticks only while recording.
    property int recordElapsed: 0
    property var pins: []

    readonly property var commandOsd: ({
            annotate: ["Select screenshot region", "document-edit-symbolic"],
            measure: ["Select area to measure", "tool-measure"],
            colorPicker: ["Pick a color", "color-select-symbolic"],
            palette: ["Select area for palette", "applications-graphics-symbolic"],
            ocr: ["Select area for OCR", "insert-text-symbolic"],
            qr: ["Select area for QR scan", "view-grid-symbolic"],
            lens: ["Select area for Lens", "edit-find-symbolic"]
        })

    function formatElapsed(seconds: int): string {
        const s = Math.max(0, seconds);
        return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
    }

    readonly property string stopTooltip: "Stop recording (" + formatElapsed(recordElapsed) + ")"

    // Run once no bar draws a panel any more (their close animation must
    // not be in a capture), plus a frame or two for the compositor. An
    // action that captures right away (`immediate`) hides the OSD first, so
    // the same wait covers its surface.
    function afterPanelsClose(action: var, immediate: bool): void {
        PanelState.closeAll();
        if (immediate)
            Osd.hide();
        pending.action = action;
        pending.waited = 0;
        pending.lastFrame = false;
        pending.restart();
    }

    function panelsDrawn(): bool {
        return Object.values(UiState.barWidgets).some(w => (w?.panels?.panelCount ?? 0) > 0);
    }

    function osd(label: string, icon: string): void {
        Osd.show({ kind: "screen", icon: icon, label: label, value: null });
    }

    // A fire-and-forget action (annotate, annotateFullscreen, annotateWindow,
    // measure, colorPicker, palette, ocr, qr, lens).
    function run(command: string, output: string): void {
        const shown = root.commandOsd[command];
        afterPanelsClose(() => {
            if (shown)
                root.osd(shown[0], shown[1]);
            Quickshell.execDetached({
                command: [root.script, command],
                environment: Object.assign({ SCREEN_TOOLKIT_OUTPUT: output }, AppLauncher.childEnvironment)
            });
        }, !shown);
    }

    // Pin a captured region ("pin-region") or a chosen image ("pick-file").
    function pin(command: string, output: string): void {
        afterPanelsClose(() => {
            root.osd(command === "pin-region" ? "Select region to pin" : "Choose image to pin", command === "pin-region" ? "insert-image-symbolic" : "folder-pictures-symbolic");
            const job = pinJob.createObject(root, { output: output });
            job.command = [root.script, command];
            job.running = true;
        }, false);
    }

    // format: "mp4" | "gif"; scope: "region" | "fullscreen" (no "window":
    // niri gives no rectangle for a tiled window);
    // duration: seconds, 0 for manual.
    function startRecording(format: string, scope: string, duration: int, output: string): void {
        if (recorder.running)
            return;
        afterPanelsClose(() => {
            if (recorder.running)
                return;
            if (scope === "region")
                root.osd("Recording " + (duration > 0 ? duration + "s " : "") + "region " + format.toUpperCase(), "media-record-symbolic");
            recorder.duration = duration;
            recorder.started = false;
            recorder.environment = Object.assign({ SCREEN_TOOLKIT_OUTPUT: output }, AppLauncher.childEnvironment);
            recorder.command = [root.script, "record", format, scope];
            recorder.running = true;
        }, scope !== "region");
    }

    function stopRecording(): void {
        if (recorder.running)
            recorder.signal(2); // SIGINT: the script stops the recorder and saves
    }

    function closePin(window: var): void {
        if (!pins.includes(window))
            return;
        pins = pins.filter(p => p !== window);
        window.visible = false;
        Qt.callLater(() => window.destroy());
    }

    // For `hf-shell ui inspect`.
    function inspect(): var {
        return {
            record: recordState,
            pins: pins.map(p => ({ title: p.title, output: p.screen?.name ?? null, loaded: p.loaded, close: p.closeTarget() }))
        };
    }

    Timer {
        id: pending

        property var action: null
        property int waited: 0
        property bool lastFrame: false

        interval: 50
        onTriggered: {
            // At most a few close animations, in case a bar never settles.
            if (root.panelsDrawn() && waited < 4 * Theme.panelCloseMs) {
                waited += interval;
                restart();
                return;
            }
            // One more interval after the last panel left, so its final
            // frame is on screen before a capture.
            if (!lastFrame) {
                lastFrame = true;
                restart();
                return;
            }
            const action = pending.action;
            pending.action = null;
            action?.();
        }
    }

    Process {
        id: recorder

        property bool started: false
        property int duration: 0

        // Never written: the script stops the recording when this pipe
        // closes, i.e. when the UI dies (Quickshell doesn't kill children
        // then).
        stdinEnabled: true

        stdout: SplitParser {
            onRead: line => {
                if (line === "recording" && !recorder.started) {
                    recorder.started = true;
                    root.recordStartedAt = Date.now();
                    root.recordElapsed = 0;
                    if (recorder.duration > 0)
                        timedStop.restart();
                }
            }
        }
        onExited: {
            started = false;
            timedStop.stop();
        }
    }

    Timer {
        id: timedStop

        interval: recorder.duration * 1000
        onTriggered: root.stopRecording()
    }

    // The stop button's elapsed time (display only).
    Timer {
        interval: 1000
        repeat: true
        running: root.recording
        onTriggered: root.recordElapsed = Math.floor((Date.now() - root.recordStartedAt) / 1000)
    }

    Component {
        id: pinJob

        Process {
            id: job

            environment: AppLauncher.childEnvironment
            property string output

            stdout: StdioCollector {
                onStreamFinished: {
                    const path = text.split("\n")[0].trim();
                    if (path !== "") {
                        const screen = Quickshell.screens.find(s => s.name === job.output) ?? null;
                        root.pins = root.pins.concat([pinWindow.createObject(root, { path: path, screen: screen })]);
                    }
                    Qt.callLater(() => job.destroy());
                }
            }
        }
    }

    Component {
        id: pinWindow

        PinWindow {}
    }
}
