import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.panels
import qs.services
import qs.theme

// Vertical bar on the left edge of one screen.
PanelWindow {
    id: bar

    required property ShellScreen modelData

    screen: modelData
    visible: UiState.barVisible(modelData?.name ?? "")

    anchors {
        top: true
        bottom: true
        left: true
    }
    // The bar strip plus, while one is open on this output, its panel
    // (drawn in this same surface, see PanelHost). The exclusive zone stays
    // the strip.
    implicitWidth: Theme.barWidth + panelHost.panelWidth
    exclusionMode: ExclusionMode.Normal
    exclusiveZone: Theme.barWidth
    color: "transparent"
    // The surface format is fixed when the window is created, which happens
    // before the backend's theme (and background_opacity) arrives. Always ask
    // for an alpha channel so later opacity changes can take effect.
    surfaceFormat.opaque: false
    // Input: the strip and the panel's content (not its tails).
    mask: Region {
        item: strip

        RectRegion {
            rect: panelHost.inputRect
        }
    }
    // Background blur (ext-background-effect, e.g. niri >= 26.04): the strip
    // and the panel's exact shape, so one effect covers both. A niri layer
    // rule can still disable it (`blur false`) or add xray.
    BackgroundEffect.blurRegion: Region {
        id: blur

        readonly property var parts: panelHost.blurParts

        RectRegion {
            rect: blur.parts?.tails[0].square ?? null
        }
        RectRegion {
            rect: blur.parts?.tails[0].circle ?? null
            shape: RegionShape.Ellipse
            intersection: Intersection.Subtract
        }
        RectRegion {
            rect: blur.parts?.tails[1].square ?? null
        }
        RectRegion {
            rect: blur.parts?.tails[1].circle ?? null
            shape: RegionShape.Ellipse
            intersection: Intersection.Subtract
        }
        RectRegion {
            rect: blur.parts?.tails[2].square ?? null
        }
        RectRegion {
            rect: blur.parts?.tails[2].circle ?? null
            shape: RegionShape.Ellipse
            intersection: Intersection.Subtract
        }
        RectRegion {
            rect: blur.parts?.tails[3].square ?? null
        }
        RectRegion {
            rect: blur.parts?.tails[3].circle ?? null
            shape: RegionShape.Ellipse
            intersection: Intersection.Subtract
        }
        // After the circles, so none of them can cut into these.
        Region {
            item: strip
        }
        RectRegion {
            rect: blur.parts?.panel ?? null
            topLeftRadius: 0
            bottomLeftRadius: 0
            topRightRadius: blur.parts?.topRightRadius ?? 0
            bottomRightRadius: blur.parts?.bottomRightRadius ?? 0
        }
        // Mid-slide, the panel parts overlap the strip (blurred anyway) and
        // the compositor clips anything left of the surface.
    }

    // The namespace is part of the external contract: Niri layer rules
    // (blur) match `^hf-shell-bar$`. It cannot change after the surface exists.
    WlrLayershell.namespace: "hf-shell-bar"
    // Overlay while a panel is drawn (or still fading out), so it shows (and gets the keyboard)
    // above a fullscreen window too; Top otherwise.
    WlrLayershell.layer: panelHost.active ? WlrLayer.Overlay : WlrLayer.Top
    // Keyboard only while a panel is open here (Escape closes it). Exclusive,
    // not on-demand: niri gives an on-demand surface focus only on a click.
    // Don't also bind `focusable`: it writes keyboardFocus (OnDemand/None).
    WlrLayershell.keyboardFocus: panelHost.panel !== null ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // Height of the bottom group; the apps and workspaces leave room for
    // it. On an output too short for the group and one row of apps it is
    // left out, so it never covers a workspace pill and the apps/workspaces
    // keep their layout.
    readonly property real bottomGroupHeight: bottomGroup.implicitHeight
    readonly property bool bottomGroupShown: bar.height - workspaceApps.y - 4 - workspaces.height - 4 - bottomGroupHeight - 4 - (tray.visible ? 24 + tray.height : 0) >= Theme.buttonHeight
    readonly property real bottomGroupTop: bottomGroupShown ? bar.height - 4 - bottomGroupHeight : bar.height

    Rectangle {
        id: strip

        width: Theme.barWidth
        height: bar.height
        color: Theme.panelBg

        Clock {
            id: clockButton

            anchors.horizontalCenter: parent.horizontalCenter
            y: 4
            output: bar.modelData?.name ?? ""
        }

        NotificationButton {
            id: notificationButton

            anchors.horizontalCenter: parent.horizontalCenter
            y: clockButton.y + clockButton.height + 4
            output: bar.modelData?.name ?? ""
        }

        // Bounded so the workspaces always fit below it; scrolls when needed.
        WorkspaceApps {
            id: workspaceApps

            anchors.horizontalCenter: parent.horizontalCenter
            y: notificationButton.y + notificationButton.height + 8 // AGS: 0.5rem below the top buttons
            maxHeight: bar.height - y - 4 - workspaces.height - (bar.bottomGroupShown ? 4 + bar.bottomGroupHeight : 0) - (tray.visible ? 24 + tray.height : 0)
            output: bar.modelData?.name ?? ""
        }

        // Primary output only (AGS: 1.5rem below the apps).
        Tray {
            id: tray

            anchors.horizontalCenter: parent.horizontalCenter
            y: workspaceApps.y + workspaceApps.height + 24
            // Leaves room for one row of apps, the workspaces and the
            // bottom group; scrolls beyond that.
            maxHeight: bar.height - workspaceApps.y - Theme.buttonHeight - 24 - 4 - workspaces.height - 4 - bar.bottomGroupHeight - 4
            output: bar.modelData?.name ?? ""
        }

        // Centred, like the AGS centre box, but pushed down rather than
        // overlapping the apps on short outputs.
        Workspaces {
            id: workspaces

            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max((tray.visible ? tray.y + tray.height : workspaceApps.y + workspaceApps.height) + 4, Math.min((bar.height - height) / 2, bar.bottomGroupTop - 4 - height))
            output: bar.modelData?.name ?? ""
        }

        // Bottom group (AGS order, top-down); hidden buttons take no room.
        Column {
            id: bottomGroup

            anchors.horizontalCenter: parent.horizontalCenter
            y: bar.height - 4 - height
            spacing: 4
            visible: bar.bottomGroupShown

            ScreenToolkitButton {
                id: screenButton

                output: bar.modelData?.name ?? ""
            }

            CaptureStopButton {
                id: captureStopButton
            }

            SystemMonitorButton {
                id: sysmonButton

                output: bar.modelData?.name ?? ""
            }

            NetworkButton {
                id: networkButton

                output: bar.modelData?.name ?? ""
            }

            BluetoothButton {
                id: bluetoothButton

                output: bar.modelData?.name ?? ""
            }

            SoundButton {
                id: soundButton

                output: bar.modelData?.name ?? ""
            }

            PowerButton {
                id: powerButton
            }

            SettingsButton {
                id: settingsButton

                output: bar.modelData?.name ?? ""
            }
        }
    }

    // For `ui inspect`.
    Component.onCompleted: UiState.barWidgets[modelData.name] = {
        bar: bar,
        workspaces: workspaces,
        apps: workspaceApps,
        panels: panelHost,
        buttons: () => ({
                clock: clockButton.geometry(),
                notifications: notificationButton.inspect(),
                network: networkButton.inspect(),
                bluetooth: bluetoothButton.inspect(),
                sound: soundButton.inspect(),
                power: powerButton.inspect(),
                settings: settingsButton.inspect(),
                screen: screenButton.inspect(),
                captureStop: captureStopButton.inspect(),
                sysmon: sysmonButton.inspect(),
                tray: tray.inspect()
            }),
        layer: () => ["background", "bottom", "top", "overlay"][bar.WlrLayershell.layer] ?? String(bar.WlrLayershell.layer),
        keyboardFocus: () => ["none", "exclusive", "ondemand"][bar.WlrLayershell.keyboardFocus] ?? String(bar.WlrLayershell.keyboardFocus)
    }
    Component.onDestruction: {
        if (UiState.barWidgets[modelData?.name]?.workspaces === workspaces)
            delete UiState.barWidgets[modelData.name];
    }

    PanelHost {
        id: panelHost

        x: Theme.barWidth
        height: bar.height
        screen: bar.modelData
        buttons: ({
                clock: clockButton,
                notifications: notificationButton,
                network: networkButton,
                bluetooth: bluetoothButton,
                sound: soundButton,
                settings: settingsButton,
                screen: screenButton,
                sysmon: sysmonButton,
                tray: tray.buttonFor(TrayMenu.item)
            })
    }
}
