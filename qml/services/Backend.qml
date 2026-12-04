pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.theme

// Connection to the Rust backend (see src/protocol.rs for the contract).
//
// Newline-delimited JSON-RPC 2.0 over the Unix socket in $HF_SHELL_SOCKET.
// The backend pushes `state.*` notifications (a snapshot after `hello`, then
// only on change); this singleton maps them onto properties. CLI commands
// arrive as `ui.*` requests and are answered from `requestHandlers`.
//
// Without $HF_SHELL_SOCKET (e.g. plain `qs -p qml`) the UI runs on defaults.
Singleton {
    id: root

    readonly property string socketPath: Quickshell.env("HF_SHELL_SOCKET") || ""
    readonly property bool connected: socket.connected

    // Backend-owned state. Never assign these from UI code; send an event.
    property var outputs: ({ primary: [] })
    // Resolved primary output (connector name) or "" while unknown.
    property string primaryOutput: ""
    // The primary output without the settings override, and the override
    // ("" for automatic; may name a disconnected output).
    property string primaryAutomatic: ""
    property string primaryOverride: ""
    // PipeWire audio devices and their profiles (see protocol.rs).
    property var audioDevices: ({ connected: false, devices: [] })

    // Send a fire-and-forget event to the backend.
    function notify(method: string, params: var): void {
        root.send({ jsonrpc: "2.0", method: method, params: params ?? null });
    }

    function send(message: var): void {
        if (!socket.connected) {
            console.warn("hf-shell: backend not connected, dropping", message.method);
            return;
        }
        socket.write(JSON.stringify(message) + "\n");
        socket.flush();
    }

    // Tell the backend which screens exist (it resolves the primary output).
    function reportScreens(): void {
        root.notify("ui.screens", { names: Quickshell.screens.map(screen => screen.name) });
    }

    // `ui.*` requests from the backend/CLI. Each returns a JSON-serialisable result.
    readonly property var requestHandlers: ({
        "ui.ping": params => ({
            pong: true,
            screens: Quickshell.screens.map(screen => screen.name)
        }),
        "ui.bar": params => UiState.applyBarAction(params.action, params.output ?? null),
        "ui.panel": params => PanelState.applyAction(params),
        // What the UI currently holds and renders. Lets tests (and humans)
        // wait for the UI rather than the backend. Extend it as widgets land.
        "ui.inspect": params => ({
            connected: root.connected,
            niri: {
                connected: Niri.connected,
                workspaces: Niri.workspaces.length,
                active: Niri.workspaces.filter(ws => ws.active).map(ws => ws.id)
            },
            iconTheme: Quickshell.env("QS_ICON_THEME") ?? null,
            primaryOutput: root.primaryOutput || null,
            primaryOverride: root.primaryOverride || null,
            screens: Quickshell.screens.map(screen => screen.name),
            network: NetworkStatus.inspect(),
            bluetooth: BluetoothStatus.inspect(),
            power: PowerStatus.inspect(),
            audio: AudioStatus.inspect(),
            // Where the OSD shows: the output whose frame draws the notch.
            osd: Osd.current ? Object.assign(Osd.inspect(), {
                output: Quickshell.screens.map(screen => screen.name).find(name => UiState.barWidgets[name]?.notch?.shown) ?? null
            }) : null,
            osdShown: Osd.shownCount,
            screenToolkit: ScreenToolkit.inspect(),
            notifications: root.popupsInspect(),
            panel: PanelState.current,
            panelContent: PanelState.content?.inspect?.() ?? null,
            panelWindow: PanelState.window ? {
                height: PanelState.window.shapeHeight,
                anchorY: PanelState.window.anchorY,
                // Drawn geometry halfway through the open/close animation.
                growth: PanelState.window.geometryAt(0.5),
                shape: PanelState.window.shape,
                inputRect: {
                    x: PanelState.window.inputRect.x,
                    y: PanelState.window.inputRect.y,
                    width: PanelState.window.inputRect.width,
                    height: PanelState.window.inputRect.height
                },
                screenHeight: PanelState.window.screenHeight,
                scrollable: PanelState.window.scrollable,
                edge: PanelState.window.edge,
                settled: PanelState.window.settled,
                blurParts: PanelState.window.blurParts,
                tail: PanelState.window.tail,
                // Content top on the screen; `drawn`/`transition` are in the
                // panel host's coordinates (the frame's hole, from originY).
                contentTop: PanelState.window.originY + PanelState.window.contentTop,
                originY: PanelState.window.originY,
                contentHeight: PanelState.window.contentHeight,
                contentWidth: PanelState.window.contentWidth,
                // The one drawn shape (canonical geometry) and the transition.
                drawn: UiState.barWidgets[PanelState.window.screen?.name]?.panels?.drawn ?? null,
                transition: UiState.barWidgets[PanelState.window.screen?.name]?.panels?.inspectTransition() ?? null
            } : null,
            bars: Quickshell.screens.map(screen => ({
                output: screen.name,
                visible: UiState.barVisible(screen.name),
                width: Theme.barWidth,
                workspaces: UiState.barWidgets[screen.name]?.workspaces?.inspect() ?? [],
                apps: UiState.barWidgets[screen.name]?.apps?.inspect() ?? [],
                appsRegion: UiState.barWidgets[screen.name]?.apps?.region() ?? null,
                height: UiState.barWidgets[screen.name]?.bar?.height ?? null,
                surfaceWidth: UiState.barWidgets[screen.name]?.bar?.width ?? null,
                panelCount: UiState.barWidgets[screen.name]?.panels?.panelCount ?? null,
                shapes: UiState.barWidgets[screen.name]?.panels ? (UiState.barWidgets[screen.name].panels.outline !== "" ? 1 : 0) : null,
                keyboardFocus: UiState.barWidgets[screen.name]?.keyboardFocus?.() ?? null,
                layer: UiState.barWidgets[screen.name]?.layer?.() ?? null,
                frame: UiState.barWidgets[screen.name]?.frame?.() ?? null,
                notch: UiState.barWidgets[screen.name]?.notch?.inspect() ?? null,
                // The last notch open/close: start offset, geometry samples.
                notchTransitions: UiState.barWidgets[screen.name]?.notchTransitions?.() ?? null,
                // The last popup container open/close: start offset, geometry samples.
                popupTransitions: UiState.barWidgets[screen.name]?.popupTransitions?.() ?? null,
                transition: UiState.barWidgets[screen.name]?.panels?.inspectTransition() ?? null,
                panels: UiState.barWidgets[screen.name]?.panels?.inspectPanels() ?? [],
                buttons: UiState.barWidgets[screen.name]?.buttons?.() ?? null
            })),
            theme: {
                bg: String(Theme.bg),
                primary: String(Theme.primary),
                fg: String(Theme.fg),
                warning: String(Theme.warning),
                panelBg: String(Theme.panelBg),
                backgroundOpacity: Theme.backgroundOpacity
            }
        })
    })

    // Notifications for `ui inspect`: the records, the live popup cards and
    // the container drawing them (the primary bar's; while the primary
    // output changes, the one showing them, else one still leaving).
    function popupsInspect(): var {
        const stacks = Quickshell.screens.map(screen => ({ output: screen.name, stack: UiState.barWidgets[screen.name]?.popups ?? null })).filter(s => s.stack?.drawn);
        const live = stacks.find(s => s.stack.shown) ?? null;
        const shown = live ?? stacks[0] ?? null;
        return Object.assign(Notifications.inspect(), {
            popups: live?.stack.inspectCards() ?? [],
            settled: live ? live.stack.settled : true,
            exits: Notifications.exitLog,
            container: shown ? Object.assign({ output: shown.output }, shown.stack.inspect()) : null
        });
    }

    readonly property var notificationHandlers: ({
        "state.theme": params => Theme.apply(params),
        "state.outputs": params => root.outputs = params,
        "state.notifications": params => {
            Notifications.timeouts = params.timeouts;
            Theme.applyNotificationSizes(params.sizes);
        },
        "state.niri.workspaces": params => {
            Niri.connected = params.connected;
            Niri.workspaces = params.workspaces;
        },
        "state.niri.apps": params => Niri.apps = params,
        // A niri event that closes an open panel (no-op when none is open).
        "niri.dismiss_panels": params => PanelState.closeAll(),
        "state.primary_output": params => {
            root.primaryOutput = params.name ?? "";
            root.primaryAutomatic = params.automatic ?? "";
            root.primaryOverride = params.override ?? "";
        },
        "state.audio.devices": params => root.audioDevices = params,
        "osd.brightness": params => Osd.showBrightness(params.value)
    })

    function handleLine(line: string): void {
        let message;
        try {
            message = JSON.parse(line);
        } catch (e) {
            console.warn("hf-shell: invalid message from backend:", e);
            return;
        }

        if (message.method === undefined)
            return; // response (only `hello`), nothing to do

        if (message.id === undefined) {
            const handler = notificationHandlers[message.method];
            if (handler)
                handler(message.params);
            else
                console.debug("hf-shell: unhandled notification", message.method);
            return;
        }

        const handler = requestHandlers[message.method];
        if (!handler) {
            root.send({ jsonrpc: "2.0", id: message.id, error: { code: -32601, message: "unknown method " + message.method } });
            return;
        }
        try {
            root.send({ jsonrpc: "2.0", id: message.id, result: handler(message.params ?? {}) ?? null });
        } catch (e) {
            root.send({ jsonrpc: "2.0", id: message.id, error: { code: -32603, message: String(e?.message ?? e) } });
        }
    }

    Socket {
        id: socket

        path: root.socketPath
        connected: root.socketPath !== ""

        onConnectedChanged: {
            if (connected) {
                root.send({ jsonrpc: "2.0", id: 0, method: "hello", params: { role: "ui" } });
                root.reportScreens();
            } else if (root.socketPath !== "") {
                reconnect.restart();
            }
        }

        parser: SplitParser {
            onRead: line => root.handleLine(line)
        }
    }

    Connections {
        target: Quickshell

        function onScreensChanged(): void {
            root.reportScreens();
        }
    }

    // The backend is our parent process, so it normally outlives us. This is
    // only a safety net for a dropped connection.
    Timer {
        id: reconnect

        interval: 1000
        onTriggered: {
            if (!socket.connected) {
                socket.connected = false;
                socket.connected = true;
                restart();
            }
        }
    }

    Component.onCompleted: {
        if (root.socketPath === "")
            console.warn("hf-shell: HF_SHELL_SOCKET is not set; running without the backend");
    }
}
