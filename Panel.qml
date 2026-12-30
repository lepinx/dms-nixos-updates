import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Common
import qs.Widgets
import qs.DCommon.Widgets

// Anchored panel for the nixosUpdates daemon, wrapped around DPopout. The
// daemon owns it, so IPC
// (togglePanel/openPanel/closePanel) works without a bar widget, and the bar
// widget just hands over its anchor before toggling. Compact mode: like the
// reference panel, at most 8 rows in all — where the list is cut, one button
// says how many updates are hidden and opens the details view; the maximize
// button in the header does the same.
Item {
    id: root

    property var daemon: null
    property bool shown: false

    // Same cap as the reference panel: rows of all sections together.
    readonly property int previewRows: 8

    function openPanel() {
        shown = true;
        panel.open();
    }

    function closePanel() {
        if (shown)
            shown = false;
        panel.close();
    }

    function togglePanel() {
        if (shown)
            closePanel();
        else
            openPanel();
    }

    // The compact panel hands over to the details view (the reference's
    // openDetails: the popout closes, the daemon opens the wider one).
    function openDetails() {
        root.closePanel();
        root.daemon?.openDetails();
    }

    function setTriggerPosition(x, y, width, section, screen, position, thickness, spacing, config, sourceItem) {
        panel.setTriggerPosition(x, y, width, section, screen, position, thickness, spacing, config, sourceItem);
    }

    function centerOn(screen) {
        if (!screen)
            return;
        panel.screen = screen;
        panel.setTriggerPosition(screen.width / 2 - 220, 60, 440, 0, screen, 0, 0, 0, null, null);
    }

    DPopout {
        id: panel
        layerNamespace: "dms:nixosupdates"
        screen: null
        popupWidth: 460
        // Follow the screen instead of a magic constant: like the built-in
        // control center popout, the preferred size (580) is clamped to the
        // space DPopout reports as free around the anchor (100 px inset).
        popupHeight: {
            const available = panel.maxBodyHeight > 0 ? panel.maxBodyHeight - 100 : 580;
            return Math.max(320, Math.min(580, available));
        }
        onBackgroundClicked: root.closePanel()
        onPopoutClosed: root.shown = false

        content: Component {
            // Fills the popout body (DPopoutHost loads the content with
            // anchors.fill); the ColumnLayout below adds the content padding.
            Item {
                id: contentRoot

                readonly property var result: root.daemon?.lastResult ?? null
                readonly property bool hasError: (root.daemon?.hasError ?? false)

                // How the preview budget is spent: packages first, then
                // inputs, keeping the panel's row order. The counts match the
                // result's count, so the hidden number adds up.
                readonly property var rowPlan: {
                    const pkgs = (result?.packages ?? []);
                    const ins = (result?.inputs ?? []);
                    const total = pkgs.length + ins.length;
                    const shownP = Math.min(pkgs.length, root.previewRows);
                    const shownI = Math.min(ins.length, Math.max(0, root.previewRows - shownP));
                    const shown = shownP + shownI;
                    return {
                        pkgs: pkgs.slice(0, shownP),
                        ins: ins.slice(0, shownI),
                        total: total,
                        hidden: total - shown,
                        cut: shown < total
                    };
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: PopoutMetrics.contentPadding
                    spacing: Theme.spacingM

                    // Header: title, live status, close.
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Theme.buttonHeightXS + Theme.spacingXS

                        Row {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingS

                            DIcon {
                                name: "snowflake"
                                size: Theme.iconSize
                                color: contentRoot.hasError ? Theme.error : ((root.daemon?.pendingCount ?? 0) > 0 ? Theme.tertiary : Theme.primary)
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            StyledText {
                                text: "NixOS Updates"
                                font.pixelSize: Theme.fontSizeLarge
                                font.weight: Font.Medium
                                color: Theme.surfaceText
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        DActionButton {
                            anchors.right: closeBtn.left
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            iconName: "open_in_full"
                            iconSize: Theme.iconSizeSmall
                            tooltipText: "Open the details view"
                            onClicked: root.openDetails()
                        }

                        DActionButton {
                            id: closeBtn

                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            iconName: "close"
                            iconSize: Theme.iconSizeSmall
                            onClicked: root.closePanel()
                        }
                    }

                    StyledText {
                        Layout.fillWidth: true
                        text: root.daemon?.statusText ?? ""
                        font.pixelSize: Theme.fontSizeSmall
                        color: contentRoot.hasError ? Theme.error : Theme.surfaceVariantText
                        elide: Text.ElideRight
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                    }

                    // While a check runs, explain why instead of looking
                    // hung: refreshing the lock downloads and evaluates a
                    // new nixpkgs revision, a cached check does not.
                    StyledText {
                        Layout.fillWidth: true
                        visible: root.daemon?.checking ?? false
                        text: "A check that refreshes the upstream lock downloads and evaluates the new nixpkgs revision and can take a few minutes; with the cached lock it takes seconds."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.7)
                        wrapMode: Text.Wrap
                    }

                    // While the update command runs, name what is running and
                    // where, so the wait is legible: the command is the user's
                    // own setting and can take a few minutes.
                    StyledText {
                        Layout.fillWidth: true
                        visible: root.daemon?.updating ?? false
                        text: "Running " + (root.daemon?.updateCommand ?? "") + " in " + (root.daemon?.flakeDir ?? "") + " — can take a few minutes"
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.7)
                        wrapMode: Text.Wrap
                    }

                    // While garbage collection runs, say so for the same
                    // reason: nix-collect-garbage can also take a while.
                    StyledText {
                        Layout.fillWidth: true
                        visible: root.daemon?.cleaning ?? false
                        text: "Nix garbage collection is running — this can take a while."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.7)
                        wrapMode: Text.Wrap
                    }

                    // Rows: package changes, then flake inputs with new commits.
                    // The Flickable fills the remaining height, so the footer
                    // stays reachable on any screen size.
                    DFlickable {
                        id: listsFlickable
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 120
                        clip: true
                        contentHeight: listsColumn.height

                        Column {
                            id: listsColumn
                            width: listsFlickable.width
                            spacing: Theme.spacingM

                            StyledText {
                                visible: !contentRoot.result
                                width: parent.width
                                text: "Never checked. Run Check now to see what an update would bring."
                                color: Theme.surfaceVariantText
                                wrapMode: Text.Wrap
                            }

                            ColumnLayout {
                                visible: contentRoot.result && (contentRoot.result.packages?.length ?? 0) === 0 && (contentRoot.result.inputs?.length ?? 0) === 0
                                width: parent.width
                                spacing: Theme.spacingS

                                DIcon {
                                    Layout.alignment: Qt.AlignHCenter
                                    name: "check_circle"
                                    size: Theme.iconSizeLarge
                                    color: Theme.primary
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    horizontalAlignment: Text.AlignHCenter
                                    text: "Up to date"
                                    color: Theme.surfaceText
                                }
                            }

                            Column {
                                visible: (contentRoot.result?.packages?.length ?? 0) > 0
                                width: parent.width
                                spacing: Theme.spacingS

                                StyledText {
                                    text: "Package changes"
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Font.Medium
                                    color: Theme.surfaceVariantText
                                }

                                Repeater {
                                    model: contentRoot.rowPlan.pkgs

                                    // No anchors inside positioners: the row
                                    // is an Item and the layout lives in the
                                    // RowLayout anchored to it.
                                    delegate: Item {
                                        id: pkgRow

                                        required property var modelData

                                        readonly property string changesUrl: (typeof modelData.changelog === "string" && modelData.changelog !== "") ? modelData.changelog : ""

                                        width: parent.width
                                        implicitHeight: pkgLayout.implicitHeight

                                        RowLayout {
                                            id: pkgLayout
                                            anchors.fill: parent
                                            spacing: Theme.spacingS

                                            Rectangle {
                                                Layout.preferredWidth: Theme.spacingXS
                                                Layout.fillHeight: true
                                                Layout.topMargin: Theme.spacingXXS
                                                Layout.bottomMargin: Theme.spacingXXS
                                                radius: Theme.cornerRadiusXXS
                                                color: modelData.kind === "added" ? Theme.tertiary : (modelData.kind === "removed" ? Theme.error : Theme.primary)
                                            }

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0

                                                StyledText {
                                                    Layout.fillWidth: true
                                                    text: modelData.name
                                                    font.pixelSize: Theme.fontSizeMedium
                                                    font.weight: Font.Medium
                                                    color: Theme.surfaceText
                                                    elide: Text.ElideRight
                                                }

                                                StyledText {
                                                    Layout.fillWidth: true
                                                    text: (modelData.old === "" ? "" : modelData.old) + " \u2192 " + (modelData.new === "" ? "" : modelData.new)
                                                    font.pixelSize: Theme.fontSizeSmall
                                                    color: Theme.surfaceVariantText
                                                    elide: Text.ElideMiddle
                                                }
                                            }
                                        }

                                        // The changes link opens in the compact
                                        // panel too, like the reference; rows
                                        // without one stay inert.
                                        MouseArea {
                                            anchors.fill: parent
                                            enabled: pkgRow.changesUrl !== ""
                                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            onClicked: root.daemon?.openUrl(pkgRow.changesUrl)
                                        }
                                    }
                                }
                            }

                            Column {
                                visible: (contentRoot.result?.inputs?.length ?? 0) > 0
                                width: parent.width
                                spacing: Theme.spacingS

                                StyledText {
                                    text: "Flake inputs with new commits"
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Font.Medium
                                    color: Theme.surfaceVariantText
                                }

                                Repeater {
                                    model: contentRoot.rowPlan.ins

                                    delegate: Item {
                                        id: inputRow

                                        required property var modelData

                                        readonly property string changesUrl: (typeof modelData.compareUrl === "string" && modelData.compareUrl !== "") ? modelData.compareUrl : ""

                                        width: parent.width
                                        implicitHeight: inputLayout.implicitHeight

                                        MouseArea {
                                            anchors.fill: parent
                                            enabled: inputRow.changesUrl !== ""
                                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            onClicked: root.daemon?.openUrl(inputRow.changesUrl)
                                        }

                                        ColumnLayout {
                                            id: inputLayout
                                            anchors.fill: parent
                                            spacing: 0

                                            StyledText {
                                                Layout.fillWidth: true
                                                text: (modelData.source !== "" ? modelData.source : modelData.name)
                                                font.pixelSize: Theme.fontSizeMedium
                                                font.weight: Font.Medium
                                                color: Theme.surfaceText
                                                elide: Text.ElideMiddle
                                            }

                                            StyledText {
                                                Layout.fillWidth: true
                                                text: (modelData.oldDate !== "" ? modelData.oldDate.split("T")[0] : "?") + "  " + modelData.oldRev + " \u2192 " + modelData.newRev + (modelData.newDate !== "" ? "  (" + modelData.newDate.split("T")[0] + ")" : "")
                                                font.pixelSize: Theme.fontSizeSmall
                                                color: Theme.surfaceVariantText
                                                elide: Text.ElideMiddle
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Where the preview cuts the list: one button with the
                    // hidden count; otherwise the details stay one click away
                    // as long as an update is pending (both like the
                    // reference panel).
                    DButton {
                        Layout.fillWidth: true
                        buttonHeight: Theme.buttonHeightXS
                        visible: contentRoot.rowPlan.cut && contentRoot.rowPlan.total > 0
                        text: contentRoot.rowPlan.hidden + " more \u00b7 show all " + contentRoot.rowPlan.total + " updates"
                        backgroundColor: Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                        textColor: Theme.primary
                        onClicked: root.openDetails()
                    }

                    DButton {
                        Layout.fillWidth: true
                        buttonHeight: Theme.buttonHeightXS
                        visible: !contentRoot.rowPlan.cut && contentRoot.rowPlan.total > 0
                        text: "Show all " + contentRoot.rowPlan.total + " updates in the details"
                        backgroundColor: Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                        textColor: Theme.primary
                        onClicked: root.openDetails()
                    }

                    // Footer actions.
                    Row {
                        Layout.fillWidth: true
                        spacing: Theme.spacingS

                        DButton {
                            text: "Check now"
                            buttonHeight: Theme.buttonHeightXS + Theme.spacingXS
                            enabled: !(root.daemon?.checking ?? false)
                            backgroundColor: root.daemon?.checking ? Theme.withAlpha(Theme.surfaceContainerHigh, 0.9) : Theme.withAlpha(Theme.primary, 0.15)
                            textColor: Theme.primary
                            onClicked: root.daemon?.checkNow()
                        }

                        DButton {
                            text: "Update"
                            buttonHeight: Theme.buttonHeightXS + Theme.spacingXS
                            // Nothing to run: no updateCommand set, so the
                            // button stays disabled instead of failing silently.
                            enabled: !(root.daemon?.updating ?? false) && (root.daemon?.updateCommand ?? "") !== ""
                            backgroundColor: root.daemon?.updating ? Theme.withAlpha(Theme.surfaceContainerHigh, 0.9) : Theme.withAlpha(Theme.primary, 0.15)
                            textColor: Theme.primary
                            tooltipText: (root.daemon?.updateCommand ?? "") !== "" ? null : "Set an update command in the plugin settings"
                            onClicked: root.daemon?.runUpdate()
                        }

                        DButton {
                            text: "Clean up"
                            buttonHeight: Theme.buttonHeightXS + Theme.spacingXS
                            enabled: !(root.daemon?.cleaning ?? false)
                            backgroundColor: Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                            textColor: Theme.surfaceText
                            onClicked: root.daemon?.runCleanup()
                        }
                    }
                }
            }
        }
    }
}
