import QtQuick
import qs
import qs.reusables
import qs.sdk

BarFace {
    id: root

    readonly property var main: plugin ? plugin.main : null
    readonly property string phase: {
        let m = root.main;
        if (!m || !m.vpnState) return "disconnected";
        return String(m.vpnState.phase || "disconnected");
    }
    readonly property bool connected: root.main ? root.main.connected === true : false
    readonly property bool connecting: root.main
        ? (root.main.connecting === true || root.phase === "connecting" || root.phase === "reconnecting")
        : false
    readonly property bool stopping: root.main
        ? (root.main.disconnecting === true || root.phase === "stopping")
        : false
    readonly property bool restarting: root.main ? root.main.restarting === true : false
    readonly property bool busy: root.connecting || root.stopping || root.restarting
    readonly property bool failed: root.main
        ? (root.phase === "error" || (root.main.lastErrorCode !== "" && !root.connected && !root.busy))
        : false
    readonly property string style: root.variant === "icon" ? "icon" : "button"
    readonly property color accentColor: root.themeAccent(root.module && root.module.moduleId ? root.module.moduleId : "")
    readonly property color stateColor: root.connected
        ? root.accentColor
        : (root.failed ? ThemeBackend.red : (root.busy ? ThemeBackend.peach : ThemeBackend.subtext0))
    readonly property color pillColor: root.connected
        ? root.accentColor
        : (root.failed ? ThemeBackend.red : (root.busy ? ThemeBackend.peach : (root.isCompact ? Qt.lighter(ThemeBackend.surface0, 1.18) : ThemeBackend.surface0)))
    readonly property color pillInk: (root.connected || root.failed || root.busy) ? ThemeBackend.base : ThemeBackend.text

    readonly property real iconSize: root.s(root.isCompact ? 14 : 15)
    readonly property real pillHeight: root.s(root.isCompact ? 28 : 30)
    readonly property real iconWidth: Math.ceil(iconMetrics.advanceWidth)
    readonly property real iconHeight: Math.ceil(iconMetrics.height)

    padding: root.style === "icon" ? root.s(root.isCompact ? 6 : 8) : root.s(5)

    function tr(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function openPopup() {
        if (root.isPreview === true) return;
        root.togglePopup("control");
    }

    onClicked: root.openPopup()

    HoverHandler {
        id: barHover
    }

    TextMetrics {
        id: iconMetrics
        font.family: ThemeBackend.iconFont
        font.pixelSize: root.iconSize
        text: "󰖂"
    }

    Item {
        implicitWidth: root.style === "icon" ? root.iconWidth : root.pillHeight
        implicitHeight: root.style === "icon" ? root.iconHeight : root.pillHeight
        width: implicitWidth
        height: implicitHeight

        ClickButton {
            id: buttonPill
            anchors.fill: parent
            visible: root.style === "button"
            cornerRadius: Math.max(0, ThemeBackend.borderRadius - root.s(2))
            horizontalPadding: 0
            buttonIcon: "󰖂"
            iconFontSize: root.iconSize
            accentColor: root.pillColor
            textColor: root.pillInk
            onClicked: root.openPopup()
        }

        Text {
            anchors.centerIn: parent
            visible: root.style === "icon"
            text: "󰖂"
            font.family: ThemeBackend.iconFont
            font.pixelSize: root.iconSize
            color: barHover.hovered ? Qt.lighter(root.stateColor, 1.15) : root.stateColor
            Behavior on color { ColorAnimation { duration: 150 } }
        }
    }
}
