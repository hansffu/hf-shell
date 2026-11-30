import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Networking
import qs.services
import qs.theme
import qs.widgets

// Network panel (Quickshell.Networking): status, the Wi-Fi switch, the
// Ethernet connection and the visible Wi-Fi networks.
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin

    readonly property int rowHeight: 48
    readonly property int fieldHeight: 44
    // Rows with an open password field (they are taller).
    property int openFields: 0
    // Rows shown before the list scrolls (the half row hints at more).
    readonly property real maxVisibleRows: 3.5

    // Shown when the settings app could not be started.
    property string launchError: ""

    readonly property string emptyText: NetworkStatus.available ? "" : "Network status unavailable"
    // Only shown while a wired connection is up.
    readonly property string ethernetText: NetworkStatus.wired ? "Ethernet connected on " + NetworkStatus.wired.name : ""
    readonly property string wifiEmptyText: {
        if (!NetworkStatus.wifi)
            return "No Wi-Fi device";
        if (!NetworkStatus.wifiHardwareEnabled)
            return "Wi-Fi is blocked by a hardware switch";
        if (!NetworkStatus.wifiEnabled)
            return "Wi-Fi is off";
        if (NetworkStatus.networks.length === 0)
            return "No networks found";
        return "";
    }

    title: "Network"
    subtitle: NetworkStatus.available ? NetworkStatus.status : ""

    function rowStatus(network: var): string {
        if (network.stateChanging)
            return network.state === ConnectionState.Disconnecting ? "Disconnecting…" : "Connecting…";
        if (network.connected)
            return "Connected";
        const parts = [NetworkStatus.isOpen(network) ? "Open" : "Secured"];
        if (network.known)
            parts.push("Known");
        return parts.join(" · ");
    }

    function rowStrength(network: var): string {
        return Math.round(network.signalStrength * 100) + "%";
    }

    function rowAction(network: var): string {
        if (network.connected)
            return "Disconnect";
        return NetworkStatus.canConnect(network) ? "Connect" : "Settings";
    }

    // The network settings app (as the AGS shell looked for it); the panel
    // closes once it is started.
    // This opening is the open panel (not one fading out after a switch,
    // possibly to Network on another output).
    readonly property bool live: PanelState.content === root

    function openSettings(): void {
        launchError = "";
        const gen = PanelState.current?.gen ?? -1;
        AppLauncher.launch([["nm-connection-editor"], ["gnome-control-center", "network"], ["systemsettings", "kcm_networkmanagement"]], "network settings", error => {
            // The lookup may finish after the user moved on: then only the
            // launch request stands; this opening's UI is left alone.
            if (PanelState.content !== root)
                return;
            if (error)
                root.launchError = error;
            else
                PanelState.dismiss(gen);
        });
    }

    // For `ui inspect` (PanelHost): an open password field or typed draft.
    function hasDraft(): bool {
        for (let i = 0; i < list.count; i++) {
            const row = list.itemAtIndex(i);
            if (row && (row.passwordOpen || row.draftLength > 0))
                return true;
        }
        return false;
    }

    function rowIcon(network: var): string {
        return "network-wireless-signal-" + NetworkStatus.strengthName(network.signalStrength) + "-symbolic";
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const listTop = list.mapToItem(null, 0, 0).y + root.origin.y;
        const rows = [];
        for (let i = 0; i < list.count; i++) {
            const row = list.itemAtIndex(i);
            if (row)
                rows.push({
                    name: row.modelData.name,
                    status: row.statusText,
                    strength: root.rowStrength(row.modelData),
                    icon: rowIcon(row.modelData),
                    action: row.actionText,
                    busy: row.busy,
                    button: center(row.button),
                    password: Object.assign(row.inspectPassword(), { field: center(row.passwordField) })
                });
        }
        return {
            subtitle: subtitle,
            empty: emptyText || null,
            wifiSwitch: { visible: wifiSwitch.visible, checked: wifiSwitch.checked, enabled: wifiSwitch.enabled },
            ethernet: ethernetText || null,
            wifiEmpty: wifiEmptyText || null,
            rows: wifiEmptyText ? [] : rows,
            list: { scrollable: list.interactive, visibleRows: list.height / rowHeight, top: Math.round(listTop), bottom: Math.round(listTop + list.height) },
            launchError: launchError || null,
            targets: { wifiSwitch: center(wifiSwitch), settings: center(settingsButton) }
        };
    }

    EmptyState {
        visible: !NetworkStatus.available
        Layout.preferredWidth: 300
        icon: "network-wireless-offline-symbolic"
        text: root.emptyText
    }

    RowLayout {
        visible: NetworkStatus.available
        Layout.preferredWidth: 300
        spacing: 8

        Item {
            Layout.fillWidth: true
        }

        Text {
            visible: NetworkStatus.wifi !== null
            text: "Wi-Fi"
            color: Theme.fg
            font.pixelSize: Theme.fontSize
        }

        Switch {
            id: wifiSwitch

            visible: NetworkStatus.wifi !== null
            checked: NetworkStatus.wifiEnabled && NetworkStatus.wifiHardwareEnabled
            enabled: NetworkStatus.wifiHardwareEnabled
            onToggled: NetworkStatus.setWifiEnabled(!NetworkStatus.wifiEnabled)
        }

        Button {
            id: settingsButton

            icon: "preferences-system-symbolic"
            iconFallback: "Settings"
            onClicked: root.openSettings()
        }
    }

    Text {
        visible: root.launchError !== ""
        Layout.preferredWidth: 300
        text: root.launchError
        color: Theme.danger
        font.pixelSize: Theme.fontSize
        horizontalAlignment: Text.AlignRight
        wrapMode: Text.Wrap
    }

    PanelSection {
        visible: NetworkStatus.available && NetworkStatus.wired !== null
        Layout.preferredWidth: 300
        title: "Ethernet"

        Text {
            text: root.ethernetText
            color: Theme.fg
            font.pixelSize: Theme.fontSize
        }
    }

    PanelSection {
        visible: NetworkStatus.available
        Layout.preferredWidth: 300
        title: "Wi-Fi"

        EmptyState {
            visible: root.wifiEmptyText !== ""
            icon: "network-wireless-offline-symbolic"
            text: root.wifiEmptyText
        }

        ListView {
            id: list

            visible: root.wifiEmptyText === ""
            Layout.fillWidth: true
            implicitHeight: Math.min(contentHeight, root.maxVisibleRows * root.rowHeight + root.openFields * root.fieldHeight)
            clip: true
            interactive: count > root.maxVisibleRows
            boundsBehavior: Flickable.StopAtBounds
            // The Network objects themselves are the model values, so a
            // re-sort moves rows instead of recreating them.
            model: ScriptModel {
                values: root.wifiEmptyText === "" ? NetworkStatus.networks : []
            }
            delegate: Item {
                id: row

                required property var modelData
                required property int index
                property alias button: action
                property alias passwordField: field
                readonly property int draftLength: field.text.length
                // Password entry for a PSK network: whether it is open and its
                // message.
                property bool passwordOpen: false
                property string message: ""
                // A request is in flight ("connect", "psk" or "disconnect"):
                // one at a time, since Quickshell reports no attempt id and a
                // late result can't be told apart from a newer one. `cancelled`:
                // the user closed the field meanwhile, so its result is dropped.
                property string pending: ""
                property bool cancelled: false
                readonly property bool busy: pending !== ""
                // A saved network that needs a secret this panel can't ask for.
                property bool needsSettings: false
                readonly property string actionText: needsSettings && !modelData.connected ? "Settings" : root.rowAction(modelData)
                readonly property bool needsPassword: !modelData.known && NetworkStatus.isPsk(modelData)
                // A message replaces the status line while no field shows it.
                readonly property bool showsMessage: message !== "" && !passwordOpen
                readonly property string statusText: showsMessage ? message : root.rowStatus(modelData)
                readonly property int security: modelData.security

                function closePassword(): void {
                    passwordOpen = false;
                    message = "";
                    field.text = "";
                    cancelled = busy;
                }

                function openPassword(text: string): void {
                    passwordOpen = true;
                    message = text;
                    field.text = "";
                    field.forceActiveFocus();
                    scrollIntoView();
                }

                function scrollIntoView(): void {
                    // After the list has grown or re-sorted.
                    Qt.callLater(() => list.positionViewAtIndex(row.index, ListView.Contain));
                }

                function finish(): void {
                    pending = "";
                    cancelled = false;
                }

                function submit(): void {
                    if (busy || field.text === "" || !NetworkStatus.isPsk(modelData))
                        return;
                    const psk = field.text;
                    field.text = "";
                    message = "";
                    pending = "psk";
                    cancelled = false;
                    modelData.connectWithPsk(psk);
                }

                function run(): void {
                    if (busy)
                        return;
                    if (actionText === "Settings")
                        root.openSettings();
                    else if (actionText === "Disconnect") {
                        pending = "disconnect";
                        modelData.disconnect();
                    } else if (passwordOpen)
                        submit();
                    else if (needsPassword)
                        openPassword("");
                    else {
                        pending = "connect";
                        cancelled = false;
                        message = "";
                        modelData.connect();
                    }
                }

                // For `ui inspect`: never the typed text, only its length.
                function inspectPassword(): var {
                    return { open: passwordOpen, length: field.text.length, message: message || null };
                }

                width: ListView.view.width
                height: root.rowHeight + (passwordOpen ? root.fieldHeight : 0)

                onPasswordOpenChanged: root.openFields += passwordOpen ? 1 : -1
                onSecurityChanged: closePassword()
                onIndexChanged: {
                    if (passwordOpen)
                        scrollIntoView();
                }
                // No longer the open panel (dismissed, or Network opened again,
                // e.g. on another output): drop any draft.
                Connections {
                    target: root

                    function onLiveChanged(): void {
                        if (!root.live)
                            row.closePassword();
                    }
                }
                Component.onDestruction: {
                    if (passwordOpen)
                        root.openFields -= 1;
                }

                Timer {
                    // A request NetworkManager never answers frees the row.
                    running: row.busy
                    interval: 15000
                    onTriggered: row.finish()
                }

                Connections {
                    target: row.modelData

                    function onConnectedChanged(): void {
                        if (row.modelData.connected) {
                            row.closePassword();
                            row.needsSettings = false;
                        }
                        row.finish();
                    }

                    function onStateChangingChanged(): void {
                        if (!row.modelData.stateChanging && row.pending === "disconnect")
                            row.finish();
                    }

                    function onConnectionFailed(reason: int): void {
                        const attempt = row.pending;
                        const dropped = row.cancelled || !root.live;
                        row.finish();
                        if (dropped || attempt === "")
                            return;
                        if (reason === ConnectionFailReason.NoSecrets) {
                            if (!NetworkStatus.isPsk(row.modelData)) {
                                row.needsSettings = true;
                                row.message = "Use network settings to connect";
                            } else if (attempt === "psk") {
                                row.message = "Wrong password";
                                row.passwordOpen = true;
                                field.forceActiveFocus();
                            } else {
                                row.openPassword("Password needed");
                            }
                            return;
                        }
                        row.message = "Connection failed";
                    }
                }

                RowLayout {
                    width: parent.width - 8
                    x: 4
                    height: root.rowHeight
                    spacing: 10

                    SymbolicIcon {
                        name: root.rowIcon(row.modelData)
                        color: row.modelData.connected ? Theme.primary : Theme.fg
                        fallback: "W"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.name
                                color: Theme.fg
                                font.pixelSize: Theme.fontSize
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Text {
                                text: root.rowStrength(row.modelData)
                                color: Theme.muted
                                font.pixelSize: Theme.fontSize - 1
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: row.statusText
                            color: row.modelData.connected ? Theme.primary : row.showsMessage ? Theme.danger : Theme.muted
                            font.pixelSize: Theme.fontSize - 1
                            elide: Text.ElideRight
                        }
                    }

                    Button {
                        id: action

                        text: row.actionText
                        accent: text === "Connect"
                        enabled: !row.busy && !row.modelData.stateChanging
                        onClicked: row.run()
                    }
                }

                ColumnLayout {
                    visible: row.passwordOpen
                    y: root.rowHeight
                    x: 4
                    width: parent.width - 8
                    spacing: 2

                    TextField {
                        id: field

                        Layout.fillWidth: true
                        implicitHeight: 26
                        echoMode: TextInput.Password
                        placeholderText: "Password"
                        placeholderTextColor: Theme.muted
                        color: Theme.fg
                        font.pixelSize: Theme.fontSize
                        leftPadding: 8
                        background: Rectangle {
                            radius: 6
                            color: Theme.withAlpha(Theme.bg, 0.4)
                            border.width: 1
                            border.color: field.activeFocus ? Theme.primary : Theme.border
                        }
                        onAccepted: row.submit()
                        // Escape closes the field first; the next one closes the panel.
                        Keys.onEscapePressed: event => {
                            row.closePassword();
                            event.accepted = true;
                        }
                    }

                    Text {
                        visible: row.message !== ""
                        text: row.message
                        color: Theme.danger
                        font.pixelSize: Theme.fontSize - 1
                    }
                }
            }
        }
    }
}
