import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.notifications
import qs.services
import qs.theme
import qs.widgets

// Notification centre (AGS NotificationCenter). Opening it marks every
// notification read, but the ones that were unread stay in their unread
// section (styled unread) until it closes: sections Critical / Normal / Low
// (unread), then History; hidden when empty. Header: do not disturb, clear
// history, close. Sections share a height budget and scroll on their own.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    // Unread when this opening began (content is created per opening).
    property var openedUnread: []

    title: Notifications.unreadCount > 0 ? "Notifications (" + Notifications.unreadCount + ")" : "Notifications"

    readonly property int screenHeight: Quickshell.screens.find(s => s.name === PanelState.current?.output)?.height ?? 720

    function shownUnread(r: var): bool {
        return !r.read || openedUnread.includes(r.key);
    }

    readonly property var sections: {
        const records = Notifications.records;
        const unread = urgency => records.filter(r => r.urgency === urgency && shownUnread(r));
        return [
            { title: "Critical", unread: true, records: unread("critical") },
            { title: "Normal", unread: true, records: unread("normal") },
            { title: "Low", unread: true, records: unread("low") },
            { title: "History", unread: false, records: records.filter(r => !shownUnread(r)) }
        ].filter(s => s.records.length > 0);
    }

    // AGS height budget: 70 % of the screen less the chrome (112) and the
    // gaps between sections (28 each), at least 96. Each section gets 96
    // plus a share of the rest by its count. As in AGS, the sections keep
    // their 96 even when that exceeds the budget (a very short screen): the
    // panel then scrolls (PanelHost) instead of shrinking cards out of reach.
    readonly property int sectionMin: 96
    readonly property int budget: Math.max(sectionMin, Math.floor(screenHeight * 0.7) - 112 - 28 * Math.max(0, sections.length - 1))
    function sectionMax(count: int): int {
        const total = sections.reduce((sum, s) => sum + s.records.length, 0);
        const extra = Math.max(0, budget - sectionMin * sections.length);
        return sectionMin + Math.floor(extra * count / Math.max(1, total));
    }

    Component.onCompleted: {
        openedUnread = Notifications.records.filter(r => !r.read).map(r => r.key);
        Notifications.markAllRead();
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const closes = {};
        for (let i = 0; i < sectionRepeater.count; i++) {
            const section = sectionRepeater.itemAt(i);
            for (const card of section?.cards() ?? [])
                closes[String(card.record.id)] = (p => ({ x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) }))(card.mapToItem(null, card.targets().close.x, card.targets().close.y));
        }
        return {
            title: root.title,
            dnd: Notifications.dnd,
            empty: root.sections.length === 0,
            budget: root.budget,
            sections: root.sections.map((s, i) => ({
                        title: s.title,
                        summaries: s.records.map(r => r.summary),
                        height: sectionRepeater.itemAt(i)?.listHeight ?? null
                    })),
            headerActions: [dndButton, clearButton, closeButton].map(b => b.Accessible.name),
            targets: {
                dnd: center(dndButton),
                clear: center(clearButton),
                close: center(closeButton),
                // Per notification id: its card's close button.
                cards: closes
            }
        };
    }

    headerEnd: [
        ToggleButton {
            id: dndButton

            icon: "notifications-disabled-symbolic"
            iconFallback: "DND"
            checked: Notifications.dnd
            checkedColor: Theme.primary
            Accessible.role: Accessible.CheckBox
            Accessible.name: "Do not disturb"
            Accessible.checked: Notifications.dnd
            onClicked: Notifications.setDnd(!Notifications.dnd)
        },
        Button {
            id: clearButton

            icon: "user-trash-symbolic"
            iconFallback: "Clear"
            Accessible.role: Accessible.Button
            Accessible.name: "Clear history"
            onClicked: Notifications.clear()
        },
        Button {
            id: closeButton

            icon: "window-close-symbolic"
            iconFallback: "x"
            Accessible.role: Accessible.Button
            Accessible.name: "Close"
            onClicked: PanelState.close("notifications")
        }
    ]

    PanelSection {
        visible: root.sections.length === 0
        title: "Notifications"
        Layout.preferredWidth: 416

        EmptyState {
            Layout.preferredHeight: 220 - 32
            icon: "preferences-system-notifications-symbolic"
            iconSize: 42
            text: "No notifications"
        }
    }

    Repeater {
        id: sectionRepeater

        model: root.sections

        PanelSection {
            id: section

            required property var modelData

            readonly property int listHeight: list.height

            function cards(): var {
                const found = [];
                for (let i = 0; i < cardRepeater.count; i++)
                    found.push(cardRepeater.itemAt(i));
                return found;
            }

            title: modelData.title
            Layout.preferredWidth: 416

            Flickable {
                id: list

                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(column.implicitHeight, root.sectionMax(section.modelData.records.length))
                contentHeight: column.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentHeight > height

                Column {
                    id: column

                    width: list.width
                    spacing: 8

                    Repeater {
                        id: cardRepeater

                        model: section.modelData.records

                        NotificationCard {
                            required property var modelData

                            width: column.width
                            record: modelData
                            unread: section.modelData.unread
                            onCloseClicked: Notifications.remove(modelData.key)
                        }
                    }
                }
            }
        }
    }
}
