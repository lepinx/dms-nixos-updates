import QtQuick
import QtQuick.Layouts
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

    // Pill colours follow the user's Widget colors setting: the neutral
    // tokens in the plain state, the active tokens while updates are pending.
    // Errors keep the theme's error colour; alerts are not user-tinted.
    readonly property bool active: count > 0 && !hasError
    readonly property color iconColor: hasError ? Theme.error : (active ? Theme.widgetActiveIconColor : Theme.widgetIconColor)
    readonly property color countColor: hasError ? Theme.error : (active ? Theme.widgetActiveTextColor : Theme.widgetTextColor)

    // Hover state of the pill MouseAreas: the tooltip may only appear while
    // the pointer is actually over the pill. The delay timer is stopped and
    // the tooltip hidden on exit — otherwise the timer could fire later and
    // pop the bubble with the pointer long gone.
    property bool hovered: false

    function hideTooltip() {
        tooltipTimer.stop();
        root.hovered = false;
        pillTooltip.hide();
    }

    onVisibleChanged: {
        if (!visible)
            hideTooltip();
    }

    // surfaceLive drops when the bar surface goes away or the widget is
    // hidden; the tooltip must not outlive it.
    onSurfaceLiveChanged: {
        if (!surfaceLive)
            hideTooltip();
    }

    function preparePanelAnchor() {
        const anchor = root.pillAnchor();
        if (!anchor)
            return;
        daemon.setAnchor(root, anchor.trigger.x, anchor.trigger.y, anchor.trigger.width, anchor.section ?? root.section, anchor.screen, anchor.position, anchor.thickness, anchor.spacing, anchor.config);
    }

    pillClickAction: () => {
        if (!daemon)
            return;
        // Opening the panel takes over from the tooltip: drop the bubble so
        // it cannot linger behind the popout.
        root.hideTooltip();
        preparePanelAnchor();
        daemon.togglePanel();
    }

    // Tooltip with the reason (pending/error status) on hover.
    DTooltip {
        id: pillTooltip
    }

    Timer {
        id: tooltipTimer
        interval: Theme.tooltipDelay
        onTriggered: root.presentTooltip()
    }

    // While the tooltip is open the reason can change (the elapsed seconds
    // of a running check, update or cleanup). Only follow it while the
    // pointer is actually on the pill: a bubble left open with the pointer
    // elsewhere is closed instead of being rewritten in place — otherwise
    // it stays stuck on a stale label like "Updating…".
    onReasonChanged: {
        if (pillTooltip.shown && root.hovered)
            pillTooltip.text = reason;
        else if (pillTooltip.shown)
            root.hideTooltip();
    }

    function presentTooltip() {
        // Only over the pill, on a live surface: a timer that fired after the
        // pointer left (or a hidden widget) must not pop the bubble.
        if (!root.hovered || !root.visible || !surfaceLive || reason === "")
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
                    color: root.iconColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    visible: pill.shownCount > 0
                    text: String(pill.shownCount)
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    font.weight: Font.Medium
                    color: root.countColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // No accepted buttons: the pill's own MouseArea below handles the
            // click (pillClickAction); this one only tracks hover for the
            // tooltip and must not swallow the press. The pointing-hand shape
            // still applies with NoButton, so the pill reads as clickable.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: {
                    root.hovered = true;
                    tooltipTimer.restart();
                }
                onExited: root.hideTooltip()
            }
        }
    }

    verticalBarPill: Component {
        Item {
            id: vPill

            readonly property int shownCount: root.count

            implicitWidth: root.widgetThickness
            implicitHeight: layout.implicitHeight + Theme.spacingM

            ColumnLayout {
                id: layout
                anchors.centerIn: parent
                spacing: 0

                DIcon {
                    Layout.alignment: Qt.AlignHCenter
                    name: "snowflake"
                    size: root.iconSize > 0 ? root.iconSize : Theme.iconSizeSmall
                    color: root.iconColor
                }

                StyledText {
                    visible: vPill.shownCount > 0
                    Layout.alignment: Qt.AlignHCenter
                    text: String(vPill.shownCount)
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.Medium
                    color: root.countColor
                }
            }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: {
                    root.hovered = true;
                    tooltipTimer.restart();
                }
                onExited: root.hideTooltip()
            }
        }
    }
}
