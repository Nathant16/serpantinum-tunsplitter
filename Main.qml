import QtQuick
import Quickshell.Io
import qs.sdk

// Background state and helper bridge for the TunSplitter plugin.
// All privileged-free work is done by helper/tunsplitter_helper.py; this file only
// prepares arguments, keeps the UI state in sync and exposes an IPC surface.
PluginMain {
    id: root

    readonly property var defaults: ({
        "mode": "selective",
        "portals_mode": "all",
        "selected_portals": "",
        "include_keywords": "",
        "exclude_keywords": "",
        "auto_select": true,
        "auto_failover": true,
        "check_interval": 30,
        "failures_before_switch": 2,
        "auto_blacklist": true,
        "bypass_lan": true,
        "ipv6": "off",
        "tun_interface": "tun0",
        "tun_stack": "mixed",
        "strict_route": false,
        "proxy_port": 2080,
        "log_level": "warn",
        "ping_timeout_ms": 1500,
        "ping_concurrency": 16,
        "test_urls_text": "https://x.com, https://discord.com, https://www.google.com",
        "core_path": "",
        "auto_update": false,
        "auto_update_hours": 12,
        "connect_on_login": false
    })

    readonly property string helperPath: root.plugin ? (root.plugin.path + "/helper/tunsplitter_helper.py") : "helper/tunsplitter_helper.py"
    readonly property bool canExec: {
        let p = root.plugin;
        if (!p || !p.permissions || !p.permissions.has) return false;
        return p.permissions.has("exec");
    }
    readonly property bool canNetwork: {
        let p = root.plugin;
        if (!p || !p.permissions || !p.permissions.has) return false;
        return p.permissions.has("network");
    }
    readonly property bool connected: root.vpnState && root.vpnState.phase === "connected" && root.vpnState.running === true
    readonly property bool supervisorActive: root.supervisorLaunched || root.supervisorRunning || root.connected
        || (root.vpnState && (root.vpnState.phase === "connecting" || root.vpnState.phase === "reconnecting" || root.vpnState.phase === "stopping"))

    property var status: null
    property var vpnState: root.emptyState()
    property var scanState: ({})
    property var nodesData: ({ "total": 0, "filtered": 0, "nodes": [] })
    property var ipdbData: ({ "available": false, "portals": [], "groups": [], "fetched_at": "" })
    property var blacklistItems: []
    property var checkResult: null
    property var diagnostics: []
    property string logsText: ""

    property string lastError: ""
    property string lastErrorCode: ""
    property string lastNoticeCode: ""
    property string lastWarningCode: ""
    property string checkErrorCode: ""
    property string checkErrorDetail: ""
    property string verifyErrorCode: ""

    property bool initialized: false
    property bool stateReady: false
    property var supervisorJob: null
    property bool supervisorLaunched: false
    property bool supervisorRunning: false
    property bool connecting: false
    property bool disconnecting: false
    property bool restarting: false
    property bool installingCore: false
    property bool grantingTun: false
    property bool updatingSub: false
    property bool addingSub: false
    property bool updatingIpdb: false
    property bool scanning: false
    property bool selectingBest: false
    property bool verifyingNode: false
    property bool activatingNode: false
    property bool checking: false
    property bool loadingDiagnostics: false
    property bool loadingLogs: false
    property bool loadingNodes: false
    property bool loadingIpdb: false
    property bool loadingBlacklist: false
    property bool scanCancelRequested: false
    property string verifyingNodeId: ""
    property bool ipdbRetryUsed: false
    property bool optionsSyncing: false
    property int nodeSelectRequestSeq: 0
    property bool manualSelectRequested: false

    property int statusSeq: 0
    property int nodesSeq: 0
    property int ipdbSeq: 0
    property int blacklistSeq: 0
    property int checkSeq: 0

    function emptyState() {
        return {
            "running": false,
            "phase": "disconnected",
            "mode": "",
            "node": null,
            "since": 0,
            "pid": 0,
            "error": "",
            "error_code": "",
            "tun_interface": "",
            "tun_active": false,
            "proxy_port": 0,
            "health": { "ok": true, "failures": 0, "checked_at": 0, "last_ok": 0 },
            "failovers": 0,
            "switches": 0
        };
    }

    function baseArgs() {
        return [
            "python3", root.helperPath,
            "--data-dir", root.plugin.dataDir,
            "--run-dir", root.plugin.runDir,
            "--cache-dir", root.plugin.cacheDir
        ];
    }

    function settingBool(key) {
        return root.plugin && root.plugin.setting(key, root.defaults[key]) === true;
    }

    function helper(args, cb) {
        if (!root.canExec) {
            let res = { "ok": false, "code": "permission_exec", "error": "The exec permission is not granted" };
            if (cb) cb(res);
            return false;
        }
        let argv = root.baseArgs().concat(args);
        let started = root.plugin.exec(argv, function(code, out, err) {
            let data = null;
            try {
                data = JSON.parse(String(out || "").trim());
            } catch (e) {
                data = null;
            }
            if (!data || typeof data !== "object") {
                let detail = String(err || "").trim();
                if (detail === "") detail = "The helper exited with code " + code;
                data = { "ok": false, "code": "helper_failed", "error": detail };
            }
            if (cb) cb(data, code);
        });
        if (!started) {
            let res = { "ok": false, "code": "permission_exec", "error": "The exec permission is not granted" };
            if (cb) cb(res);
            return false;
        }
        return true;
    }

    function parsePortalsSetting() {
        let raw = root.plugin ? root.plugin.setting("selected_portals", "") : "";
        if (typeof raw === "string" && raw.trim() !== "") {
            try {
                let parsed = JSON.parse(raw);
                if (Array.isArray(parsed)) return parsed;
            } catch (e) {}
        }
        return [];
    }

    function parseTestUrls() {
        let raw = root.plugin ? root.plugin.setting("test_urls_text", root.defaults.test_urls_text) : root.defaults.test_urls_text;
        let parts = String(raw || "").split(/[\n,]+/);
        let urls = [];
        for (let i = 0; i < parts.length; i++) {
            let value = parts[i].trim();
            if (value.indexOf("http://") === 0 || value.indexOf("https://") === 0) urls.push(value);
        }
        if (urls.length === 0) {
            return ["https://x.com", "https://discord.com", "https://www.google.com"];
        }
        return urls.slice(0, 10);
    }

    function splitKeywords(text) {
        let parts = String(text || "").split(/[,;|]+/);
        let out = [];
        let seen = {};
        for (let i = 0; i < parts.length; i++) {
            let phrase = parts[i].replace(/\s+/g, " ").trim().slice(0, 80);
            let lower = phrase.toLowerCase();
            if (phrase !== "" && !seen[lower]) {
                seen[lower] = true;
                out.push(phrase);
            }
        }
        return out;
    }

    function keywordList(key) {
        let legacyKey = key === "include_keywords" ? "include_filter" : "exclude_filter";
        let raw = root.plugin ? root.plugin.setting(key, "") : "";
        if (typeof raw === "string" && raw.trim() !== "") {
            try {
                let parsed = JSON.parse(raw);
                if (Array.isArray(parsed)) {
                    let out = [];
                    let seen = {};
                    for (let i = 0; i < parsed.length; i++) {
                        let phrase = String(parsed[i] || "").replace(/\s+/g, " ").trim().slice(0, 80);
                        let lower = phrase.toLowerCase();
                        if (phrase !== "" && !seen[lower]) {
                            seen[lower] = true;
                            out.push(phrase);
                        }
                    }
                    return out.slice(0, 100);
                }
            } catch (e) {}
        }
        if (!root.plugin) return [];
        let legacy = root.plugin.setting(legacyKey, "");
        if (typeof legacy === "string" && legacy.trim() !== "") return root.splitKeywords(legacy).slice(0, 100);
        return [];
    }

    function setKeywordList(key, list) {
        if (!root.plugin) return;
        root.plugin.setSetting(key, JSON.stringify(list));
    }

    function addKeyword(key, text) {
        let phrase = String(text || "").replace(/\s+/g, " ").trim().slice(0, 80);
        if (phrase === "") return "empty";
        let list = root.keywordList(key);
        let lower = phrase.toLowerCase();
        for (let i = 0; i < list.length; i++) {
            if (list[i].toLowerCase() === lower) return "duplicate";
        }
        if (list.length >= 100) return "limit";
        list.push(phrase);
        root.setKeywordList(key, list);
        return "ok";
    }

    function removeKeyword(key, phrase) {
        let list = root.keywordList(key);
        let lower = String(phrase || "").toLowerCase();
        let next = [];
        for (let i = 0; i < list.length; i++) {
            if (list[i].toLowerCase() !== lower) next.push(list[i]);
        }
        root.setKeywordList(key, next);
    }

    function migrateKeywordSettings() {
        if (!root.plugin) return;
        let pairs = [["include_keywords", "include_filter"], ["exclude_keywords", "exclude_filter"]];
        for (let i = 0; i < pairs.length; i++) {
            let newKey = pairs[i][0];
            let oldKey = pairs[i][1];
            let rawNew = root.plugin.setting(newKey, "");
            let validNew = false;
            if (typeof rawNew === "string" && rawNew.trim() !== "") {
                try {
                    let parsed = JSON.parse(rawNew);
                    validNew = Array.isArray(parsed);
                } catch (e) {}
            }
            if (!validNew) {
                let legacy = root.plugin.setting(oldKey, "");
                let phrases = typeof legacy === "string" ? root.splitKeywords(legacy) : [];
                if (phrases.length > 0) root.plugin.setSetting(newKey, JSON.stringify(phrases));
                if (typeof legacy === "string" && legacy !== "") root.plugin.setSetting(oldKey, "");
            }
        }
    }

    function currentOptions() {
        let s = function(key) { return root.plugin.setting(key, root.defaults[key]); };
        return {
            "mode": s("mode"),
            "portals_mode": s("portals_mode"),
            "portals": root.parsePortalsSetting(),
            "include_keywords": root.keywordList("include_keywords"),
            "exclude_keywords": root.keywordList("exclude_keywords"),
            "auto_select": s("auto_select") === true,
            "auto_failover": s("auto_failover") === true,
            "check_interval": Number(s("check_interval")),
            "failures_before_switch": Number(s("failures_before_switch")),
            "auto_blacklist": s("auto_blacklist") === true,
            "bypass_lan": s("bypass_lan") === true,
            "ipv6": s("ipv6"),
            "tun_interface": String(s("tun_interface")),
            "tun_stack": s("tun_stack"),
            "strict_route": s("strict_route") === true,
            "proxy_port": Number(s("proxy_port")),
            "log_level": s("log_level"),
            "ping_timeout_ms": Number(s("ping_timeout_ms")),
            "ping_concurrency": Number(s("ping_concurrency")),
            "test_urls": root.parseTestUrls(),
            "core_path": String(s("core_path")),
            "auto_update": s("auto_update") === true,
            "auto_update_hours": Number(s("auto_update_hours")),
            "connect_on_login": s("connect_on_login") === true
        };
    }

    function syncOptions(cb) {
        if (!root.canExec) {
            if (cb) cb(false);
            return;
        }
        root.optionsSyncing = true;
        let payload = JSON.stringify(root.currentOptions());
        root.helper(["save-options", payload], function(data) {
            root.optionsSyncing = false;
            let ok = !!(data && data.ok === true);
            if (!ok && data) root.setErrorFrom(data);
            if (cb) cb(ok, data);
        });
    }

    function setErrorFrom(data) {
        if (!data) {
            root.lastErrorCode = "unknown_error";
            root.lastError = "";
            return;
        }
        let code = data.code ? String(data.code) : "";
        if (code === "" && data.error) code = "error";
        root.lastErrorCode = code;
        root.lastError = data.error ? String(data.error) : "";
    }

    function syncBusyFromState() {
        let phase = root.vpnState ? String(root.vpnState.phase || "") : "";
        if (phase === "connected") {
            root.connecting = false;
            root.disconnecting = false;
            root.restarting = false;
            root.lastError = "";
            root.lastErrorCode = "";
        } else if (phase === "error") {
            root.connecting = false;
            root.restarting = false;
            root.lastErrorCode = root.vpnState.error_code ? String(root.vpnState.error_code) : "core_start_failed";
            root.lastError = root.vpnState.error ? String(root.vpnState.error) : "";
        } else if (phase === "disconnected") {
            if (root.disconnecting) root.disconnecting = false;
        }
    }

    function applyVpnState(state) {
        if (!state || typeof state !== "object" || !root.stateReady) return;
        root.vpnState = state;
        let phase = String(state.phase || "disconnected");
        if (phase === "connected") {
            root.connecting = false;
            root.disconnecting = false;
            root.restarting = false;
            root.supervisorRunning = true;
            root.lastError = "";
            root.lastErrorCode = "";
        } else if (phase === "error") {
            root.connecting = false;
            root.restarting = false;
            root.supervisorRunning = false;
            root.lastErrorCode = state.error_code ? String(state.error_code) : "core_start_failed";
            root.lastError = state.error ? String(state.error) : "";
        } else if (phase === "disconnected") {
            root.supervisorRunning = false;
            if (root.disconnecting) root.disconnecting = false;
        } else if (phase === "stopping") {
            root.supervisorRunning = true;
        } else if (phase === "connecting" || phase === "reconnecting") {
            root.supervisorRunning = true;
        }
    }

    function refreshStatus(cb) {
        root.statusSeq += 1;
        let seq = root.statusSeq;
        root.helper(["status"], function(data) {
            if (seq === root.statusSeq && data && data.ok === true) {
                root.status = data;
                root.supervisorRunning = data.supervisor_alive === true;
                if (data.vpn && typeof data.vpn === "object") root.vpnState = data.vpn;
                if (data.scan && typeof data.scan === "object") root.scanState = data.scan;
                root.stateReady = true;
                root.syncBusyFromState();
            }
            if (cb) cb(data);
        });
    }

    function loadNodes(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        root.nodesSeq += 1;
        let seq = root.nodesSeq;
        root.loadingNodes = true;
        root.helper(["nodes"], function(data) {
            if (seq === root.nodesSeq) {
                root.loadingNodes = false;
                if (data && data.ok === true) root.nodesData = data;
            }
            if (cb) cb(data);
        });
    }

    function loadIpdb(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        root.ipdbSeq += 1;
        let seq = root.ipdbSeq;
        root.loadingIpdb = true;
        root.helper(["ipdb"], function(data) {
            if (seq === root.ipdbSeq) {
                root.loadingIpdb = false;
                if (data && data.ok === true) root.ipdbData = data;
            }
            if (cb) cb(data);
        });
    }

    function loadBlacklist(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        root.blacklistSeq += 1;
        let seq = root.blacklistSeq;
        root.loadingBlacklist = true;
        root.helper(["blacklist-list"], function(data) {
            if (seq === root.blacklistSeq) {
                root.loadingBlacklist = false;
                if (data && data.ok === true) root.blacklistItems = data.items || [];
            }
            if (cb) cb(data);
        });
    }

    function reloadConnectedConfig() {
        if (!root.supervisorActive) return;
        root.helper(["ctl", JSON.stringify({ "cmd": "reload" })], function(data) {
            if (data && data.ok === false && data.code && data.code !== "not_running") root.setErrorFrom(data);
            if (data && data.state) root.applyVpnState(data.state);
            root.refreshStatus();
        });
    }

    function applySettingsChanged() {
        if (!root.initialized || root.optionsSyncing) return;
        root.syncOptions(function(ok) {
            if (!ok) return;
            root.refreshStatus();
            root.loadNodes();
            if (root.supervisorActive) root.reloadConnectedConfig();
        });
    }

    function autoUpdateDue(data) {
        if (!root.canNetwork || !data || !data.subscription) return false;
        if (!root.settingBool("auto_update")) return false;
        let sub = data.subscription;
        if (!sub.configured || !sub.updated_ts) return false;
        let hours = Number(root.plugin.setting("auto_update_hours", root.defaults.auto_update_hours));
        if (hours <= 0) hours = 12;
        return (Date.now() / 1000 - Number(sub.updated_ts)) >= hours * 3600;
    }

    function maybeAutoConnect() {
        if (!root.settingBool("connect_on_login")) return;
        if (root.supervisorActive || root.connecting) return;
        if (!root.status || !root.status.subscription || !root.status.subscription.configured) return;
        root.connect(true);
    }

    function initialLoad() {
        if (!root.plugin) return;
        root.migrateKeywordSettings();
        root.initialized = true;
        root.syncOptions(function() {
            root.refreshStatus(function(data) {
                if (!data || data.ok !== true) {
                    root.setErrorFrom(data);
                    return;
                }
                root.loadNodes();
                if (data.ipdb && data.ipdb.available !== true && root.canNetwork && !root.updatingIpdb) {
                    root.updateIpdb(function() {
                        root.refreshStatus(function() {
                            root.maybeAutoConnect();
                        });
                    }, true);
                    return;
                }
                if (root.autoUpdateDue(data)) {
                    root.updateSubscription(true, function() {
                        root.maybeAutoConnect();
                    });
                } else {
                    root.maybeAutoConnect();
                }
            });
        });
    }

    function requestPrepare(silent) {
        root.helper(["prepare"], function(prep) {
            if (!prep || prep.ok !== true) {
                if (prep && prep.code === "ipdb_missing" && root.canNetwork && !root.ipdbRetryUsed) {
                    root.ipdbRetryUsed = true;
                    root.updateIpdb(function() {
                        root.requestPrepare(silent);
                    }, true);
                    return;
                }
                root.connecting = false;
                root.setErrorFrom(prep);
                return;
            }
            root.lastWarningCode = (prep.warnings && prep.warnings.indexOf("selective_empty") !== -1) ? "selective_empty" : "";
            root.launchSupervisor();
        });
    }

    function connect(silent) {
        if (root.connecting || root.disconnecting || root.restarting) return;
        if (!root.canExec) {
            root.lastErrorCode = "permission_exec";
            root.lastError = "";
            return;
        }
        if (!root.canNetwork) {
            root.lastErrorCode = "permission_network";
            root.lastError = "";
            return;
        }
        if (root.supervisorActive || root.connected) return;
        root.connecting = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.lastNoticeCode = "";
        root.lastWarningCode = "";
        root.ipdbRetryUsed = false;
        root.syncOptions(function(ok) {
            if (!ok) {
                root.connecting = false;
                root.lastErrorCode = "options_failed";
                return;
            }
            root.requestPrepare(silent === true);
        });
    }

    function launchSupervisor() {
        if (root.supervisorLaunched) return;
        if (!root.canExec) {
            root.connecting = false;
            root.lastErrorCode = "permission_exec";
            root.lastError = "";
            return;
        }
        if (!root.canNetwork) {
            root.connecting = false;
            root.lastErrorCode = "permission_network";
            root.lastError = "";
            return;
        }
        root.supervisorLaunched = true;
        // The supervisor must be a tracked job so that revoking exec or
        // unloading the plugin stops the tunnel automatically.
        let job = root.plugin.run(root.baseArgs().concat(["supervise"]), {
            "onExit": function(code, out, err) {
                root.supervisorJob = null;
                root.supervisorLaunched = false;
                root.supervisorRunning = false;
                if (root.connecting) root.connecting = false;
                if (root.disconnecting) root.disconnecting = false;
                if (root.restarting) root.restarting = false;
                let hadExec = root.canExec;
                if (!hadExec) root.vpnState = root.emptyState();
                root.refreshStatus(function(data) {
                    if (!hadExec) return;
                    if (code !== 0 && code !== -2 && root.lastErrorCode === "") {
                        root.lastErrorCode = "core_start_failed";
                        if (data && data.vpn && data.vpn.error) root.lastError = String(data.vpn.error);
                    }
                });
            }
        });
        if (!job) {
            root.supervisorLaunched = false;
            root.connecting = false;
            root.lastErrorCode = "permission_exec";
            root.lastError = "";
            return;
        }
        root.supervisorJob = job;
        connectTimer.restart();
    }

    function disconnect() {
        if (root.disconnecting) return;
        if (!root.canExec) {
            root.supervisorLaunched = false;
            root.supervisorRunning = false;
            root.connecting = false;
            root.disconnecting = false;
            root.restarting = false;
            root.vpnState = root.emptyState();
            return;
        }
        root.disconnecting = true;
        root.connecting = false;
        root.lastError = "";
        root.lastErrorCode = "";
        root.helper(["ctl", JSON.stringify({ "cmd": "disconnect" })], function(data) {
            if (!data || data.ok !== true) {
                if (!data || data.code !== "not_running") root.setErrorFrom(data);
                root.disconnecting = false;
                root.supervisorRunning = false;
                root.refreshStatus();
                return;
            }
            disconnectTimer.restart();
        });
    }

    onCanExecChanged: {
        if (!root.canExec) {
            root.supervisorJob = null;
            root.supervisorLaunched = false;
            root.supervisorRunning = false;
            root.connecting = false;
            root.disconnecting = false;
            root.restarting = false;
            root.vpnState = root.emptyState();
        } else if (root.initialized) {
            root.refreshStatus();
        }
    }

    onCanNetworkChanged: {
        if (!root.canNetwork) {
            if (root.scanning || root.selectingBest) root.cancelScan();
            if (root.supervisorLaunched || root.supervisorRunning || root.supervisorActive || root.vpnState.running === true) {
                root.disconnect();
            }
        }
    }

    function restartTunnel() {
        if (root.restarting || !root.connected) return;
        root.restarting = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.helper(["ctl", JSON.stringify({ "cmd": "restart" })], function(data) {
            root.restarting = false;
            if (!data || data.ok !== true) root.setErrorFrom(data);
            else if (data.state) root.applyVpnState(data.state);
            root.refreshStatus();
        });
    }

    function afterActiveChanged(chosen, done) {
        root.loadNodes();
        root.refreshStatus();
        if (root.supervisorActive) {
            root.helper(["ctl", JSON.stringify({ "cmd": "reload" })], function(data) {
                if (data && data.ok === false) root.setErrorFrom(data);
                if (data && data.state) root.applyVpnState(data.state);
                root.refreshStatus(function() {
                    if (done) done(true);
                });
            });
        } else {
            root.refreshStatus(function() {
                if (done) done(true);
            });
        }
    }

    function selectBest(done) {
        if (!root.canExec) {
            root.lastErrorCode = "permission_exec";
            root.lastError = "";
            if (done) done(false);
            return;
        }
        if (!root.canNetwork) {
            root.lastErrorCode = "permission_network";
            root.lastError = "";
            if (done) done(false);
            return;
        }
        if (root.selectingBest || root.scanning) {
            if (done) done(false);
            return;
        }
        root.selectingBest = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.helper(["select-best"], function(data) {
            root.selectingBest = false;
            root.loadNodes();
            if (data && data.ok === true) {
                root.lastNoticeCode = data.warning === "traffic_unverified" ? "selected_unverified" : "selected_best";
                root.afterActiveChanged(data.chosen, done);
            } else {
                if (!(data && data.code === "scan_cancelled")) root.setErrorFrom(data);
                root.refreshStatus();
                if (done) done(false);
            }
        });
    }

    function runScan(thenSelect, done) {
        if (!root.canExec) {
            root.lastErrorCode = "permission_exec";
            root.lastError = "";
            if (done) done(false);
            return;
        }
        if (!root.canNetwork) {
            root.lastErrorCode = "permission_network";
            root.lastError = "";
            if (done) done(false);
            return;
        }
        if (root.scanning || root.selectingBest) {
            if (done) done(false);
            return;
        }
        root.scanning = true;
        root.scanCancelRequested = false;
        root.lastError = "";
        root.lastErrorCode = "";
        root.scanState = { "running": true, "phase": "ping", "total": 0, "done": 0, "ok": 0 };
        root.helper(["scan"], function(data) {
            root.scanning = false;
            root.scanCancelRequested = false;
            root.loadNodes();
            if (!data || data.ok !== true) {
                root.setErrorFrom(data);
                root.refreshStatus();
                if (done) done(false);
                return;
            }
            if (thenSelect === true && data.cancelled !== true) {
                root.selectBest(done);
            } else {
                root.refreshStatus(function() {
                    if (done) done(data.cancelled !== true);
                });
            }
        });
    }

    function cancelScan() {
        if (!root.scanning && !root.selectingBest) return;
        root.scanCancelRequested = true;
        root.helper(["cancel-scan"], function() {});
    }

    function addSubscription(url, cb) {
        if (!root.canExec) {
            root.lastErrorCode = "permission_exec";
            if (cb) cb(false);
            return;
        }
        if (root.addingSub) {
            if (cb) cb(false);
            return;
        }
        let value = String(url || "").trim();
        if (value === "") {
            root.lastErrorCode = "empty_url";
            root.lastError = "";
            if (cb) cb(false);
            return;
        }
        let lower = value.toLowerCase();
        if (!root.canNetwork && (lower.indexOf("http://") === 0 || lower.indexOf("https://") === 0)) {
            root.lastErrorCode = "permission_network";
            root.lastError = "";
            if (cb) cb(false);
            return;
        }
        root.addingSub = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.lastNoticeCode = "";
        let filePath = root.plugin.runDir + "/secret_input.txt";
        secretWriter.setText(value + "\n");
        root.helper(["add-subscription", "--file", filePath], function(data) {
            root.addingSub = false;
            if (data && data.ok === true) {
                root.lastNoticeCode = "subscription_added";
                root.loadNodes();
                root.reloadConnectedConfig();
                root.refreshStatus(function() {
                    if (cb) cb(true);
                });
            } else {
                root.setErrorFrom(data);
                if (cb) cb(false);
            }
        });
    }

    function removeSubscription(id, cb) {
        if (!root.canExec) {
            if (cb) cb(false);
            return;
        }
        root.helper(["remove-subscription", "--id", String(id)], function(data) {
            if (data && data.ok === true) {
                root.lastNoticeCode = "subscription_removed";
                root.loadNodes();
                root.reloadConnectedConfig();
                root.refreshStatus(function() {
                    if (cb) cb(true);
                });
            } else {
                root.setErrorFrom(data);
                if (cb) cb(false);
            }
        });
    }

    function reorderSubscriptions(ids, cb) {
        if (!root.canExec) {
            if (cb) cb(false);
            return;
        }
        root.helper(["reorder-subscriptions", JSON.stringify(ids || [])], function(data) {
            if (data && data.ok === true) {
                if (root.supervisorActive) root.reloadConnectedConfig();
                root.refreshStatus(function() {
                    if (cb) cb(true);
                });
            } else {
                root.setErrorFrom(data);
                root.refreshStatus();
                if (cb) cb(false);
            }
        });
    }

    function updateSubscription(silent, cb, forceSelect) {
        if (!root.canExec || root.updatingSub) {
            if (cb) cb(false);
            return;
        }
        if (!root.canNetwork) {
            if (silent === true) {
                if (root.plugin && root.plugin.log) root.plugin.log.warn("Subscription auto-update skipped: network permission is not granted");
            } else {
                root.lastErrorCode = "permission_network";
                root.lastError = "";
            }
            if (cb) cb(false);
            return;
        }
        if (silent !== true) {
            root.lastError = "";
            root.lastErrorCode = "";
            root.lastNoticeCode = "";
        }
        root.updatingSub = true;
        root.helper(["update-subscription"], function(data) {
            if (data && data.ok === true) {
                if (silent !== true) {
                    root.lastNoticeCode = data.partial === true ? "subscription_updated_partial" : "subscription_updated";
                } else if (data.partial === true && root.plugin && root.plugin.log) {
                    root.plugin.log.warn("Subscription auto-update failed for some subscriptions");
                }
                root.afterSubscriptionChanged(function() {
                    root.updatingSub = false;
                    if (cb) cb(true);
                }, forceSelect === true);
            } else {
                root.updatingSub = false;
                if (silent === true) {
                    if (root.plugin && root.plugin.log) root.plugin.log.warn("Subscription auto-update failed: " + (data && data.error ? data.error : "unknown error"));
                } else {
                    root.setErrorFrom(data);
                }
                root.refreshStatus();
                if (cb) cb(false);
            }
        });
    }

    function afterSubscriptionChanged(done, forceSelect) {
        root.loadNodes();
        root.syncOptions(function() {
            if (root.settingBool("auto_select") || forceSelect === true) {
                root.runScan(true, function() {
                    root.refreshStatus();
                    if (done) done();
                });
            } else {
                root.reloadConnectedConfig();
                root.refreshStatus(function() {
                    if (done) done();
                });
            }
        });
    }

    function activateNode(id, cb) {
        if (root.activatingNode) return;
        root.activatingNode = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.helper(["activate-node", "--id", String(id)], function(data) {
            root.activatingNode = false;
            if (data && data.ok === true) {
                if (data.state) root.applyVpnState(data.state);
                root.loadNodes();
                root.refreshStatus(function() {
                    if (cb) cb(data);
                });
            } else {
                root.setErrorFrom(data);
                if (cb) cb(data || { "ok": false, "code": "error" });
            }
        });
    }

    function verifyNode(id, cb) {
        if (!root.canExec) {
            root.verifyErrorCode = "permission_exec";
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        if (!root.canNetwork) {
            root.verifyErrorCode = "permission_network";
            if (cb) cb({ "ok": false, "code": "permission_network" });
            return;
        }
        if (root.verifyingNode) return;
        root.verifyingNode = true;
        root.verifyingNodeId = String(id);
        root.verifyErrorCode = "";
        root.helper(["verify-node", String(id)], function(data) {
            root.verifyingNode = false;
            root.verifyingNodeId = "";
            root.loadNodes();
            if (data && data.ok === true) {
                if (cb) cb(data);
            } else {
                root.verifyErrorCode = data && data.code ? String(data.code) : "error";
                if (cb) cb(data || { "ok": false, "code": "error" });
            }
        });
    }

    function nextNode(cb) {
        root.helper(["next-node"], function(data) {
            if (data && data.ok === true) {
                if (data.state) root.applyVpnState(data.state);
                root.refreshStatus();
                root.loadNodes();
            } else {
                root.setErrorFrom(data);
            }
            if (cb) cb(data);
        });
    }

    function applyBlacklistResult(data, reload, cb) {
        if (data && data.ok === true) {
            if (data.items) root.blacklistItems = data.items;
            if (data.state) root.applyVpnState(data.state);
            root.loadNodes();
            root.refreshStatus();
            if (reload && root.supervisorActive) root.reloadConnectedConfig();
            if (cb) cb(true);
        } else {
            root.setErrorFrom(data);
            if (cb) cb(false);
        }
    }

    function blacklistAddNode(id, cb) {
        root.helper(["blacklist-add", "--node-id", String(id)], function(data) {
            root.applyBlacklistResult(data, true, cb);
        });
    }

    function blacklistAddCurrent(cb) {
        root.helper(["blacklist-add", "--current"], function(data) {
            root.applyBlacklistResult(data, false, cb);
        });
    }

    function blacklistAddManual(target, reason, cb) {
        root.helper(["blacklist-add", "--target", String(target), "--reason", String(reason)], function(data) {
            root.applyBlacklistResult(data, true, cb);
        });
    }

    function blacklistRemove(key, cb) {
        root.helper(["blacklist-remove", "--key", String(key)], function(data) {
            root.applyBlacklistResult(data, true, cb);
        });
    }

    function blacklistClear(cb) {
        root.helper(["blacklist-clear"], function(data) {
            root.applyBlacklistResult(data, true, cb);
        });
    }

    function updateIpdb(cb, silent) {
        if (!root.canExec) {
            root.lastErrorCode = "permission_exec";
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        if (!root.canNetwork) {
            root.lastErrorCode = "permission_network";
            if (cb) cb({ "ok": false, "code": "permission_network" });
            return;
        }
        if (root.updatingIpdb) {
            if (cb) cb({ "ok": false, "code": "busy" });
            return;
        }
        root.updatingIpdb = true;
        if (silent !== true) {
            root.lastError = "";
            root.lastErrorCode = "";
            root.lastNoticeCode = "";
            root.lastWarningCode = "";
        }
        root.helper(["update-ipdb"], function(data) {
            root.updatingIpdb = false;
            if (data && data.ok === true) {
                if (silent !== true) root.lastNoticeCode = "ipdb_updated";
                root.loadIpdb();
                root.refreshStatus();
                if (root.supervisorActive) root.reloadConnectedConfig();
                if (cb) cb(data);
            } else {
                if (silent !== true) root.setErrorFrom(data);
                else if (root.plugin && root.plugin.log) root.plugin.log.warn("IP list update failed: " + (data && data.error ? data.error : "unknown error"));
                root.refreshStatus();
                if (cb) cb(data || { "ok": false, "code": "fetch_failed" });
            }
        });
    }

    function runCheck(cb) {
        if (!root.canExec) {
            root.checkErrorCode = "permission_exec";
            root.checkErrorDetail = "";
            if (cb) cb({ "ok": false, "code": "permission_exec" });
            return;
        }
        if (!root.canNetwork) {
            root.checkErrorCode = "permission_network";
            root.checkErrorDetail = "";
            if (cb) cb({ "ok": false, "code": "permission_network" });
            return;
        }
        root.checkSeq += 1;
        let seq = root.checkSeq;
        root.checking = true;
        root.checkResult = null;
        root.checkErrorCode = "";
        root.checkErrorDetail = "";
        root.helper(["check"], function(data) {
            if (seq !== root.checkSeq) return;
            root.checking = false;
            if (data && data.ok === true) {
                root.checkResult = data;
            } else {
                root.checkErrorCode = data && data.code ? String(data.code) : "check_failed";
                root.checkErrorDetail = data && data.error ? String(data.error) : "";
            }
            if (cb) cb(data);
        });
    }

    function loadDiagnostics(cb) {
        root.loadingDiagnostics = true;
        root.helper(["doctor"], function(data) {
            root.loadingDiagnostics = false;
            if (data && data.ok === true) root.diagnostics = data.checks || [];
            else root.setErrorFrom(data);
            if (cb) cb(data);
        });
    }

    function loadLogs(cb) {
        root.loadingLogs = true;
        root.helper(["logs", "--lines", "300"], function(data) {
            root.loadingLogs = false;
            if (data && data.ok === true) root.logsText = String(data.text || "");
            else root.logsText = data && data.error ? String(data.error) : "";
            if (cb) cb(data);
        });
    }

    function resetSettings() {
        let keys = Object.keys(root.defaults);
        for (let i = 0; i < keys.length; i++) {
            root.plugin.setSetting(keys[i], root.defaults[keys[i]]);
        }
        root.lastNoticeCode = "settings_reset";
        root.lastError = "";
        root.lastErrorCode = "";
    }

    function clearMessages() {
        root.lastError = "";
        root.lastErrorCode = "";
        root.lastNoticeCode = "";
        root.lastWarningCode = "";
    }

    function requestManualSelect() {
        root.manualSelectRequested = true;
        root.nodeSelectRequestSeq += 1;
    }

    function consumeManualSelectRequest() {
        if (!root.manualSelectRequested) return false;
        root.manualSelectRequested = false;
        return true;
    }

    function fetchInstallPlan(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        root.helper(["install-plan"], function(data) {
            if (cb) cb(data || { "ok": false, "code": "helper_failed", "error": "" });
        });
    }

    function openInstallTerminal(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        if (root.installingCore) {
            if (cb) cb({ "ok": false, "code": "busy", "error": "" });
            return;
        }
        root.installingCore = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.lastNoticeCode = "";
        root.helper(["install-core"], function(data) {
            root.installingCore = false;
            if (data && data.ok === true) {
                if (data.already === true) root.refreshStatus();
                else root.lastNoticeCode = "install_started";
            }
            if (cb) cb(data || { "ok": false, "code": "terminal_failed", "error": "" });
        });
    }

    function fetchTunPlan(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        root.helper(["tun-plan"], function(data) {
            if (cb) cb(data || { "ok": false, "code": "helper_failed", "error": "" });
        });
    }

    function openTunGrantTerminal(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        if (root.grantingTun) {
            if (cb) cb({ "ok": false, "code": "busy", "error": "" });
            return;
        }
        root.grantingTun = true;
        root.lastError = "";
        root.lastErrorCode = "";
        root.lastNoticeCode = "";
        root.helper(["grant-tun"], function(data) {
            root.grantingTun = false;
            if (data && data.ok === true) {
                if (data.already === true) root.refreshStatus();
                else root.lastNoticeCode = "tun_grant_started";
            }
            if (cb) cb(data || { "ok": false, "code": "terminal_failed", "error": "" });
        });
    }

    Connections {
        target: root.plugin
        ignoreUnknownSignals: true
        function onSettingsChanged() {
            if (!root.initialized) return;
            optionsDebounce.restart();
        }
    }

    Timer {
        id: optionsDebounce
        interval: 280
        repeat: false
        onTriggered: root.applySettingsChanged()
    }

    Timer {
        id: connectTimer
        interval: 11000
        repeat: false
        onTriggered: {
            if (!root.connecting) return;
            root.refreshStatus(function() {
                if (root.connecting && !root.connected) {
                    root.connecting = false;
                    root.lastErrorCode = "start_timeout";
                    root.lastError = "";
                }
            });
        }
    }

    Timer {
        id: disconnectTimer
        interval: 4500
        repeat: false
        onTriggered: {
            root.refreshStatus(function(data) {
                if (!data || data.supervisor_alive !== true) {
                    root.disconnecting = false;
                    root.supervisorRunning = false;
                }
            });
        }
    }

    // The state and scan files can be created after the plugin loads, so a
    // coarse reload timer backs up the file watchers while work is active.
    Timer {
        id: statePollTimer
        interval: 900
        repeat: true
        running: root.initialized && (root.supervisorLaunched || root.supervisorRunning || root.connecting || root.connected || root.disconnecting || root.restarting)
        onTriggered: stateFile.reload()
    }

    Timer {
        id: scanPollTimer
        interval: 550
        repeat: true
        running: root.initialized && (root.scanning || root.selectingBest || root.verifyingNode)
        onTriggered: scanFile.reload()
    }

    FileView {
        id: stateFile
        path: root.plugin ? (root.plugin.runDir + "/state.json") : ""
        watchChanges: true
        preload: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            let raw = typeof text === "function" ? text() : text;
            try {
                root.applyVpnState(JSON.parse(String(raw || "").trim()));
            } catch (e) {}
        }
    }

    FileView {
        id: scanFile
        path: root.plugin ? (root.plugin.runDir + "/scan.json") : ""
        watchChanges: true
        preload: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            let raw = typeof text === "function" ? text() : text;
            try {
                let obj = JSON.parse(String(raw || "").trim());
                if (obj && typeof obj === "object") root.scanState = obj;
            } catch (e) {}
        }
    }

    FileView {
        id: secretWriter
        path: root.plugin ? (root.plugin.runDir + "/secret_input.txt") : ""
        preload: false
        printErrors: false
    }

    onLoaded: {
        root.initialLoad();
    }

    Ipc {
        function state(): string {
            return JSON.stringify(root.vpnState);
        }

        function status(): string {
            return JSON.stringify(root.status || {});
        }

        function reloadData(): string {
            root.initialLoad();
            return "ok";
        }

        function connectTunnel(): string {
            root.connect(false);
            return "started";
        }

        function disconnectTunnel(): string {
            root.disconnect();
            return "started";
        }

        function restartTunnel(): string {
            root.restartTunnel();
            return "started";
        }

        function updateSubscriptionNow(): string {
            root.updateSubscription(false, null);
            return "started";
        }

        function updateIpdbNow(): string {
            root.updateIpdb(null, false);
            return "started";
        }

        function scanNow(): string {
            root.runScan(false, null);
            return "started";
        }

        function selectBestNow(): string {
            root.selectBest(null);
            return "started";
        }

        function scanAndSelectNow(): string {
            root.runScan(true, null);
            return "started";
        }

        function checkNow(): string {
            root.runCheck(null);
            return "started";
        }

        function saveOptionsNow(): string {
            root.syncOptions(null);
            return "ok";
        }
    }
}
