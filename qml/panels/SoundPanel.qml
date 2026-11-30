import QtQuick
import QtQuick.Layouts
import qs.services
import qs.theme
import qs.widgets

// Sound panel (AudioStatus): Output and Input sections, each with the
// default device's icon, name, volume and mute, a device dropdown (picks
// the default), a profile dropdown (backend device profiles; hidden with
// one or none) and a volume slider (0–150 %).
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    title: "Sound"
    subtitle: "Devices"

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const at = (item, x) => {
            const p = item.mapToItem(null, x, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const section = s => ({
            device: s.node ? AudioStatus.label(s.node) : null,
            percent: s.controllable ? s.percentText : null,
            muted: s.mute.checked,
            muteEnabled: s.mute.enabled,
            icon: s.headerIcon,
            empty: s.emptyText || null,
            select: s.devices.inspect(),
            profile: s.profileShown ? s.profiles.inspect() : null,
            slider: { value: Math.round(s.slider.shown * 100), enabled: s.slider.enabled },
            targets: {
                mute: center(s.mute),
                select: center(s.devices),
                profile: s.profileShown ? center(s.profiles) : null,
                options: s.devices.open ? s.devices.options.map((_, i) => center(s.devices.optionItem(i))) : [],
                profileOptions: s.profiles.open ? s.profiles.options.map((_, i) => center(s.profiles.optionItem(i))) : [],
                slider0: at(s.slider, s.slider.xFor(0)),
                slider50: at(s.slider, s.slider.xFor(0.5)),
                slider100: at(s.slider, s.slider.xFor(1)),
                slider150: at(s.slider, s.slider.xFor(1.5))
            }
        });
        return { subtitle: subtitle, output: section(output), input: section(input) };
    }

    component AudioSection: PanelSection {
        id: section

        // The section's own header row names it (AGS also titled the box).
        required property string heading
        required property bool isSink
        required property string kindIcon
        readonly property var node: isSink ? AudioStatus.sink : AudioStatus.source
        // Quickshell 0.3 controls only plain Audio/Sink and Audio/Source
        // nodes (a virtual source, e.g. a filter chain, has no audio).
        readonly property bool controllable: (node?.audio ?? null) !== null
        readonly property var nodes: isSink ? AudioStatus.sinks : AudioStatus.sources
        readonly property var device: AudioStatus.deviceOf(node)
        readonly property var profileList: device?.profiles ?? []
        readonly property bool profileShown: profileList.length > 1
        readonly property string percentText: Math.round((node?.audio?.volume ?? 0) * 100) + "%"
        readonly property string headerIcon: node?.audio?.muted ? "audio-volume-muted-symbolic" : kindIcon
        readonly property string emptyText: nodes.length === 0 ? "No devices" : ""
        property alias mute: muteButton
        property alias devices: deviceSelect
        property alias profiles: profileSelect
        property alias slider: volume

        Layout.preferredWidth: 296

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            SymbolicIcon {
                name: section.headerIcon
                fallback: section.isSink ? "OUT" : "IN"
                color: section.node?.audio?.muted ? Theme.danger : Theme.fg
                size: 18
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Text {
                    text: section.heading
                    color: Theme.fg
                    font.pixelSize: Theme.fontSize
                    font.bold: true
                }

                Text {
                    Layout.fillWidth: true
                    text: section.node ? AudioStatus.label(section.node) : "No device"
                    color: Theme.muted
                    font.pixelSize: Theme.fontSize - 1
                    elide: Text.ElideRight
                }
            }

            Text {
                visible: section.controllable
                text: section.percentText
                color: Theme.fg
                font.pixelSize: Theme.fontSize
            }

            ToggleButton {
                id: muteButton

                enabled: section.controllable
                checked: section.node?.audio?.muted ?? false
                icon: section.kindIcon
                checkedIcon: "audio-volume-muted-symbolic"
                iconFallback: "M"
                onClicked: AudioStatus.toggleMute(section.node)
            }
        }

        // Keyed by node id: a choice resolves against the live list.
        Select {
            id: deviceSelect

            Layout.fillWidth: true
            enabled: section.nodes.length > 0
            model: {
                const labels = AudioStatus.labels(section.nodes);
                return section.nodes.map((node, i) => ({ key: node.id, label: labels[i] }));
            }
            currentKey: section.node?.id ?? null
            placeholder: "No devices"
            onActivated: key => AudioStatus.setDefault(section.nodes.find(node => node.id === key) ?? null)
        }

        ColumnLayout {
            visible: section.profileShown
            Layout.fillWidth: true
            spacing: 4

            Text {
                text: "Device profile"
                color: Theme.muted
                font.pixelSize: Theme.fontSize - 1
            }

            // Keyed by device and profile: a choice can't land on another
            // card's profile, and the backend checks it is still offered.
            Select {
                id: profileSelect

                Layout.fillWidth: true
                enabled: section.profileShown
                model: section.profileList.map(profile => ({ key: section.device.id + ":" + profile.index, label: profile.label, enabled: profile.available }))
                currentKey: section.device ? section.device.id + ":" + section.device.active : null
                placeholder: "Profile"
                onActivated: key => AudioStatus.setProfileByKey(key)
            }
        }

        Slider {
            id: volume

            Layout.fillWidth: true
            enabled: section.controllable
            from: 0
            to: 1.5
            step: 0.01
            value: section.node?.audio?.volume ?? 0
            onMoved: value => AudioStatus.setVolume(section.node, value)
        }
    }

    AudioSection {
        id: output

        heading: "Output"
        isSink: true
        kindIcon: "audio-speakers-symbolic"
    }

    AudioSection {
        id: input

        heading: "Input"
        isSink: false
        kindIcon: "audio-input-microphone-symbolic"
    }
}
