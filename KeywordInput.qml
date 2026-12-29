import QtQuick
import QtQuick.Layouts
import qs
import qs.reusables

RowLayout {
    id: root

    property var tab: null
    property var plugin: null
    property string settingKey: ""
    property string placeholder: ""
    property string hint: ""

    readonly property var main: root.tab ? root.tab.main : null

    spacing: s(6)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function addPhrase() {
        if (!root.main) return;
        let value = String(input.text || "").trim();
        if (value === "") return;
        let result = root.main.addKeyword(root.settingKey, value);
        if (result === "ok") {
            input.text = "";
            root.hint = "";
            input.hasError = false;
            hintTimer.stop();
        } else {
            if (result === "duplicate") root.hint = root.t("keywords.duplicate", "Already in the list.");
            else if (result === "limit") root.hint = root.t("keywords.limit", "Limit of 100 phrases reached.");
            else root.hint = "";
            input.hasError = root.hint !== "";
            if (root.hint !== "") hintTimer.restart();
        }
    }

    Input {
        id: input
        Layout.preferredWidth: root.s(196)
        implicitHeight: root.s(32)
        maximumLength: 80
        text: ""
        placeholderText: root.placeholder
        accentColor: ThemeBackend.mauve
        baseColor: ThemeBackend.surface1
        borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
        textColor: ThemeBackend.text
        subTextColor: ThemeBackend.subtext0
        fontPixelSize: root.s(12)
        cornerRadius: ThemeBackend.borderRadius
        enabled: root.main !== null && root.main.canExec === true
        onTextEdited: function(value) {
            root.hint = "";
            input.hasError = false;
            hintTimer.stop();
        }
        onAccepted: root.addPhrase()
    }

    IconButton {
        size: root.s(32)
        cornerRadius: ThemeBackend.borderRadius
        iconFontSize: root.s(15)
        buttonIcon: "󰐕"
        enabled: root.main !== null && root.main.canExec === true && String(input.text || "").trim() !== ""
        opacity: enabled ? 1.0 : 0.55
        accentColor: enabled ? ThemeBackend.mauve : ThemeBackend.surface1
        textColor: enabled ? (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust) : ThemeBackend.subtext0
        onClicked: root.addPhrase()
    }

    Text {
        visible: root.hint !== ""
        Layout.maximumWidth: root.s(180)
        text: root.hint
        textFormat: Text.PlainText
        color: ThemeBackend.red
        font.family: ThemeBackend.fontFamily
        font.pixelSize: root.s(10)
        elide: Text.ElideRight
    }

    Timer {
        id: hintTimer
        interval: 3200
        repeat: false
        onTriggered: {
            root.hint = "";
            input.hasError = false;
        }
    }
}
