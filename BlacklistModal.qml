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
    property string targetText: ""
    property string reasonText: ""
    property string errorText: ""
    property bool confirmClear: false
    property bool confirmBlockCurrent: false
    property bool busy: false

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    title: modal.t("blacklist.title", "Blacklist")
    preferredWidth: s(600)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(12)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).replace("{" + key + "}", String(value));
    }

    function items() {
        return modal.main && modal.main.blacklistItems ? modal.main.blacklistItems : [];
    }

    function reasonLabel(reason) {
        let value = String(reason || "");
        if (value === "Blocked by user") return modal.t("blacklist.reason_user", "Blocked by user");
        if (value === "Failed traffic check") return modal.t("blacklist.reason_failed_check", "Failed traffic check");
        if (value === "Health check failed") return modal.t("blacklist.reason_health", "Health check failed");
        return value;
    }

    function openModal() {
        modal.targetText = "";
        modal.reasonText = "";
        targetInput.text = "";
        reasonInput.text = "";
        modal.errorText = "";
        modal.confirmClear = false;
        modal.confirmBlockCurrent = false;
        modal.busy = false;
        modal.open();
        if (modal.main) modal.main.loadBlacklist();
    }

    onClosed: {
        modal.confirmClear = false;
        modal.confirmBlockCurrent = false;
        modal.errorText = "";
    }

    function showError() {
        if (!modal.main) return;
        modal.errorText = modal.tab ? modal.tab.formatError(modal.main.lastErrorCode, modal.main.lastError) : String(modal.main.lastError || "");
    }

    function addManual() {
        let target = modal.targetText.trim();
        if (target === "" || !modal.main) {
            modal.errorText = modal.t("error.invalid_target", "Enter a node name or server:port.");
            return;
        }
        modal.busy = true;
        modal.errorText = "";
        modal.main.blacklistAddManual(target, modal.reasonText.trim(), function(ok) {
            modal.busy = false;
            if (ok) {
                modal.targetText = "";
                modal.reasonText = "";
                targetInput.text = "";
                reasonInput.text = "";
            } else {
                modal.showError();
            }
        });
    }

    function removeItem(key) {
        if (!modal.main) return;
        modal.busy = true;
        modal.errorText = "";
        modal.main.blacklistRemove(key, function(ok) {
            modal.busy = false;
            if (!ok) modal.showError();
        });
    }

    function clearAll() {
        if (!modal.main) return;
        if (!modal.confirmClear) {
            modal.confirmClear = true;
            return;
        }
        modal.busy = true;
        modal.errorText = "";
        modal.main.blacklistClear(function(ok) {
            modal.busy = false;
            modal.confirmClear = false;
            if (!ok) modal.showError();
        });
    }

    function blockCurrent() {
        if (!modal.main) return;
        let active = modal.tab ? modal.tab.activeNode : null;
        if (!active) return;
        if (!modal.confirmBlockCurrent) {
            modal.confirmBlockCurrent = true;
            return;
        }
        modal.busy = true;
        modal.errorText = "";
        modal.main.blacklistAddCurrent(function(ok) {
            modal.busy = false;
            modal.confirmBlockCurrent = false;
            if (!ok) modal.showError();
        });
    }

    Text {
        Layout.fillWidth: true
        text: modal.t("blacklist.intro", "Blocked nodes are skipped by auto-select and failover. You can still connect to a node after removing it from this list.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
    }

    Text {
        Layout.fillWidth: true
        text: modal.replace(modal.t("blacklist.count", "{n} blocked nodes"), "n", modal.items().length)
        textFormat: Text.PlainText
        color: ThemeBackend.text
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
        font.weight: Font.Medium
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(236)

        ListView {
            id: blacklistView
            anchors.fill: parent
            clip: true
            spacing: modal.s(3)
            model: modal.items()
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            delegate: Item {
                id: blackRow
                required property var modelData
                width: blacklistView.width
                height: modal.s(46)

                Rectangle {
                    anchors.fill: parent
                    radius: ThemeBackend.borderRadius
                    color: Qt.alpha(ThemeBackend.surface1, blackHover.hovered ? 0.55 : 0.3)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: modal.s(12)
                    anchors.rightMargin: modal.s(8)
                    spacing: modal.s(8)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: modal.s(1)

                        Text {
                            Layout.fillWidth: true
                            text: String(blackRow.modelData.name || blackRow.modelData.key || "")
                            textFormat: Text.PlainText
                            color: ThemeBackend.text
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: modal.s(12)
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: {
                                let parts = [];
                                if (blackRow.modelData.server) parts.push(String(blackRow.modelData.server) + (blackRow.modelData.port ? ":" + String(blackRow.modelData.port) : ""));
                                if (blackRow.modelData.reason) parts.push(modal.reasonLabel(blackRow.modelData.reason));
                                return parts.join("  •  ");
                            }
                            textFormat: Text.PlainText
                            color: ThemeBackend.subtext0
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: modal.s(10)
                            elide: Text.ElideRight
                        }
                    }

                    DeleteButton {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        size: modal.s(28)
                        cornerRadius: modal.s(8)
                        iconFontSize: modal.s(14)
                        enabled: modal.main && modal.main.canExec && !modal.busy
                        opacity: enabled ? 1.0 : 0.5
                        onClicked: modal.removeItem(blackRow.modelData.key)
                    }
                }

                HoverHandler {
                    id: blackHover
                }
            }
        }

        Text {
            anchors.centerIn: parent
            visible: modal.items().length === 0
            text: modal.t("blacklist.empty", "No blocked nodes.")
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Input {
            id: targetInput
            Layout.fillWidth: true
            implicitHeight: modal.s(34)
            text: modal.targetText
            placeholderText: modal.t("blacklist.target_placeholder", "Name or server:port")
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
            textColor: ThemeBackend.text
            subTextColor: ThemeBackend.subtext0
            fontPixelSize: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            onTextEdited: function(value) { modal.targetText = value; }
        }

        Input {
            id: reasonInput
            Layout.preferredWidth: modal.s(170)
            implicitHeight: modal.s(34)
            text: modal.reasonText
            placeholderText: modal.t("blacklist.reason_placeholder", "Reason (optional)")
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
            textColor: ThemeBackend.text
            subTextColor: ThemeBackend.subtext0
            fontPixelSize: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            onTextEdited: function(value) { modal.reasonText = value; }
            onAccepted: modal.addManual()
        }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && !modal.busy && modal.targetText.trim() !== ""
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.t("blacklist.add", "Add")
            buttonIcon: "󰐕"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            onClicked: modal.addManual()
        }
    }

    Text {
        Layout.fillWidth: true
        visible: modal.errorText !== ""
        text: modal.errorText
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.red
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && modal.tab && modal.tab.activeNode && !modal.busy
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.confirmBlockCurrent
                ? modal.t("blacklist.confirm_block_current", "Confirm block")
                : modal.t("blacklist.block_current", "Block current node")
            buttonIcon: "󰅚"
            iconFontSize: modal.s(13)
            textFontSize: modal.s(11)
            accentColor: modal.confirmBlockCurrent ? ThemeBackend.red : ThemeBackend.surface1
            textColor: modal.confirmBlockCurrent ? ThemeBackend.crust : ThemeBackend.text
            onClicked: modal.blockCurrent()
        }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && modal.items().length > 0 && !modal.busy
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.confirmClear
                ? modal.t("blacklist.confirm_clear", "Confirm clear")
                : modal.t("blacklist.clear", "Clear all")
            buttonIcon: "󰗼"
            iconFontSize: modal.s(13)
            textFontSize: modal.s(11)
            accentColor: modal.confirmClear ? ThemeBackend.red : ThemeBackend.surface1
            textColor: modal.confirmClear ? ThemeBackend.crust : ThemeBackend.text
            onClicked: modal.clearAll()
        }

        Item { Layout.fillWidth: true }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(16)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("common.close", "Close")
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            textFontSize: modal.s(12)
            onClicked: modal.close()
        }
    }
}
