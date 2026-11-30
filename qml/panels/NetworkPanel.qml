import QtQuick
import QtQuick.Layouts
import qs.theme

// Network panel: a placeholder until the backend network service (status,
// Wi-Fi, Ethernet, VPN) exists.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    title: "Network"

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        return { empty: empty.text };
    }

    PanelSection {
        Layout.preferredWidth: 300

        EmptyState {
            id: empty

            icon: "network-wireless-symbolic"
            text: "Network status isn't available yet"
        }
    }
}
