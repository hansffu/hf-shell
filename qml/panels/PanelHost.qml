import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.services
import qs.theme

// The panel windows of one screen. Each bar has a PanelHost.
//
// A panel is its own layer surface next to the bar, not an xdg popup: a
// grabbing popup needs an input serial, so it can't be opened from the CLI
// or a keybinding. Instead:
// - the panel window (Overlay layer, exclusive keyboard so Escape works),
//   created only on the panel's output while it is open;
// - a transparent "scrim" window on every output while any panel is open,
//   which closes the panel on a click outside it. It leaves the bar strip
//   free, so another bar button switches panels with one click.
// Both are created per opening (keyed by PanelState.current.gen): content
// state resets on every open, and a window of an older opening can only
// dismiss that opening.
Scope {
    id: host

    required property ShellScreen screen
    // Bar button per panel name; the panel opens level with it.
    property var buttons: ({})

    readonly property var current: PanelState.current
    readonly property var components: ({
            clock: clockPanel
        })

    Component {
        id: clockPanel

        ClockPanel {}
    }

    // Outside-click catcher.
    Variants {
        model: host.current !== null ? [host.current.gen] : []

        PanelWindow {
            required property int modelData

            screen: host.screen
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            // Leave the bar clickable; cover the strip when the bar is hidden.
            margins.left: UiState.barVisible(host.screen?.name ?? "") ? Theme.barWidth : 0
            exclusionMode: ExclusionMode.Ignore
            color: "transparent"
            surfaceFormat.opaque: false

            // New namespace; no blur rule should match it.
            WlrLayershell.namespace: "hf-shell-scrim"
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: PanelState.dismiss(modelData)
            }
        }
    }

    // The panel itself, keyed "name#gen".
    Variants {
        model: host.current !== null && host.current.output === host.screen?.name ? [host.current.name + "#" + host.current.gen] : []

        PanelWindow {
            id: win

            required property string modelData
            readonly property string name: modelData.split("#")[0]
            readonly property int gen: parseInt(modelData.split("#")[1])
            readonly property Item button: host.buttons[name] ?? null
            readonly property int screenHeight: host.screen?.height ?? 0
            // Content taller than the screen scrolls inside the window.
            readonly property bool scrollable: loader.implicitHeight > screenHeight
            // Level with the button, but always fully on screen.
            readonly property int topOffset: {
                const y = button ? button.mapToItem(null, 0, 0).y : 0;
                return Math.max(0, Math.min(y, screenHeight - implicitHeight));
            }

            screen: host.screen
            anchors {
                top: true
                left: true
            }
            margins {
                left: Theme.barWidth
                top: topOffset
            }
            exclusionMode: ExclusionMode.Ignore
            implicitWidth: loader.implicitWidth
            implicitHeight: Math.min(loader.implicitHeight, screenHeight)
            color: "transparent"
            surfaceFormat.opaque: false

            // Same namespace as the bar, so the bar's niri blur rule applies.
            WlrLayershell.namespace: "hf-shell-bar"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            Rectangle {
                id: frame

                width: win.implicitWidth
                height: win.implicitHeight
                radius: Theme.radius * 2
                color: Theme.panelBg
                focus: true
                Keys.onEscapePressed: PanelState.dismiss(win.gen)

                // Slide in from the bar edge on every open.
                NumberAnimation on x {
                    from: -win.implicitWidth
                    to: 0
                    duration: 140
                    easing.type: Easing.OutCubic
                }

                Flickable {
                    anchors.fill: parent
                    clip: true
                    contentWidth: loader.implicitWidth
                    contentHeight: loader.implicitHeight
                    interactive: win.scrollable
                    boundsBehavior: Flickable.StopAtBounds

                    Loader {
                        id: loader

                        sourceComponent: host.components[win.name] ?? null
                        onLoaded: {
                            // mapToItem(null, …) inside the window already
                            // includes the slide and scroll offsets.
                            item.origin = Qt.binding(() => Qt.point(Theme.barWidth, win.topOffset));
                            PanelState.content = item;
                        }
                    }
                }
            }

            Component.onCompleted: PanelState.window = win
            Component.onDestruction: {
                if (PanelState.content === loader.item)
                    PanelState.content = null;
                if (PanelState.window === win)
                    PanelState.window = null;
            }
        }
    }
}
