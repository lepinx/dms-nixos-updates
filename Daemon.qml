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

    // Fingerprint of the flake.lock this check compares against, captured
    // when it starts: the file can change while the check runs, and the stamp
    // saved afterwards has to be the one the result came from.
    property string checkLockStamp: ""

    function checkNow(forceLock) {
        if (checking)
            return;
        checking = true;
        checkLockStamp = lockReady === true ? currentLockStamp() : "";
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
            root.persistLockStamp();
            root.notifyFresh(result);
        } else if (error.code === "lock") {
            // Only a lock resolve that failed on the network or the GitHub
            // quota is worth retrying sooner: the other errors repeat until
            // something changes (token setting, flake path, the configuration
            // under the new lock), so they wait for the regular interval.
            root.scheduleRetry();
        }
    }

    // The user's own update (nju, another terminal, the Update button)
    // rewrites flake.lock, and the count must not keep showing the pre-update
    // result until the interval. The lock content is fingerprinted and the
    // fingerprint the last successful check saw is persisted next to the
    // result, so a change made while the shell was off is caught on the next
    // start too; a check follows once the writes settle, like the reference
    // service's 20 s settle delay.
    property bool lockTouched: false
    property bool lockReady: false
    property bool stampReady: false

    function lockFingerprint(text) {
        // FNV-1a: only needs to detect a changed flake.lock.
        let h = 0x811c9dc5;
        for (let i = 0; i < text.length; i++) {
            h ^= text.charCodeAt(i);
            h = Math.imul(h, 0x01000193) >>> 0;
        }
        return h.toString(16) + ":" + text.length;
    }

    function currentLockStamp() {
        return lockFingerprint(flakeLockView.text() ?? "");
    }

    function compareLockStamp() {
        if (!root.lockReady || !root.stampReady)
            return;
        if ((lockStampAdapter.stamp ?? "") === root.currentLockStamp())
            return;
        // Unknown or different lock: the last result was computed against
        // another flake.lock (or before the stamp existed), so check again.
        root.lockTouched = true;
        settleTimer.restart();
    }

    function persistLockStamp() {
        if (!root.lockReady || root.checkLockStamp === "")
            return;
        lockStampAdapter.stamp = root.checkLockStamp;
        try {
            lockStampView.writeAdapter();
        } catch (e) {}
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
            const saved = lockStampAdapter.stamp ?? "";
            // A check already ran and persisted this lock (the Update button
            // path, or a check that finished while the timer was running).
            if (saved === root.currentLockStamp())
                return;
            // The cached upstream resolve may predate the change or belong to
            // the previous flake directory after a settings edit, so this
            // check resolves again.
            root.checkNow(true);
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

    // Runs the configured update command in the flake directory, through a
    // shell so quotes, && and pipes in the setting work as typed.
    function runUpdate() {
        if (root.updating || root.updateCommand.trim() === "")
            return;
        root.updating = true;
        root.busyElapsedSeconds = 0;
        Proc.runCommand("nixosUpdates.update", ["sh", "-c", 'cd "$1" || exit 1; exec sh -c "$2"', "_", root.flakeDir, root.updateCommand], (stdout, exitCode) => {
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
    // nix-collect-garbage. Starting the system unit needs polkit approval, so
    // the prompt is left enabled for the DMS polkit agent, and when it is
    // denied or the unit fails, the user's own nix-collect-garbage still runs.
    function runCleanup() {
        if (root.cleaning)
            return;
        root.cleaning = true;
        root.busyElapsedSeconds = 0;
        Proc.runCommand("nixosUpdates.gcProbe", ["systemctl", "cat", "nix-gc.service"], (probeOut, probeCode) => {
            if (probeCode === 0)
                root.startGcService();
            else
                root.collectGarbage(false);
        });
    }

    function startGcService() {
        Proc.runCommand("nixosUpdates.cleanup", ["systemctl", "start", "nix-gc.service"], (stdout, exitCode) => {
            if (exitCode === 0) {
                root.cleaning = false;
                root.busyElapsedSeconds = 0;
                ToastService.showInfo("Nix garbage collection done");
                return;
            }
            root.collectGarbage(true);
        }, 0, 60 * 60 * 1000);
    }

    function collectGarbage(serviceFailed) {
        Proc.runCommand("nixosUpdates.cleanup", ["nix-collect-garbage"], (stdout, exitCode) => {
            root.cleaning = false;
            root.busyElapsedSeconds = 0;
            if (exitCode === 0) {
                ToastService.showInfo(serviceFailed
                    ? "Nix garbage collection done (nix-gc.service was not started)"
                    : "Nix garbage collection done");
            } else {
                ToastService.showError("nix-collect-garbage failed (exit " + exitCode + "); it may lack permissions on the store");
            }
        }, 0, 60 * 60 * 1000);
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
        onLoaded: {
            root.lockReady = true;
            root.compareLockStamp();
        }
        onLoadFailed: error => {
            root.lockReady = true;
            root.compareLockStamp();
        }
    }

    FileView {
        id: lockStampView
        path: root.dataDir + "/lock-stamp.json"
        blockLoading: true
        printErrors: false
        onLoaded: {
            root.stampReady = true;
            root.compareLockStamp();
        }
        onLoadFailed: error => {
            root.stampReady = true;
            root.compareLockStamp();
        }

        JsonAdapter {
            id: lockStampAdapter
            property string stamp: ""
        }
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
