import QtQuick
import qs.Common
import qs.Modules.Plugins
import qs.Services
import qs.DCommon.Widgets
import qs.Modules.Settings.Widgets
import qs.Modals.FileBrowser

PluginSettings {
    id: root

    pluginId: "nixosUpdates"

    // Defaults match the upstream plugin; per-machine values (flake path, update
    // command) are set in DMS Settings -> Plugins and stored in plugin_settings.json.
    readonly property var defaults: {
        "flakeDir": "/etc/nixos",
        "nixosConfiguration": "",
        "checkIntervalHours": 6,
        "lockTtlMinutes": 60,
        "updateCommand": "",
        "checkPackages": true,
        "notify": true,
        "githubTokenFile": "",
        "ignoredInputs": ""
    }

    function loadValue(key, fallback) {
        const stored = SettingsData.pluginSettings[pluginId] ?? {};
        const value = stored[key];
        return value !== undefined ? value : fallback;
    }

    // PluginSettings ships loadValue(key, fallback) and saveValue(key, value)
    // (see the installed quickCapture SaveTab.qml); save() keeps the local
    // mirror in sync after the built-in write.
    function save(key, value) {
        saveValue(key, value);
        loadAll();
    }

    property string flakeDir: defaults.flakeDir
    property string nixosConfiguration: defaults.nixosConfiguration
    property int checkIntervalHours: defaults.checkIntervalHours
    property int lockTtlMinutes: defaults.lockTtlMinutes
    property string updateCommand: defaults.updateCommand
    property bool checkPackages: defaults.checkPackages
    property bool notify: defaults.notify
    property string githubTokenFile: defaults.githubTokenFile
    property string ignoredInputs: defaults.ignoredInputs

    function loadAll() {
        flakeDir = loadValue("flakeDir", defaults.flakeDir);
        nixosConfiguration = loadValue("nixosConfiguration", defaults.nixosConfiguration);
        checkIntervalHours = parseInt(loadValue("checkIntervalHours", defaults.checkIntervalHours), 10) || defaults.checkIntervalHours;
        // 0 is a valid TTL (always re-resolve), so the falsy shortcut above
        // does not apply here: parse and clamp instead.
        const lockTtl = parseInt(loadValue("lockTtlMinutes", defaults.lockTtlMinutes), 10);
        lockTtlMinutes = (isNaN(lockTtl) || lockTtl < 0) ? defaults.lockTtlMinutes : Math.min(lockTtl, 1440);
        updateCommand = loadValue("updateCommand", defaults.updateCommand);
        checkPackages = loadValue("checkPackages", defaults.checkPackages) === true;
        notify = loadValue("notify", defaults.notify) === true;
        githubTokenFile = loadValue("githubTokenFile", defaults.githubTokenFile);
        ignoredInputs = loadValue("ignoredInputs", defaults.ignoredInputs);
    }

    Component.onCompleted: loadAll()

    function cleanPath(url) {
        let path = url.toString();
        if (path.startsWith("file://"))
            path = path.substring(7);
        if (path.length > 1 && path.endsWith("/"))
            path = path.substring(0, path.length - 1);
        return path;
    }

    Column {
        width: parent.width

        SettingsSectionLabel {
            width: parent.width
            text: "Check"
        }

        SettingsGroup {
            width: parent.width
            slotColor: SettingsMetrics.controlColor

            SettingsTextFieldRow {
                id: flakeDirField
                text: "Flake directory"
                placeholderText: root.defaults.flakeDir
                value: root.flakeDir
                modified: root.flakeDir !== root.defaults.flakeDir
                onResetRequested: {
                    root.flakeDir = root.defaults.flakeDir;
                    flakeDirField.value = root.defaults.flakeDir;
                    root.save("flakeDir", root.defaults.flakeDir);
                }
                onValueEdited: val => {
                    root.flakeDir = val;
                    root.save("flakeDir", val);
                }
                actions: DActionButton {
                    iconName: "folder_open"
                    tooltipText: "Browse"
                    onClicked: flakeDirBrowser.open()
                }
            }

            SettingsTextFieldRow {
                id: configurationField
                text: "NixOS configuration"
                placeholderText: "empty = the current hostname"
                value: root.nixosConfiguration
                modified: root.nixosConfiguration !== root.defaults.nixosConfiguration
                onResetRequested: {
                    root.nixosConfiguration = root.defaults.nixosConfiguration;
                    configurationField.value = root.defaults.nixosConfiguration;
                    root.save("nixosConfiguration", root.defaults.nixosConfiguration);
                }
                onValueEdited: val => {
                    root.nixosConfiguration = val;
                    root.save("nixosConfiguration", val);
                }
            }

            SettingsToggleRow {
                text: "Check packages"
                description: "Evaluate environment.systemPackages, the kernel and the Home Manager users' packages under both locks."
                checked: root.checkPackages
                modified: root.checkPackages !== root.defaults.checkPackages
                resetByKeys: false
                onResetRequested: {
                    root.checkPackages = root.defaults.checkPackages;
                    root.save("checkPackages", root.defaults.checkPackages);
                }
                onToggled: isChecked => {
                    root.checkPackages = isChecked;
                    root.save("checkPackages", isChecked);
                }
            }

            SettingsSliderRow {
                text: "Check interval"
                value: root.checkIntervalHours
                minimum: 1
                maximum: 168
                step: 1
                unit: "h"
                modified: root.checkIntervalHours !== root.defaults.checkIntervalHours
                resetByKeys: false
                onResetRequested: {
                    root.checkIntervalHours = root.defaults.checkIntervalHours;
                    root.save("checkIntervalHours", root.defaults.checkIntervalHours);
                }
                onSliderDragFinished: finalValue => {
                    root.checkIntervalHours = finalValue;
                    root.save("checkIntervalHours", finalValue);
                }
            }

            SettingsSliderRow {
                text: "Lock cache TTL"
                value: root.lockTtlMinutes
                minimum: 0
                maximum: 1440
                step: 1
                unit: "m"
                modified: root.lockTtlMinutes !== root.defaults.lockTtlMinutes
                resetByKeys: false
                onResetRequested: {
                    root.lockTtlMinutes = root.defaults.lockTtlMinutes;
                    root.save("lockTtlMinutes", root.defaults.lockTtlMinutes);
                }
                onSliderDragFinished: finalValue => {
                    root.lockTtlMinutes = finalValue;
                    root.save("lockTtlMinutes", finalValue);
                }
            }

            SettingsNoteRow {
                noteIconName: "info"
                tint: Theme.primary
                tintBackground: Theme.withAlpha(Theme.primary, 0.08)
                text: "Minutes a resolved upstream lock is reused before checking again; 0 always re-resolves. A check that reuses the cache takes seconds, one that refreshes the lock can take a few minutes."
            }

            SettingsToggleRow {
                text: "Notify about fresh updates"
                checked: root.notify
                modified: root.notify !== root.defaults.notify
                resetByKeys: false
                onResetRequested: {
                    root.notify = root.defaults.notify;
                    root.save("notify", root.defaults.notify);
                }
                onToggled: isChecked => {
                    root.notify = isChecked;
                    root.save("notify", isChecked);
                }
            }
        }

        SettingsSectionLabel {
            width: parent.width
            text: "Actions"
        }

        SettingsGroup {
            width: parent.width
            slotColor: SettingsMetrics.controlColor

            SettingsTextFieldRow {
                id: updateCommandField
                text: "Update command"
                placeholderText: "e.g. just update"
                value: root.updateCommand
                modified: root.updateCommand !== root.defaults.updateCommand
                onResetRequested: {
                    root.updateCommand = root.defaults.updateCommand;
                    updateCommandField.value = root.defaults.updateCommand;
                    root.save("updateCommand", root.defaults.updateCommand);
                }
                onValueEdited: val => {
                    root.updateCommand = val;
                    root.save("updateCommand", val);
                }
            }

            SettingsNoteRow {
                noteIconName: "info"
                tint: Theme.primary
                tintBackground: Theme.withAlpha(Theme.primary, 0.08)
                text: "The command runs inside the flake directory. While it is empty, the panel's Update button is disabled."
            }
        }

        SettingsSectionLabel {
            width: parent.width
            text: "Advanced"
        }

        SettingsGroup {
            width: parent.width
            slotColor: SettingsMetrics.controlColor

            SettingsTextFieldRow {
                id: tokenField
                text: "GitHub token file"
                placeholderText: "optional; mode 400/600, outside the flake dir"
                value: root.githubTokenFile
                modified: root.githubTokenFile !== root.defaults.githubTokenFile
                onResetRequested: {
                    root.githubTokenFile = root.defaults.githubTokenFile;
                    tokenField.value = root.defaults.githubTokenFile;
                    root.save("githubTokenFile", root.defaults.githubTokenFile);
                }
                onValueEdited: val => {
                    root.githubTokenFile = val;
                    root.save("githubTokenFile", val);
                }
            }

            SettingsTextFieldRow {
                id: ignoredInputsField
                text: "Ignored inputs"
                placeholderText: "comma or newline separated input names"
                value: root.ignoredInputs
                modified: root.ignoredInputs !== root.defaults.ignoredInputs
                onResetRequested: {
                    root.ignoredInputs = root.defaults.ignoredInputs;
                    ignoredInputsField.value = root.defaults.ignoredInputs;
                    root.save("ignoredInputs", root.defaults.ignoredInputs);
                }
                onValueEdited: val => {
                    root.ignoredInputs = val;
                    root.save("ignoredInputs", val);
                }
            }

            SettingsNoteRow {
                noteIconName: "info"
                tint: Theme.primary
                tintBackground: Theme.withAlpha(Theme.primary, 0.08)
                text: "Ignored inputs are matched by exact name, separated by commas or line breaks."
            }

            SettingsNoteRow {
                noteIconName: "info"
                tint: Theme.primary
                tintBackground: Theme.withAlpha(Theme.primary, 0.08)
                text: "The token is read once per check, passed to nix through the environment only, and must not be readable by other users or live inside the flake directory."
            }
        }
    }

    FileBrowserSurfaceModal {
        id: flakeDirBrowser
        browserTitle: "Flake directory"
        browserType: "folder_picker"
        folderMode: true
        saveMode: false
        fileExtensions: []
        revealPath: root.flakeDir
        onAccepted: paths => {
            if (paths && paths.length > 0) {
                const cleaned = root.cleanPath(paths[0]);
                root.flakeDir = cleaned;
                flakeDirField.value = cleaned;
                root.save("flakeDir", cleaned);
            }
        }
    }
}
