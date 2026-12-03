pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// System monitor (AGS widget/SystemMonitor.tsx): CPU, memory, CPU
// temperature, load, processes and uptime, sampled once a second for all
// bars (AGS ran one sampler per bar), with 90-sample histories for the
// panel's graphs. UI state: the history starts over on a UI restart.
//
// Reads are FileView loads (asynchronous, off the GUI thread; /proc files
// are read to EOF). HF_SHELL_PROC_DIR / HF_SHELL_SYS_DIR replace /proc and
// /sys (e2e fixtures).
Singleton {
    id: root

    readonly property string procDir: Quickshell.env("HF_SHELL_PROC_DIR") || "/proc"
    readonly property string sysDir: Quickshell.env("HF_SHELL_SYS_DIR") || "/sys"
    readonly property int historyLimit: 90

    // Latest sample. Memory in KiB; cpu and memoryUsage 0..1; temp in °C or
    // null without a CPU sensor.
    property real cpu: 0
    property real memoryUsage: 0
    property real memoryTotal: 0
    property real memoryUsed: 0
    property real memoryAvailable: 0
    property var temp: null
    property string load: "0.00 0.00 0.00"
    property int processes: 0
    property string uptime: "0m"

    property var cpuHistory: []
    // Temperature / 100, only for real readings.
    property var tempHistory: []
    property var memoryHistory: []

    // AGS thresholds.
    readonly property bool cpuDanger: cpu > 0.7
    readonly property bool memoryDanger: memoryUsage > 0.7
    readonly property bool tempDanger: temp !== null && temp >= 70

    // Temperature inputs chosen at startup (see `sensors`): [{ path, zone }].
    property var sensorPaths: []
    property var previousCpu: null
    property bool sampled: false

    function percent(value: real): string {
        return Math.round(value * 100) + "%";
    }

    function formatTemp(value: var): string {
        return value === null ? "--" : Math.round(value) + "°";
    }

    function formatKib(kib: real): string {
        const gib = kib / 1024 / 1024;
        return gib >= 1 ? gib.toFixed(1) + " GiB" : Math.round(kib / 1024) + " MiB";
    }

    readonly property string tooltip: "CPU " + percent(cpu) + " · Temp " + formatTemp(temp) + " · Memory " + percent(memoryUsage)

    function pushed(history: var, value: real): var {
        const next = history.concat([Math.max(0, Math.min(1, value))]);
        return next.length > historyLimit ? next.slice(next.length - historyLimit) : next;
    }

    // "cpu  user nice system idle iowait …": usage since the previous read
    // (the first read is the baseline: 0).
    function parseStat(text: string): void {
        const line = text.split("\n").find(l => l.startsWith("cpu "));
        if (!line)
            return;
        const values = line.trim().split(/\s+/).slice(1).map(Number);
        const idle = (values[3] ?? 0) + (values[4] ?? 0);
        const total = values.reduce((sum, v) => sum + v, 0);
        const prev = previousCpu;
        previousCpu = { idle: idle, total: total };
        if (!prev)
            return;
        const dt = total - prev.total;
        // No time passed (a file that didn't change): keep the last value.
        if (dt > 0)
            cpu = Math.max(0, Math.min(1, 1 - (idle - prev.idle) / dt));
    }

    function parseMeminfo(text: string): void {
        const values = {};
        for (const line of text.split("\n")) {
            const m = line.match(/^([^:]+):\s+(\d+)/);
            if (m)
                values[m[1]] = Number(m[2]);
        }
        const total = values.MemTotal ?? 0;
        // Linux reports reclaimable GPU pool memory separately from MemAvailable.
        const available = Math.min(total, (values.MemAvailable ?? 0) + (values.GPUReclaim ?? 0));
        memoryTotal = total;
        memoryAvailable = available;
        memoryUsed = total - available;
        memoryUsage = total > 0 ? memoryUsed / total : 0;
    }

    function parseLoadavg(text: string): void {
        const parts = text.trim().split(/\s+/);
        load = [parts[0] ?? "0.00", parts[1] ?? "0.00", parts[2] ?? "0.00"].join(" ");
        const m = text.match(/\s\d+\/(\d+)\s/);
        processes = m ? Number(m[1]) : 0;
    }

    function parseUptime(text: string): void {
        const seconds = Math.floor(Number(text.split(/\s+/)[0]) || 0);
        const days = Math.floor(seconds / 86400);
        const hours = Math.floor(seconds % 86400 / 3600);
        const minutes = Math.floor(seconds % 3600 / 60);
        uptime = days > 0 ? days + "d " + hours + "h" : hours > 0 ? hours + "h " + minutes + "m" : minutes + "m";
    }

    // Millidegrees (sysfs) or degrees; null for a missing/invalid reading.
    function parseTemp(text: string): var {
        const value = Number(text.trim());
        if (!text.trim() || !isFinite(value) || value <= 0)
            return null;
        return value > 1000 ? value / 1000 : value;
    }

    // AGS rules: hwmon inputs of a CPU-looking chip (name), or with a
    // CPU-looking label; CPU-looking thermal zones are the fallback when no
    // such hwmon input gives a valid reading (see updateTemp). Lines from
    // the discovery script: "hwmon<TAB>input<TAB>name<TAB>label" /
    // "zone<TAB>temp<TAB>type".
    function chooseSensors(lines: var): var {
        const names = ["coretemp", "k10temp", "zenpower", "cpu", "acpi"];
        const labels = ["tctl", "tdie", "tccd", "package", "core", "cpu"];
        const zoneTypes = ["x86_pkg_temp", "cpu", "k10temp", "coretemp", "acpitz"];
        const hwmon = [];
        const zones = [];
        for (const line of lines) {
            const f = line.split("\t");
            if (f[0] === "hwmon") {
                const name = (f[2] ?? "").trim().toLowerCase();
                const label = (f[3] ?? "").trim().toLowerCase();
                if (names.some(n => name.includes(n)) || (label && labels.some(l => label.includes(l))))
                    hwmon.push({ path: f[1], zone: false });
            } else if (f[0] === "zone") {
                const type = (f[2] ?? "").trim().toLowerCase();
                if (zoneTypes.some(t => type.includes(t)))
                    zones.push({ path: f[1], zone: true });
            }
        }
        return hwmon.concat(zones);
    }

    // The hottest valid hwmon reading, else the hottest thermal zone.
    function updateTemp(): void {
        const max = [null, null]; // hwmon, zones
        for (let i = 0; i < sensorFiles.count; i++) {
            const file = sensorFiles.objectAt(i);
            const value = file?.value ?? null;
            const k = file?.zone ? 1 : 0;
            if (value !== null && (max[k] === null || value > max[k]))
                max[k] = value;
        }
        temp = max[0] ?? max[1];
    }

    function sample(): void {
        if (sampled) {
            cpuHistory = pushed(cpuHistory, cpu);
            memoryHistory = pushed(memoryHistory, memoryUsage);
            if (temp !== null)
                tempHistory = pushed(tempHistory, temp / 100);
        }
        stat.reload();
        meminfo.reload();
        loadavg.reload();
        uptimeFile.reload();
        for (let i = 0; i < sensorFiles.count; i++)
            sensorFiles.objectAt(i)?.reload();
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.sample()
    }

    FileView {
        id: stat

        path: root.procDir + "/stat"
        onLoaded: {
            root.parseStat(text());
            root.sampled = root.previousCpu !== null;
        }
    }

    FileView {
        id: meminfo

        path: root.procDir + "/meminfo"
        onLoaded: root.parseMeminfo(text())
    }

    FileView {
        id: loadavg

        path: root.procDir + "/loadavg"
        onLoaded: root.parseLoadavg(text())
    }

    FileView {
        id: uptimeFile

        path: root.procDir + "/uptime"
        onLoaded: root.parseUptime(text())
    }

    Instantiator {
        id: sensorFiles

        model: root.sensorPaths

        FileView {
            required property var modelData
            readonly property bool zone: modelData.zone
            property var value: null

            path: modelData.path
            printErrors: false
            onLoaded: {
                value = root.parseTemp(text());
                root.updateTemp();
            }
            onLoadFailed: {
                value = null;
                root.updateTemp();
            }
        }
    }

    // Sensor discovery, once: sysfs directories can't be listed with FileView.
    Process {
        id: sensors

        running: true
        command: ["sh", "-c", 'for d in "$1"/class/hwmon/*/; do for i in "$d"temp*_input; do [ -e "$i" ] || continue; l="${i%_input}_label"; printf "hwmon\\t%s\\t%s\\t%s\\n" "$i" "$(cat "$d"name 2>/dev/null)" "$(cat "$l" 2>/dev/null)"; done; done; for z in "$1"/class/thermal/thermal_zone*/; do [ -e "$z"temp ] && printf "zone\\t%s\\t%s\\n" "$z"temp "$(cat "$z"type 2>/dev/null)"; done; true', "sh", root.sysDir]
        stdout: StdioCollector {
            onStreamFinished: root.sensorPaths = root.chooseSensors(text.split("\n").filter(l => l !== ""))
        }
    }
}
