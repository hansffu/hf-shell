pragma Singleton

import QtQuick
import Quickshell

// Runtime theme. Base roles come from the backend (`state.theme`, resolved
// from config.toml); derived colours are computed here with the same formulas
// the AGS stylesheet used, so Stylix palettes look the same.
//
// The defaults below mirror DEFAULT_COLORS in src/config.rs and only apply
// until the first snapshot arrives.
Singleton {
    id: root

    property color bg: "#1c1e24"
    property color surface: "#1c1f24"
    property color surfaceText: "#bbc2cf"
    property color border: "#3f444a"
    property color fg: "#bbc2cf"
    property color muted: "#7f8490"
    property color primary: "#51afef"
    property color secondary: "#c678dd"
    property color danger: "#ff6c6b"
    property color warning: "#e5c07b"
    property color accentText: "#1c1f24"

    // [appearance] background_opacity, 0..1.
    property real backgroundOpacity: 1

    readonly property bool translucent: backgroundOpacity < 1
    // Raised surfaces sit on the panel background; use a light tint when
    // translucent to avoid stacking nearly opaque fills.
    readonly property real raisedOpacity: translucent ? backgroundOpacity * 0.25 : 1

    readonly property color panelBg: withAlpha(bg, backgroundOpacity)
    readonly property color panelRaisedBg: withAlpha(shade(surface, 1.2), raisedOpacity)
    readonly property color graphBg: withAlpha("#1c1e26", raisedOpacity)
    readonly property color panelSectionShadow: Qt.rgba(0, 0, 0, backgroundOpacity * backgroundOpacity)
    readonly property color surfaceHover: shade(surface, 1.12)
    readonly property color surfaceRaised: shade(surface, 1.2)
    readonly property color primaryHover: shade(primary, 1.15)
    readonly property color secondaryHover: shade(secondary, 1.15)
    readonly property color workspaceEmpty: withAlpha(secondary, 0.35)
    readonly property color dangerBg: withAlpha(danger, 0.16)
    readonly property color dangerBgHover: withAlpha(danger, 0.24)

    // Metrics (1rem = 16px in the AGS stylesheet), in logical px.
    // Configurable ones (`[appearance]`, pushed with the theme): the strip
    // width (buttons span the strip), the base text size, and the frame's
    // edge (below).
    property int barWidth: 40
    readonly property int buttonHeight: 28
    readonly property int radius: 4
    property int fontSize: 12
    // Panels (PanelHost): outer corner radius, and the size of the concave
    // "tails" that join a panel to the bar and to the screen edge.
    readonly property int panelRadius: 16
    readonly property int panelTail: 28
    // Panels grow out of their anchor on open and shrink back on close.
    readonly property int panelOpenMs: 220
    readonly property int panelCloseMs: 160
    // Switching panels morphs one shape into the next (a "blob", tuned with
    // the user on a prototype): the leading edge goes first, the trailing
    // edge follows (stretch, edge easing exponent); mid-way, screen-edge
    // tails melt into corners of panelBlobRadius and the width narrows by
    // panelBlobSqueeze, plateau = how long that lasts. How much blob scales
    // with the distance between the two anchors: none at panelBlobNear px
    // (a plain morph), full at panelBlobFar.
    readonly property int panelSwitchMs: 180
    readonly property int panelBlobRadius: 20
    readonly property real panelBlobStretch: 0.8
    readonly property real panelBlobCurve: 2.5
    readonly property real panelBlobSqueeze: 0.8
    readonly property real panelBlobPlateau: 0.3
    readonly property int panelBlobNear: 70
    readonly property int panelBlobFar: 516

    // The frame (Bar): the strip plus thin top/right/bottom edges around a
    // "hole" with rounded inner corners, and a soft shadow from the frame
    // into the hole (agreed on a mock with the user, M5b).
    // `edge_width`; 0: no edges, and the hole's corners are square (no
    // edge to round into).
    property int frameEdge: 7
    readonly property int frameRadius: frameEdge > 0 ? 12 : 0
    readonly property int frameShadowBlur: 10
    readonly property int frameShadowOffsetY: 4
    readonly property real frameShadowAlpha: 0.45
    readonly property int popupCardShadowBlur: 8
    readonly property int popupCardShadowOffsetY: 1
    readonly property color popupCardShadow: Qt.rgba(0, 0, 0, 0.45)
    // Notification cards (popups and centre): width, icon and type roles
    // (`[notifications]` sizes, pushed with `state.notifications`). Text the
    // size of desktop text (Qt's application font is its own 9 pt fallback
    // under Quickshell, so fixed sizes); the width grows with the output,
    // so cards stay noticeable on a big screen.
    property int notificationWidth: 440
    property int notificationMaxWidth: 560
    property int notificationIconSize: 48
    property int notificationBodySize: 14
    readonly property int notificationTitleSize: notificationBodySize + 2
    readonly property int notificationMetaSize: notificationBodySize - 2
    // The OSD notch: content size below the top edge.
    readonly property int notchWidth: 360
    readonly property int notchDepth: 54

    function applyNotificationSizes(sizes: var): void {
        notificationBodySize = sizes.font_size;
        notificationWidth = sizes.width;
        notificationMaxWidth = sizes.max_width;
        notificationIconSize = sizes.icon_size;
    }

    // Card width on an output `outputWidth` logical px wide: 11 % of it,
    // within notificationWidth..notificationMaxWidth, and never more than
    // half the output (a large width at a large scale).
    function notificationWidthFor(outputWidth: real): int {
        const wanted = Math.max(notificationWidth, Math.min(notificationMaxWidth, outputWidth * 0.11));
        return Math.round(Math.min(wanted, outputWidth / 2));
    }

    function apply(theme: var): void {
        const c = theme.colors;
        bg = c.bg;
        surface = c.surface;
        surfaceText = c.on_surface;
        border = c.border;
        fg = c.fg;
        muted = c.muted;
        primary = c.primary;
        secondary = c.secondary;
        danger = c.danger;
        warning = c.warning;
        accentText = c.on_accent;
        backgroundOpacity = theme.background_opacity;
        fontSize = theme.sizes.font_size;
        barWidth = theme.sizes.bar_width;
        frameEdge = theme.sizes.edge_width;
    }

    // GTK alpha(): multiply the colour's alpha.
    function withAlpha(c: color, factor: real): color {
        return Qt.rgba(c.r, c.g, c.b, c.a * factor);
    }

    // GTK shade(): scale HSL lightness and saturation by `factor`, clamped.
    function shade(c: color, factor: real): color {
        const clamp = v => Math.max(0, Math.min(1, v));
        return Qt.hsla(Math.max(0, c.hslHue), clamp(c.hslSaturation * factor), clamp(c.hslLightness * factor), c.a);
    }
}
