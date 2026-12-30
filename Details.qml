import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Common
import qs.Widgets
import qs.DCommon.Widgets

// Details view for the nixosUpdates daemon: every pending update in one
// table (name, installed, new, where to read the changes), with a search
// field and a filter by kind. Opened from the compact panel's maximize
// button or its "show all" buttons; the daemon owns it and anchors it like
// the compact panel (same DPopout pattern, wider and taller).
Item {
    id: root

    property var daemon: null
    property bool shown: false

    // Table column widths follow the popout width instead of pinning pixels.
    readonly property real versionColumnWidth: Math.max(110, Math.round(panel.popupWidth * 0.22))
    readonly property real changesColumnWidth: Math.max(130, Math.round(panel.popupWidth * 0.24))

    // Search text (compared lower-cased) and kind filter, as in the
    // reference details view.
    property string query: ""
    property string kindFilter: "all"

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

    function setTriggerPosition(x, y, width, section, screen, position, thickness, spacing, config, sourceItem) {
        panel.setTriggerPosition(x, y, width, section, screen, position, thickness, spacing, config, sourceItem);
    }

    function centerOn(screen) {
        if (!screen)
            return;
        panel.screen = screen;
        panel.setTriggerPosition(screen.width / 2 - 320, 60, 640, 0, screen, 0, 0, 0, null, null);
    }

    function matches(text) {
        if (query === "")
            return true;
        return String(text ?? "").toLowerCase().indexOf(query.toLowerCase()) >= 0;
    }

    DPopout {
        id: panel
        layerNamespace: "dms:nixosupdates-details"
        screen: null
        popupWidth: 640
        // Same free-space clamp as the compact panel, with more room for
        // the table.
        popupHeight: {
            const available = panel.maxBodyHeight > 0 ? panel.maxBodyHeight - 100 : 640;
            return Math.max(420, Math.min(640, available));
        }
        onBackgroundClicked: root.closePanel()
        onPopoutClosed: {
            root.shown = false;
            root.query = "";
            root.kindFilter = "all";
        }

        content: Component {
            // Fills the popout body (DPopoutHost loads the content with
            // anchors.fill); the ColumnLayout below adds the content padding.
            Item {
                id: contentRoot

                readonly property var result: root.daemon?.lastResult ?? null
                readonly property bool hasError: (root.daemon?.hasError ?? false)

                readonly property var packages: (result?.packages ?? []).filter(p => (root.kindFilter === "all" || root.kindFilter === "packages") && (root.matches(p.name) || root.matches(p.old) || root.matches(p.new)))
                readonly property var inputs: (result?.inputs ?? []).filter(i => (root.kindFilter === "all" || root.kindFilter === "inputs") && (root.matches(i.name) || root.matches(i.source)))
                readonly property int shownCount: packages.length + inputs.length

                // Every opening starts with an empty search and all kinds
                // shown, and the search field gets the focus.
                Connections {
                    target: panel
                    function onOpened() {
                        root.query = "";
                        root.kindFilter = "all";
                        searchField.forceActiveFocus();
                    }
                }

                // Label of the changes cell: "Releases" when the link is the
                // releases page the homepage fell back to, else "Changelog".
                function changesLabel(url) {
                    return String(url ?? "").endsWith("/releases") ? "Releases" : "Changelog";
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

                    // Search field and kind filter, one row.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingS

                        DTextField {
                            id: searchField

                            Layout.fillWidth: true
                            placeholderText: "Search by name"
                            showClearButton: true
                            onTextChanged: root.query = text
                        }

                        DButton {
                            text: "All"
                            buttonHeight: Theme.buttonHeightXS
                            backgroundColor: root.kindFilter === "all" ? Theme.withAlpha(Theme.primary, 0.2) : Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                            textColor: root.kindFilter === "all" ? Theme.primary : Theme.surfaceText
                            onClicked: root.kindFilter = "all"
                        }

                        DButton {
                            text: "Packages"
                            buttonHeight: Theme.buttonHeightXS
                            backgroundColor: root.kindFilter === "packages" ? Theme.withAlpha(Theme.primary, 0.2) : Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                            textColor: root.kindFilter === "packages" ? Theme.primary : Theme.surfaceText
                            onClicked: root.kindFilter = "packages"
                        }

                        DButton {
                            text: "Inputs"
                            buttonHeight: Theme.buttonHeightXS
                            backgroundColor: root.kindFilter === "inputs" ? Theme.withAlpha(Theme.primary, 0.2) : Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                            textColor: root.kindFilter === "inputs" ? Theme.primary : Theme.surfaceText
                            onClicked: root.kindFilter = "inputs"
                        }
                    }

                    // The table, one section per kind, same order as the
                    // compact panel.
                    DFlickable {
                        id: tableFlickable
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 160
                        clip: true
                        contentHeight: tableColumn.height

                        Column {
                            id: tableColumn
                            width: tableFlickable.width
                            spacing: Theme.spacingM

                            StyledText {
                                visible: !contentRoot.result
                                width: parent.width
                                text: "Never checked. Run Check now to see what an update would bring."
                                color: Theme.surfaceVariantText
                                wrapMode: Text.Wrap
                            }

                            ColumnLayout {
                                visible: contentRoot.result && contentRoot.shownCount === 0
                                width: parent.width
                                spacing: Theme.spacingS

                                DIcon {
                                    Layout.alignment: Qt.AlignHCenter
                                    name: contentRoot.packages.length + contentRoot.inputs.length === 0 && (contentRoot.result?.count ?? 0) === 0 ? "check_circle" : "search_off"
                                    size: Theme.iconSizeLarge
                                    color: Theme.primary
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    horizontalAlignment: Text.AlignHCenter
                                    text: root.query !== "" ? "No matching updates" : ((contentRoot.result?.count ?? 0) === 0 ? "Up to date" : "No updates of this kind")
                                    color: Theme.surfaceText
                                }
                            }

                            Repeater {
                                model: [
                                    {
                                        title: "Package changes",
                                        rows: contentRoot.packages,
                                        kind: "package"
                                    },
                                    {
                                        title: "Flake inputs with new commits",
                                        rows: contentRoot.inputs,
                                        kind: "input"
                                    }
                                ]

                                delegate: Column {
                                    id: sectionCol

                                    required property var modelData
                                    readonly property bool isInput: modelData.kind === "input"

                                    width: parent.width
                                    spacing: Theme.spacingS
                                    visible: modelData.rows.length > 0

                                    StyledText {
                                        text: modelData.title + " (" + modelData.rows.length + ")"
                                        font.pixelSize: Theme.fontSizeSmall
                                        font.weight: Font.Medium
                                        color: Theme.surfaceVariantText
                                    }

                                    RowLayout {
                                        width: parent.width
                                        spacing: Theme.spacingS

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: "Name"
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.weight: Font.Medium
                                            color: Theme.surfaceVariantText
                                        }

                                        StyledText {
                                            Layout.preferredWidth: root.versionColumnWidth
                                            text: "Installed"
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.weight: Font.Medium
                                            color: Theme.surfaceVariantText
                                        }

                                        StyledText {
                                            Layout.preferredWidth: root.versionColumnWidth
                                            text: "New"
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.weight: Font.Medium
                                            color: Theme.surfaceVariantText
                                        }

                                        StyledText {
                                            Layout.preferredWidth: root.changesColumnWidth
                                            text: "Changes"
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.weight: Font.Medium
                                            color: Theme.surfaceVariantText
                                        }
                                    }

                                    Repeater {
                                        model: modelData.rows

                                        delegate: Rectangle {
                                            id: rowRect

                                            required property var modelData
                                            required property int index

                                            readonly property bool isInput: sectionCol.isInput
                                            readonly property string changesUrl: (typeof modelData.changelog === "string" && modelData.changelog !== "") ? modelData.changelog : (typeof modelData.compareUrl === "string" && modelData.compareUrl !== "") ? modelData.compareUrl : ""
                                            readonly property string installedText: isInput ? (modelData.oldDate !== "" ? modelData.oldRev + "  (" + modelData.oldDate.split("T")[0] + ")" : modelData.oldRev) : (modelData.kind === "added" ? "not installed" : modelData.old)
                                            readonly property string newText: isInput ? (modelData.newDate !== "" ? modelData.newRev + "  (" + modelData.newDate.split("T")[0] + ")" : modelData.newRev) : (modelData.kind === "removed" ? "removed" : modelData.new)

                                            width: parent.width
                                            height: rowLayout.implicitHeight + Theme.spacingS * 2
                                            radius: Theme.cornerRadiusS
                                            color: index % 2 === 0 ? Theme.withAlpha(Theme.surfaceContainerHigh, 0.5) : "transparent"

                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: rowRect.changesUrl !== ""
                                                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                                onClicked: root.daemon?.openUrl(rowRect.changesUrl)
                                            }

                                            RowLayout {
                                                id: rowLayout

                                                anchors.fill: parent
                                                anchors.margins: Theme.spacingS
                                                spacing: Theme.spacingS

                                                Column {
                                                    Layout.fillWidth: true
                                                    spacing: 0

                                                    StyledText {
                                                        width: parent.width
                                                        text: rowRect.isInput ? (modelData.source !== "" ? modelData.source : modelData.name) : modelData.name
                                                        font.pixelSize: Theme.fontSizeMedium
                                                        font.weight: Font.Medium
                                                        color: Theme.surfaceText
                                                        elide: Text.ElideRight
                                                    }

                                                    StyledText {
                                                        visible: rowRect.isInput
                                                        width: parent.width
                                                        text: modelData.name
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        color: Theme.surfaceVariantText
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                StyledText {
                                                    Layout.preferredWidth: root.versionColumnWidth
                                                    text: rowRect.installedText
                                                    font.pixelSize: Theme.fontSizeSmall
                                                    color: Theme.surfaceVariantText
                                                    elide: Text.ElideMiddle
                                                }

                                                StyledText {
                                                    Layout.preferredWidth: root.versionColumnWidth
                                                    text: rowRect.newText
                                                    font.pixelSize: Theme.fontSizeSmall
                                                    font.weight: Font.Medium
                                                    color: rowRect.isInput ? Theme.primary : (modelData.kind === "removed" ? Theme.error : Theme.tertiary)
                                                    elide: Text.ElideMiddle
                                                }

                                                Row {
                                                    Layout.preferredWidth: root.changesColumnWidth
                                                    spacing: Theme.spacingXS

                                                    DIcon {
                                                        name: "open_in_new"
                                                        size: Theme.iconSizeSmall
                                                        color: rowRect.changesUrl !== "" ? Theme.secondary : Theme.withAlpha(Theme.surfaceVariantText, 0.6)
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    StyledText {
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        width: parent.width - Theme.iconSizeSmall - Theme.spacingXS
                                                        text: rowRect.changesUrl === "" ? (rowRect.isInput ? "No comparison available" : "No changelog") : (rowRect.isInput ? "Compare commits" : contentRoot.changesLabel(rowRect.changesUrl))
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        color: rowRect.changesUrl !== "" ? Theme.secondary : Theme.withAlpha(Theme.surfaceVariantText, 0.6)
                                                        elide: Text.ElideRight
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Footer actions, the same as the compact panel.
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
