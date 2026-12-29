import QtQuick
import QtQuick.Layouts
import qs
import qs.reusables
import qs.sdk

Popup {
    id: root

    readonly property var main: plugin ? plugin.main : null
    readonly property var vpn: root.main && root.main.vpnState ? root.main.vpnState : ({})
    readonly property var status: root.main && root.main.status ? root.main.status : null
    readonly property string phase: root.vpn && root.vpn.phase ? String(root.vpn.phase) : "disconnected"
    readonly property bool connected: root.main ? root.main.connected === true : false
    readonly property bool connecting: root.main
        ? (root.main.connecting === true || root.phase === "connecting" || root.phase === "reconnecting")
        : false
    readonly property bool stopping: root.main
        ? (root.main.disconnecting === true || root.phase === "stopping")
        : false
    readonly property bool restarting: root.main ? root.main.restarting === true : false
    readonly property bool transition: root.connecting || root.stopping || root.restarting
    readonly property bool updating: root.main ? root.main.updatingSub === true : false
    readonly property bool scanning: root.main ? root.main.scanning === true : false
    readonly property bool selecting: root.main ? root.main.selectingBest === true : false
    readonly property bool subscriptionBusy: root.updating || root.scanning || root.selecting
    readonly property bool canExec: root.main ? root.main.canExec === true : false
    readonly property bool canNetwork: root.main ? root.main.canNetwork === true : false
    readonly property bool hasSubscription: root.status && root.status.subscription ? root.status.subscription.configured === true : false
    readonly property bool hasNodes: root.hasSubscription && Number(root.status.subscription.nodes_total || 0) > 0
    readonly property bool hasError: root.main ? (root.main.lastErrorCode !== "" || root.main.lastError !== "") : false
    readonly property bool failed: root.phase === "error" || root.hasError

    property int settingsTick: 0
    property real introMain: 0.0
    readonly property string modeValue: {
        let tick = root.settingsTick;
        return root.plugin ? String(root.plugin.setting("mode", "selective")) : "selective";
    }
    readonly property bool wholePc: root.modeValue === "full"

    readonly property string phaseText: {
        if (!root.main || !root.main.status) return root.tr("status.loading", "Loading…");
        if (root.stopping) return root.tr("status.disconnecting", "Disconnecting…");
        if (root.connecting) {
            return root.phase === "reconnecting"
                ? root.tr("status.reconnecting", "Reconnecting…")
                : root.tr("status.connecting", "Connecting…");
        }
        if (root.connected) {
            let node = root.activeNode();
            let text = root.tr("status.connected", "Connected");
            if (node && node.name) text += "  •  " + String(node.name);
            return text;
        }
        if (root.failed) return root.errorText();
        return root.tr("status.disconnected", "Disconnected") + "  •  " + root.modeLabel(root.modeValue);
    }

    readonly property color statusColor: root.connected
        ? ThemeBackend.green
        : (root.failed ? ThemeBackend.red : (root.transition ? ThemeBackend.yellow : ThemeBackend.subtext0))

    readonly property color statusTextColor: root.failed
        ? ThemeBackend.red
        : (root.connected ? ThemeBackend.text : (root.transition ? ThemeBackend.yellow : ThemeBackend.subtext0))

    readonly property string connectButtonText: root.connected || root.stopping
        ? root.tr("header.disconnect", "Disconnect")
        : (root.connecting
            ? root.tr("header.connecting", "Connecting...")
            : root.tr("header.connect", "Connect"))

    readonly property string connectButtonIcon: root.connected || root.stopping
        ? "󰈂"
        : (root.connecting ? "󰔟" : "󰐊")

    readonly property string updateButtonText: {
        if (root.updating) return root.tr("popup.updating", "Updating...");
        if (root.scanning) return root.tr("popup.scanning", "Scanning...");
        if (root.selecting) return root.tr("popup.selecting", "Selecting best...");
        return root.tr("popup.update_subscription", "Update subscription");
    }

    function s(v) {
        return Scaler.s(v);
    }

    function tr(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function activeNode() {
        if (root.vpn && root.vpn.node) return root.vpn.node;
        if (root.status && root.status.nodes && root.status.nodes.active) return root.status.nodes.active;
        return null;
    }

    function modeLabel(mode) {
        if (mode === "full") return root.tr("mode.full", "Whole PC");
        if (mode === "proxy") return root.tr("mode.proxy", "Local proxy only");
        return root.tr("mode.selective", "Selected IPs only");
    }

    function chooseNode() {
        if (!root.main) return;
        root.main.requestManualSelect();
        if (typeof ShellRouter !== "undefined") {
            ShellRouter.embeddedSettings("open", "plugins:nathant.tunsplitter/tunsplitter");
        } else if (root.canExec) {
            root.plugin.exec(["serpantinum", "settings", "open", "plugins", "nathant.tunsplitter/tunsplitter"], null);
            root.close();
        }
    }

    function errorText() {
        let code = root.main && root.main.lastErrorCode ? String(root.main.lastErrorCode) : "";
        let detail = root.main && root.main.lastError ? String(root.main.lastError) : "";
        let text = code !== "" ? root.tr("error." + code, "") : "";
        if (text === "") text = detail !== "" ? detail : (code !== "" ? code : root.tr("status.error", "Connection error"));
        return text;
    }

    NumberAnimation {
        id: introAnim
        target: root
        property: "introMain"
        from: 0.0
        to: 1.0
        duration: 560
        easing.type: Easing.OutExpo
    }

    onShownChanged: {
        if (root.shown) {
            root.introMain = 0.0;
            introAnim.restart();
            if (root.main) root.main.refreshStatus();
        } else {
            introAnim.stop();
            root.introMain = 0.0;
        }
    }

    Connections {
        target: root.plugin
        ignoreUnknownSignals: true
        function onSettingsChanged() { root.settingsTick += 1; }
    }

    Item {
        id: bodyRoot
        anchors.fill: parent
        scale: 0.95 + (0.05 * root.introMain)
        opacity: root.introMain
        transform: Translate { y: root.s(20) * (1.0 - root.introMain) }
        readonly property Item glassBackdropItem: bgBlur

        Rectangle {
            id: panel
            anchors.fill: parent
            radius: ThemeBackend.borderRadius
            color: Qt.alpha(ThemeBackend.base, ThemeBackend.elementOpacity)
            clip: true

            WallpaperBlur {
                id: bgBlur
                z: -1
                anchors.fill: parent
                radius: parent.radius
                surfaceEnabled: root.shown
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: root.s(18)
            spacing: root.s(14)

            RowLayout {
                Layout.fillWidth: true
                spacing: root.s(12)

                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    implicitWidth: root.s(48)
                    implicitHeight: root.s(48)
                    width: implicitWidth
                    height: implicitHeight
                    radius: ThemeBackend.borderRadius
                    color: Qt.alpha(root.statusColor, 0.16)
                    Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }

                    Text {
                        anchors.centerIn: parent
                        text: "󰖂"
                        font.family: ThemeBackend.iconFont
                        font.pixelSize: root.s(24)
                        color: root.statusColor
                        Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: root.s(2)

                    Text {
                        Layout.fillWidth: true
                        text: root.tr("bar_name", "TunSplitter")
                        textFormat: Text.PlainText
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: root.s(14)
                        font.weight: Font.Bold
                        color: ThemeBackend.text
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.phaseText
                        textFormat: Text.PlainText
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: root.s(11)
                        color: root.statusTextColor
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }
                }
            }

            Rectangle {
                id: wholePcCard
                Layout.fillWidth: true
                implicitHeight: wholePcRow.implicitHeight + root.s(20)
                radius: Math.min(ThemeBackend.borderRadius, root.s(24))
                color: ThemeBackend.liquidGlass ? "transparent" : ThemeBackend.surface0

                GlassFill {
                    anchors.fill: parent
                    radius: parent.radius
                    tintColor: ThemeBackend.surface0
                    tintAmount: 0.3
                }

                RowLayout {
                    id: wholePcRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: root.s(12)
                    anchors.rightMargin: 0
                    spacing: root.s(10)

                    Text {
                        Layout.alignment: Qt.AlignVCenter
                        text: "󰖟"
                        font.family: ThemeBackend.iconFont
                        font.pixelSize: root.s(18)
                        color: root.wholePc ? ThemeBackend.mauve : ThemeBackend.text
                        Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        text: root.tr("routing.whole_pc_title", "Proxy whole PC")
                        textFormat: Text.PlainText
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: root.s(13)
                        font.weight: Font.Bold
                        color: ThemeBackend.text
                        elide: Text.ElideRight
                    }

                    Toggle {
                        id: wholePcSwitch
                        Layout.alignment: Qt.AlignVCenter
                        checked: root.wholePc
                        accentColor: ThemeBackend.mauve
                        baseColor: ThemeBackend.surface1
                        handleColor: ThemeBackend.crust
                        handleOffColor: ThemeBackend.text
                        onToggled: function(value) {
                            if (root.plugin) {
                                let next = value ? "full" : "selective";
                                if (root.plugin.setting("mode", "selective") !== next) root.plugin.setSetting("mode", next);
                            }
                            wholePcSwitch.checked = Qt.binding(function() { return root.wholePc; });
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: root.s(8)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: root.s(8)

                    ClickButton {
                        id: chooseButton
                        implicitHeight: root.s(34)
                        horizontalPadding: root.s(16)
                        cornerRadius: ThemeBackend.borderRadius
                        enabled: root.canExec && root.hasNodes
                        opacity: enabled ? 1.0 : 0.5
                        buttonText: root.tr("popup.choose_node", "Choose node")
                        buttonIcon: "󰒄"
                        iconFontSize: root.s(15)
                        textFontSize: root.s(12)
                        accentColor: ThemeBackend.surface0
                        textColor: ThemeBackend.text
                        onClicked: root.chooseNode()
                    }

                    ClickButton {
                        id: updateButton
                        Layout.fillWidth: true
                        implicitHeight: root.s(34)
                        horizontalPadding: root.s(16)
                        cornerRadius: ThemeBackend.borderRadius
                        enabled: root.canExec && root.canNetwork && root.hasSubscription && !root.subscriptionBusy && !root.transition
                        opacity: enabled ? 1.0 : 0.5
                        buttonText: root.updateButtonText
                        buttonIcon: root.subscriptionBusy ? "󰔟" : "󰑐"
                        iconFontSize: root.s(15)
                        textFontSize: root.s(12)
                        accentColor: ThemeBackend.surface0
                        textColor: ThemeBackend.text
                        onClicked: {
                            if (!root.main) return;
                            root.main.updateSubscription(false, null, true);
                        }
                    }
                }

                ClickButton {
                    id: connectButton
                    Layout.fillWidth: true
                    implicitHeight: root.s(34)
                    horizontalPadding: root.s(16)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && !root.transition
                    opacity: enabled ? 1.0 : 0.5
                    buttonText: root.connectButtonText
                    buttonIcon: root.connectButtonIcon
                    iconFontSize: root.s(15)
                    textFontSize: root.s(12)
                    accentColor: root.connected || root.stopping ? ThemeBackend.surface0 : ThemeBackend.mauve
                    textColor: root.connected || root.stopping
                        ? ThemeBackend.text
                        : (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust)
                    onClicked: {
                        if (!root.main) return;
                        if (root.connected || root.stopping || root.main.disconnecting === true) {
                            root.main.disconnect();
                        } else if (!root.connecting) {
                            root.main.connect(false);
                        }
                    }
                }
            }
        }
    }
}
