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

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    title: modal.t("check.title", "Check connection")
    preferredWidth: s(540)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(14)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).replace("{" + key + "}", String(value));
    }

    function openModal() {
        modal.open();
    }

    onOpened: {
        if (modal.main) modal.main.runCheck();
    }

    readonly property bool checking: modal.main ? modal.main.checking === true : false
    readonly property var result: modal.main ? modal.main.checkResult : null
    readonly property string errorCode: modal.main ? String(modal.main.checkErrorCode || "") : ""
    readonly property string errorDetail: modal.main ? String(modal.main.checkErrorDetail || "") : ""
    readonly property bool hasResult: modal.result !== null && modal.result !== undefined

    function summaryText() {
        if (!modal.hasResult) return "";
        if (modal.result.passed === true) return modal.t("check.passed", "TunSplitter works");
        if (modal.result.any_passed === true) return modal.t("check.partial", "TunSplitter is partially working");
        return modal.t("check.failed", "TunSplitter is not passing traffic");
    }

    function summaryColor() {
        if (!modal.hasResult) return ThemeBackend.text;
        if (modal.result.passed === true) return ThemeBackend.green;
        if (modal.result.any_passed === true) return ThemeBackend.peach;
        return ThemeBackend.red;
    }

    function tunLine() {
        if (!modal.hasResult) return "";
        let tun = modal.result.tun || {};
        if (tun.required === true) {
            if (tun.exists === true) return modal.replace(modal.t("check.tun_up", "TUN interface {iface} is up"), "iface", String(tun.interface || ""));
            return modal.replace(modal.t("check.tun_missing", "TUN interface {iface} is missing"), "iface", String(tun.interface || ""));
        }
        return modal.t("check.tun_proxy", "Local proxy only: no TUN interface is used.");
    }

    function urlStatus(item) {
        if (item.ok === true) {
            let ms = item.ms ? (Math.round(Number(item.ms)) + " ms") : "";
            return modal.t("check.ok", "OK") + (ms !== "" ? "  •  " + ms : "");
        }
        if (item.status && item.status > 0) return modal.t("check.failed_status", "Failed") + "  (HTTP " + String(item.status) + ")";
        return modal.t("check.failed_status", "Failed");
    }

    Text {
        Layout.fillWidth: true
        visible: modal.checking
        horizontalAlignment: Text.AlignHCenter
        text: modal.t("check.running", "Testing sites through the active tunnel…")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
    }

    Text {
        Layout.fillWidth: true
        visible: !modal.checking && modal.errorCode !== ""
        text: modal.tab ? modal.tab.formatError(modal.errorCode, modal.errorDetail) : modal.errorDetail
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.red
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
    }

    ColumnLayout {
        Layout.fillWidth: true
        visible: !modal.checking && modal.hasResult
        spacing: modal.s(10)

        RowLayout {
            Layout.fillWidth: true
            spacing: modal.s(8)

            Text {
                text: modal.hasResult && modal.result.passed === true ? "󰄬" : "󰅙"
                font.family: ThemeBackend.iconFont
                font.pixelSize: modal.s(20)
                color: modal.summaryColor()
            }

            Text {
                Layout.fillWidth: true
                text: modal.summaryText()
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: modal.summaryColor()
                font.family: ThemeBackend.fontFamily
                font.pixelSize: modal.s(14)
                font.weight: Font.Medium
            }
        }

        Text {
            Layout.fillWidth: true
            visible: modal.hasResult && modal.result.node
            text: {
                if (!modal.hasResult || !modal.result.node) return "";
                let node = modal.result.node;
                let parts = [];
                if (node.name) parts.push(String(node.name));
                if (node.protocol) parts.push(String(node.protocol));
                return parts.join("  •  ");
            }
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(11)
        }

        Text {
            Layout.fillWidth: true
            text: modal.tunLine()
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: (modal.result && modal.result.tun && modal.result.tun.required === true && modal.result.tun.exists !== true) ? ThemeBackend.red : ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(11)
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: modal.s(1)
            color: Qt.alpha(ThemeBackend.surface2, 0.4)
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: modal.s(8)

            Repeater {
                model: modal.hasResult ? (modal.result.urls || []) : []

                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: modal.s(8)

                    Text {
                        text: modelData.ok === true ? "󰄬" : "󰅙"
                        font.family: ThemeBackend.iconFont
                        font.pixelSize: modal.s(14)
                        color: modelData.ok === true ? ThemeBackend.green : ThemeBackend.red
                    }

                    Text {
                        Layout.fillWidth: true
                        text: String(modelData.url || "")
                        textFormat: Text.PlainText
                        color: ThemeBackend.text
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(12)
                        elide: Text.ElideMiddle
                    }

                    Text {
                        text: modal.urlStatus(modelData)
                        textFormat: Text.PlainText
                        color: modelData.ok === true ? ThemeBackend.subtext0 : ThemeBackend.red
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(11)
                    }
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Item { Layout.fillWidth: true }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(14)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && !modal.checking
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.checking ? modal.t("check.checking", "Checking...") : modal.t("check.retry", "Retry")
            buttonIcon: modal.checking ? "󰔟" : "󰑐"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            onClicked: if (modal.main) modal.main.runCheck()
        }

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
