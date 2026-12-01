import QtQuick
import qs.services
import qs.theme
import qs.widgets

// Notifications: bell icon (crossed out while do not disturb is on) with a
// red unread badge (hidden at 0); a click toggles the notification centre
// on this output.
BarButton {
    id: button

    required property string output

    active: PanelState.isOpen("notifications", output)
    tooltip: Notifications.dnd ? "Notifications (do not disturb)" : "Notifications"
    onClicked: PanelState.toggle("notifications", output)

    function inspect(): var {
        return Object.assign(geometry(), { icon: icon.name, badge: badge.visible ? badgeText.text : "" });
    }

    Column {
        spacing: -4

        SymbolicIcon {
            id: icon

            anchors.horizontalCenter: parent.horizontalCenter
            name: Notifications.dnd ? "notifications-disabled-symbolic" : "preferences-system-notifications-symbolic"
            color: button.foreground
            size: 18
            fallback: "N"
        }

        // AGS: 0.58rem bold pill, at least 0.875rem, overlapping the icon.
        Rectangle {
            id: badge

            anchors.horizontalCenter: parent.horizontalCenter
            visible: Notifications.unreadCount > 0
            implicitWidth: Math.max(14, badgeText.implicitWidth + 6)
            implicitHeight: 14
            radius: 7
            color: Theme.danger

            Text {
                id: badgeText

                anchors.centerIn: parent
                text: Notifications.unreadCount
                color: Theme.accentText
                font.pixelSize: 9
                font.bold: true
            }
        }
    }
}
