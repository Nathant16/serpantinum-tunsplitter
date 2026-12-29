import QtQuick
import QtQuick.Layouts
import qs
import qs.reusables

// Compact priority-ordered subscription list with drag reordering.
ColumnLayout {
    id: editor

    property var tab: null
    property var plugin: null
    readonly property var main: editor.tab ? editor.tab.main : null

    property var pendingOrder: []
    property string dragId: ""
    property int dragIndex: -1
    property int dropIndex: -1
    property bool adding: false

    Layout.fillWidth: true
    spacing: s(4)

    function s(v) {
        return Scaler.s(v);
    }

    function t(key, fallback) {
        return (editor.plugin && editor.plugin.t) ? editor.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).replace("{" + key + "}", String(value));
    }

    readonly property var items: {
        let tick = editor.tab ? editor.tab.settingsTick : 0;
        if (!editor.main || !editor.main.status || !editor.main.status.subscription) return [];
        let list = editor.main.status.subscription.subscriptions;
        return Array.isArray(list) ? list : [];
    }

    readonly property var orderedItems: {
        let list = editor.items.slice();
        if (editor.pendingOrder && editor.pendingOrder.length > 0) {
            let rank = {};
            for (let i = 0; i < editor.pendingOrder.length; i++) rank[String(editor.pendingOrder[i])] = i;
            list.sort(function(a, b) {
                let ra = rank[String(a.id)];
                let rb = rank[String(b.id)];
                if (ra === undefined) ra = 9999;
                if (rb === undefined) rb = 9999;
                return ra - rb;
            });
        }
        return list;
    }

    function itemMeta(item) {
        if (item.last_error) {
            return editor.t("subs.update_failed", "Update failed") + ": " + String(item.last_error);
        }
        let text = editor.t("subs.item_meta", "{nodes} nodes • updated {date}");
        text = editor.replace(text, "nodes", editor.tab ? editor.tab.fmtNumber(item.nodes_count || 0) : String(item.nodes_count || 0));
        text = editor.replace(text, "date", item.updated_at && editor.tab ? editor.tab.fmtDate(item.updated_at) : "—");
        return text;
    }

    function resetDrag() {
        editor.dragId = "";
        editor.dragIndex = -1;
        editor.dropIndex = -1;
    }

    function updateDrop(pointerY) {
        let list = editor.orderedItems;
        let insert = 0;
        for (let i = 0; i < list.length; i++) {
            if (i === editor.dragIndex) continue;
            let row = subRepeater.itemAt(i);
            if (!row) continue;
            if (pointerY > row.y + row.height / 2) insert++;
        }
        editor.dropIndex = Math.max(0, Math.min(list.length - 1, insert));
    }

    function applyOrder(ids) {
        editor.pendingOrder = ids;
        if (!editor.main) {
            editor.pendingOrder = [];
            return;
        }
        editor.main.reorderSubscriptions(ids, function() {
            editor.pendingOrder = [];
        });
    }

    function commitDrag() {
        let list = editor.orderedItems;
        let from = editor.dragIndex;
        let to = editor.dropIndex;
        if (from < 0 || to < 0 || from === to) return;
        let ids = [];
        for (let i = 0; i < list.length; i++) ids.push(String(list[i].id));
        let moved = ids.splice(from, 1)[0];
        if (moved === undefined) return;
        ids.splice(to, 0, moved);
        applyOrder(ids);
    }

    function moveBy(index, delta) {
        let list = editor.orderedItems;
        let target = index + delta;
        if (index < 0 || target < 0 || target >= list.length) return;
        let ids = [];
        for (let i = 0; i < list.length; i++) ids.push(String(list[i].id));
        let tmp = ids[index];
        ids[index] = ids[target];
        ids[target] = tmp;
        applyOrder(ids);
    }

    function removeItem(item) {
        if (!editor.main || !editor.tab || !item) return;
        editor.tab.askConfirmAction(
            editor.t("confirm.remove_subscription_title", "Remove subscription?"),
            editor.replace(editor.t("confirm.remove_subscription_message", "Remove {name} and its nodes from the list?"), "name", String(item.name || "")),
            editor.t("confirm.remove_subscription_button", "Remove"),
            true,
            function() {
                editor.main.removeSubscription(item.id, null);
            }
        );
    }

    function isRemoteUrl(text) {
        let value = String(text || "").trim().toLowerCase();
        return value.indexOf("http://") === 0 || value.indexOf("https://") === 0;
    }

    function addSubscription() {
        if (!editor.main || editor.adding || editor.main.updatingSub) return;
        let value = String(addInput.text || "").trim();
        if (value === "") return;
        if (!editor.main.canNetwork && editor.isRemoteUrl(value)) {
            editor.main.lastErrorCode = "permission_network";
            editor.main.lastError = "";
            return;
        }
        editor.adding = true;
        editor.main.addSubscription(value, function(ok) {
            editor.adding = false;
            if (ok) addInput.text = "";
        });
    }

    Repeater {
        id: subRepeater
        model: editor.orderedItems

        delegate: Item {
            id: subRowItem
            required property var modelData
            required property int index

            readonly property bool dragging: editor.dragId === String(subRowItem.modelData.id)
            readonly property bool dropTarget: editor.dragId !== "" && subRowItem.index === editor.dropIndex && !subRowItem.dragging

            Layout.fillWidth: true
            Layout.preferredHeight: editor.s(38)

            Rectangle {
                anchors.fill: parent
                radius: ThemeBackend.borderRadius
                color: subRowItem.dragging
                    ? Qt.alpha(ThemeBackend.mauve, 0.16)
                    : (subRowItem.dropTarget
                        ? Qt.alpha(ThemeBackend.mauve, 0.10)
                        : (rowHover.hovered ? Qt.alpha(ThemeBackend.surface1, 0.55) : Qt.alpha(ThemeBackend.surface1, 0.30)))
                Behavior on color { ColorAnimation { duration: 130; easing.type: Easing.OutCubic } }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: editor.s(4)
                anchors.rightMargin: editor.s(4)
                spacing: editor.s(4)

                Item {
                    Layout.preferredWidth: editor.s(22)
                    Layout.fillHeight: true

                    Text {
                        anchors.centerIn: parent
                        text: "⠿"
                        color: handleHover.hovered || handleMa.pressed ? ThemeBackend.text : ThemeBackend.subtext0
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: editor.s(15)
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }

                    MouseArea {
                        id: handleMa
                        anchors.fill: parent
                        hoverEnabled: true
                        preventStealing: true
                        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                        onPressed: function(mouse) {
                            editor.dragId = String(subRowItem.modelData.id);
                            editor.dragIndex = subRowItem.index;
                            editor.dropIndex = subRowItem.index;
                        }
                        onPositionChanged: function(mouse) {
                            if (!pressed || editor.dragId === "") return;
                            let pt = handleMa.mapToItem(editor, mouse.x, mouse.y);
                            editor.updateDrop(pt.y);
                        }
                        onReleased: function(mouse) {
                            if (editor.dragId !== "") editor.commitDrag();
                            editor.resetDrag();
                        }
                        onCanceled: editor.resetDrag()
                    }

                    HoverHandler {
                        id: handleHover
                    }
                }

                Text {
                    Layout.preferredWidth: editor.s(14)
                    horizontalAlignment: Text.AlignHCenter
                    text: String(subRowItem.index + 1)
                    color: ThemeBackend.subtext0
                    font.family: ThemeBackend.fontFamily
                    font.pixelSize: editor.s(10)
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 0

                    Text {
                        Layout.fillWidth: true
                        text: String(subRowItem.modelData.name || "")
                        textFormat: Text.PlainText
                        color: ThemeBackend.text
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: editor.s(12)
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        text: editor.itemMeta(subRowItem.modelData)
                        textFormat: Text.PlainText
                        color: subRowItem.modelData.last_error ? ThemeBackend.red : ThemeBackend.subtext0
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: editor.s(10)
                        elide: Text.ElideRight
                    }
                }

                IconButton {
                    size: editor.s(22)
                    cornerRadius: ThemeBackend.borderRadius
                    iconFontSize: editor.s(12)
                    buttonIcon: "󰁝"
                    accentColor: "transparent"
                    textColor: subRowItem.index > 0 ? ThemeBackend.subtext0 : Qt.alpha(ThemeBackend.subtext0, 0.3)
                    enabled: subRowItem.index > 0 && editor.dragId === ""
                    opacity: enabled ? 1.0 : 0.5
                    onClicked: editor.moveBy(subRowItem.index, -1)
                }

                IconButton {
                    size: editor.s(22)
                    cornerRadius: ThemeBackend.borderRadius
                    iconFontSize: editor.s(12)
                    buttonIcon: "󰁅"
                    accentColor: "transparent"
                    textColor: subRowItem.index < editor.orderedItems.length - 1 ? ThemeBackend.subtext0 : Qt.alpha(ThemeBackend.subtext0, 0.3)
                    enabled: subRowItem.index < editor.orderedItems.length - 1 && editor.dragId === ""
                    opacity: enabled ? 1.0 : 0.5
                    onClicked: editor.moveBy(subRowItem.index, 1)
                }

                DeleteButton {
                    size: editor.s(22)
                    cornerRadius: editor.s(6)
                    iconFontSize: editor.s(12)
                    accentColor: "transparent"
                    enabled: editor.dragId === "" && !editor.adding
                    opacity: enabled ? 1.0 : 0.5
                    onClicked: editor.removeItem(subRowItem.modelData)
                }
            }

            HoverHandler {
                id: rowHover
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: editor.s(6)

        Input {
            id: addInput
            Layout.fillWidth: true
            implicitHeight: editor.s(32)
            masked: true
            text: ""
            placeholderText: editor.t("subs.add_placeholder", "VPN subscription URL, or vless:// / hysteria2:// link")
            accentColor: ThemeBackend.mauve
            baseColor: ThemeBackend.surface1
            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
            textColor: ThemeBackend.text
            subTextColor: ThemeBackend.subtext0
            fontPixelSize: editor.s(12)
            cornerRadius: ThemeBackend.borderRadius
            enabled: editor.main !== null && editor.main.canExec === true && !editor.adding && !editor.main.updatingSub
            onAccepted: editor.addSubscription()
        }

        ClickButton {
            id: addButton
            readonly property bool canAdd: editor.main !== null && editor.main.canExec === true && !editor.adding && !editor.main.updatingSub && String(addInput.text || "").trim() !== ""
                && (editor.main.canNetwork === true || !editor.isRemoteUrl(addInput.text))
            implicitHeight: editor.s(32)
            horizontalPadding: editor.s(10)
            cornerRadius: ThemeBackend.borderRadius
            enabled: canAdd
            opacity: enabled ? 1.0 : 0.55
            buttonText: editor.adding ? editor.t("subs.adding", "Adding...") : editor.t("subs.add", "Add")
            buttonIcon: editor.adding ? "󰔟" : "󰐕"
            iconFontSize: editor.s(14)
            textFontSize: editor.s(12)
            accentColor: canAdd ? ThemeBackend.mauve : ThemeBackend.surface1
            textColor: canAdd ? (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust) : ThemeBackend.subtext0
            onClicked: editor.addSubscription()
        }
    }

    Text {
        Layout.fillWidth: true
        visible: editor.main !== null && editor.main.canExec === true && editor.main.canNetwork !== true && editor.isRemoteUrl(addInput.text)
        text: editor.t("error.permission_network", "The network permission is needed to download subscriptions and the IP list.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.peach
        font.family: ThemeBackend.fontFamily
        font.pixelSize: editor.s(10)
    }
}
