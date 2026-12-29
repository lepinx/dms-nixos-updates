import QtQuick
import Quickshell
import qs.Common
import qs.Modules.Plugins
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets

PluginComponent {
    id: root

    pluginId: "nixosUpdates"
    pluginService: PluginService

    readonly property var daemon: PluginService.pluginDaemonInstances[pluginId] ?? null
    readonly property int count: daemon?.pendingCount ?? 0
    readonly property bool hasError: daemon?.hasError ?? false
    readonly property string reason: daemon?.statusText ?? "Never checked"

    // Highlight colour while updates are pending (the reference widget's
    // "tertiary" default), error colour on a failed check.
    readonly property color pillColor: hasError ? Theme.error : (count > 0 ? Theme.tertiary : Theme.surfaceText)

    // pillClickAction is safe here: no popoutContent is declared, so the
    // developer-guide pitfall (triggerPopout looping into pillClickAction)
    // cannot occur. Left click opens the daemon-owned panel.
    function preparePanelAnchor() {
        if (!daemon)
            return;
        const pos = mapToItem(null, 0, 0);
        const screen = parentScreen || Quickshell.screens[0];
        const edge = axis?.edge === "left" ? 2 : axis?.edge === "right" ? 3 : axis?.edge === "bottom" ? 1 : 0;
        const trigger = SettingsData.getPopupTriggerPosition(pos, screen, barThickness, width, barSpacing, edge, barConfig);
        daemon.setAnchor(root, trigger.x, trigger.y, trigger.width, section, screen, edge, barThickness, barSpacing, barConfig);
    }

    pillClickAction: () => {
        if (!daemon)
            return;
        preparePanelAnchor();
        daemon.togglePanel();
    }

    // Tooltip with the reason (pending/error status), following the installed
    // quickCapture CapturePill hover pattern.
    DTooltip {
        id: pillTooltip
    }

    Timer {
        id: tooltipTimer
        interval: Theme.tooltipDelay
        onTriggered: root.presentTooltip()
    }

    function presentTooltip() {
        if (reason === "" || !surfaceLive)
            return;
        const anchor = root.pillAnchor();
        if (!anchor)
            return;
        pillTooltip.text = reason;
        const edge = root.axis?.edge ?? "top";
        if (root.isVertical) {
            const pos = mapToItem(null, 0, height / 2);
            const isLeft = edge === "left";
            pillTooltip.show(reason, anchor.trigger.x, pos.y, anchor.screen, isLeft, !isLeft);
            return;
        }
        const pos = mapToItem(null, width / 2, 0);
        const y = edge === "bottom" ? (anchor.trigger.y - pillTooltip.tooltipHeight) : anchor.trigger.y;
        pillTooltip.show(reason, pos.x, y, anchor.screen, false, false);
    }

    horizontalBarPill: Component {
        Item {
            id: pill

            readonly property int shownCount: root.count

            implicitWidth: layout.implicitWidth + Theme.spacingM
            implicitHeight: root.widgetThickness

            Row {
                id: layout
                anchors.centerIn: parent
                spacing: Theme.spacingXS

                DIcon {
                    name: "snowflake"
                    size: root.iconSize > 0 ? root.iconSize : Theme.iconSizeSmall
                    color: root.pillColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    visible: pill.shownCount > 0
                    text: String(pill.shownCount)
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    font.weight: Font.Medium
                    color: root.pillColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: tooltipTimer.restart()
                onExited: pillTooltip.hide()
            }
        }
    }

    verticalBarPill: Component {
        Item {
            id: vPill

            readonly property int shownCount: root.count

            implicitWidth: root.widgetThickness
            implicitHeight: layout.implicitHeight + Theme.spacingM

            Column {
                id: layout
                anchors.centerIn: parent
                spacing: 0

                DIcon {
                    name: "snowflake"
                    size: root.iconSize > 0 ? root.iconSize : Theme.iconSizeSmall
                    color: root.pillColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }

                StyledText {
                    visible: vPill.shownCount > 0
                    text: String(vPill.shownCount)
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.Medium
                    color: root.pillColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }
            }

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: tooltipTimer.restart()
                onExited: pillTooltip.hide()
            }
        }
    }
}
