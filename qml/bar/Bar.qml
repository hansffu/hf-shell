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
    implicitWidth: Theme.barWidth
    exclusionMode: ExclusionMode.Auto
    focusable: false
    color: Theme.panelBg
    // The surface format is fixed when the window is created, which happens
    // before the backend's theme (and background_opacity) arrives. Always ask
    // for an alpha channel so later opacity changes can take effect.
    surfaceFormat.opaque: false

    // The namespace is part of the external contract: Niri layer rules
    // (blur) match `^hf-shell-bar$`. It cannot change after the surface exists.
    WlrLayershell.namespace: "hf-shell-bar"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    Column {
        id: topColumn

        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            topMargin: 4
        }
        spacing: 4

        Clock {
            id: clockButton

            anchors.horizontalCenter: parent.horizontalCenter
            output: bar.modelData?.name ?? ""
        }

        WorkspaceApps {
            id: workspaceApps

            anchors.horizontalCenter: parent.horizontalCenter
            topPadding: 4 // AGS: 0.5rem margin, less the column spacing
            output: bar.modelData?.name ?? ""
        }
    }

    // Centred, like the AGS centre box, but pushed down rather than
    // overlapping the top widgets on short outputs.
    Workspaces {
        id: workspaces

        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(topColumn.y + topColumn.height + 4, (bar.height - height) / 2)
        output: bar.modelData?.name ?? ""
    }

    // For `ui inspect`.
    Component.onCompleted: UiState.barWidgets[modelData.name] = {
        workspaces: workspaces,
        apps: workspaceApps
    }
    Component.onDestruction: {
        if (UiState.barWidgets[modelData?.name]?.workspaces === workspaces)
            delete UiState.barWidgets[modelData.name];
    }

    PanelHost {
        screen: bar.modelData
        buttons: ({
                clock: clockButton
            })
    }
}
