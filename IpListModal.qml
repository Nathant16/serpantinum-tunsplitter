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
    property string viewMode: "portals"
    property string searchText: ""
    property string selectionMode: "all"
    property var selectedPortals: []
    property string downloadError: ""

    rootObj: modal.tab ? modal.tab.effectiveRootObj : null
    title: modal.t("iplist.modal_title", "Selective proxy IP list")
    preferredWidth: s(640)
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

    function data() {
        return modal.main && modal.main.ipdbData ? modal.main.ipdbData : ({ "available": false, "portals": [], "groups": [] });
    }

    function portalNames() {
        let list = [];
        let items = modal.data().portals || [];
        for (let i = 0; i < items.length; i++) list.push(items[i].name);
        return list;
    }

    function portalTotal() {
        let items = modal.data().portals || [];
        return items.length;
    }

    function isSelected(name) {
        return modal.selectedPortals.indexOf(name) !== -1;
    }

    function syncFromData() {
        let names = modal.portalNames();
        if (names.length === 0) return;
        if (modal.selectionMode === "all") {
            modal.selectedPortals = names;
            return;
        }
        let filtered = [];
        for (let i = 0; i < modal.selectedPortals.length; i++) {
            let name = modal.selectedPortals[i];
            if (names.indexOf(name) !== -1 && filtered.indexOf(name) === -1) filtered.push(name);
        }
        modal.selectedPortals = filtered;
    }

    function openModal() {
        modal.viewMode = "portals";
        modal.searchText = "";
        searchInput.text = "";
        modal.downloadError = "";
        let savedMode = modal.plugin ? modal.plugin.setting("portals_mode", "all") : "all";
        modal.selectionMode = savedMode === "custom" ? "custom" : "all";
        let saved = [];
        if (modal.plugin) {
            let raw = modal.plugin.setting("selected_portals", "");
            if (typeof raw === "string" && raw.trim() !== "") {
                try {
                    let parsed = JSON.parse(raw);
                    if (Array.isArray(parsed)) saved = parsed;
                } catch (e) {}
            }
        }
        modal.selectedPortals = modal.selectionMode === "all" ? modal.portalNames() : saved;
        modal.syncFromData();
        modal.open();
        if (modal.main) {
            modal.main.loadIpdb(function() {
                modal.syncFromData();
            });
        }
    }

    function selectAll() {
        modal.selectionMode = "all";
        modal.selectedPortals = modal.portalNames();
    }

    function clearAll() {
        modal.selectionMode = "custom";
        modal.selectedPortals = [];
    }

    function togglePortal(name, checked) {
        let list = modal.selectionMode === "all" ? modal.portalNames() : modal.selectedPortals.slice();
        let index = list.indexOf(name);
        if (checked && index === -1) list.push(name);
        else if (!checked && index !== -1) list.splice(index, 1);
        modal.selectionMode = "custom";
        modal.selectedPortals = list;
    }

    function groupPortals(group) {
        return group && group.portals ? group.portals : [];
    }

    function groupFullySelected(group) {
        let portals = modal.groupPortals(group);
        if (portals.length === 0) return false;
        for (let i = 0; i < portals.length; i++) {
            if (modal.selectedPortals.indexOf(portals[i]) === -1) return false;
        }
        return true;
    }

    function groupSelectedCount(group) {
        let portals = modal.groupPortals(group);
        let count = 0;
        for (let i = 0; i < portals.length; i++) {
            if (modal.selectedPortals.indexOf(portals[i]) !== -1) count++;
        }
        return count;
    }

    function toggleGroup(group, checked) {
        let list = modal.selectionMode === "all" ? modal.portalNames() : modal.selectedPortals.slice();
        let portals = modal.groupPortals(group);
        for (let i = 0; i < portals.length; i++) {
            let name = portals[i];
            let index = list.indexOf(name);
            if (checked && index === -1) list.push(name);
            else if (!checked && index !== -1) list.splice(index, 1);
        }
        modal.selectionMode = "custom";
        modal.selectedPortals = list;
    }

    function applySelection() {
        if (!modal.plugin) return;
        if (modal.selectionMode === "all") {
            modal.plugin.setSetting("portals_mode", "all");
            modal.plugin.setSetting("selected_portals", "[]");
        } else {
            modal.plugin.setSetting("portals_mode", "custom");
            modal.plugin.setSetting("selected_portals", JSON.stringify(modal.selectedPortals));
        }
        modal.close();
    }

    readonly property var portalModel: {
        let items = modal.data().portals || [];
        let query = modal.searchText.trim().toLowerCase();
        let out = [];
        for (let i = 0; i < items.length; i++) {
            let item = items[i];
            if (query !== "" && String(item.name).toLowerCase().indexOf(query) === -1 && String(item.group).toLowerCase().indexOf(query) === -1) continue;
            out.push(item);
        }
        return out;
    }

    readonly property var groupModel: {
        let items = modal.data().groups || [];
        let query = modal.searchText.trim().toLowerCase();
        let out = [];
        for (let i = 0; i < items.length; i++) {
            let item = items[i];
            if (query !== "" && String(item.name).toLowerCase().indexOf(query) === -1) continue;
            out.push(item);
        }
        out.sort(function(a, b) { return String(a.name).localeCompare(String(b.name)); });
        return out;
    }

    readonly property string selectionSummary: {
        let total = modal.portalTotal();
        if (modal.selectionMode === "all" || (total > 0 && modal.selectedPortals.length >= total)) {
            return modal.replace(modal.t("iplist.all_selected", "All {portals} portals selected"), "portals", total);
        }
        return modal.replace(modal.t("iplist.selected_count", "{n} of {portals} portals selected"), "n", modal.selectedPortals.length).replace("{portals}", String(total));
    }

    Connections {
        target: modal.main
        ignoreUnknownSignals: true
        function onIpdbDataChanged() {
            modal.syncFromData();
        }
    }

    function downloadList() {
        if (!modal.main) return;
        modal.downloadError = "";
        modal.main.updateIpdb(function(result) {
            if (result && result.ok === true) {
                modal.main.loadIpdb(function() {
                    modal.syncFromData();
                });
            } else {
                modal.downloadError = modal.t("error.fetch_failed", "Could not download data. Check the connection and try again.");
            }
        }, false);
    }

    Text {
        Layout.fillWidth: true
        visible: modal.tab && modal.tab.modeValue === "full"
        text: modal.t("iplist.full_notice", "Whole PC mode is on: every connection is proxied. The portal selection below applies when you switch back to Selected IPs.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.peach
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(11)
    }

    Text {
        Layout.fillWidth: true
        text: modal.t("iplist.intro", "Only addresses that belong to the selected portals go through the tunnel. Everything else connects directly.")
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: ThemeBackend.subtext0
        font.family: ThemeBackend.fontFamily
        font.pixelSize: modal.s(12)
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Text {
            Layout.fillWidth: true
            text: modal.selectionSummary
            textFormat: Text.PlainText
            color: ThemeBackend.text
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
            font.weight: Font.Medium
            elide: Text.ElideRight
        }

        ClickButton {
            implicitHeight: modal.s(30)
            horizontalPadding: modal.s(10)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("iplist.select_all", "Select all")
            textFontSize: modal.s(11)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            enabled: modal.portalTotal() > 0
            opacity: enabled ? 1.0 : 0.55
            onClicked: modal.selectAll()
        }

        ClickButton {
            implicitHeight: modal.s(30)
            horizontalPadding: modal.s(10)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("iplist.clear", "Clear")
            textFontSize: modal.s(11)
            accentColor: ThemeBackend.surface1
            textColor: ThemeBackend.text
            enabled: modal.selectedPortals.length > 0
            opacity: enabled ? 1.0 : 0.55
            onClicked: modal.clearAll()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Input {
            id: searchInput
            Layout.fillWidth: true
            implicitHeight: modal.s(34)
            text: modal.searchText
            placeholderText: modal.viewMode === "groups" ? modal.t("iplist.search_groups", "Search groups…") : modal.t("iplist.search_portals", "Search portals…")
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

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("iplist.portals", "Portals")
            buttonIcon: "󰖟"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: modal.viewMode === "portals" ? ThemeBackend.mauve : ThemeBackend.surface1
            textColor: modal.viewMode === "portals" ? (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust) : ThemeBackend.text
            onClicked: { modal.viewMode = "portals"; modal.searchText = ""; searchInput.text = ""; }
        }

        ClickButton {
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(12)
            cornerRadius: ThemeBackend.borderRadius
            buttonText: modal.t("iplist.groups", "Groups")
            buttonIcon: "󰓇"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: modal.viewMode === "groups" ? ThemeBackend.mauve : ThemeBackend.surface1
            textColor: modal.viewMode === "groups" ? (ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust) : ThemeBackend.text
            onClicked: { modal.viewMode = "groups"; modal.searchText = ""; searchInput.text = ""; }
        }
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(330)
        visible: modal.data().available === true

        ListView {
            id: portalList
            anchors.fill: parent
            visible: modal.viewMode === "portals"
            clip: true
            spacing: modal.s(2)
            model: modal.viewMode === "portals" ? modal.portalModel : []
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            delegate: Item {
                id: portalRow
                required property var modelData
                width: portalList.width
                height: modal.s(34)

                Rectangle {
                    anchors.fill: parent
                    radius: ThemeBackend.borderRadius
                    color: portalHover.hovered ? Qt.alpha(ThemeBackend.surface1, 0.45) : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: modal.s(6)
                    anchors.rightMargin: modal.s(10)
                    spacing: modal.s(8)

                    Checkbox {
                        id: portalCheck
                        Layout.fillWidth: true
                        text: portalRow.modelData.name
                        checked: modal.isSelected(portalRow.modelData.name)
                        textFontSize: modal.s(12)
                        textColor: ThemeBackend.text
                        accentColor: ThemeBackend.mauve
                        baseColor: ThemeBackend.surface1
                        hoverColor: ThemeBackend.surface2
                        checkColor: ThemeBackend.crust
                        size: modal.s(20)
                        onToggled: function(value) {
                            modal.togglePortal(portalRow.modelData.name, value);
                            portalCheck.checked = Qt.binding(function() { return modal.isSelected(portalRow.modelData.name); });
                        }
                    }

                    Text {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        text: modal.replace(modal.t("iplist.networks_short", "{n} networks"), "n", portalRow.modelData.count)
                        textFormat: Text.PlainText
                        color: ThemeBackend.subtext0
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(11)
                    }
                }

                HoverHandler {
                    id: portalHover
                }
            }
        }

        ListView {
            id: groupList
            anchors.fill: parent
            visible: modal.viewMode === "groups"
            clip: true
            spacing: modal.s(3)
            model: modal.viewMode === "groups" ? modal.groupModel : []
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: StyledScrollBar {
                rootObj: modal.tab ? modal.tab.effectiveRootObj : null
            }

            delegate: Item {
                id: groupRow
                required property var modelData
                width: groupList.width
                height: modal.s(38)

                Rectangle {
                    anchors.fill: parent
                    radius: ThemeBackend.borderRadius
                    color: groupHover.hovered ? Qt.alpha(ThemeBackend.surface1, 0.45) : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: modal.s(6)
                    anchors.rightMargin: modal.s(10)
                    spacing: modal.s(8)

                    Checkbox {
                        id: groupCheck
                        Layout.fillWidth: true
                        text: {
                            let name = String(groupRow.modelData.name || "");
                            if (name.length === 0) return name;
                            return name.charAt(0).toUpperCase() + name.slice(1);
                        }
                        checked: modal.groupFullySelected(groupRow.modelData)
                        textFontSize: modal.s(12)
                        textColor: ThemeBackend.text
                        accentColor: ThemeBackend.mauve
                        baseColor: ThemeBackend.surface1
                        hoverColor: ThemeBackend.surface2
                        checkColor: ThemeBackend.crust
                        size: modal.s(20)
                        onToggled: function(value) {
                            modal.toggleGroup(groupRow.modelData, value);
                            groupCheck.checked = Qt.binding(function() { return modal.groupFullySelected(groupRow.modelData); });
                        }
                    }

                    Text {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        text: modal.replace(modal.t("iplist.group_count", "{selected} / {total} portals"), "selected",
                            modal.groupSelectedCount(groupRow.modelData)).replace("{total}", String(groupRow.modelData.count))
                        textFormat: Text.PlainText
                        color: ThemeBackend.subtext0
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: modal.s(11)
                    }
                }

                HoverHandler {
                    id: groupHover
                }
            }
        }

        Text {
            anchors.centerIn: parent
            visible: (modal.viewMode === "portals" ? modal.portalModel.length : modal.groupModel.length) === 0
            text: modal.t("iplist.no_results", "Nothing found")
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.preferredHeight: modal.s(180)
        visible: modal.data().available !== true
        spacing: modal.s(10)

        Item { Layout.fillHeight: true }

        Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: modal.main && modal.main.loadingIpdb
                ? modal.t("iplist.loading", "Loading IP list…")
                : (modal.downloadError !== "" ? modal.downloadError : modal.t("iplist.not_downloaded", "The IP list is not downloaded yet."))
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: modal.downloadError !== "" ? ThemeBackend.red : ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(12)
        }

        ClickButton {
            Layout.alignment: Qt.AlignHCenter
            implicitHeight: modal.s(34)
            horizontalPadding: modal.s(16)
            cornerRadius: ThemeBackend.borderRadius
            enabled: modal.main && modal.main.canNetwork && !modal.main.updatingIpdb
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.main && modal.main.updatingIpdb
                ? modal.t("routing.updating", "Updating...")
                : modal.t("iplist.download", "Download IP list")
            buttonIcon: "󰇚"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            onClicked: modal.downloadList()
        }

        Item { Layout.fillHeight: true }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: modal.s(8)

        Text {
            Layout.fillWidth: true
            text: {
                if (modal.data().available !== true) return "";
                let updated = modal.main && modal.main.status && modal.main.status.ipdb ? modal.tab.fmtDate(modal.main.status.ipdb.fetched_at) : "";
                return modal.replace(modal.t("iplist.updated", "Updated {date} • iplist.opencck.org"), "date", updated);
            }
            textFormat: Text.PlainText
            color: ThemeBackend.subtext0
            font.family: ThemeBackend.fontFamily
            font.pixelSize: modal.s(11)
            elide: Text.ElideRight
        }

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
            enabled: modal.data().available === true
            opacity: enabled ? 1.0 : 0.55
            buttonText: modal.t("iplist.apply", "Apply")
            buttonIcon: "󰄬"
            iconFontSize: modal.s(14)
            textFontSize: modal.s(12)
            accentColor: ThemeBackend.mauve
            textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
            onClicked: modal.applySelection()
        }
    }
}
