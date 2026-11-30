import QtQuick
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import qs.services
import qs.theme

// System tray (Quickshell.Services.SystemTray), on the primary output's bar
// only; hidden when empty. Items sorted by label (tooltip, title, id).
// Left click activates (or shows the menu of a menu-only item); right click
// opens the item's menu as the "tray" panel.
Flickable {
    id: root

    required property string output
    // At most this tall; scrolls beyond it.
    property real maxHeight: Infinity
    readonly property var items: SystemTray.items.values.slice().sort((a, b) => label(a).localeCompare(label(b)))
    readonly property bool shown: output === Backend.primaryOutput && items.length > 0

    visible: shown
    implicitWidth: Theme.barWidth
    implicitHeight: Math.min(column.implicitHeight, Math.max(Theme.buttonHeight, maxHeight))
    width: implicitWidth
    height: implicitHeight
    contentHeight: column.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    function label(item: var): string {
        return item?.tooltipTitle || item?.title || item?.id || "";
    }

    // Another item's menu is a new opening (its own panel instance).
    function openMenu(item: var): void {
        if (!item?.hasMenu)
            return;
        if (TrayMenu.item !== item)
            PanelState.close("tray");
        TrayMenu.item = item;
        PanelState.open("tray", root.output);
    }

    // The tray left this bar (the primary output changed): so does its menu.
    onShownChanged: {
        if (!shown && PanelState.isOpen("tray", output))
            PanelState.close("tray");
    }

    // The button of an item (the tray panel's anchor), or null.
    function buttonFor(item: var): Item {
        for (let i = 0; i < repeater.count; i++) {
            if (repeater.itemAt(i)?.modelData === item)
                return repeater.itemAt(i);
        }
        return null;
    }

    // For `ui inspect` (bars[].buttons.tray).
    function inspect(): var {
        return {
            shown: shown,
            items: items.map((item, i) => Object.assign(repeater.itemAt(i)?.geometry() ?? {}, {
                    id: item.id,
                    label: label(item),
                    icon: String(item.icon),
                    hasMenu: item.hasMenu
                }))
        };
    }

    Column {
        id: column

        spacing: 4

        Repeater {
            id: repeater

            model: root.items

            BarButton {
                required property var modelData

                active: PanelState.isOpen("tray", root.output) && TrayMenu.item === modelData
                tooltip: root.label(modelData)
                secondaryClickable: true
                onClicked: {
                    if (modelData.onlyMenu)
                        root.openMenu(modelData);
                    else
                        modelData.activate();
                }
                onSecondaryClicked: root.openMenu(modelData)

                IconImage {
                    source: modelData.icon
                    implicitSize: 18
                }
            }
        }
    }
}
