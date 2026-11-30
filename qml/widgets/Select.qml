import QtQuick
import qs.services
import qs.theme

// Dropdown (panel kit control). The options open inline below the field
// (the panel grows with them), so they never leave the panel's shape.
// `model`: options as { key, label, enabled } (enabled defaults to true;
// plain strings get their index as key). `currentKey` is the one to show
// (none: `placeholder`). Only a user's choice of a different, enabled option
// emits activated(key): the owner resolves the key against its live data,
// so a choice can never land on another entry. While open the labels stay
// as they were; if the options themselves change (hotplug, another device)
// it closes instead. One dropdown is open at a time (PanelState), and it
// takes focus, so Escape closes it before the panel. Opening scrolls the
// enclosing Flickable (a panel too tall for its screen) to show the options.
Column {
    id: root

    property var model: []
    property var currentKey: null
    property string placeholder: ""
    readonly property var items: model.map((m, i) => typeof m === "string" ? { key: i, label: m, enabled: true } : { key: m.key, label: m.label, enabled: m.enabled !== false })
    readonly property string itemKeys: JSON.stringify(items.map(item => item.key))
    // The options while open (a snapshot of `items`).
    property var frozen: null
    readonly property bool open: frozen !== null
    readonly property var options: frozen ?? items
    readonly property int currentIndex: items.findIndex(item => item.key === currentKey)
    readonly property string text: currentIndex >= 0 ? items[currentIndex].label : placeholder

    signal activated(var key)

    function toggle(): void {
        if (open) {
            close();
        } else if (enabled && items.length > 0) {
            if (PanelState.openSelect && PanelState.openSelect !== root)
                PanelState.openSelect.close();
            frozen = items.slice();
            PanelState.openSelect = root;
            forceActiveFocus();
            Qt.callLater(reveal);
        }
    }
    function close(): void {
        frozen = null;
        if (PanelState.openSelect === root)
            PanelState.openSelect = null;
    }
    function choose(index: int): void {
        const item = options[index];
        close();
        if (item && item.enabled && item.key !== currentKey)
            activated(item.key);
    }
    // Scroll the nearest Flickable ancestor so the whole dropdown shows.
    function reveal(): void {
        let f = parent;
        while (f && !(f.contentItem && f.contentY !== undefined))
            f = f.parent;
        if (!f || !open)
            return;
        const top = mapToItem(f.contentItem, 0, 0).y;
        const maxY = Math.max(0, f.contentHeight - f.height);
        if (top + height > f.contentY + f.height)
            f.contentY = Math.min(maxY, top + height - f.height);
        if (top < f.contentY)
            f.contentY = Math.max(0, top);
    }

    // For panels' inspect(): option centres are mapped by the caller.
    function inspect(): var {
        return {
            text: text,
            open: open,
            enabled: enabled,
            options: options.map(item => item.label),
            disabled: options.filter(item => !item.enabled).map(item => item.label),
            current: currentIndex
        };
    }
    function optionItem(index: int): Item {
        return list.itemAt(index);
    }

    onItemKeysChanged: {
        if (open && JSON.stringify(frozen.map(item => item.key)) !== itemKeys)
            close();
    }
    Component.onDestruction: close()

    spacing: 2
    opacity: enabled ? 1 : 0.6
    onEnabledChanged: {
        if (!enabled)
            close();
    }
    Keys.onEscapePressed: event => {
        event.accepted = open;
        close();
    }

    Rectangle {
        id: field

        width: root.width
        implicitWidth: Math.max(120, label.implicitWidth + arrow.implicitWidth + 30)
        height: 28
        radius: 6
        color: fieldMouse.containsMouse && root.enabled ? Theme.surfaceHover : Theme.withAlpha(Theme.bg, 0.4)
        border.width: 1
        border.color: root.open ? Theme.primary : Theme.border

        Text {
            id: label

            anchors.left: parent.left
            anchors.right: arrow.left
            anchors.leftMargin: 10
            anchors.rightMargin: 6
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            color: root.currentIndex >= 0 ? Theme.fg : Theme.muted
            font.pixelSize: Theme.fontSize
            elide: Text.ElideRight
        }

        Text {
            id: arrow

            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: root.open ? "▴" : "▾"
            color: Theme.muted
            font.pixelSize: Theme.fontSize
        }

        MouseArea {
            id: fieldMouse

            anchors.fill: parent
            enabled: root.enabled
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.toggle()
        }
    }

    Rectangle {
        visible: root.open
        width: root.width
        height: optionsColumn.implicitHeight + 8
        radius: 6
        color: Theme.withAlpha(Theme.bg, 0.6)
        border.width: 1
        border.color: Theme.border

        Column {
            id: optionsColumn

            x: 4
            y: 4
            width: parent.width - 8

            Repeater {
                id: list

                model: root.open ? root.options : []

                // Labels wrap, so long ones stay legible; disabled options
                // are muted and can't be picked.
                delegate: Rectangle {
                    id: option

                    required property var modelData
                    required property int index
                    readonly property bool current: modelData.key === root.currentKey

                    width: optionsColumn.width
                    height: Math.max(26, optionText.implicitHeight + 8)
                    radius: 4
                    color: optionMouse.containsMouse && modelData.enabled ? Theme.surfaceHover : "transparent"

                    Text {
                        id: optionText

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: option.modelData.label
                        color: !option.modelData.enabled ? Theme.muted : option.current ? Theme.primary : Theme.fg
                        font.pixelSize: Theme.fontSize
                        font.bold: option.current
                        font.italic: !option.modelData.enabled
                        wrapMode: Text.Wrap
                    }

                    MouseArea {
                        id: optionMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: option.modelData.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: root.choose(option.index)
                    }
                }
            }
        }
    }
}
