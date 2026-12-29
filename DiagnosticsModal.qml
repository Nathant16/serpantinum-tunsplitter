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
    title: modal.t("diag.title", "Diagnostics")
    preferredWidth: s(640)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(14)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function openModal() {
        modal.open();
    }

    onOpened: {
        if (modal.main) modal.main.loadDiagnostics();
    }

    readonly property bool loading: modal.main ? modal.main.loadingDiagnostics === true : false
    readonly property var checks: modal.main ? modal.main.diagnostics : []

    function checkLabel(code) {
        let value = modal.t("diag." + code, "");
        return value !== "" ? value : String(code);
    }

    function checkDetail(item) {
        if (!item) return "";
        let key = item.detail_key ? String(item.detail_key) : "";
        let args = item.detail_args && typeof item.detail_args === "object" ? item.detail_args : ({});
        if (key !== "") {
            let text = modal.t(key, "");
            if (text !== "") {
                for (let name in args) {
                    let value = String(args[name] === undefined || args[name] === null ? "" : args[name]);
                    if (key === "diag.detail_tunnel_on" && name === "phase" && value !== "") {
                        value = modal.t("status." + value, value);
                    }
                    text = text.split("{" + name + "}").join(value);
                }
                return text;
            }
        }
        return String(item.detail || "");
    }

    readonly property int okCount: {
        let count = 0;
        for (let i = 0; i < modal.checks.length; i++) {
            if (modal.checks[i].ok === true) count++;
        }
        return count;
    }

    readonly property string summaryText: {
        let text = modal.t("diag.summary", "{ok} of {total} checks passed");
        return text.replace("{ok}", String(modal.okCount)).replace("{total}", String(modal.checks.length));
    }

    Text {
        Layout.fillWidth: true
        visible: modal.checks.length > 0
        text: modal.summaryText
        textFormat: Text.PlainText
        color: modal.okCount === modal.checks.length ? ThemeBackend.green : ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
        font.weight: Font.Medium
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(360)

        ListView {
            id: checkList
            anchors.fill: parent
            clip: true
            spacing: modal.s(5)
            model: modal.checks
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            delegate: SettingsRow {
                required property var modelData
                width: checkList.width
                height: implicitHeight
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
                searchable: false
                icon: modelData.ok === true ? "󰄬" : "󰅙"
                iconTextColor: modelData.ok === true ? ThemeBackend.green : ThemeBackend.red
                title: modal.checkLabel(modelData.code)
                description: modal.checkDetail(modelData)
                wrapText: true
                verticalPadding: modal.s(8)
            }
        }

        Text {
            anchors.centerIn: parent
            visible: modal.checks.length === 0 && !modal.loading
            text: modal.t("diag.empty", "No diagnostics data yet.")
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }

        Text {
            anchors.centerIn: parent
            visible: modal.loading && modal.checks.length === 0
            text: modal.t("diag.loading", "Checking…")
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Text {
            Layout.fillWidth: true
            text: modal.t("diag.hint", "Checks cover the core, TUN permission, configuration, subscription, routes and DNS.")
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(10)
        }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(14)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canExec && !modal.loading
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.loading ? modal.t("diag.loading_short", "Checking...") : modal.t("diag.refresh", "Refresh")
            buttonIcon: modal.loading ? "󰔟" : "󰑐"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            onClicked: if (modal.main) modal.main.loadDiagnostics()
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
