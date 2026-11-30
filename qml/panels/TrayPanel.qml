import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.theme

// A tray item's menu (dbusmenu via QsMenuOpener) as a panel. A submenu
// replaces the list with a Back row; Escape goes back before it closes the
// panel. Choosing an entry triggers it and closes the panel.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin
    // The item this opening shows (fixed: another item is a new opening),
    // and its menus from the root down to the one shown.
    property var item: null
    property var stack: []
    Component.onCompleted: {
        item = TrayMenu.item;
        stack = item?.menu ? [item.menu] : [];
    }
    readonly property var entries: openers[stack.length - 1]?.children?.values ?? []

    title: item ? (item.tooltipTitle || item.title || item.id) : "Tray"
    subtitle: stack.length > 1 ? stack[stack.length - 1].text : ""

    function push(menu: var): void {
        stack = stack.concat([menu]);
        keys.forceActiveFocus();
    }
    function pop(): void {
        stack = stack.slice(0, -1);
    }
    function choose(entry: var): void {
        if (!entry.enabled || entry.isSeparator)
            return;
        if (entry.hasChildren) {
            if (stack.length < openers.length)
                push(entry);
            return;
        }
        entry.triggered();
        PanelState.close("tray");
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        return {
            title: title,
            depth: stack.length,
            entries: entries.map(e => e.isSeparator ? "-" : e.text),
            disabled: entries.filter(e => !e.isSeparator && !e.enabled).map(e => e.text),
            targets: {
                entries: entries.map((_, i) => rows.itemAt(i) ? center(rows.itemAt(i)) : null),
                back: back.visible ? center(back) : null
            }
        };
    }

    // One opener per level: the parent menus stay open while a submenu is
    // shown (closing one drops its children's layout in Quickshell 0.3).
    // Deeper submenus than this are not shown.
    readonly property var openers: [opener0, opener1, opener2, opener3]

    QsMenuOpener {
        id: opener0

        menu: root.stack[0] ?? null
    }
    QsMenuOpener {
        id: opener1

        menu: root.stack[1] ?? null
    }
    QsMenuOpener {
        id: opener2

        menu: root.stack[2] ?? null
    }
    QsMenuOpener {
        id: opener3

        menu: root.stack[3] ?? null
    }

    // Holds the keyboard while a submenu is shown, so Escape goes back first.
    Item {
        id: keys

        focus: root.stack.length > 1
        Keys.onEscapePressed: event => {
            event.accepted = root.stack.length > 1;
            if (event.accepted)
                root.pop();
        }
    }

    ColumnLayout {
        Layout.preferredWidth: 240
        spacing: 2

        MenuRow {
            id: back

            visible: root.stack.length > 1
            text: "‹ Back"
            onClicked: root.pop()
        }

        Text {
            visible: root.entries.length === 0
            text: "Empty menu"
            color: Theme.muted
            font.pixelSize: Theme.fontSize
        }

        Repeater {
            id: rows

            model: root.entries

            Loader {
                id: row

                required property var modelData

                Layout.fillWidth: true
                sourceComponent: modelData.isSeparator ? separator : entry

                Component {
                    id: separator

                    Rectangle {
                        implicitHeight: 9
                        color: "transparent"

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: 1
                            color: Theme.border
                        }
                    }
                }

                Component {
                    id: entry

                    MenuRow {
                        text: (row.modelData.checkState === Qt.Checked ? "✓ " : "") + row.modelData.text
                        enabled: row.modelData.enabled
                        submenu: row.modelData.hasChildren
                        onClicked: root.choose(row.modelData)
                    }
                }
            }
        }
    }

    component MenuRow: Rectangle {
        id: menuRow

        property string text
        property bool submenu: false

        signal clicked

        Layout.fillWidth: true
        implicitWidth: Math.max(200, label.implicitWidth + 40)
        implicitHeight: 28
        radius: 6
        color: mouse.containsMouse && enabled ? Theme.surfaceHover : "transparent"

        Text {
            id: label

            anchors.verticalCenter: parent.verticalCenter
            x: 10
            width: parent.width - 36
            text: menuRow.text
            elide: Text.ElideRight
            color: menuRow.enabled ? Theme.fg : Theme.muted
            font.italic: !menuRow.enabled
            font.pixelSize: Theme.fontSize
        }

        Text {
            visible: menuRow.submenu
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: 10
            text: "›"
            color: Theme.muted
            font.pixelSize: Theme.fontSize
        }

        MouseArea {
            id: mouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: menuRow.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: {
                if (menuRow.enabled)
                    menuRow.clicked();
            }
        }
    }
}
