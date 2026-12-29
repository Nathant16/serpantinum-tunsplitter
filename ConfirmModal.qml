import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import qs
import qs.reusables

GuideModal {
    id: modal

    property var tab: null
    property var plugin: null
    property string message: ""
    property string confirmLabel: ""
    property bool danger: false

    signal confirmed()

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    preferredWidth: s(420)
    padding: s(20)
    cornerRadius: ThemeBackend.clampedBorderRadius
    contentSpacing: s(16)
    showCloseButton: false

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (modal.plugin && modal.plugin.t) ? modal.plugin.t(key, fallback) : fallback;
    }

    function show(titleText, messageText, label, isDanger) {
        modal.title = titleText;
        modal.message = messageText;
        modal.confirmLabel = label;
        modal.danger = isDanger === true;
        modal.open();
    }

    Text {
        Layout.fillWidth: true
        text: modal.message
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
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
            buttonText: modal.confirmLabel
            accentColor: modal.danger ? ThemeBackend.red : ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            textFontSize: modal.s(12)
            onClicked: {
                modal.confirmed();
                modal.close();
            }
        }
    }
}
