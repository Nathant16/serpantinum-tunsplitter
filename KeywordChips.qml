import QtQuick
import QtQuick.Layouts
import qs
import qs.reusables

Flow {
    id: root

    property var tab: null
    property var plugin: null
    property string settingKey: ""

    readonly property var main: root.tab ? root.tab.main : null
    readonly property var phrases: {
        let tick = root.tab ? root.tab.settingsTick : 0;
        return root.main ? root.main.keywordList(root.settingKey) : [];
    }

    Layout.fillWidth: true
    Layout.preferredHeight: implicitHeight
    visible: phrases.length > 0
    spacing: s(6)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function symbolWord(code) {
        if (code === 0x2B50 || code === 0x2605 || code === 0x2606) return root.t("symbol.star", "star");
        if (code === 0x26A1) return root.t("symbol.fast", "fast");
        if (code === 0x2705 || code === 0x2714 || code === 0x2713) return root.t("symbol.check", "check");
        if (code === 0x26A0) return root.t("symbol.warn", "warning");
        if (code === 0x2B07 || code === 0x2193) return root.t("symbol.down", "down");
        if (code === 0x1F48E) return root.t("symbol.gem", "gem");
        if (code === 0x1F525) return root.t("symbol.fire", "fire");
        if (code === 0x1F680) return root.t("symbol.rocket", "rocket");
        return "";
    }

    function displayPhrase(value) {
        let text = String(value || "");
        let out = "";
        for (let i = 0; i < text.length; i++) {
            let code = text.charCodeAt(i);
            if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
                let next = text.charCodeAt(i + 1);
                if (next >= 0xDC00 && next <= 0xDFFF) {
                    let full = text.codePointAt(i);
                    if (full >= 0x1F1E6 && full <= 0x1F1FF) {
                        let first = String.fromCharCode(65 + (full - 0x1F1E6));
                        if (i + 2 < text.length) {
                            let nextFull = text.codePointAt(i + 2);
                            if (nextFull >= 0x1F1E6 && nextFull <= 0x1F1FF) {
                                out += first + String.fromCharCode(65 + (nextFull - 0x1F1E6));
                                i += 3;
                                continue;
                            }
                        }
                        i += 1;
                        continue;
                    }
                    let word = root.symbolWord(full);
                    if (word !== "") out += "[" + word + "]";
                    i += 1;
                    continue;
                }
            }
            if (code === 0xFE0F || code === 0x200D) continue;
            let mapped = root.symbolWord(code);
            if (mapped !== "") {
                out += "[" + mapped + "]";
                continue;
            }
            if ((code >= 0x2600 && code <= 0x27BF) || (code >= 0x2B00 && code <= 0x2BFF) || (code >= 0x2190 && code <= 0x21FF) || code >= 0x1F000) {
                continue;
            }
            out += text.charAt(i);
        }
        out = out.replace(/\s+/g, " ").trim();
        return out !== "" ? out : text;
    }

    Repeater {
        model: root.phrases

        delegate: Rectangle {
            id: chip
            required property var modelData

            implicitWidth: chipRow.implicitWidth + root.s(12)
            implicitHeight: root.s(28)
            radius: ThemeBackend.borderRadius
            color: chipHover.hovered ? Qt.alpha(ThemeBackend.surface2, 0.9) : Qt.alpha(ThemeBackend.surface1, 0.55)
            Behavior on color { ColorAnimation { duration: 120; easing.type: Easing.OutCubic } }

            RowLayout {
                id: chipRow
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: root.s(8)
                spacing: root.s(2)

                Text {
                    Layout.maximumWidth: root.s(240)
                    text: root.displayPhrase(chip.modelData)
                    textFormat: Text.PlainText
                    color: ThemeBackend.text
                    font.family: ThemeBackend.fontFamily
                    font.pixelSize: root.s(11)
                    elide: Text.ElideRight
                }

                DeleteButton {
                    size: root.s(20)
                    cornerRadius: root.s(6)
                    iconFontSize: root.s(11)
                    accentColor: "transparent"
                    onClicked: {
                        if (root.main) root.main.removeKeyword(root.settingKey, chip.modelData);
                    }
                }
            }

            HoverHandler {
                id: chipHover
            }
        }
    }
}
