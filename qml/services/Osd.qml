pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.Pipewire

// On-screen display (AGS service/Osd.ts): a short card above the
// notification popups after a volume, microphone or brightness change.
// Shown for 1.4 s; a new event replaces it and starts over.
//
// Volume and microphone come from the default sink/source (AudioStatus): a
// change above half a percent or a mute flip shows it; switching the
// default device doesn't (the new device is the new baseline), and nothing
// shows in the first 1.5 s after start. Brightness comes from the backend
// (`osd.brightness`), which already applies its baseline rule.
Singleton {
    id: root

    // { kind, icon, label, value } (value 0..1, or null for label only), or null.
    property var current: null
    // How many times it was shown (e2e: "no OSD" over a step).
    property int shownCount: 0
    property bool started: false

    function show(state: var): void {
        current = state;
        shownCount += 1;
        hideTimer.restart();
    }

    function hide(): void {
        hideTimer.stop();
        current = null;
    }

    function percent(value: real): int {
        return Math.max(0, Math.round(value * 100));
    }

    function showVolume(node: var): void {
        const muted = node.audio.muted;
        const value = muted ? 0 : Math.max(0, Math.min(1, node.audio.volume));
        show({
            kind: "volume",
            icon: AudioStatus.iconFor(node),
            label: muted ? "Muted" : "Volume " + percent(value) + "%",
            value: value
        });
    }

    function showMicrophone(node: var): void {
        const muted = node.audio.muted;
        const value = muted ? 0 : Math.max(0, Math.min(1, node.audio.volume));
        show({
            kind: "microphone",
            icon: muted ? "microphone-sensitivity-muted-symbolic" : "audio-input-microphone-symbolic",
            label: muted ? "Microphone muted" : "Microphone " + percent(value) + "%",
            value: value
        });
    }

    function showBrightness(value: real): void {
        const v = Math.max(0, Math.min(1, value));
        show({ kind: "brightness", icon: "display-brightness-symbolic", label: "Brightness " + percent(v) + "%", value: v });
    }

    // For `hf-shell ui inspect`.
    function inspect(): var {
        return current ? { kind: current.kind, icon: current.icon, label: current.label, percent: current.value === null ? null : percent(current.value) } : null;
    }

    Timer {
        id: hideTimer

        interval: 1400
        onTriggered: root.current = null
    }

    Timer {
        interval: 1500
        running: true
        onTriggered: root.started = true
    }

    // One watcher per default endpoint.
    component Endpoint: QtObject {
        id: endpoint

        property var node
        readonly property real volume: node?.audio?.volume ?? 0
        readonly property bool muted: node?.audio?.muted ?? false
        property var baseNode: null
        property real baseVolume: 0
        property bool baseMuted: false
        signal changed(var node)

        // After a default switch, PipeWire may still adjust the new device
        // (e.g. a restored route volume): changes within this window only
        // move the baseline (AGS re-read it once the burst was over).
        property Timer settling: Timer {
            interval: 300
        }

        function check(): void {
            // A different default (in whichever order the bindings update):
            // its current values are the new baseline.
            if (node !== baseNode || !node?.audio || settling.running) {
                if (node !== baseNode)
                    settling.restart();
                baseNode = node;
                baseVolume = volume;
                baseMuted = muted;
                return;
            }
            const differs = Math.abs(volume - baseVolume) > 0.005 || muted !== baseMuted;
            baseVolume = volume;
            baseMuted = muted;
            if (differs && root.started)
                changed(node);
        }

        onNodeChanged: check()
        onVolumeChanged: check()
        onMutedChanged: check()
    }

    property Endpoint sink: Endpoint {
        node: AudioStatus.sink
        onChanged: node => root.showVolume(node)
    }

    property Endpoint source: Endpoint {
        node: AudioStatus.source
        onChanged: node => root.showMicrophone(node)
    }
}
