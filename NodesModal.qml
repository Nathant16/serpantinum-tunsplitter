import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import qs
import qs.reusables

GuideModal {
    id: modal

    property var tab: null
    property var plugin: null
    property var main: modal.tab ? modal.tab.main : null
    property string searchText: ""
    property int sortMode: 0
    property bool showAll: false
    property string selectedId: ""
    property string verifyState: "idle"
    property string verifyErrorCode: ""
    property string verifyDetail: ""

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    title: modal.t("nodesmodal.title", "Choose node")
    preferredWidth: s(660)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(12)
    showCloseButton: false

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).replace("{" + key + "}", String(value));
    }

    function nodes() {
        return modal.main && modal.main.nodesData && modal.main.nodesData.nodes ? modal.main.nodesData.nodes : [];
    }

    function findNode(id) {
        let list = modal.nodes();
        for (let i = 0; i < list.length; i++) {
            if (list[i].id === id) return list[i];
        }
        return null;
    }

    function openModal() {
        modal.searchText = "";
        searchInput.text = "";
        modal.sortMode = 0;
        modal.showAll = false;
        modal.verifyState = "idle";
        modal.verifyErrorCode = "";
        modal.verifyDetail = "";
        let active = modal.tab ? modal.tab.activeNode : null;
        modal.selectedId = active && active.id ? String(active.id) : "";
        modal.open();
        if (modal.main) {
            modal.main.loadNodes(function() {
                Qt.callLater(function() { modal.scrollToSelected(); });
            });
        }
    }

    function scrollToSelected() {
        if (modal.selectedId === "") return;
        let list = modal.itemModel;
        for (let i = 0; i < list.length; i++) {
            if (String(list[i].id) === modal.selectedId) {
                nodeList.positionViewAtIndex(i, ListView.Center);
                return;
            }
        }
    }

    onClosed: {
        modal.verifyState = "idle";
        modal.verifyErrorCode = "";
        modal.verifyDetail = "";
    }

    function protocolBadge(node) {
        let protocol = node && node.protocol ? String(node.protocol) : "";
        return protocol === "Hysteria2" ? "HY2" : protocol;
    }

    function pingText(node) {
        if (!node) return "";
        if (node.http_rtt_ms !== null && node.http_rtt_ms !== undefined && !modal.main.verifyingNode) {
            if (node.ping_ms !== null && node.ping_ms !== undefined) return Math.round(Number(node.ping_ms)) + " ms";
            return Math.round(Number(node.http_rtt_ms)) + " ms";
        }
        if (node.ping_ms !== null && node.ping_ms !== undefined) return Math.round(Number(node.ping_ms)) + " ms";
        return "—";
    }

    readonly property var selectedNode: modal.findNode(modal.selectedId)
    readonly property bool selectedBlocked: modal.selectedNode ? modal.selectedNode.is_bl === true : false
    readonly property bool scanBusy: modal.main ? (modal.main.scanning || modal.main.selectingBest) : false
    readonly property var currentScan: modal.main && modal.main.scanState ? modal.main.scanState : ({})

    readonly property var itemModel: {
        let items = modal.nodes().slice();
        let query = modal.searchText.trim().toLowerCase();
        let out = [];
        for (let i = 0; i < items.length; i++) {
            let node = items[i];
            if (!modal.showAll && node.is_filtered !== true) continue;
            if (query !== "") {
                let haystack = (String(node.name || "") + " " + String(node.server || "") + " " + String(node.protocol || "")).toLowerCase();
                if (haystack.indexOf(query) === -1) continue;
            }
            out.push(node);
        }
        if (modal.sortMode === 1) {
            out.sort(function(a, b) {
                let ap = a.ping_ms === null || a.ping_ms === undefined ? 999999 : Number(a.ping_ms);
                let bp = b.ping_ms === null || b.ping_ms === undefined ? 999999 : Number(b.ping_ms);
                return ap - bp;
            });
        } else if (modal.sortMode === 2) {
            out.sort(function(a, b) {
                let p = String(a.protocol || "").localeCompare(String(b.protocol || ""));
                if (p !== 0) return p;
                return String(a.name || "").localeCompare(String(b.name || ""));
            });
        } else if (modal.sortMode === 3) {
            out.sort(function(a, b) { return String(a.name || "").localeCompare(String(b.name || "")); });
        }
        return out;
    }

    readonly property string countText: {
        let shown = modal.itemModel.length;
        let total = modal.nodes().length;
        return modal.replace(modal.t("nodesmodal.count", "Showing {shown} of {total} nodes"), "shown", shown).replace("{total}", String(total));
    }

    readonly property string scanText: {
        let state = modal.currentScan || {};
        if (modal.main && modal.main.selectingBest) {
            let current = state.current ? String(state.current) : "";
            let base = modal.replace(modal.t("nodesmodal.verifying_best", "Testing traffic {done}/{total}"),
                "done", Number(state.done || 0)).replace("{total}", String(Math.max(1, Number(state.total || 1))));
            return current !== "" ? base + "  •  " + current : base;
        }
        if (modal.main && modal.main.scanning) {
            return modal.replace(modal.t("nodesmodal.scanning", "Scanning latency {done}/{total}"), "done", Number(state.done || 0)).replace("{total}", String(Number(state.total || 0)));
        }
        if (state && state.kind === "ping" && state.phase === "done") {
            return modal.replace(modal.t("nodesmodal.scan_done", "Last scan: {ok} of {total} nodes responded"), "ok", Number(state.ok || 0)).replace("{total}", String(Number(state.total || 0)));
        }
        if (state && state.kind === "ping" && state.phase === "cancelled") {
            return modal.t("nodesmodal.scan_cancelled", "The scan was cancelled.");
        }
        return "";
    }

    function selectRow(node) {
        if (!node) return;
        modal.selectedId = String(node.id);
        modal.verifyState = "idle";
        modal.verifyErrorCode = "";
        modal.verifyDetail = "";
    }

    function activateSelected() {
        let node = modal.selectedNode;
        if (!node) return;
        modal.verifyState = "activating";
        if (modal.main) {
            modal.main.activateNode(node.id, function(result) {
                if (result && result.ok === true) {
                    modal.close();
                } else {
                    modal.verifyState = "error";
                    modal.verifyErrorCode = result && result.code ? String(result.code) : "error";
                    modal.verifyDetail = result && result.error ? String(result.error) : "";
                }
            });
        }
    }

    function useSelected(force) {
        let node = modal.selectedNode;
        if (!node || node.is_bl === true) return;
        if (force === true) {
            modal.activateSelected();
            return;
        }
        modal.verifyState = "verifying";
        modal.verifyErrorCode = "";
        modal.verifyDetail = "";
        if (modal.main) {
            modal.main.verifyNode(node.id, function(result) {
                if (result && result.ok === true && result.passed === true) {
                    modal.activateSelected();
                } else if (result && result.ok === true) {
                    modal.verifyState = "failed";
                    modal.verifyErrorCode = "traffic_check_failed";
                    modal.verifyDetail = result.error ? String(result.error) : "";
                } else {
                    modal.verifyState = "error";
                    modal.verifyErrorCode = result && result.code ? String(result.code) : "verify_failed";
                    modal.verifyDetail = result && result.error ? String(result.error) : "";
                }
            });
        }
    }

    function verifyMessage() {
        let code = modal.verifyErrorCode;
        if (code === "") return "";
        if (modal.verifyState === "failed") {
            return modal.t("nodesmodal.verify_failed", "The traffic test did not pass. You can pick another node or use this one anyway.");
        }
        let msg = modal.t("error." + code, "");
        if (msg === "") msg = modal.verifyDetail !== "" ? modal.verifyDetail : code;
        else if (modal.verifyDetail !== "" && (code === "core_start_failed" || code === "config_invalid"
                || code === "internal_error" || code === "helper_failed")) {
            msg = msg + "\n" + modal.verifyDetail;
        }
        return msg;
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Input {
            id: searchInput
            Layout.fillWidth: true
            implicitHeight: modal.s(34)
            text: modal.searchText
            placeholderText: modal.t("nodesmodal.search_placeholder", "Search nodes…")
            leadingIcon: "󰍉"
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
            textColor: ThemeBackend.text
            subTextColor: ThemeBackend.subtext0
            fontPixelSize: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            onTextEdited: function(value) { modal.searchText = value; }
        }

        Dropdown {
            id: sortDropdown
            Layout.preferredWidth: modal.s(160)
            implicitHeight: modal.s(34)
            options: [
                modal.t("nodesmodal.sort_default", "Default order"),
                modal.t("nodesmodal.sort_ping", "Lowest latency"),
                modal.t("nodesmodal.sort_protocol", "Protocol"),
                modal.t("nodesmodal.sort_name", "Name")
            ]
            currentIndex: modal.sortMode
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            hoverColor: ThemeBackend.surface2
            dropdownColor: ThemeBackend.surface1
            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
            textColor: ThemeBackend.text
            activeTextColor: ThemeBackend.crust
            fontPixelSize: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            onValueChanged: function(index) {
                if (index >= 0) modal.sortMode = index;
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Text {
            Layout.fillWidth: true
            text: modal.countText
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(11)
            elide: Text.ElideRight
        }

        Checkbox {
            id: showAllCheck
            text: modal.t("nodesmodal.show_all", "Show filtered and blocked")
            checked: modal.showAll
            textFontSize: modal.s(11)
            textColor: ThemeBackend.subtext0
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            hoverColor: ThemeBackend.surface2
            checkColor: ThemeBackend.crust
            size: modal.s(18)
            onToggled: function(value) {
                modal.showAll = value;
                showAllCheck.checked = Qt.binding(function() { return modal.showAll; });
            }
        }
    }

    // Scan controls and progress
    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        ColumnLayout {
            Layout.fillWidth: true
            spacing: modal.s(4)

            Text {
                Layout.fillWidth: true
                visible: modal.scanText !== ""
                text: modal.scanText
                textFormat: Text.PlainText
                color: modal.scanBusy ? ThemeBackend.peach : ThemeBackend.subtext0
                font.family: ThemeBackend.fontFamily
                font.pixelSize: modal.s(11)
                elide: Text.ElideRight
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: modal.s(3)
                radius: modal.s(1.5)
                color: ThemeBackend.surface1
                visible: modal.scanBusy
                clip: true

                Rectangle {
                    height: parent.height
                    radius: parent.radius
                    color: ThemeBackend.mauve
                    width: {
                        let state = modal.currentScan || {};
                        let total = Number(state.total || 0);
                        let done = Number(state.done || 0);
                        if (total <= 0) return 0;
                        return parent.width * Math.max(0, Math.min(1, done / total));
                    }
                    Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                }
            }
        }

        ClickButton {
            implicitHeight: modal.s(32)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && !modal.scanBusy
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.t("nodes.scan", "Scan ping")
            buttonIcon: "󰓅"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            onClicked: if (modal.main) modal.main.runScan(false, null)
        }

        ClickButton {
            visible: modal.scanBusy
            implicitHeight: modal.s(32)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("common.cancel", "Cancel")
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.surface0
            textColor: ThemeBackend.text
            onClicked: if (modal.main) modal.main.cancelScan()
        }
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(322)

        ListView {
            id: nodeList
            anchors.fill: parent
            clip: true
            spacing: modal.s(3)
            model: modal.itemModel
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            delegate: Item {
                id: nodeRow
                required property var modelData
                width: nodeList.width
                height: modal.s(44)

                readonly property bool selected: modal.selectedId === String(nodeRow.modelData.id)
                readonly property bool blocked: nodeRow.modelData.is_bl === true

                Rectangle {
                    anchors.fill: parent
                    radius: ThemeBackend.borderRadius
                    color: nodeRow.selected
                        ? Qt.alpha(ThemeBackend.mauve, 0.20)
                        : (rowHover.hovered ? Qt.alpha(ThemeBackend.surface1, 0.45) : "transparent")
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: modal.s(12)
                    anchors.rightMargin: modal.s(12)
                    spacing: modal.s(10)

                    Text {
                        Layout.preferredWidth: modal.s(44)
                        text: modal.protocolBadge(nodeRow.modelData)
                        textFormat: Text.PlainText
                        color: nodeRow.modelData.protocol === "Hysteria2" ? ThemeBackend.sapphire : ThemeBackend.mauve
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(10)
                        font.bold: true
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: modal.s(1)

                        Text {
                            Layout.fillWidth: true
                            text: String(nodeRow.modelData.name || "")
                            textFormat: Text.PlainText
                            color: nodeRow.blocked ? ThemeBackend.subtext0 : ThemeBackend.text
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: modal.s(12)
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: String(nodeRow.modelData.server || "") + ":" + String(nodeRow.modelData.port || "")
                            textFormat: Text.PlainText
                            color: ThemeBackend.subtext0
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: modal.s(10)
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        visible: nodeRow.modelData.is_active === true && !nodeRow.blocked
                        text: modal.t("nodesmodal.active", "Active")
                        textFormat: Text.PlainText
                        color: ThemeBackend.green
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(10)
                        font.bold: true
                    }

                    Text {
                        visible: nodeRow.blocked
                        text: modal.t("nodesmodal.blocked", "Blocked")
                        textFormat: Text.PlainText
                        color: ThemeBackend.red
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(10)
                        font.bold: true
                    }

                    Text {
                        visible: nodeRow.modelData.is_filtered !== true
                        text: modal.t("nodesmodal.filtered", "Filtered")
                        textFormat: Text.PlainText
                        color: ThemeBackend.subtext0
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(10)
                    }

                    Text {
                        Layout.preferredWidth: modal.s(62)
                        horizontalAlignment: Text.AlignRight
                        text: modal.pingText(nodeRow.modelData)
                        textFormat: Text.PlainText
                        color: (nodeRow.modelData.ping_ms === null && !(nodeRow.modelData.http_rtt_ms !== null && nodeRow.modelData.http_rtt_ms !== undefined))
                            ? ThemeBackend.subtext0
                            : ThemeBackend.text
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(11)
                    }
                }

                HoverHandler {
                    id: rowHover
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton
                    onClicked: modal.selectRow(nodeRow.modelData)
                }
            }
        }

        Text {
            anchors.centerIn: parent
            visible: modal.itemModel.length === 0
            text: modal.nodes().length === 0
                ? modal.t("nodesmodal.empty", "No nodes loaded. Update the subscription first.")
                : modal.t("nodesmodal.no_results", "No nodes match the search.")
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            width: parent.width - modal.s(40)
            horizontalAlignment: Text.AlignHCenter
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }
    }

    // Feedback line
    Text {
        Layout.fillWidth: true
        visible: modal.verifyState !== "idle"
        text: {
            if (modal.verifyState === "verifying") return modal.t("nodesmodal.testing", "Testing traffic through the selected node…");
            if (modal.verifyState === "activating") return modal.t("nodesmodal.activating", "Applying the node…");
            return modal.verifyMessage();
        }
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: (modal.verifyState === "failed" || modal.verifyState === "error") ? ThemeBackend.red : ThemeBackend.peach
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    Text {
        Layout.fillWidth: true
        visible: modal.selectedBlocked && modal.verifyState === "idle"
        text: modal.t("nodesmodal.blocked_hint", "This node is blocked. Remove it from the blacklist first to use it.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.red
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Item { Layout.fillWidth: true }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(16)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("confirm.cancel", "Cancel")
            accentColor: ThemeBackend.surface0
            textColor: ThemeBackend.text
            textFontSize: modal.s(12)
            onClicked: modal.close()
        }

        ClickButton {
            visible: modal.verifyState === "failed"
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(14)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.selectedNode !== null && !modal.selectedBlocked
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.t("nodesmodal.use_anyway", "Use anyway")
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            textFontSize: modal.s(12)
            onClicked: modal.useSelected(true)
        }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(16)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.selectedNode !== null && !modal.selectedBlocked && modal.verifyState !== "verifying" && modal.verifyState !== "activating"
            opacity: enabled ? 1.0 : 0.55
            buttonText: (modal.verifyState === "verifying" || modal.verifyState === "activating")
                ? modal.t("nodesmodal.testing_short", "Testing...")
                : modal.t("nodesmodal.use_node", "Use node")
            buttonIcon: "󰄬"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            onClicked: modal.useSelected(false)
        }
    }
}
