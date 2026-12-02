import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.theme

// Space reservation for the frame. The frame is one surface anchored on all
// four edges, and a layer surface can only reserve space along one edge, so
// four invisible surfaces ("struts") reserve the strip on the left and the
// thin edges at the top, right and bottom. They draw nothing, take no input
// and are never blurred (own namespace, `hf-shell-strut`).
Scope {
    id: struts

    required property ShellScreen screen
    required property bool shown

    component Strut: PanelWindow {
        screen: struts.screen
        visible: struts.shown
        implicitWidth: 1
        implicitHeight: 1
        exclusionMode: ExclusionMode.Normal
        color: "transparent"
        surfaceFormat.opaque: false
        mask: Region {}
        WlrLayershell.namespace: "hf-shell-strut"
        WlrLayershell.layer: WlrLayer.Background
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    }

    // Each anchored to its edge and the two perpendicular ones.
    Strut {
        anchors {
            left: true
            top: true
            bottom: true
        }
        exclusiveZone: Theme.barWidth
    }

    Strut {
        anchors {
            top: true
            left: true
            right: true
        }
        exclusiveZone: Theme.frameEdge
    }

    Strut {
        anchors {
            right: true
            top: true
            bottom: true
        }
        exclusiveZone: Theme.frameEdge
    }

    Strut {
        anchors {
            bottom: true
            left: true
            right: true
        }
        exclusiveZone: Theme.frameEdge
    }
}
