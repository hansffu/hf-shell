pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.UPower

// Battery state for the bar's power indicator (Quickshell.Services.UPower:
// the display device, UPower's composite of all batteries). Without UPower
// or a present battery it is unavailable and the indicator hides.
Singleton {
    id: root

    readonly property UPowerDevice device: UPower.displayDevice
    readonly property bool available: device !== null && device.ready && device.type === UPowerDeviceType.Battery && device.isPresent
    // UPower reports 0..100; Quickshell passes it on as 0..1.
    readonly property real fraction: Math.max(0, Math.min(1, device?.percentage ?? 0))
    readonly property int percent: Math.round(fraction * 100)
    readonly property bool charging: available && device.state === UPowerDeviceState.Charging
    readonly property bool discharging: available && device.state === UPowerDeviceState.Discharging
    // On AC: full, or held below full (e.g. a charge limit).
    readonly property string status: {
        if (charging)
            return "Charging";
        if (available && device.state === UPowerDeviceState.FullyCharged)
            return "Fully charged";
        if (available && device.state === UPowerDeviceState.PendingCharge)
            return "Plugged in, not charging";
        return "On battery";
    }
    // AGS classes: charging, then critical (<= 10 %), low (<= 20 %),
    // medium (<= 50 %), high (by capacity also while charging is paused).
    readonly property string level: charging ? "charging" : fraction <= 0.1 ? "critical" : fraction <= 0.2 ? "low" : fraction <= 0.5 ? "medium" : "high"
    readonly property string icon: device?.iconName || "battery-missing-symbolic"
    readonly property string label: percent + "%"
    readonly property string tooltip: {
        if (!available)
            return "";
        // Estimates only while (dis)charging.
        const time = duration(charging ? device.timeToFull : discharging ? device.timeToEmpty : 0);
        return ["Battery " + label, status, time ? (charging ? "Time until full: " : "Time remaining: ") + time : ""].filter(line => line !== "").join("\n");
    }

    // "2h 5m", "1h", "5m"; "" when unknown.
    function duration(seconds: real): string {
        if (!(seconds > 0))
            return "";
        const total = Math.max(1, Math.round(seconds / 60));
        const hours = Math.floor(total / 60);
        const minutes = total % 60;
        if (hours > 0 && minutes > 0)
            return hours + "h " + minutes + "m";
        return hours > 0 ? hours + "h" : minutes + "m";
    }

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        return {
            available: available,
            percent: available ? percent : null,
            charging: charging,
            level: available ? level : null
        };
    }
}
