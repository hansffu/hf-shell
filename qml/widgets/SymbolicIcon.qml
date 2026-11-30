import QtQuick
import QtQuick.Effects
import Quickshell
import qs.theme

// A symbolic icon from the icon theme (QS_ICON_THEME), drawn in `color`:
// the icon is only used as an alpha mask over a fill of that colour, so any
// theme's symbolic icons follow our palette exactly. Neither the icon nor
// the fill is drawn on its own. When the theme has no such icon (a selected
// theme that doesn't inherit one that has it), `fallback` text is shown in
// the same colour instead, so the control never goes blank.
Item {
    id: root

    property string name
    property color color: Theme.fg
    property int size: 16
    property string fallback: ""
    readonly property bool loaded: image.status === Image.Ready
    readonly property bool fallbackShown: !loaded && fallback !== ""

    implicitWidth: fallbackShown ? Math.max(size, fallbackText.implicitWidth) : size
    implicitHeight: size

    Text {
        id: fallbackText

        anchors.centerIn: parent
        visible: root.fallbackShown
        text: root.fallback
        color: root.color
        font.pixelSize: Theme.fontSize - 2
        font.bold: true
    }

    Image {
        id: image

        anchors.fill: parent
        visible: false
        layer.enabled: true
        source: root.name ? Quickshell.iconPath(root.name, true) : ""
        sourceSize: Qt.size(root.size, root.size)
        fillMode: Image.PreserveAspectFit
        smooth: true
    }

    Rectangle {
        id: fill

        anchors.fill: parent
        visible: false
        layer.enabled: true
        color: root.color
    }

    MultiEffect {
        anchors.fill: parent
        visible: root.loaded
        source: fill
        maskEnabled: true
        maskSource: image
        // Alpha follows the mask's alpha (keeps antialiased edges): with
        // this threshold and full spread the cut-off ramps over 0..1. A
        // threshold of 0 would let fully transparent pixels through.
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1
    }
}
