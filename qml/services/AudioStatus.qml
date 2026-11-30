pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.Pipewire

// Audio state for the sound button and panel (Quickshell.Services.Pipewire:
// sinks, sources, defaults, volume, mute). Device profiles come from the
// backend (`state.audio.devices`), which Quickshell doesn't expose.
Singleton {
    id: root

    readonly property bool ready: Pipewire.ready
    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property PwNode source: Pipewire.defaultAudioSource
    // Hardware/virtual endpoints (not application streams), by label.
    readonly property var sinks: endpoints(true)
    readonly property var sources: endpoints(false)

    readonly property real volume: sink?.audio?.volume ?? 0
    readonly property bool muted: sink?.audio?.muted ?? false
    readonly property int percent: Math.round(volume * 100)
    readonly property string icon: iconFor(sink)
    readonly property string tooltip: sink ? (muted ? "Muted " : "Volume ") + percent + "%" : "No output device"

    function endpoints(isSink: bool): var {
        // The default always shows, even one Quickshell 0.3 can't track
        // (e.g. a virtual source: no audio object).
        const current = isSink ? Pipewire.defaultAudioSink : Pipewire.defaultAudioSource;
        return Pipewire.nodes.values.filter(node => node === current || node.audio && !node.isStream && node.isSink === isSink).sort((a, b) => label(a).localeCompare(label(b)));
    }

    function label(node: var): string {
        return node?.description || node?.nickname || node?.name || "Audio device";
    }

    // Labels for a list, duplicates suffixed with the node name (AGS).
    function labels(nodes: var): var {
        const texts = nodes.map(label);
        return texts.map((text, i) => texts.filter(t => t === text).length > 1 ? text + " (" + nodes[i].name + ")" : text);
    }

    function iconFor(node: var): string {
        const a = node?.audio;
        if (!a || a.muted || a.volume <= 0)
            return "audio-volume-muted-symbolic";
        if (a.volume < 0.34)
            return "audio-volume-low-symbolic";
        if (a.volume < 0.67)
            return "audio-volume-medium-symbolic";
        return "audio-volume-high-symbolic";
    }

    // Clamped to 0..150 %; changes under half a percent are skipped (AGS).
    function setVolume(node: var, value: real): void {
        const a = node?.audio;
        if (!a)
            return;
        const next = Math.max(0, Math.min(1.5, value));
        if (Math.abs(a.volume - next) > 0.005)
            a.volume = next;
    }

    function toggleMute(node: var): void {
        if (node?.audio)
            node.audio.muted = !node.audio.muted;
    }

    function setDefault(node: var): void {
        if (!node || node === (node.isSink ? sink : source))
            return;
        if (node.isSink)
            Pipewire.preferredDefaultAudioSink = node;
        else
            Pipewire.preferredDefaultAudioSource = node;
    }

    // The backend's device for a node (`device.id`), or null.
    function deviceOf(node: var): var {
        const id = Number(node?.properties?.["device.id"]);
        return Backend.audioDevices.devices.find(device => device.id === id) ?? null;
    }

    // The backend's device for a Bluetooth address, or null.
    function bluetoothDevice(address: string): var {
        const want = address.toUpperCase();
        return Backend.audioDevices.devices.find(device => device.bluez_address === want) ?? null;
    }

    // "device:index" (a Select key): only a profile the device still offers
    // as available (the backend checks again).
    function setProfileByKey(key: string): void {
        const [id, index] = key.split(":").map(Number);
        const device = Backend.audioDevices.devices.find(d => d.id === id);
        const offered = device && device.profiles.concat(device.headset_profiles).some(p => p.index === index && p.available);
        if (offered && device.active !== index)
            Backend.notify("audio.set_profile", { device: id, index: index });
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const node = n => n ? { name: n.name, label: label(n), volume: Math.round((n.audio?.volume ?? 0) * 100), muted: n.audio?.muted ?? false, isSink: n.isSink, isStream: n.isStream, type: PwNodeType.toString(n.type) } : null;
        return {
            ready: ready,
            sink: node(sink),
            source: node(source),
            sinks: labels(sinks),
            sources: labels(sources),
            devices: Backend.audioDevices.devices.length
        };
    }

    // Live volume/mute (and properties) need the nodes bound.
    PwObjectTracker {
        objects: root.sinks.concat(root.sources, [root.sink, root.source].filter(n => n !== null))
    }
}
