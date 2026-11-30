import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.theme
import qs.widgets

// Settings panel: "Displays" → the primary monitor. Automatic follows
// `[outputs] primary` in config.toml; a chosen output overrides it (the
// backend owns and persists the choice). A chosen output that is gone
// stays listed as disconnected.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    title: "Settings"

    readonly property string override: Backend.primaryOverride
    readonly property var options: {
        const screens = Quickshell.screens;
        const list = [{ key: "", label: "Automatic (" + (Backend.primaryAutomatic || "none") + ")" }];
        for (const screen of screens)
            list.push({ key: screen.name, label: screen.model ? screen.model + " (" + screen.name + ")" : screen.name });
        if (override && !screens.some(screen => screen.name === override))
            list.push({ key: override, label: override + " (disconnected)" });
        return list;
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        return {
            primary: primarySelect.inspect(),
            targets: {
                primary: center(primarySelect),
                options: primarySelect.open ? primarySelect.options.map((_, i) => center(primarySelect.optionItem(i))) : []
            }
        };
    }

    PanelSection {
        title: "Displays"
        Layout.preferredWidth: 296

        Text {
            text: "Primary monitor"
            color: Theme.muted
            font.pixelSize: Theme.fontSize - 1
        }

        Select {
            id: primarySelect

            Layout.fillWidth: true
            model: root.options
            currentKey: root.override
            onActivated: key => Backend.notify("outputs.set_primary", { name: key || null })
        }

        Text {
            Layout.fillWidth: true
            text: "Gets notifications, the OSD and the tray."
            color: Theme.muted
            wrapMode: Text.Wrap
            font.pixelSize: Theme.fontSize - 1
        }
    }
}
