import QtQuick
import QtQuick.Layouts
import qs
import qs.reusables
import qs.sdk

SettingsTab {
    id: root

    spacing: Scaler.s(6)

    property int settingsTick: 0
    property int handledNodeSelectSeq: 0
    property string pendingConfirm: ""
    property var pendingCallback: null
    property bool advancedOpen: false

    readonly property var main: root.plugin ? root.plugin.main : null
    readonly property var status: root.main && root.main.status ? root.main.status : null
    readonly property var vpn: root.main && root.main.vpnState ? root.main.vpnState : ({})
    readonly property var core: root.status && root.status.core ? root.status.core : null
    readonly property var sub: root.status && root.status.subscription ? root.status.subscription : null
    readonly property var nodesInfo: root.status && root.status.nodes ? root.status.nodes : null
    readonly property var ipdbInfo: root.status && root.status.ipdb ? root.status.ipdb : null
    readonly property var activeNode: {
        if (root.vpn && root.vpn.node) return root.vpn.node;
        if (root.nodesInfo && root.nodesInfo.active) return root.nodesInfo.active;
        return null;
    }
    readonly property string phase: root.vpn && root.vpn.phase ? String(root.vpn.phase) : "disconnected"
    readonly property bool connected: root.phase === "connected" && root.vpn && root.vpn.running === true
    readonly property bool anyBusy: root.main ? (root.main.connecting || root.main.disconnecting || root.main.restarting) : false
    readonly property string modeValue: root.setting("mode", "selective")
    readonly property bool scanningActive: root.main ? (root.main.scanning || root.main.selectingBest) : false
    readonly property bool canExec: root.main ? root.main.canExec === true : false
    readonly property bool canNetwork: root.main ? root.main.canNetwork === true : false

    function tr(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function setting(key, fallback) {
        let tick = root.settingsTick;
        return root.plugin ? root.plugin.setting(key, fallback) : fallback;
    }

    function fmtNumber(value) {
        let n = Number(value || 0);
        let text = String(Math.round(n));
        let out = "";
        while (text.length > 3) {
            out = "," + text.slice(text.length - 3) + out;
            text = text.slice(0, text.length - 3);
        }
        return text + out;
    }

    function fmtDate(iso) {
        if (!iso) return "";
        let date = new Date(String(iso));
        if (isNaN(date.getTime())) return String(iso);
        let pad = function(n) { return n < 10 ? "0" + n : String(n); };
        return pad(date.getDate()) + "." + pad(date.getMonth() + 1) + "." + date.getFullYear()
            + " " + pad(date.getHours()) + ":" + pad(date.getMinutes());
    }

    function replace(text, key, value) {
        return String(text).replace("{" + key + "}", String(value));
    }

    function modeLabel(mode) {
        if (mode === "full") return root.tr("mode.full", "Whole PC");
        if (mode === "proxy") return root.tr("mode.proxy", "Local proxy only");
        return root.tr("mode.selective", "Selected IPs only");
    }

    function formatError(code, detail) {
        if (!code && !detail) return "";
        let msg = code ? root.tr("error." + code, "") : "";
        if (msg === "") msg = detail ? String(detail) : String(code);
        else if (detail && (code === "core_start_failed" || code === "config_invalid" || code === "fetch_failed" || code === "helper_failed" || code === "internal_error" || code === "core_exited" || code === "no_terminal" || code === "terminal_failed")) {
            msg = msg + "\n" + String(detail);
        }
        return msg;
    }

    readonly property string statusText: {
        if (!root.main || !root.main.status) return root.tr("status.loading", "Loading…");
        let phase = root.phase;
        if (phase === "connecting") return root.tr("status.connecting", "Connecting…");
        if (phase === "reconnecting") return root.tr("status.reconnecting", "Reconnecting…");
        if (phase === "stopping" || (root.main && root.main.disconnecting)) return root.tr("status.disconnecting", "Disconnecting…");
        if (root.connected) {
            let parts = [root.tr("status.connected", "Connected")];
            let node = root.activeNode;
            if (node) {
                let rtt = node.http_rtt_ms;
                let ping = node.ping_ms;
                let latency = "";
                if (rtt !== null && rtt !== undefined) latency = Math.round(Number(rtt)) + " ms";
                else if (ping !== null && ping !== undefined) latency = Math.round(Number(ping)) + " ms";
                if (node.name) parts.push(String(node.name));
                if (node.protocol) parts.push(String(node.protocol));
                if (latency !== "") parts.push(latency);
            }
            parts.push(root.modeLabel(root.vpn.mode || root.modeValue));
            return parts.join("  •  ");
        }
        if (phase === "error") return root.tr("status.error", "Connection error");
        return root.tr("status.disconnected", "Disconnected") + "  •  " + root.modeLabel(root.modeValue);
    }

    readonly property string subscriptionSummary: {
        let tick = root.settingsTick;
        if (!root.sub || root.sub.configured !== true) return root.tr("subscription.not_loaded", "No VPN subscription saved yet. Add a subscription URL or node link below.");
        let text = root.tr("subscription.list_summary", "Subscriptions: {count} • {total} nodes, {filtered} after filters");
        text = root.replace(text, "count", root.fmtNumber(root.sub.count || 0));
        text = root.replace(text, "total", root.fmtNumber(root.sub.nodes_total));
        text = root.replace(text, "filtered", root.fmtNumber(root.sub.nodes_filtered));
        return text;
    }

    function nodeDescription() {
        let node = root.activeNode;
        if (!node) return root.tr("nodes.none_desc", "Load a VPN subscription, then choose a node or let auto-select find the fastest working one.");
        let parts = [];
        if (node.protocol) parts.push(String(node.protocol));
        let ping = node.ping_ms;
        let rtt = node.http_rtt_ms;
        if (ping !== null && ping !== undefined) parts.push(Math.round(Number(ping)) + " ms");
        if (rtt !== null && rtt !== undefined) parts.push(root.tr("nodes.rtt", "response") + " " + Math.round(Number(rtt)) + " ms");
        if (!root.connected) parts.push(root.tr("nodes.selected", "Selected"));
        return parts.join("  •  ");
    }

    readonly property string iplistSummary: {
        let tick = root.settingsTick;
        let info = root.ipdbInfo;
        if (!info || info.available !== true) return root.tr("routing.iplist_not_loaded", "Not downloaded yet. Press Update to load the current list from iplist.opencck.org.");
        if (root.modeValue === "full") return root.tr("routing.iplist_full", "Whole PC mode proxies all traffic; the IP list is ignored.");
        let text = "";
        if (info.selected_mode === "all") {
            text = root.tr("routing.iplist_all", "All {portals} portals • {networks} networks selected");
        } else {
            text = root.tr("routing.iplist_custom", "{selected} of {portals} portals • {networks} networks selected");
            text = root.replace(text, "selected", root.fmtNumber(info.selected_portals));
        }
        text = root.replace(text, "portals", root.fmtNumber(info.portals_total));
        text = root.replace(text, "networks", root.fmtNumber(info.selected_networks));
        let meta = root.replace(root.tr("routing.iplist_updated", "Updated {date} • source: iplist.opencck.org"), "date", root.fmtDate(info.fetched_at));
        return text + "\n" + meta;
    }

    readonly property string coreDescription: {
        let c = root.core;
        if (!c) return "";
        if (!c.installed) return root.tr("service.core_desc_missing", "Install sing-box 1.11 or newer with your package manager.");
        if (c.can_tun) return root.replace(root.tr("service.core_desc_ready", "{path} • TUN ready"), "path", c.path);
        return root.replace(root.tr("service.core_desc_no_tun", "{path} • TUN permission missing"), "path", c.path);
    }

    readonly property string blacklistSummary: {
        if (!root.sub || !root.sub.nodes_blacklisted) return root.tr("nodes.blacklist_empty", "No nodes are blocked.");
        let text = root.tr("nodes.blacklist_desc", "{n} blocked nodes");
        return root.replace(text, "n", root.fmtNumber(root.sub.nodes_blacklisted));
    }

    readonly property bool showExecCard: root.main && root.main.canExec !== true
    readonly property bool showNetworkCard: root.main && root.main.canExec === true && root.main.canNetwork !== true
    readonly property bool showCoreCard: root.main && root.main.status && root.core && root.core.installed !== true
    readonly property bool showTunCard: root.status && root.core && root.core.installed === true && root.core.can_tun !== true

    readonly property bool hasError: root.main && (root.main.lastErrorCode !== "" || root.main.lastError !== "")
    readonly property bool hasNotice: root.main && root.main.lastNoticeCode !== ""
    readonly property bool hasWarning: root.main && root.main.lastWarningCode !== ""

    function noticeText(code) {
        if (code === "subscription_added") return root.tr("notice.subscription_added", "Subscription added.");
        if (code === "subscription_removed") return root.tr("notice.subscription_removed", "Subscription removed.");
        if (code === "subscription_updated") return root.tr("notice.subscription_updated", "Subscriptions updated.");
        if (code === "subscription_updated_partial") return root.tr("notice.subscription_updated_partial", "Subscriptions updated, but some failed.");
        if (code === "ipdb_updated") return root.tr("notice.ipdb_updated", "IP list updated from iplist.opencck.org.");
        if (code === "selected_best") return root.tr("notice.selected_best", "Best node selected after testing traffic.");
        if (code === "selected_unverified") return root.tr("notice.selected_unverified", "Lowest latency node selected; the traffic test did not pass.");
        if (code === "settings_reset") return root.tr("notice.settings_reset", "Settings restored to defaults.");
        if (code === "install_started") return root.tr("notice.install_started", "Terminal opened with the sing-box install command. Enter your password there, then press Recheck.");
        if (code === "tun_grant_started") return root.tr("notice.tun_grant_started", "Terminal opened with the setcap command. Enter your password there, then press Recheck.");
        return code;
    }

    function warningText(code) {
        if (code === "selective_empty") return root.tr("warning.selective_empty", "No IP networks are selected. In Selected IPs mode nothing will be routed through the tunnel.");
        return code;
    }

    function startScan(thenSelect) {
        if (!root.main || root.scanningActive) return;
        root.main.runScan(thenSelect === true, null);
    }

    function openInstallDialog() {
        if (!root.main) return;
        root.main.fetchInstallPlan(function(plan) {
            if (plan && plan.ok === true && plan.already === true) {
                root.main.refreshStatus();
                return;
            }
            installCoreModal.showPlan(plan || { "ok": false, "code": "error", "error": "" });
        });
    }

    function openTunPermissionDialog() {
        if (!root.main) return;
        root.main.fetchTunPlan(function(plan) {
            if (plan && plan.ok === true && plan.already === true) {
                root.main.refreshStatus();
                return;
            }
            tunPermissionModal.showPlan(plan || { "ok": false, "code": "error", "error": "" });
        });
    }

    function askConfirm(kind, title, message, button, danger) {
        root.pendingCallback = null;
        root.pendingConfirm = kind;
        confirmModal.show(title, message, button, danger === true);
    }

    function askConfirmAction(title, message, button, danger, callback) {
        root.pendingConfirm = "";
        root.pendingCallback = callback;
        confirmModal.show(title, message, button, danger === true);
    }

    function runConfirmed() {
        let callback = root.pendingCallback;
        root.pendingCallback = null;
        if (typeof callback === "function") {
            callback();
            return;
        }
        let kind = root.pendingConfirm;
        root.pendingConfirm = "";
        if (!root.main) return;
        if (kind === "disconnect") root.main.disconnect();
        else if (kind === "restart") root.main.restartTunnel();
        else if (kind === "block_current") root.main.blacklistAddCurrent(null);
        else if (kind === "reset") root.main.resetSettings();
    }

    function consumeNodeSelectRequest() {
        if (!root.active || !root.main) return;
        let seq = Number(root.main.nodeSelectRequestSeq || 0);
        if (seq <= root.handledNodeSelectSeq) return;
        root.handledNodeSelectSeq = seq;
        // The request is a one-shot token: a recreated tab must not reopen the
        // modal for an old request from a previous session.
        let requested = typeof root.main.consumeManualSelectRequest === "function"
            && root.main.consumeManualSelectRequest() === true;
        if (!requested) return;
        if (root.canExec && root.sub && root.sub.configured === true && Number(root.sub.nodes_total || 0) > 0) {
            nodesModal.openModal();
        }
    }

    Component.onCompleted: Qt.callLater(root.consumeNodeSelectRequest)

    Connections {
        target: root.plugin
        ignoreUnknownSignals: true
        function onSettingsChanged() {
            root.settingsTick += 1;
        }
    }

    Connections {
        target: root.main
        ignoreUnknownSignals: true
        function onNodeSelectRequestSeqChanged() {
            Qt.callLater(root.consumeNodeSelectRequest);
        }
    }

    onHasErrorChanged: {
        if (root.hasError && root.contentY !== 0) root.contentY = 0;
    }

    onActiveChanged: {
        if (active && root.plugin && root.plugin.main) {
            root.plugin.main.refreshStatus();
            root.plugin.main.loadNodes();
            if (root.plugin.main.autoUpdateDue(root.plugin.main.status)) {
                root.plugin.main.updateSubscription(true, null);
            }
            Qt.callLater(root.consumeNodeSelectRequest);
        }
    }

    // Permission and setup guidance ------------------------------------------------
    SettingsBlob {
        visible: root.showExecCard
        baseColor: Qt.alpha(ThemeBackend.red, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰅙"
            iconTextColor: ThemeBackend.red
            title: root.tr("setup.permission_exec_title", "Exec permission required")
            description: root.tr("setup.permission_exec_desc", "Allow the exec permission for TunSplitter so the helper can manage sing-box.")
            wrapText: true
        }
    }

    SettingsBlob {
        visible: root.showNetworkCard
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰀪"
            iconTextColor: ThemeBackend.peach
            title: root.tr("setup.permission_network_title", "Network permission required")
            description: root.tr("setup.permission_network_desc", "Allow the network permission to download subscriptions and the IP list from iplist.opencck.org.")
            wrapText: true
        }
    }

    SettingsBlob {
        visible: root.showCoreCard
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰏗"
            iconTextColor: ThemeBackend.peach
            title: root.tr("setup.core_title", "sing-box is not installed")
            description: root.tr("setup.core_desc", "TunSplitter uses the sing-box core. Press Install to prepare the package-manager command, or install version 1.11 or newer yourself, then press Recheck.")
            wrapText: true
            RowLayout {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                spacing: root.s(8)
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.main && !root.main.installingCore
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("setup.install", "Install")
                    buttonIcon: "󰇚"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                    onClicked: root.openInstallDialog()
                }
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    buttonText: root.tr("setup.recheck", "Recheck")
                    buttonIcon: "󰑐"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: if (root.main) root.main.refreshStatus()
                }
            }
        }
    }

    SettingsBlob {
        visible: root.showTunCard
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰌾"
            iconTextColor: ThemeBackend.peach
            title: root.tr("setup.tun_title", "TUN permission required")
            description: {
                let template = root.tr("setup.tun_desc",
                    "Whole PC and Selected IPs modes need network capabilities. Press Grant permissions to prepare this command, or run it once in a terminal, then press Recheck:\n{command}\nLocal proxy only works without it.");
                let text = root.replace(template, "command", root.core && root.core.cap_command ? root.core.cap_command : "");
                if (root.modeValue === "proxy") {
                    text += "\n" + root.tr("setup.tun_proxy_hint", "Local proxy only is on. After granting permissions, press Use TUN or turn off Local proxy only in Routing to use TUN.");
                }
                return text;
            }
            wrapText: true
            RowLayout {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                spacing: root.s(8)
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.main && !root.main.grantingTun
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("setup.grant_tun", "Grant permissions")
                    buttonIcon: "󰌾"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                    onClicked: root.openTunPermissionDialog()
                }
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    buttonText: root.tr("setup.recheck", "Recheck")
                    buttonIcon: "󰑐"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: if (root.main) root.main.refreshStatus()
                }
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    buttonText: root.modeValue === "proxy"
                        ? root.tr("setup.use_tun", "Use TUN")
                        : root.tr("setup.use_proxy", "Use local proxy")
                    buttonIcon: "󰖟"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: if (root.plugin) root.plugin.setSetting("mode", root.modeValue === "proxy" ? "selective" : "proxy")
                }
            }
        }
    }

    // Status header ----------------------------------------------------------------
    SettingsBlob {
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰖂"
            title: root.tr("header.title", "TunSplitter")
            description: root.statusText
            wrapText: true
            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                implicitHeight: root.s(34)
                horizontalPadding: root.s(16)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.canExec && !root.anyBusy
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.connected || root.phase === "stopping"
                    ? root.tr("header.disconnect", "Disconnect")
                    : (root.phase === "connecting" || root.phase === "reconnecting" || (root.main && root.main.connecting)
                        ? root.tr("header.connecting", "Connecting...")
                        : root.tr("header.connect", "Connect"))
                buttonIcon: root.connected || root.phase === "stopping" ? "󰈂" : (root.phase === "connecting" || root.phase === "reconnecting" || (root.main && root.main.connecting) ? "󰔟" : "󰐊")
                iconFontSize: root.s(15)
                textFontSize: root.s(12)
                accentColor: root.connected || root.phase === "stopping" ? ThemeBackend.surface1 : ThemeBackend.mauve
                textColor: root.connected || root.phase === "stopping" ? ThemeBackend.text : (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust)
                onClicked: {
                    if (!root.main) return;
                    if (root.connected || root.phase === "stopping") {
                        root.askConfirm("disconnect",
                            root.tr("confirm.disconnect_title", "Disconnect TunSplitter?"),
                            root.tr("confirm.disconnect_message", "The tunnel will be stopped and all traffic will go directly again."),
                            root.tr("confirm.disconnect_button", "Disconnect"), false);
                    } else if (root.phase !== "connecting" && root.phase !== "reconnecting") {
                        root.main.connect(false);
                    }
                }
            }
        }
    }

    // Error, warning and success rows ------------------------------------------------
    SettingsBlob {
        visible: root.hasError
        baseColor: Qt.alpha(ThemeBackend.red, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰅙"
            iconTextColor: ThemeBackend.red
            title: root.tr("error.card_title", "Action failed")
            description: root.main ? root.formatError(root.main.lastErrorCode, root.main.lastError) : ""
            wrapText: true
            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                implicitHeight: root.s(30)
                horizontalPadding: root.s(10)
                cornerRadius: ThemeBackend.borderRadius
                buttonText: root.tr("common.dismiss", "Dismiss")
                textFontSize: root.s(11)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: if (root.main) root.main.clearMessages()
            }
        }
    }

    SettingsBlob {
        visible: root.hasWarning && !root.hasError
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰀪"
            iconTextColor: ThemeBackend.peach
            title: root.tr("warning.card_title", "Note")
            description: root.main ? root.warningText(root.main.lastWarningCode) : ""
            wrapText: true
            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                implicitHeight: root.s(30)
                horizontalPadding: root.s(10)
                cornerRadius: ThemeBackend.borderRadius
                buttonText: root.tr("common.dismiss", "Dismiss")
                textFontSize: root.s(11)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: if (root.main) root.main.clearMessages()
            }
        }
    }

    SettingsBlob {
        visible: root.hasNotice && !root.hasError
        baseColor: Qt.alpha(ThemeBackend.green, 0.10)
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰄬"
            iconTextColor: ThemeBackend.green
            title: root.tr("notice.card_title", "Done")
            description: root.main ? root.noticeText(root.main.lastNoticeCode) : ""
            wrapText: true
            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                implicitHeight: root.s(30)
                horizontalPadding: root.s(10)
                cornerRadius: ThemeBackend.borderRadius
                buttonText: root.tr("common.dismiss", "Dismiss")
                textFontSize: root.s(11)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: if (root.main) root.main.clearMessages()
            }
        }
    }

    // Subscriptions ------------------------------------------------------------------
    SettingsBlob {
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰇚"
            title: root.tr("subscription.title", "Subscriptions")
            description: root.subscriptionSummary
            wrapText: true
            bottomSpacing: root.s(2)
            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                visible: root.sub && root.sub.configured === true
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.canExec && root.canNetwork && !root.main.updatingSub && !root.scanningActive && !root.main.addingSub
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.main && root.main.updatingSub
                    ? root.tr("subscription.updating", "Updating...")
                    : root.tr("subscription.update", "Update all")
                buttonIcon: root.main && root.main.updatingSub ? "󰔟" : "󰑐"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: if (root.main) root.main.updateSubscription(false, null)
            }

            bottomContent: SubscriptionsEditor {
                tab: root
                plugin: root.plugin
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰑓"
            title: root.tr("subscription.auto_update_title", "Auto-update subscriptions")
            description: root.tr("subscription.auto_update_desc", "Refresh every subscription when the shell starts or this tab opens, if the interval has passed.")
            wrapText: true
            PluginSwitch {
                settingKey: "auto_update"
                defaultValue: false
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.setting("auto_update", false) === true
            icon: "󰔚"
            title: root.tr("subscription.interval_title", "Update interval")
            description: root.tr("subscription.interval_desc", "How often auto-update may refresh subscriptions.")
            PluginDropdown {
                settingKey: "auto_update_hours"
                values: [1, 3, 6, 12, 24]
                options: [
                    root.tr("subscription.interval_1", "Every hour"),
                    root.tr("subscription.interval_3", "Every 3 hours"),
                    root.tr("subscription.interval_6", "Every 6 hours"),
                    root.tr("subscription.interval_12", "Every 12 hours"),
                    root.tr("subscription.interval_24", "Every 24 hours")
                ]
                defaultValue: 12
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰐊"
            title: root.tr("advanced.connect_on_login_title", "Connect on login")
            description: root.tr("advanced.connect_on_login_desc", "Start the tunnel when Serpantinum starts.")
            wrapText: true
            PluginSwitch {
                settingKey: "connect_on_login"
                defaultValue: false
            }
        }
    }

    // Servers and nodes --------------------------------------------------------------
    SettingsBlob {
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒄"
            title: root.activeNode && root.activeNode.name ? String(root.activeNode.name) : root.tr("nodes.none", "No node selected")
            description: root.nodeDescription()
            wrapText: true
            RowLayout {
                spacing: root.s(8)
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.sub && root.sub.nodes_total > 0
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("nodes.choose", "Choose")
                    buttonIcon: "󰒄"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                    onClicked: nodesModal.openModal()
                }
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.sub && root.sub.nodes_filtered > 0 && !root.scanningActive
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.scanningActive
                        ? root.tr("nodes.scanning", "Scanning...")
                        : root.tr("nodes.scan", "Scan ping")
                    buttonIcon: root.scanningActive ? "󰔟" : "󰓅"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: root.startScan(false)
                }
                ClickButton {
                    visible: root.connected
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: !root.scanningActive && root.sub && root.sub.nodes_available > 1
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("nodes.next", "Next")
                    buttonIcon: "󰄼"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: if (root.main) root.main.nextNode(null)
                }
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰈲"
            title: root.tr("nodes.include_title", "Include keywords")
            description: root.tr("nodes.include_desc", "Keep only nodes whose name contains any of these phrases.")
            wrapText: true
            bottomSpacing: root.s(2)
            KeywordInput {
                tab: root
                plugin: root.plugin
                settingKey: "include_keywords"
                placeholder: root.tr("nodes.include_placeholder", "e.g. DE, NL")
            }
            bottomContent: KeywordChips {
                tab: root
                plugin: root.plugin
                settingKey: "include_keywords"
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰈳"
            title: root.tr("nodes.exclude_title", "Exclude keywords")
            description: root.tr("nodes.exclude_desc", "Skip nodes whose name contains any of these phrases.")
            wrapText: true
            bottomSpacing: root.s(2)
            KeywordInput {
                tab: root
                plugin: root.plugin
                settingKey: "exclude_keywords"
                placeholder: root.tr("nodes.exclude_placeholder", "e.g. LTE, Relay, Slow")
            }
            bottomContent: KeywordChips {
                tab: root
                plugin: root.plugin
                settingKey: "exclude_keywords"
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒅"
            title: root.tr("nodes.auto_select_title", "Auto-select best")
            description: root.tr("nodes.auto_select_desc", "After a subscription update, test latency and traffic and pick the fastest working node.")
            wrapText: true
            PluginSwitch {
                settingKey: "auto_select"
                defaultValue: true
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰑓"
            title: root.tr("nodes.auto_failover_title", "Auto-failover")
            description: root.tr("nodes.auto_failover_desc", "Switch to another node when the active node fails health checks.")
            wrapText: true
            PluginSwitch {
                settingKey: "auto_failover"
                defaultValue: true
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰔚"
            title: root.tr("nodes.interval_title", "Health check interval")
            description: root.tr("nodes.interval_desc", "How often the active node is checked while connected.")
            wrapText: true
            PluginDropdown {
                settingKey: "check_interval"
                values: [10, 15, 30, 60]
                options: [
                    root.replace(root.tr("nodes.seconds", "{n} seconds"), "n", 10),
                    root.replace(root.tr("nodes.seconds", "{n} seconds"), "n", 15),
                    root.replace(root.tr("nodes.seconds", "{n} seconds"), "n", 30),
                    root.replace(root.tr("nodes.seconds", "{n} seconds"), "n", 60)
                ]
                defaultValue: 30
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰙨"
            title: root.tr("nodes.failures_title", "Failures before switching")
            description: root.tr("nodes.failures_desc", "Consecutive failed checks before failover switches the node.")
            wrapText: true
            PluginDropdown {
                settingKey: "failures_before_switch"
                values: [2, 3, 5]
                options: [
                    root.tr("nodes.checks_2", "2 checks"),
                    root.tr("nodes.checks_3", "3 checks"),
                    root.tr("nodes.checks_5", "5 checks")
                ]
                defaultValue: 2
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰅚"
            title: root.tr("nodes.auto_blacklist_title", "Block failed nodes")
            description: root.tr("nodes.auto_blacklist_desc", "Add nodes that fail traffic tests during auto-selection or failover to the blacklist.")
            wrapText: true
            PluginSwitch {
                settingKey: "auto_blacklist"
                defaultValue: true
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰈳"
            title: root.tr("nodes.blacklist_title", "Blacklist")
            description: root.blacklistSummary
            wrapText: true
            ClickButton {
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.canExec
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.tr("nodes.manage", "Manage")
                buttonIcon: "󰒓"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: blacklistModal.openModal()
            }
        }
    }

    // Routing ------------------------------------------------------------------------
    SettingsBlob {
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰖟"
            title: root.tr("routing.whole_pc_title", "Proxy whole PC")
            PluginSwitch {
                id: wholePcSwitch
                checked: root.modeValue === "full"
                accentColor: ThemeBackend.mauve
                baseColor: ThemeBackend.surface1
                handleColor: ThemeBackend.crust
                handleOffColor: ThemeBackend.text
                onToggled: function(value) {
                    if (root.plugin) {
                        let next = value ? "full" : "selective";
                        if (root.plugin.setting("mode", "selective") !== next) root.plugin.setSetting("mode", next);
                    }
                    wholePcSwitch.checked = Qt.binding(function() { return root.modeValue === "full"; });
                }
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒋"
            title: root.tr("routing.local_proxy_title", "Local proxy only (no TUN)")
            description: root.modeValue === "proxy"
                ? root.replace(root.tr("routing.local_proxy_desc_on", "SOCKS/HTTP proxy on 127.0.0.1:{port}. No TUN interface or extra permissions. Turn off to return to Selected IPs (TUN)."), "port", root.setting("proxy_port", 2080))
                : root.replace(root.tr("routing.local_proxy_desc_off", "Local SOCKS/HTTP proxy on 127.0.0.1:{port} without routing system traffic. Turn off the switch to return to Selected IPs (TUN) mode."), "port", root.setting("proxy_port", 2080))
            wrapText: true
            PluginSwitch {
                id: localProxySwitch
                checked: root.modeValue === "proxy"
                accentColor: ThemeBackend.mauve
                baseColor: ThemeBackend.surface1
                handleColor: ThemeBackend.crust
                handleOffColor: ThemeBackend.text
                onToggled: function(value) {
                    if (root.plugin) {
                        let next = value ? "proxy" : "selective";
                        if (root.plugin.setting("mode", "selective") !== next) root.plugin.setSetting("mode", next);
                    }
                    localProxySwitch.checked = Qt.binding(function() { return root.modeValue === "proxy"; });
                }
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒃"
            title: root.tr("routing.iplist_title", "IP list")
            description: root.iplistSummary
            wrapText: true
            RowLayout {
                spacing: root.s(8)
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.ipdbInfo && root.ipdbInfo.available === true
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("routing.choose_ips", "Choose IPs")
                    buttonIcon: "󰒃"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                    onClicked: ipListModal.openModal()
                }
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.canNetwork && !(root.main && root.main.updatingIpdb)
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.main && root.main.updatingIpdb
                        ? root.tr("routing.updating", "Updating...")
                        : root.tr("routing.update", "Update")
                    buttonIcon: root.main && root.main.updatingIpdb ? "󰔟" : "󰑐"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: if (root.main) root.main.updateIpdb(null, false)
                }
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒄"
            title: root.tr("routing.bypass_lan_title", "Bypass local networks")
            description: root.tr("routing.bypass_lan_desc", "Keep LAN, private networks and the VPN server itself outside the tunnel.")
            wrapText: true
            PluginSwitch {
                settingKey: "bypass_lan"
                defaultValue: true
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.modeValue !== "proxy"
            icon: "󰲝"
            title: root.tr("routing.ipv6_title", "IPv6")
            description: root.tr("routing.ipv6_desc", "Block IPv6 to prevent leaks in Whole PC mode. Off routes IPv4 only.")
            wrapText: true
            PluginDropdown {
                settingKey: "ipv6"
                values: ["off", "block"]
                options: [
                    root.tr("routing.ipv6_off", "Off (IPv4 only)"),
                    root.tr("routing.ipv6_block", "Block IPv6")
                ]
                defaultValue: "off"
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.modeValue !== "proxy"
            icon: "󰖩"
            title: root.tr("routing.tun_interface_title", "TUN interface")
            description: root.tr("routing.tun_interface_desc", "Network interface name used for TUN mode.")
            wrapText: true
            PluginInput {
                Layout.preferredWidth: root.s(160)
                settingKey: "tun_interface"
                defaultValue: "tun0"
                placeholderText: "tun0"
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.modeValue !== "proxy"
            icon: "󰒍"
            title: root.tr("routing.tun_stack_title", "TUN stack")
            description: root.tr("routing.tun_stack_desc", "sing-box TUN stack: Mixed, System or GVisor.")
            wrapText: true
            PluginDropdown {
                settingKey: "tun_stack"
                values: ["mixed", "system", "gvisor"]
                options: [
                    root.tr("routing.tun_stack_mixed", "Mixed"),
                    root.tr("routing.tun_stack_system", "System"),
                    root.tr("routing.tun_stack_gvisor", "GVisor")
                ]
                defaultValue: "mixed"
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.modeValue !== "proxy"
            icon: "󰌾"
            title: root.tr("routing.strict_route_title", "Strict route")
            description: root.tr("routing.strict_route_desc", "Helps prevent traffic leaks in Whole PC mode.")
            wrapText: true
            PluginSwitch {
                settingKey: "strict_route"
                defaultValue: false
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰌷"
            title: root.tr("routing.port_title", "Local proxy port")
            description: root.tr("routing.port_desc", "SOCKS/HTTP port on 127.0.0.1 used for local proxy mode and connection checks.")
            wrapText: true
            PluginNumber {
                settingKey: "proxy_port"
                from: 1024
                to: 65535
                stepSize: 1
                defaultValue: 2080
            }
        }
    }

    // Service ------------------------------------------------------------------------
    SettingsBlob {
        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰒓"
            title: root.core && root.core.installed ? ("sing-box " + String(root.core.version || "")) : root.tr("service.core_not_installed", "sing-box is not installed")
            description: root.coreDescription
            wrapText: true
            ClickButton {
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.canExec
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.tr("service.diagnostics", "Diagnostics")
                buttonIcon: "󰋽"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: diagnosticsModal.openModal()
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰌐"
            title: root.tr("service.logs_title", "Logs")
            description: root.tr("service.logs_desc", "Recent helper and sing-box output with secrets removed.")
            wrapText: true
            ClickButton {
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.canExec
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.tr("service.show_logs", "Show logs")
                buttonIcon: "󰌐"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: logsModal.openModal()
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰖟"
            title: root.tr("service.check_title", "Check connection")
            description: root.tr("service.check_desc", "Test the configured websites through the active tunnel.")
            wrapText: true
            ClickButton {
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.connected && root.canExec
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.tr("service.check", "Check")
                buttonIcon: "󰄬"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: checkModal.openModal()
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰑐"
            title: root.tr("service.restart_title", "Restart core")
            description: root.tr("service.restart_desc", "Restart sing-box and reload the configuration.")
            wrapText: true
            ClickButton {
                implicitHeight: root.s(32)
                horizontalPadding: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.connected && root.canExec && !root.main.restarting
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.main && root.main.restarting
                    ? root.tr("service.restarting", "Restarting...")
                    : root.tr("service.restart", "Restart")
                buttonIcon: "󰑐"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: root.askConfirm("restart",
                    root.tr("confirm.restart_title", "Restart core?"),
                    root.tr("confirm.restart_message", "sing-box will be restarted and the tunnel will briefly reconnect."),
                    root.tr("confirm.restart_button", "Restart"), false)
            }
        }
    }

    // Advanced -----------------------------------------------------------------------
    SettingsGroup {
        rootObj: root.effectiveRootObj
        settingId: "tunnel_advanced"
        searchKeywords: "tunnel advanced log ping urls core login reset"
        icon: "󰒓"
        title: root.tr("advanced.title", "Advanced")
        description: root.tr("advanced.desc", "Logging, probing and service options")
        expanded: root.advancedOpen

        ClickButton {
            implicitHeight: root.s(32)
            horizontalPadding: root.s(12)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: root.advancedOpen ? root.tr("advanced.hide", "Hide") : root.tr("advanced.show", "Show")
            buttonIcon: root.advancedOpen ? "󰁝" : "󰁅"
            iconFontSize: root.s(14)
            textFontSize: root.s(12)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            onClicked: root.advancedOpen = !root.advancedOpen
        }

        subSettings: [
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰌐"
                title: root.tr("advanced.log_level_title", "Log level")
                description: root.tr("advanced.log_level_desc", "sing-box log verbosity. Warning keeps logs small.")
                wrapText: true
                PluginDropdown {
                    settingKey: "log_level"
                    values: ["error", "warn", "info", "debug"]
                    options: [
                        root.tr("advanced.log_error", "Error"),
                        root.tr("advanced.log_warn", "Warning"),
                        root.tr("advanced.log_info", "Info"),
                        root.tr("advanced.log_debug", "Debug")
                    ]
                    defaultValue: "warn"
                }
            },
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰓅"
                title: root.tr("advanced.ping_timeout_title", "Ping timeout")
                description: root.tr("advanced.ping_timeout_desc", "Timeout for one node latency probe.")
                wrapText: true
                PluginNumber {
                    settingKey: "ping_timeout_ms"
                    from: 300
                    to: 10000
                    stepSize: 100
                    suffix: " ms"
                    defaultValue: 1500
                }
            },
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰓅"
                title: root.tr("advanced.concurrency_title", "Ping concurrency")
                description: root.tr("advanced.concurrency_desc", "Number of nodes probed at the same time.")
                wrapText: true
                PluginNumber {
                    settingKey: "ping_concurrency"
                    from: 1
                    to: 64
                    stepSize: 1
                    defaultValue: 16
                }
            },
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰖟"
                title: root.tr("advanced.test_urls_title", "Test URLs")
                description: root.tr("advanced.test_urls_desc", "Comma-separated URLs used by connection checks and failover probes.")
                wrapText: true
                PluginInput {
                    Layout.preferredWidth: root.s(340)
                    settingKey: "test_urls_text"
                    defaultValue: "https://x.com, https://discord.com, https://www.google.com"
                    placeholderText: "https://x.com, https://discord.com"
                }
            },
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰒓"
                title: root.tr("advanced.core_path_title", "Core binary")
                description: root.tr("advanced.core_path_desc", "Command name or full path to sing-box. Leave empty to detect it from PATH.")
                wrapText: true
                PluginInput {
                    Layout.preferredWidth: root.s(260)
                    settingKey: "core_path"
                    defaultValue: ""
                    placeholderText: root.tr("advanced.core_path_placeholder", "Auto-detect (sing-box)")
                }
            },
            SettingsRow {
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰗼"
                title: root.tr("advanced.reset_title", "Reset settings")
                description: root.tr("advanced.reset_desc", "Restore all TunSplitter options to their defaults. Saved subscription and IP list stay.")
                wrapText: true
                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    buttonText: root.tr("advanced.reset", "Reset")
                    buttonIcon: "󰗼"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: root.askConfirm("reset",
                        root.tr("confirm.reset_title", "Reset settings?"),
                        root.tr("confirm.reset_message", "All TunSplitter options will be restored to defaults. The saved subscription and cached IP list stay."),
                        root.tr("confirm.reset_button", "Reset"), true)
                }
            }
        ]
    }

    IpListModal {
        id: ipListModal
        tab: root
        plugin: root.plugin
    }

    NodesModal {
        id: nodesModal
        tab: root
        plugin: root.plugin
    }

    BlacklistModal {
        id: blacklistModal
        tab: root
        plugin: root.plugin
    }

    CheckModal {
        id: checkModal
        tab: root
        plugin: root.plugin
    }

    DiagnosticsModal {
        id: diagnosticsModal
        tab: root
        plugin: root.plugin
    }

    LogsModal {
        id: logsModal
        tab: root
        plugin: root.plugin
    }

    InstallCoreModal {
        id: installCoreModal
        tab: root
        plugin: root.plugin
    }

    TunPermissionModal {
        id: tunPermissionModal
        tab: root
        plugin: root.plugin
    }

    ConfirmModal {
        id: confirmModal
        tab: root
        plugin: root.plugin
        onConfirmed: root.runConfirmed()
    }
}
