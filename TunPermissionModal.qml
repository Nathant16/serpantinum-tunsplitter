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
    property var plan: null
    property string errorCode: ""
    property string errorDetail: ""
    property bool opening: false

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    title: modal.t("tunpermission.title", "Grant TUN permissions")
    preferredWidth: s(560)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(14)
    showCloseButton: false

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).split("{" + key + "}").join(String(value));
    }

    function showPlan(data) {
        modal.plan = data && typeof data === "object" ? data : null;
        modal.errorCode = "";
        modal.errorDetail = "";
        modal.opening = false;
        if (!modal.plan || modal.plan.ok !== true) {
            modal.errorCode = modal.plan && modal.plan.code ? String(modal.plan.code) : "error";
            modal.errorDetail = modal.plan && modal.plan.error ? String(modal.plan.error) : "";
        }
        modal.open();
    }

    function errorText() {
        if (modal.errorCode === "") return "";
        if (modal.tab) return modal.tab.formatError(modal.errorCode, modal.errorDetail);
        return modal.errorDetail !== "" ? modal.errorDetail : modal.errorCode;
    }

    readonly property bool planOk: modal.plan !== null && modal.plan.ok === true
    readonly property string commandText: modal.planOk && modal.plan.command ? String(modal.plan.command) : "—"
    readonly property bool canOpen: modal.planOk && modal.plan.can_open_terminal === true && !modal.opening && modal.main !== null && modal.main.grantingTun !== true
    readonly property string terminalHint: {
        if (!modal.planOk) return "";
        if (modal.plan.can_open_terminal === true) {
            return modal.replace(modal.t("install.terminal_hint", "Opens {terminal} with this command. You will enter your password in the terminal."), "terminal", String(modal.plan.terminal || ""));
        }
        return modal.t("install.no_terminal", "No terminal emulator was found. Run the command above in your terminal, then press Recheck.");
    }

    function openTerminal() {
        if (!modal.main || !modal.canOpen) return;
        modal.opening = true;
        modal.errorCode = "";
        modal.errorDetail = "";
        modal.main.openTunGrantTerminal(function(result) {
            modal.opening = false;
            if (result && result.ok === true) {
                modal.close();
                return;
            }
            modal.errorCode = result && result.code ? String(result.code) : "terminal_failed";
            modal.errorDetail = result && result.error ? String(result.error) : "";
        });
    }

    onClosed: {
        modal.plan = null;
        modal.errorCode = "";
        modal.errorDetail = "";
        modal.opening = false;
    }

    Text {
        Layout.fillWidth: true
        text: modal.t("tunpermission.intro", "TUN modes need CAP_NET_ADMIN and CAP_NET_RAW on the sing-box binary. TunSplitter does not run sudo itself. Review the command below and run it in a terminal with your own password; after it finishes, press Recheck.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
    }

    Text {
        Layout.fillWidth: true
        visible: modal.errorCode !== ""
        text: modal.errorText()
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.red
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    Text {
        Layout.fillWidth: true
        text: modal.t("tunpermission.command_title", "Command for sing-box")
        textFormat: Text.PlainText
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: modal.s(72)
        radius: ThemeBackend.borderRadius
        color: ThemeBackend.surface0

        TextEdit {
            anchors.fill: parent
            anchors.margins: modal.s(12)
            text: modal.commandText
            textFormat: TextEdit.PlainText
            readOnly: true
            selectByMouse: true
            wrapMode: TextEdit.WrapAnywhere
            color: ThemeBackend.text
            selectionColor: ThemeBackend.mauve
            selectedTextColor: ThemeBackend.crust
            font.family: "monospace"
            font.pixelSize: modal.s(12)
        }
    }

    Text {
        Layout.fillWidth: true
        visible: modal.terminalHint !== ""
        text: modal.terminalHint
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: modal.planOk ? ThemeBackend.subtext0 : ThemeBackend.peach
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
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(16)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.canOpen
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.opening ? modal.t("install.opening", "Opening...") : modal.t("install.open_terminal", "Open terminal")
            buttonIcon: modal.opening ? "󰔟" : "󰆍"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            onClicked: modal.openTerminal()
        }
    }
}
