import QtQuick

// Content of the e2e-only "kit" panel (HF_SHELL_E2E_KIT_PANEL). PanelHost
// wraps it in the shared Panel chrome; it has no bar button, so it opens
// centred on the screen.
Item {
    // PanelHost scales its open/close animation by this: slow enough for the
    // e2e scenario to observe intermediate states.
    readonly property real animationScale: 10

    implicitWidth: 240
    implicitHeight: 120

    Text {
        anchors.centerIn: parent
        text: "Kit fixture"
        color: "#abb2bf"
        font.pixelSize: 12
    }
}
