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
    title: modal.t("logs.title", "Logs")
    preferredWidth: s(720)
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
        if (modal.main) modal.main.loadLogs();
    }

    readonly property bool loading: modal.main ? modal.main.loadingLogs === true : false
    readonly property string text: modal.main ? String(modal.main.logsText || "") : ""

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(400)
        radius: ThemeBackend.borderRadius
        color: ThemeBackend.surface0
        clip: true

        Flickable {
            id: logFlick
            anchors.fill: parent
            anchors.margins: modal.s(12)
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: logEdit.contentHeight + modal.s(4)
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            TextEdit {
                id: logEdit
                width: logFlick.width
                readOnly: true
                selectByMouse: true
                text: modal.text
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.WrapAnywhere
                color: ThemeBackend.text
                selectionColor: ThemeBackend.mauve
                selectedTextColor: ThemeBackend.crust
                font.family: "monospace"
                font.pixelSize: modal.s(11)
            }
        }

        Text {
            anchors.centerIn: parent
            visible: modal.loading && modal.text === ""
            text: modal.t("logs.loading", "Loading logs…")
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }

        Text {
            anchors.centerIn: parent
            visible: !modal.loading && modal.text === ""
            text: modal.t("logs.empty", "No log entries yet.")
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
            text: modal.t("logs.hint", "Tokens, UUIDs, passwords and subscription links are removed from this view.")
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
            buttonText: modal.loading ? modal.t("logs.refreshing", "Refreshing...") : modal.t("logs.refresh", "Refresh")
            buttonIcon: modal.loading ? "󰔟" : "󰑐"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            onClicked: if (modal.main) modal.main.loadLogs()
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
