import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Modules.Plugins
import qs.Services

PluginComponent {
    id: root

    pluginId: "nixosUpdates"
    pluginService: PluginService

    // Same defaults as Settings.qml; stored plugin settings override them.
    readonly property string flakeDir: String(pluginData.flakeDir ?? "/etc/nixos")
    readonly property string nixosConfiguration: String(pluginData.nixosConfiguration ?? "")
    readonly property int checkIntervalHours: {
        const parsed = parseInt(pluginData.checkIntervalHours, 10);
        return (isNaN(parsed) || parsed < 1) ? 6 : Math.min(parsed, 168);
    }
    // Minutes the resolved upstream lock is reused before re-resolving
    // (0 = always resolve), clamped like checkIntervalHours.
    readonly property int lockTtlMinutes: {
        const parsed = parseInt(pluginData.lockTtlMinutes, 10);
        if (isNaN(parsed) || parsed < 0)
            return 60;
        return Math.min(parsed, 1440);
    }
    readonly property string updateCommand: String(pluginData.updateCommand ?? "")
    readonly property bool checkPackages: (pluginData.checkPackages ?? true) === true
    readonly property bool notify: (pluginData.notify ?? true) === true
    readonly property string githubTokenFile: String(pluginData.githubTokenFile ?? "")
    readonly property string ignoredInputs: String(pluginData.ignoredInputs ?? "")

    // The plugin source is mounted read-only, so the script runs through bash
    // and resolves its own directory; store files are not executable.
    readonly property string pluginDir: {
        let url = Qt.resolvedUrl(".").toString();
        if (url.startsWith("file://"))
            url = url.substring(7);
        while (url.endsWith("/"))
            url = url.substring(0, url.length - 1);
        return url;
    }

    readonly property string dataDir: {
        const home = Quickshell.env("HOME") || "";
        const base = Quickshell.env("XDG_DATA_HOME") || (home + "/.local/share");
        return base + "/dms-nixos-updates";
    }
    readonly property string stateFile: dataDir + "/last.json"

    // Last known good result (from the state file across restarts) and the
    // transient error of the latest run; the widget and panel read both.
    property var lastResult: null
    property string lastError: ""
    property bool checking: false
    // Seconds the current busy operation (check, update or garbage
    // collection) has been running; reset when one starts or finishes.
    property int busyElapsedSeconds: 0
    property bool updating: false
    property bool cleaning: false

    readonly property int pendingCount: lastResult?.count ?? 0
    readonly property bool hasError: lastError !== ""
    // The state file and IPC keep the raw ISO stamp; only this display
    // string is formatted, in the system's local timezone. An unparseable
    // stamp falls back to the raw string.
    readonly property string checkedAtText: {
        const iso = lastResult?.checkedAt ?? "";
        if (iso === "")
            return "";
        const d = new Date(iso);
        return isNaN(d.getTime()) ? iso : Qt.formatDateTime(d, "yyyy-MM-dd HH:mm:ss");
    }

    // Reason shown in the widget tooltip and the panel status line.
    readonly property string statusText: {
        if (checking)
            return "Checking… " + busyElapsedSeconds + " s";
        if (updating)
            return "Updating… " + busyElapsedSeconds + " s";
        if (cleaning)
            return "Cleaning… " + busyElapsedSeconds + " s";
        if (hasError)
            return lastError;
        if (!lastResult)
            return "Never checked";
        if (pendingCount === 0)
            return "Up to date (" + (checkedAtText || "unknown time") + ")";
        return pendingCount + " update" + (pendingCount === 1 ? "" : "s") + " pending (" + (checkedAtText || "unknown time") + ")";
    }

    function settingArgs() {
        return ["--flake-dir", flakeDir,
                "--configuration", nixosConfiguration,
                "--packages", checkPackages ? "1" : "0",
                "--token-file", githubTokenFile,
                "--ignored-inputs", ignoredInputs,
                "--lock-ttl", String(lockTtlMinutes),
                "--result-file", stateFile];
    }

    function readState() {
        stateView.path = "";
        stateView.path = stateFile;
        const text = (stateView.text() || "").trim();
        if (!text)
            return null;
        try {
            const parsed = JSON.parse(text);
            return parsed && typeof parsed === "object" ? parsed : null;
        } catch (e) {
            return null;
        }
    }

    Component.onCompleted: {
        lastResult = readState();
        // First check runs only when the last result is older than the
        // interval (the reference service's startup behavior).
        if (!lastResult || !lastResult.checkedAt || isStale(lastResult.checkedAt))
            Qt.callLater(root.checkNow);
        checkTimer.restart();
    }

    function isoToMs(iso) {
        return Date.parse(iso) || 0;
    }

    function isStale(iso) {
        const ageMs = Date.now() - isoToMs(iso);
        return ageMs >= checkIntervalHours * 3600 * 1000;
    }

    function checkNow(forceLock) {
        if (checking)
            return;
        checking = true;
        busyElapsedSeconds = 0;
        // 20-minute kill: the script's own worst case is three nix calls at
        // 6 minutes each (18 minutes), so a wedged run never waits forever.
        const args = ["bash", pluginDir + "/scripts/check.sh"].concat(settingArgs());
        if (forceLock === true) {
            // Only for the check right after a successful update: the lock
            // cache still holds the pre-update resolution, so this one check
            // re-resolves against the just-bumped flake.lock.
            args[args.indexOf("--lock-ttl") + 1] = "0";
        }
        Proc.runCommand("nixosUpdates.check", args, (stdout, exitCode) => {
            root.checking = false;
            root.busyElapsedSeconds = 0;
            root.handleCheckOutput(stdout, exitCode);
        }, 0, 20 * 60 * 1000);
    }

    function handleCheckOutput(stdout, exitCode) {
        let result = null;
        try {
            result = JSON.parse((stdout || "").trim());
        } catch (e) {
            result = null;
        }
        if (!result || typeof result.checkedAt !== "string") {
            root.lastError = "check script produced no valid JSON (exit " + exitCode + ")";
            checkTimer.restart();
            root.scheduleRetry();
            return;
        }
        const error = result.error ?? null;
        root.lastError = error ? (error.code + ": " + error.message) : "";
        // The timer is single shot and must be re-armed after every check,
        // error or not: a token error would otherwise stop the interval for
        // good, even after the token is fixed.
        checkTimer.restart();
        if (!error) {
            root.lastResult = result;
            root.notifyFresh(result);
        } else if (!error.code.startsWith("token_")) {
            // Token errors repeat until the setting is fixed; everything else
            // (offline, nix failure) is worth retrying sooner, like the
            // reference service's 15-minute retry.
            root.scheduleRetry();
        }
    }

    // The user's own update (nju, another terminal, the Update button)
    // rewrites flake.lock, and the count must not keep showing the pre-update
    // result until the interval. The lock file is watched and a check follows
    // once the writes settle, like the reference service's 20 s settle delay.
    property string lockStamp: ""
    property bool lockTouched: false

    function noteLockText() {
        const text = flakeLockView.text() ?? "";
        if (root.lockStamp === "") {
            // First load: just remember the content the last result was made
            // from; staleness is the startup check's business.
            root.lockStamp = text;
            return;
        }
        if (text === root.lockStamp)
            return;
        root.lockTouched = true;
        settleTimer.restart();
    }

    Timer {
        id: settleTimer
        interval: 20 * 1000
        onTriggered: {
            if (!root.lockTouched)
                return;
            if (root.checking || root.updating) {
                settleTimer.restart();
                return;
            }
            root.lockTouched = false;
            const text = flakeLockView.text() ?? "";
            // The Update button already checks right after it finishes; a
            // lock whose content matches the stamp was handled there.
            if (text === root.lockStamp)
                return;
            root.lockStamp = text;
            root.checkNow();
        }
    }

    function scheduleRetry() {
        retryTimer.restart();
    }

    Timer {
        id: checkTimer
        interval: root.checkIntervalHours * 3600 * 1000
        onTriggered: root.checkNow()
    }

    Timer {
        id: retryTimer
        interval: 15 * 60 * 1000
        onTriggered: root.checkNow()
    }

    // Per-second elapsed counter for the busy states: a check after an
    // input bump, the update command and the garbage collection can all
    // take a while, so the status line shows the time passing instead of
    // a frozen label. Runs only while one of them is in flight; a
    // finished operation resets the count.
    Timer {
        id: elapsedTimer
        interval: 1000
        repeat: true
        running: root.checking || root.updating || root.cleaning
        onTriggered: root.busyElapsedSeconds += 1
    }

    // Notify once per fresh result: the check script compares the pending
    // keys of this result against the previous state file, so a restart never
    // repeats the notification for updates the user has already seen.
    function notifyFresh(result) {
        if (!root.notify || !result.fresh || (result.count ?? 0) <= 0)
            return;
        const body = (result.count === 1) ? "1 update pending" : (result.count + " updates pending");
        Proc.runCommand("nixosUpdates.notify", [Proc.dmsBin, "notify", "--app", "NixOS Updates", "--icon", "package", "--timeout", "8000", "NixOS Updates", body]);
    }

    // Runs the configured update command in the flake directory. $2 expands
    // unquoted on purpose: the whole command string is the user's own setting.
    function runUpdate() {
        if (root.updating || root.updateCommand.trim() === "")
            return;
        root.updating = true;
        root.busyElapsedSeconds = 0;
        Proc.runCommand("nixosUpdates.update", ["sh", "-c", 'cd "$1" && exec $2', "_", root.flakeDir, root.updateCommand], (stdout, exitCode) => {
            root.updating = false;
            root.busyElapsedSeconds = 0;
            if (exitCode === 0) {
                ToastService.showInfo("Update finished");
                // flake.lock just moved: check again right away so the widget
                // drops to 0 without waiting for the interval, and force a
                // fresh resolve for that one check so it compares against the
                // new lock instead of the cached pre-update one.
                Qt.callLater(function() { root.checkNow(true); });
            } else {
                ToastService.showError("Update failed (exit " + exitCode + ")");
            }
        }, 0, 60 * 60 * 1000);
    }

    // Clean up after the reference cleanup.sh: nix-gc.service when the system
    // has one (it runs the configured nix.gc rules), else plain
    // nix-collect-garbage. Starting the service needs system privileges
    // (polkit), so --no-ask-password keeps a headless prompt from hanging the
    // call and the toast reports the failure instead of hiding it.
    function runCleanup() {
        if (root.cleaning)
            return;
        root.cleaning = true;
        root.busyElapsedSeconds = 0;
        Proc.runCommand("nixosUpdates.gcProbe", ["systemctl", "cat", "nix-gc.service"], (probeOut, probeCode) => {
            const useService = probeCode === 0;
            const args = useService ? ["systemctl", "--no-ask-password", "start", "nix-gc.service"] : ["nix-collect-garbage"];
            Proc.runCommand("nixosUpdates.cleanup", args, (stdout, exitCode) => {
                root.cleaning = false;
                root.busyElapsedSeconds = 0;
                if (exitCode === 0) {
                    ToastService.showInfo("Nix garbage collection done");
                } else if (useService) {
                    ToastService.showError("nix-gc.service failed (exit " + exitCode + "); starting it needs system privileges (polkit)");
                } else {
                    ToastService.showError("nix-collect-garbage failed (exit " + exitCode + "); it may lack permissions on the store");
                }
            }, 0, 60 * 60 * 1000);
        });
    }

    // Panel anchoring, filled by the bar widget before each toggle; IPC
    // open/toggle falls back to the last anchor or the primary screen.
    property var lastAnchor: null

    function setAnchor(item, x, y, width, section, screen, position, thickness, spacing, config) {
        lastAnchor = {
            item: item,
            x: x,
            y: y,
            width: width,
            section: section,
            screen: screen,
            position: position,
            thickness: thickness,
            spacing: spacing,
            config: config
        };
    }

    // Both the compact panel and the details view use the same anchor; the
    // details view takes it wider and taller (their own DPopout each).
    function anchorPopout(view) {
        const a = lastAnchor;
        const screen = a?.screen ?? CompositorService.getFocusedScreen() ?? Quickshell.screens[0] ?? null;
        if (a && screen)
            view.setTriggerPosition(a.x, a.y, a.width, a.section ?? 0, screen, a.position ?? 0, a.thickness ?? 0, a.spacing ?? 0, a.config ?? null, a.item ?? null);
        else
            view.centerOn(screen);
    }

    function anchorPanel() {
        anchorPopout(panelView);
    }

    // Opens a changes link in the default browser. The check script only
    // emits plain http(s) URLs, but the state file lives on disk and may have
    // been written by anything, so the shape is re-checked here before
    // xdg-open gets the argument (the reference openUrl's rule).
    function openUrl(url) {
        if (typeof url !== "string" || url.length === 0 || url.length > 2048)
            return;
        if (!/^https?:\/\/[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?([\/?#].*)?$/.test(url))
            return;
        Proc.runCommand("nixosUpdates.open", ["xdg-open", url], (stdout, exitCode) => {
            if (exitCode !== 0)
                ToastService.showError("Could not open " + url);
        }, 0, 20 * 1000);
    }

    // The details view and the compact panel are mutually exclusive, like the
    // reference's panel/details windows.
    function toggleDetails() {
        if (detailsView.shown) {
            closeDetails();
        } else {
            openDetails();
        }
    }

    function openDetails() {
        if (detailsView.shown)
            return;
        closePanel();
        anchorPopout(detailsView);
        detailsView.openPanel();
    }

    function closeDetails() {
        detailsView.closePanel();
    }

    function togglePanel() {
        if (panelView.shown) {
            closePanel();
        } else {
            closeDetails();
            anchorPanel();
            panelView.openPanel();
        }
    }

    function openPanel() {
        if (panelView.shown)
            return;
        closeDetails();
        anchorPanel();
        panelView.openPanel();
    }

    function closePanel() {
        panelView.closePanel();
    }

    IpcHandler {
        target: "nixosUpdates"

        function check(): string {
            root.checkNow();
            return root.checking ? "CHECKING" : "QUEUED";
        }

        function status(): string {
            return JSON.stringify({
                "count": root.pendingCount,
                "checking": root.checking,
                "updating": root.updating,
                "cleaning": root.cleaning,
                "error": root.hasError ? root.lastError : null,
                "checkedAt": root.lastResult?.checkedAt ?? null,
                "stateFile": root.stateFile
            });
        }

        function togglePanel(): string {
            root.togglePanel();
            return panelView.shown ? "OPENED" : "CLOSED";
        }

        function openPanel(): string {
            root.openPanel();
            return "OPENED";
        }

        function closePanel(): string {
            root.closePanel();
            return "CLOSED";
        }

        function update(): string {
            root.runUpdate();
            return root.updating ? "UPDATING" : "SKIPPED";
        }

        function cleanup(): string {
            root.runCleanup();
            return root.cleaning ? "CLEANING" : "SKIPPED";
        }

        function openDetails(): string {
            root.openDetails();
            return "OPENED";
        }

        function closeDetails(): string {
            root.closeDetails();
            return "CLOSED";
        }

        function toggleDetails(): string {
            root.toggleDetails();
            return detailsView.shown ? "OPENED" : "CLOSED";
        }
    }

    FileView {
        id: stateView
        blockLoading: true
        printErrors: false
    }

    FileView {
        id: flakeLockView
        path: root.flakeDir !== "" ? root.flakeDir + "/flake.lock" : ""
        blockLoading: true
        blockWrites: true
        watchChanges: true
        printErrors: false
        onFileChanged: flakeLockView.reload()
        onLoaded: root.noteLockText()
        onLoadFailed: error => {}
    }

    Panel {
        id: panelView
        daemon: root
    }

    Details {
        id: detailsView
        daemon: root
    }
}
