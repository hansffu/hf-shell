import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import qs.notifications
import qs.osd
import qs.panels
import qs.services
import qs.theme

// The frame of one screen: the bar strip on the left plus thin edges at the
// top, right and bottom, around a "hole" with rounded inner corners, and a
// soft shadow from the frame into the hole. One layer surface over the whole
// output: niri computes blur per surface, so the strip, the edges, an open
// panel (PanelHost), the OSD notch (Notch) and the notification popups'
// container (Popups) share one backdrop, with no seams. Anchored on all
// four edges and not exclusive; Struts reserve the space. Blur: the frame
// (output minus the rounded hole) plus the panel's, the notch's and the
// container's shapes. The frame, panel content, popup cards and Dismiss all
// button take input. The hole and its shadow pass clicks through.
PanelWindow {
    id: bar

    required property ShellScreen modelData
    readonly property string output: modelData?.name ?? ""
    // The frame is drawn (not hidden with `ui bar hide`).
    readonly property bool frameShown: UiState.barVisible(output)
    // The OSD and the notification popups show on the primary output.
    readonly property bool primary: output === (Quickshell.screens.find(s => s.name === Backend.primaryOutput) ?? Quickshell.screens[0])?.name
    // A panel is open on another output while the popups show here: this
    // bar catches the outside clicks on its output (instead of a scrim
    // under or over the cards, depending on the stacking order).
    readonly property bool popupsCatchOutside: popups.shown && PanelState.current !== null && !panelHost.catchesOutside
    readonly property bool catchesOutside: panelHost.catchesOutside || popupsCatchOutside
    // The hole, in surface (= screen) coordinates.
    // From the screen, not the window: the window's size follows its
    // visibility, which follows the notch, which is laid out on the hole.
    readonly property rect hole: Qt.rect(Theme.barWidth, Theme.frameEdge, Math.max(0, (modelData?.width ?? 0) - Theme.barWidth - Theme.frameEdge), Math.max(0, (modelData?.height ?? 0) - 2 * Theme.frameEdge))

    screen: modelData
    // A hidden bar's surface stays for the notch alone (no frame).
    visible: frameShown || notch.active || popups.active

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    // The surface format is fixed when the window is created, which happens
    // before the backend's theme (and background_opacity) arrives. Always ask
    // for an alpha channel so later opacity changes can take effect.
    surfaceFormat.opaque: false
    // Input covers the frame, the panel's content, popup cards and Dismiss all. The
    // same rounded hole as the blur, so the painted inner corners take
    // input. While a panel is open here (or elsewhere, with the popups
    // here): the whole output, so a click outside it dismisses it
    // (`outside`, below).
    mask: Region {
        Region {
            width: bar.frameShown ? bar.width : 0
            height: bar.frameShown ? bar.height : 0

            Region {
                x: bar.hole.x
                y: bar.hole.y
                width: bar.hole.width
                height: bar.hole.height
                radius: Theme.frameRadius
                intersection: Intersection.Subtract
            }
        }
        RectRegion {
            rect: panelHost.inputRect
        }
        // One per popup card (at most Notifications.maxPopups = 5).
        RectRegion {
            rect: popups.cardRects[0] ?? null
        }
        RectRegion {
            rect: popups.cardRects[1] ?? null
        }
        RectRegion {
            rect: popups.cardRects[2] ?? null
        }
        RectRegion {
            rect: popups.cardRects[3] ?? null
        }
        RectRegion {
            rect: popups.cardRects[4] ?? null
        }
        RectRegion {
            rect: popups.dismissAllRect
        }
        Region {
            width: bar.catchesOutside ? bar.width : 0
            height: bar.catchesOutside ? bar.height : 0
        }
    }
    // Background blur (ext-background-effect, e.g. niri >= 26.04): the
    // frame and the exact shapes of the panel and the notch, so one effect
    // covers them all (not the shadow). A niri layer rule can still disable
    // it (`blur false`) or add xray. Each tail is its own square minus
    // circle, so the circle can't cut into the frame or another shape.
    BackgroundEffect.blurRegion: Region {
        id: blur

        readonly property var parts: panelHost.blurParts
        readonly property var notchParts: notch.blurParts
        readonly property var popupParts: popups.blurParts

        Region {
            width: bar.frameShown ? bar.width : 0
            height: bar.frameShown ? bar.height : 0

            Region {
                x: bar.hole.x
                y: bar.hole.y
                width: bar.hole.width
                height: bar.hole.height
                radius: Theme.frameRadius
                intersection: Intersection.Subtract
            }
        }
        TailRegion {
            part: blur.parts?.tails[0] ?? null
        }
        TailRegion {
            part: blur.parts?.tails[1] ?? null
        }
        TailRegion {
            part: blur.parts?.tails[2] ?? null
        }
        TailRegion {
            part: blur.parts?.tails[3] ?? null
        }
        RectRegion {
            rect: blur.parts?.panel ?? null
            topLeftRadius: 0
            bottomLeftRadius: 0
            topRightRadius: blur.parts?.topRightRadius ?? 0
            bottomRightRadius: blur.parts?.bottomRightRadius ?? 0
        }
        TailRegion {
            part: blur.notchParts?.tails[0] ?? null
        }
        TailRegion {
            part: blur.notchParts?.tails[1] ?? null
        }
        RectRegion {
            rect: blur.notchParts?.panel ?? null
            topLeftRadius: 0
            topRightRadius: 0
            bottomLeftRadius: blur.notchParts?.bottomLeftRadius ?? 0
            bottomRightRadius: blur.notchParts?.bottomRightRadius ?? 0
        }
        TailRegion {
            part: blur.popupParts?.tails[1] ?? null
        }
        TailRegion {
            part: blur.popupParts?.tails[2] ?? null
        }
        RectRegion {
            rect: blur.popupParts?.panel ?? null
            topRightRadius: 0
            bottomRightRadius: 0
            topLeftRadius: blur.popupParts?.topLeftRadius ?? 0
            bottomLeftRadius: blur.popupParts?.bottomLeftRadius ?? 0
        }
    }

    // A concave tail's blur: its square minus the circle its curve follows.
    component TailRegion: Region {
        id: tailRegion

        property var part: null

        RectRegion {
            rect: tailRegion.part?.square ?? null
        }
        RectRegion {
            rect: tailRegion.part?.circle ?? null
            shape: RegionShape.Ellipse
            intersection: Intersection.Subtract
        }
    }

    // The namespace is part of the external contract: Niri layer rules
    // (blur) match `^hf-shell-bar$`. It cannot change after the surface exists.
    WlrLayershell.namespace: "hf-shell-bar"
    // Overlay while a panel, the notch or the popups are drawn (or still
    // animating out), so they show (and a panel gets the keyboard) above a
    // fullscreen window too; Top otherwise.
    WlrLayershell.layer: panelHost.active || notch.active || popups.active ? WlrLayer.Overlay : WlrLayer.Top
    // Keyboard only while a panel is open here (Escape closes it). Exclusive,
    // not on-demand: niri gives an on-demand surface focus only on a click.
    // Don't also bind `focusable`: it writes keyboardFocus (OnDemand/None).
    WlrLayershell.keyboardFocus: panelHost.panel !== null ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // SVG path of the frame: the rect grown by `grow` on every side, minus
    // the rounded hole (odd-even fill). Without edges the hole runs past
    // the screen's top, right and bottom too, so only the strip is left
    // (and casts the shadow).
    function framePath(grow: real): string {
        const r = Theme.frameRadius, h = hole, open = Theme.frameEdge > 0 ? 0 : grow + 1;
        const x0 = h.x, y0 = h.y - open, x1 = h.x + h.width + open, y1 = h.y + h.height + open;
        if (r === 0)
            return `M ${-grow} ${-grow} H ${width + grow} V ${height + grow} H ${-grow} Z `
                + `M ${x0} ${y0} H ${x1} V ${y1} H ${x0} Z`;
        return `M ${-grow} ${-grow} H ${width + grow} V ${height + grow} H ${-grow} Z `
            + `M ${x0 + r} ${y0} H ${x1 - r} A ${r} ${r} 0 0 1 ${x1} ${y0 + r} V ${y1 - r} A ${r} ${r} 0 0 1 ${x1 - r} ${y1} `
            + `H ${x0 + r} A ${r} ${r} 0 0 1 ${x0} ${y1 - r} V ${y0 + r} A ${r} ${r} 0 0 1 ${x0 + r} ${y0} Z`;
    }

    // The frame, the panel shape and the notch, painted opaque in one layer
    // that takes the effective alpha (Theme.panelBg) as a whole: where they overlap (a
    // panel in a rounded inner corner, the notch on the edge) nothing blends
    // twice.
    Item {
        anchors.fill: parent
        // The effective alpha (theme colour alpha x background_opacity),
        // applied once; the shapes inside are opaque.
        opacity: Theme.panelBg.a
        layer.enabled: Theme.panelBg.a < 1

        // The shadow, first: the frame in black, shifted down and blurred.
        // The opaque shapes above cover it, so it only shows in the hole,
        // never under the translucent frame or a panel. Its alpha makes up
        // for the layer's opacity. A static texture (panels are not in it;
        // the notch while it shows).
        Item {
            anchors.fill: parent
            visible: bar.frameShown

            Item {
                id: shadowShapes

                anchors.fill: parent

                Shape {
                    y: Theme.frameShadowOffsetY
                    width: parent.width
                    height: parent.height

                    ShapePath {
                        fillColor: "black"
                        fillRule: ShapePath.OddEvenFill
                        strokeWidth: -1

                        PathSvg {
                            path: bar.framePath(4 * Theme.frameShadowBlur)
                        }
                    }
                }

                // The notch and the popups' container are part of the
                // frame and cast the same shadow (re-rendered only while
                // they show).
                Item {
                    y: Theme.frameShadowOffsetY
                    width: parent.width
                    height: parent.height
                    visible: notch.outline !== ""

                    Shape {
                        width: parent.width
                        height: parent.height

                        ShapePath {
                            fillColor: "black"
                            strokeWidth: -1

                            PathSvg {
                                path: notch.outline
                            }
                        }
                    }
                }

                Item {
                    y: Theme.frameShadowOffsetY
                    width: parent.width
                    height: parent.height
                    visible: popups.outline !== ""

                    Shape {
                        width: parent.width
                        height: parent.height

                        ShapePath {
                            fillColor: "black"
                            strokeWidth: -1

                            PathSvg {
                                path: popups.outline
                            }
                        }
                    }
                }
            }

            // Not a hidden layer: a Shape in an invisible subtree isn't
            // polished, so a changing path (the notch) never reached the
            // texture. hideSource keeps the shapes visible but undrawn.
            ShaderEffectSource {
                id: shadowSource

                anchors.fill: parent
                sourceItem: shadowShapes
                hideSource: true
                visible: false
            }

            MultiEffect {
                anchors.fill: parent
                source: shadowSource
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1
                blurMax: Theme.frameShadowBlur
                opacity: Math.min(1, Theme.frameShadowAlpha / Math.max(0.01, Theme.panelBg.a))
            }
        }

        Shape {
            anchors.fill: parent
            visible: bar.frameShown
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                fillColor: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 1)
                fillRule: ShapePath.OddEvenFill
                strokeWidth: -1

                PathSvg {
                    path: bar.framePath(0)
                }
            }
        }

        // The open panel's one shape (PanelHost): square on the bar side,
        // rounded outer corners, concave tails into the bar and the edges.
        Shape {
            x: panelHost.x
            y: panelHost.y
            width: panelHost.panelWidth
            height: panelHost.height
            preferredRendererType: Shape.CurveRenderer
            visible: panelHost.outline !== ""

            ShapePath {
                fillColor: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 1)
                strokeWidth: -1

                PathSvg {
                    path: panelHost.outline
                }
            }
        }

        Shape {
            preferredRendererType: Shape.CurveRenderer
            visible: notch.outline !== ""

            ShapePath {
                fillColor: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 1)
                strokeWidth: -1

                PathSvg {
                    path: notch.outline
                }
            }
        }

        Shape {
            preferredRendererType: Shape.CurveRenderer
            visible: popups.outline !== ""

            ShapePath {
                fillColor: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 1)
                strokeWidth: -1

                PathSvg {
                    path: popups.outline
                }
            }
        }
    }

    // Outside clicks while a panel is open here, or elsewhere with the
    // popups here (under the strip, the panel and the cards, which take
    // their own clicks).
    MouseArea {
        id: outside

        anchors.fill: parent
        enabled: bar.catchesOutside
        acceptedButtons: Qt.AllButtons
        onClicked: PanelState.dismiss(PanelState.current?.gen ?? -1)
    }

    // Clicks on the panel that no control takes (padding, a header, content
    // not yet revealed) stop here, above the outside catcher.
    MouseArea {
        x: panelHost.inputRect.x
        y: panelHost.inputRect.y
        width: panelHost.inputRect.width
        height: panelHost.inputRect.height
        enabled: panelHost.catchesOutside
        acceptedButtons: Qt.AllButtons
    }

    // Height of the bottom group; the apps and workspaces leave room for
    // it. On an output too short for the group and one row of apps it is
    // left out, so it never covers a workspace pill and the apps/workspaces
    // keep their layout.
    readonly property real bottomGroupHeight: bottomGroup.implicitHeight
    readonly property bool bottomGroupShown: bar.height - workspaceApps.y - 4 - workspaces.height - 4 - bottomGroupHeight - 4 - (tray.visible ? 24 + tray.height : 0) >= Theme.buttonHeight
    readonly property real bottomGroupTop: bottomGroupShown ? bar.height - 4 - bottomGroupHeight : bar.height

    // The strip's content (painted by the frame above).
    Item {
        id: strip

        width: Theme.barWidth
        height: bar.height
        visible: bar.frameShown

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
        keyboardFocus: () => ["none", "exclusive", "ondemand"][bar.WlrLayershell.keyboardFocus] ?? String(bar.WlrLayershell.keyboardFocus),
        notch: notch,
        notchTransitions: () => notch.transitions,
        popups: popups,
        popupTransitions: () => popups.inspectTransitions(),
        frame: () => ({
                shown: bar.frameShown,
                edge: Theme.frameEdge,
                radius: Theme.frameRadius,
                hole: { x: bar.hole.x, y: bar.hole.y, width: bar.hole.width, height: bar.hole.height },
                // What takes input: the frame and an open panel's content.
                inputParts: (bar.frameShown ? ["frame"] : []).concat(panelHost.inputRect.width > 0 ? ["panel"] : [], popups.cardRects.length > 0 || popups.dismissAllRect ? ["popups"] : [], bar.catchesOutside ? ["outside"] : [])
            })
    }
    Component.onDestruction: {
        if (UiState.barWidgets[modelData?.name]?.workspaces === workspaces)
            delete UiState.barWidgets[modelData.name];
    }

    PanelHost {
        id: panelHost

        x: bar.hole.x
        y: bar.hole.y
        height: bar.hole.height
        screen: bar.modelData
        popupsCatchOutside: bar.popupsCatchOutside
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

    // The OSD notch, on the primary output only; from the top edge, or from
    // the top of the screen when the frame is hidden.
    Notch {
        id: notch

        anchors.fill: parent
        shown: Osd.current !== null && bar.primary
        originX: bar.frameShown ? bar.hole.x : 0
        originY: bar.frameShown ? bar.hole.y : 0
        length: bar.frameShown ? bar.hole.width : (bar.modelData?.width ?? 0)
        edgeless: bar.frameShown && Theme.frameEdge === 0
    }

    // The notification popups' container, on the primary output only; from
    // the top-right corner of the hole, or of the screen when the frame is
    // hidden. Above the strip and the outside catcher: the cards take
    // their own clicks.
    Popups {
        id: popups

        anchors.fill: parent
        primary: bar.primary
        owner: bar.output
        outputWidth: bar.modelData?.width ?? 0
        edgeless: bar.frameShown && Theme.frameEdge === 0
        originRight: bar.frameShown ? bar.hole.x + bar.hole.width : (bar.modelData?.width ?? 0)
        originY: bar.frameShown ? bar.hole.y : 0
        holeHeight: bar.frameShown ? bar.hole.height : (bar.modelData?.height ?? 0)
    }

    Struts {
        screen: bar.modelData
        shown: bar.frameShown
    }
}
