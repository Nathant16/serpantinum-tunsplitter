#!/usr/bin/env python3
"""TunSplitter plugin helper.

The helper is split into short-lived commands that return JSON to the QML UI and
one long-running `supervise` command that owns the sing-box process while the
tunnel is connected. All persistent files live in the plugin data directory;
the run directory only holds the control socket, live state and progress data.

No command downloads or executes code from the network. The only programs
started are the user's `sing-box` binary, short helper subprocesses, and the
user's terminal emulator when the user opens the optional install command.
"""

import argparse
import base64
import concurrent.futures
import ctypes
import errno
import hashlib
import ipaddress
import json
import os
import re
import secrets
import select
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import unicodedata
import urllib.parse
import urllib.request
from datetime import datetime, timezone

APP_NAME = "TunSplitter"
IPDB_URL = "https://iplist.opencck.org/?format=json&data=cidr4"
IPDB_TIMEOUT = 25
HTTP_TIMEOUT = 15
SUBSCRIPTION_UA = "v2rayNG/1.8.23 (sing-box; Linux x86_64)"
SCRIPT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORTAL_GROUPS_FILE = os.path.join(SCRIPT_DIR, "portal_groups.json")
if not os.path.exists(PORTAL_GROUPS_FILE):
    _local_groups = os.path.join(os.path.dirname(os.path.abspath(__file__)), "portal_groups.json")
    if os.path.exists(_local_groups):
        PORTAL_GROUPS_FILE = _local_groups

DEFAULT_OPTIONS = {
    "mode": "selective",
    "portals_mode": "all",
    "portals": [],
    "include_keywords": [],
    "exclude_keywords": [],
    "auto_select": True,
    "auto_failover": True,
    "check_interval": 30,
    "failures_before_switch": 2,
    "auto_blacklist": True,
    "bypass_lan": True,
    "ipv6": "off",
    "tun_interface": "tun0",
    "tun_stack": "mixed",
    "strict_route": False,
    "proxy_port": 2080,
    "log_level": "warn",
    "ping_timeout_ms": 1500,
    "ping_concurrency": 16,
    "test_urls": [
        "https://x.com",
        "https://discord.com",
        "https://www.google.com",
    ],
    "core_path": "",
    "auto_update": False,
    "auto_update_hours": 12,
    "connect_on_login": False,
}

BLACKLIST_REASON_USER = "Blocked by user"
BLACKLIST_REASON_FAILED = "Failed traffic check"
BLACKLIST_REASON_HEALTH = "Health check failed"


class HelperError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


# ---------------------------------------------------------------------------
# Files and small utilities
# ---------------------------------------------------------------------------

class Paths:
    def __init__(self, data_dir, run_dir, cache_dir):
        self.data_dir = os.path.abspath(data_dir)
        self.run_dir = os.path.abspath(run_dir)
        self.cache_dir = os.path.abspath(cache_dir)
        self.logs_dir = os.path.join(self.data_dir, "logs")
        for folder in (self.data_dir, self.run_dir, self.cache_dir, self.logs_dir):
            try:
                os.makedirs(folder, exist_ok=True)
                os.chmod(folder, 0o700)
            except OSError:
                pass
        self.options = os.path.join(self.data_dir, "options.json")
        self.subscriptions = os.path.join(self.data_dir, "subscriptions.json")
        self.sub_nodes = os.path.join(self.data_dir, "sub_nodes.json")
        self.subscription = os.path.join(self.data_dir, "subscription.json")
        self.cached_nodes = os.path.join(self.data_dir, "cached-nodes.txt")
        self.nodes = os.path.join(self.data_dir, "nodes.json")
        self.active = os.path.join(self.data_dir, "active-node.json")
        self.blacklist = os.path.join(self.data_dir, "blacklist.json")
        self.ipdb = os.path.join(self.data_dir, "ipdb.json")
        self.ipdb_meta = os.path.join(self.data_dir, "ipdb-meta.json")
        self.config = os.path.join(self.data_dir, "config.json")
        self.config_prev = os.path.join(self.data_dir, "config.prev.json")
        self.state = os.path.join(self.run_dir, "state.json")
        self.scan = os.path.join(self.run_dir, "scan.json")
        self.scan_cancel = os.path.join(self.run_dir, "scan.cancel")
        self.socket = os.path.join(self.run_dir, "ctl.sock")
        self.supervisor_lock = os.path.join(self.run_dir, "supervisor.lock")
        self.singbox_log = os.path.join(self.logs_dir, "sing-box.log")
        self.tunnel_log = os.path.join(self.logs_dir, "tunsplitter.log")


def now_iso():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def format_timestamp(value):
    text = str(value or "").strip()
    if not text:
        return ""
    try:
        dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone().strftime("%d.%m.%Y %H:%M")
    except Exception:
        return text


def now_ts():
    return int(time.time())


def read_json(path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except Exception:
        return default


def atomic_write_text(path, text, mode=0o600):
    directory = os.path.dirname(os.path.abspath(path))
    try:
        os.makedirs(directory, exist_ok=True)
    except OSError:
        pass
    tmp = "%s.tmp.%d.%d" % (path, os.getpid(), int(time.time() * 1000) % 100000)
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
        return True
    except Exception:
        try:
            if os.path.exists(tmp):
                os.unlink(tmp)
        except OSError:
            pass
        return False


def atomic_write_json(path, obj, mode=0o600, compact=False):
    if compact:
        text = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
    else:
        text = json.dumps(obj, ensure_ascii=False, indent=2)
    return atomic_write_text(path, text + "\n", mode)


def write_json_inplace(path, obj, mode=0o600):
    """Write a small JSON file in place so FileView watchChanges sees the update."""
    try:
        data = json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n"
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(data)
            handle.flush()
        try:
            os.chmod(path, mode)
        except OSError:
            pass
        return True
    except Exception:
        return False


def append_log(path, text, max_bytes=400000):
    try:
        if os.path.exists(path) and os.path.getsize(path) > max_bytes:
            backup = path + ".1"
            try:
                os.replace(path, backup)
                os.chmod(backup, 0o600)
            except OSError:
                try:
                    os.unlink(path)
                except OSError:
                    pass
        with open(path, "a", encoding="utf-8") as handle:
            handle.write("%s %s\n" % (now_iso(), text))
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
    except Exception:
        pass


def strip_ansi(text):
    return re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", str(text or ""))


def sanitize(text, secrets_list):
    if not text:
        return ""
    result = strip_ansi(str(text))
    for secret in secrets_list:
        if secret and len(secret) >= 4 and secret in result:
            result = result.replace(secret, "***")
    result = re.sub(r"(?:vless|hysteria2|hy2)://[^\s\"']+", "***", result)
    return result


def display_name(value):
    """Keep readable letters, numbers and punctuation; drop symbol glyphs that render poorly."""
    text = str(value or "").strip()
    kept = []
    for ch in text:
        code = ord(ch)
        if code < 128 or ch in "\u2116\u2019\u2018\u201c\u201d\u00ab\u00bb\u2014\u2013\u2026":
            kept.append(ch)
            continue
        category = unicodedata.category(ch)
        if category.startswith("L") or category.startswith("N") or category.startswith("P") or category.startswith("Z"):
            kept.append(ch)
    cleaned = re.sub(r"\s+", " ", "".join(kept)).strip()
    cleaned = cleaned.strip(" |/-\u2014\u2013")
    cleaned = re.sub(r"^[|/\-\u2014\u2013\s]+", "", cleaned)
    return cleaned if cleaned != "" else text


def blacklist_view(items):
    out = []
    for item in items or []:
        if not isinstance(item, dict):
            continue
        view = dict(item)
        view["name"] = display_name(item.get("name") or item.get("key") or "")
        out.append(view)
    return out


def collect_secrets(paths):
    values = []
    urls = []
    stored = read_json(paths.subscriptions, {}) or {}
    for item in stored.get("items", []) if isinstance(stored, dict) else []:
        if isinstance(item, dict) and item.get("url"):
            urls.append(str(item["url"]))
    legacy = read_json(paths.subscription, {}) or {}
    if isinstance(legacy, dict) and legacy.get("url"):
        urls.append(str(legacy["url"]))
    for url in urls:
        values.append(url)
        parsed = urllib.parse.urlparse(url)
        if parsed.query:
            values.append(parsed.query)
    nodes = []
    mapping = read_json(paths.sub_nodes, {}) or {}
    if isinstance(mapping, dict):
        for items in mapping.values():
            if isinstance(items, list):
                nodes.extend(items)
    if not nodes:
        legacy_nodes = read_json(paths.nodes, []) or []
        if isinstance(legacy_nodes, list):
            nodes = legacy_nodes
    for node in nodes:
        if not isinstance(node, dict):
            continue
        if node.get("raw_url"):
            values.append(str(node["raw_url"]))
        outbound = node.get("outbound") or {}
        for key in ("uuid", "password"):
            if outbound.get(key):
                values.append(str(outbound[key]))
    return values


def valid_port(value, default=0):
    try:
        port = int(value)
    except Exception:
        return default
    if 1 <= port <= 65535:
        return port
    return default


def find_free_port(preferred=None):
    candidates = []
    if preferred and valid_port(preferred):
        candidates.append(int(preferred))
    for _ in range(30):
        candidates.append(19090 + secrets.randbelow(800))
    for port in candidates:
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("127.0.0.1", port))
            sock.close()
            return port
        except OSError:
            sock.close()
    return 19090


def is_root():
    return hasattr(os, "geteuid") and os.geteuid() == 0


# ---------------------------------------------------------------------------
# Options
# ---------------------------------------------------------------------------

def clean_keyword_list(value):
    if isinstance(value, str):
        parts = re.split(r"[,;|]", value) if value.strip() else []
    elif isinstance(value, (list, tuple)):
        parts = list(value)
    else:
        parts = []
    result = []
    seen = set()
    for part in parts:
        phrase = re.sub(r"\s+", " ", str(part)).strip()[:80]
        if phrase and phrase.lower() not in seen:
            seen.add(phrase.lower())
            result.append(phrase)
    return result[:100]


def load_options(paths):
    stored = read_json(paths.options, {}) or {}
    options = dict(DEFAULT_OPTIONS)
    if isinstance(stored, dict):
        options.update(sanitize_options(stored, strict=False))
    return options


def sanitize_options(raw, strict=True):
    if not isinstance(raw, dict):
        if strict:
            raise HelperError("invalid_options", "Options must be a JSON object")
        return {}
    out = {}
    if "mode" in raw:
        value = str(raw["mode"])
        if value not in ("selective", "full", "proxy"):
            value = "selective"
        out["mode"] = value
    if "portals_mode" in raw:
        value = str(raw["portals_mode"])
        if value not in ("all", "custom"):
            value = "all"
        out["portals_mode"] = value
    if "portals" in raw:
        items = raw["portals"]
        if isinstance(items, list):
            seen = set()
            clean = []
            for item in items:
                name = str(item).strip()
                if name and len(name) <= 120 and name not in seen:
                    seen.add(name)
                    clean.append(name)
            out["portals"] = clean[:1000]
        else:
            out["portals"] = []
    for key, limit in (("core_path", 500), ("tun_interface", 32)):
        if key in raw:
            out[key] = str(raw[key])[:limit]
    if "include_keywords" in raw:
        out["include_keywords"] = clean_keyword_list(raw.get("include_keywords"))
    elif "include_filter" in raw:
        out["include_keywords"] = clean_keyword_list(raw.get("include_filter"))
    if "exclude_keywords" in raw:
        out["exclude_keywords"] = clean_keyword_list(raw.get("exclude_keywords"))
    elif "exclude_filter" in raw:
        out["exclude_keywords"] = clean_keyword_list(raw.get("exclude_filter"))
    for key in ("auto_select", "auto_failover", "auto_blacklist", "bypass_lan", "strict_route", "auto_update", "connect_on_login"):
        if key in raw:
            out[key] = bool(raw[key])
    if "check_interval" in raw:
        try:
            value = int(raw["check_interval"])
        except Exception:
            value = 30
        out["check_interval"] = value if value in (10, 15, 30, 60) else 30
    if "failures_before_switch" in raw:
        try:
            value = int(raw["failures_before_switch"])
        except Exception:
            value = 2
        out["failures_before_switch"] = value if value in (2, 3, 5) else 2
    if "ipv6" in raw:
        value = str(raw["ipv6"])
        out["ipv6"] = value if value in ("off", "block") else "off"
    if "tun_stack" in raw:
        value = str(raw["tun_stack"])
        out["tun_stack"] = value if value in ("mixed", "system", "gvisor") else "mixed"
    if "proxy_port" in raw:
        try:
            value = int(raw["proxy_port"])
        except Exception:
            value = 2080
        out["proxy_port"] = value if 1024 <= value <= 65535 else 2080
    if "log_level" in raw:
        value = str(raw["log_level"])
        out["log_level"] = value if value in ("error", "warn", "info", "debug") else "warn"
    if "ping_timeout_ms" in raw:
        try:
            value = int(raw["ping_timeout_ms"])
        except Exception:
            value = 1500
        out["ping_timeout_ms"] = max(300, min(10000, value))
    if "ping_concurrency" in raw:
        try:
            value = int(raw["ping_concurrency"])
        except Exception:
            value = 16
        out["ping_concurrency"] = max(1, min(64, value))
    if "test_urls" in raw:
        items = raw["test_urls"]
        if isinstance(items, list):
            urls = []
            for item in items:
                url = str(item).strip()
                if url.startswith("http://") or url.startswith("https://"):
                    urls.append(url[:300])
            out["test_urls"] = urls[:10]
    if "auto_update_hours" in raw:
        try:
            value = int(raw["auto_update_hours"])
        except Exception:
            value = 12
        out["auto_update_hours"] = value if value in (1, 3, 6, 12, 24) else 12
    if "tun_interface" in out:
        iface = out["tun_interface"].strip()
        out["tun_interface"] = iface if re.match(r"^[A-Za-z0-9_.-]{1,15}$", iface) else "tun0"
    return out


# ---------------------------------------------------------------------------
# Core detection and capabilities
# ---------------------------------------------------------------------------

def find_core_path(options):
    configured = str(options.get("core_path") or "").strip()
    if configured:
        if os.path.sep in configured:
            if os.path.isfile(configured) and os.access(configured, os.X_OK):
                return configured
            return ""
        return shutil.which(configured) or ""
    return shutil.which("sing-box") or ""


def parse_version(text):
    match = re.search(r"sing-box version\s+v?([0-9]+(?:\.[0-9]+)*)", text or "")
    if not match:
        return ""
    return match.group(1)


def core_version(path):
    if not path:
        return ""
    try:
        res = subprocess.run([path, "version"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=4)
        return parse_version(res.stdout or res.stderr)
    except Exception:
        return ""


def version_tuple(version):
    parts = []
    for piece in str(version or "").split("."):
        try:
            parts.append(int(re.sub(r"[^0-9].*$", "", piece) or 0))
        except Exception:
            parts.append(0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def file_has_net_caps(path):
    if not path:
        return False
    if is_root():
        return True
    try:
        data = os.getxattr(path, "security.capability")
    except OSError:
        data = b""
    if len(data) >= 8:
        magic = int.from_bytes(data[0:4], "little")
        effective = bool(magic & 1)
        permitted_low = int.from_bytes(data[4:8], "little")
        need = (1 << 12) | (1 << 13)  # CAP_NET_ADMIN, CAP_NET_RAW
        if effective and (permitted_low & need) == need:
            return True
        return False
    return False


def core_info(options):
    path = find_core_path(options)
    version = core_version(path) if path else ""
    can_tun = file_has_net_caps(path)
    cap_command = ""
    if path and not can_tun:
        cap_command = "sudo setcap cap_net_admin,cap_net_raw+ep %s" % shlex.quote(path)
    return {
        "installed": bool(path),
        "path": path,
        "version": version,
        "can_tun": can_tun,
        "cap_command": cap_command,
        "is_root": is_root(),
    }


def require_core(options, need_tun):
    info = core_info(options)
    if not info["installed"]:
        raise HelperError("core_missing", "sing-box was not found in PATH")
    if need_tun and not info["can_tun"]:
        raise HelperError("tun_permission_missing", "sing-box needs CAP_NET_ADMIN and CAP_NET_RAW for TUN mode")
    return info


TERMINAL_CANDIDATES = [
    ("xdg-terminal-exec", ["--"]),
    ("kitty", []),
    ("foot", []),
    ("ghostty", ["-e"]),
    ("alacritty", ["-e"]),
    ("wezterm", ["start", "--"]),
    ("konsole", ["-e"]),
    ("gnome-terminal", ["--"]),
    ("kgx", ["--"]),
    ("xterm", ["-e"]),
]


def detect_terminal():
    for binary, prefix in TERMINAL_CANDIDATES:
        if shutil.which(binary):
            return binary, prefix
    return None


def terminal_command_argv(terminal, command):
    if not terminal:
        raise HelperError("no_terminal", "Run in a terminal: %s" % command)
    binary, prefix = terminal
    script = (
        str(command)
        + '; rc=$?; printf "\\nExit code: %s\\n" "$rc"; '
        + 'printf "Press Enter to close... "; read -r _'
    )
    return [binary] + prefix + ["sh", "-c", script]


def launch_terminal_command(command):
    terminal = detect_terminal()
    if terminal is None:
        raise HelperError("no_terminal", "Run in a terminal: %s" % command)
    argv = terminal_command_argv(terminal, command)
    try:
        subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
    except Exception as exc:
        raise HelperError("terminal_failed", "Could not open terminal: %s" % exc)
    return terminal[0]


def install_plan():
    managers = [
        ("pacman", ["sudo", "pacman", "-S", "--needed", "sing-box"]),
        ("apt", ["sudo", "apt", "install", "sing-box"]),
        ("dnf", ["sudo", "dnf", "install", "sing-box"]),
        ("zypper", ["sudo", "zypper", "install", "sing-box"]),
        ("apk", ["sudo", "apk", "add", "sing-box"]),
    ]
    chosen = None
    for binary, argv in managers:
        if shutil.which(binary):
            chosen = (binary, argv)
            break
    if chosen is None:
        raise HelperError("install_unsupported", "No supported package manager was found")
    terminal = detect_terminal()
    command = " ".join(chosen[1])
    return {
        "manager": chosen[0],
        "command": command,
        "terminal": terminal[0] if terminal else "",
        "can_open_terminal": bool(terminal),
    }


def cmd_install_plan(paths, options):
    if core_info(options)["installed"]:
        return {"ok": True, "already": True}
    return {"ok": True, "already": False, **install_plan()}


def cmd_install_core(paths, options):
    if core_info(options)["installed"]:
        return {"ok": True, "already": True}
    plan = install_plan()
    terminal = launch_terminal_command(plan["command"])
    return {
        "ok": True,
        "already": False,
        "started": True,
        "manager": plan["manager"],
        "terminal": terminal,
        "command": plan["command"],
    }


def tun_capability_plan(options):
    core = core_info(options)
    if not core["installed"]:
        raise HelperError("core_missing", "sing-box was not found in PATH")
    if core["can_tun"]:
        return {"ok": True, "already": True}
    terminal = detect_terminal()
    return {
        "ok": True,
        "already": False,
        "command": core["cap_command"],
        "terminal": terminal[0] if terminal else "",
        "can_open_terminal": bool(terminal),
    }


def cmd_tun_plan(paths, options):
    return tun_capability_plan(options)


def cmd_grant_tun(paths, options):
    plan = tun_capability_plan(options)
    if plan.get("already") is True:
        return {"ok": True, "already": True}
    terminal = launch_terminal_command(plan["command"])
    return {
        "ok": True,
        "already": False,
        "started": True,
        "terminal": terminal,
        "command": plan["command"],
    }


# ---------------------------------------------------------------------------
# Subscription parsing (compatible with ptvpn 2.6 links)
# ---------------------------------------------------------------------------

def is_ip_address(value):
    try:
        ipaddress.ip_address(str(value).strip("[]"))
        return True
    except ValueError:
        return False


def parse_vless(url_str, tag="proxy"):
    url_str = url_str.strip()
    parsed = urllib.parse.urlparse(url_str)
    if parsed.scheme != "vless":
        raise ValueError("Expected a vless:// link")
    uuid = urllib.parse.unquote(parsed.username or "")
    if not uuid:
        raise ValueError("Missing UUID")
    server = parsed.hostname
    if not server:
        raise ValueError("Missing server address")
    port = parsed.port or 443
    params = urllib.parse.parse_qs(parsed.query)
    name = urllib.parse.unquote(parsed.fragment or ("%s:%d" % (server, port)))

    def get_param(key, default=""):
        return params.get(key, [default])[0]

    flow = get_param("flow")
    security = get_param("security", "none").lower()
    net_type = get_param("type", "tcp").lower()
    if net_type in ("xhttp", "splithttp"):
        raise ValueError("The xhttp transport is not supported in TUN mode")

    outbound = {
        "type": "vless",
        "tag": tag,
        "server": server,
        "server_port": int(port),
        "uuid": uuid,
        "packet_encoding": "xudp",
    }
    if flow:
        outbound["flow"] = flow

    if security in ("reality", "tls"):
        tls_obj = {
            "enabled": True,
            "server_name": get_param("sni", server),
        }
        fp = get_param("fp", "chrome").lower()
        valid_fps = ("chrome", "firefox", "safari", "ios", "android", "edge", "360", "qq")
        if not fp or fp in ("random", "randomized") or fp not in valid_fps:
            fp = "chrome"
        tls_obj["utls"] = {"enabled": True, "fingerprint": fp}
        alpn = get_param("alpn")
        if alpn:
            tls_obj["alpn"] = [item.strip() for item in alpn.split(",") if item.strip()][:8]
        if security == "reality":
            public_key = get_param("pbk")
            if not public_key:
                raise ValueError("Reality requires the pbk parameter")
            reality = {"enabled": True, "public_key": public_key}
            short_id = get_param("sid")
            if short_id:
                reality["short_id"] = short_id
            tls_obj["reality"] = reality
        else:
            insecure = get_param("insecure") or get_param("allowInsecure")
            if insecure in ("1", "true", "True"):
                tls_obj["insecure"] = True
        outbound["tls"] = tls_obj

    path = get_param("path", "/")
    host = get_param("host", "")
    if net_type in ("ws", "websocket"):
        transport = {"type": "ws", "path": path}
        if host:
            transport["headers"] = {"Host": host}
        outbound["transport"] = transport
    elif net_type == "grpc":
        service_name = get_param("serviceName") or get_param("service_name") or path.lstrip("/") or "GunService"
        outbound["transport"] = {"type": "grpc", "service_name": service_name}
    elif net_type == "httpupgrade":
        transport = {"type": "httpupgrade", "path": path}
        if host:
            transport["host"] = host
        outbound["transport"] = transport
    elif net_type in ("http", "h2"):
        transport = {"type": "http", "path": path}
        if host:
            transport["host"] = [host]
        outbound["transport"] = transport

    return {
        "name": name,
        "protocol": "VLESS",
        "server": server,
        "port": int(port),
        "raw_url": url_str,
        "outbound": outbound,
    }


def parse_hysteria2(url_str, tag="proxy"):
    raw_original = url_str.strip()
    working = raw_original
    port_list = []
    try:
        match = re.search(r"://([^@]+@)?([^/\?]+?):(\d[\d,\-]*)([/\?]|$)", working)
        if match:
            port_spec = match.group(3)
            if "," in port_spec or "-" in port_spec:
                for part in port_spec.split(","):
                    part = part.strip()
                    if "-" in part:
                        port_list.append(part.replace("-", ":"))
                    elif part.isdigit():
                        port_list.append("%s:%s" % (part, part))
                first_port = port_spec.split(",")[0].split("-")[0]
                working = working[:match.start(3)] + first_port + working[match.end(3):]
    except Exception:
        pass

    parsed = urllib.parse.urlparse(working)
    if parsed.scheme not in ("hysteria2", "hy2"):
        raise ValueError("Expected a hysteria2:// link")
    server = parsed.hostname
    if not server:
        raise ValueError("Missing server address")
    port = parsed.port or 443
    password = urllib.parse.unquote(parsed.username or parsed.password or "")
    params = urllib.parse.parse_qs(parsed.query)
    name = urllib.parse.unquote(parsed.fragment or ("%s:%d" % (server, port)))

    def get_param(key, default=""):
        return params.get(key, [default])[0]

    if not password and get_param("auth"):
        password = get_param("auth")
    if not password:
        raise ValueError("Missing Hysteria2 authentication password")

    query_mport = get_param("mport")
    if query_mport and not port_list:
        for part in query_mport.split(","):
            part = part.strip()
            if "-" in part or ":" in part:
                port_list.append(part.replace("-", ":"))
            elif part.isdigit():
                port_list.append("%s:%s" % (part, part))

    outbound = {
        "type": "hysteria2",
        "tag": tag,
        "server": server,
        "server_port": int(port),
        "password": password,
    }
    if port_list:
        outbound["server_ports"] = port_list

    obfs_type = get_param("obfs")
    obfs_pass = get_param("obfs-password") or get_param("obfs_password")
    if obfs_type and obfs_type.lower() != "none":
        outbound["obfs"] = {"type": obfs_type, "password": obfs_pass}

    tls_obj = {"enabled": True}
    sni = get_param("sni") or get_param("peer")
    if sni:
        tls_obj["server_name"] = sni
    elif not is_ip_address(server):
        tls_obj["server_name"] = server
    alpn = get_param("alpn")
    if alpn:
        tls_obj["alpn"] = [item.strip() for item in alpn.split(",") if item.strip()][:8]
    insecure = get_param("insecure") or get_param("allowInsecure")
    if insecure in ("1", "true", "True"):
        tls_obj["insecure"] = True
    outbound["tls"] = tls_obj

    return {
        "name": name,
        "protocol": "Hysteria2",
        "server": server,
        "port": int(port),
        "raw_url": raw_original,
        "outbound": outbound,
    }


def parse_any_link(line):
    line = line.strip()
    if not line:
        return None
    if line.startswith("vless://"):
        return parse_vless(line)
    if line.startswith("hysteria2://") or line.startswith("hy2://"):
        return parse_hysteria2(line)
    return None


def decode_subscription_content(raw_text):
    text = (raw_text or "").strip()
    if "vless://" in text or "hysteria2://" in text or "hy2://" in text:
        return text
    cleaned = re.sub(r"\s+", "", text)
    padded = cleaned + "=" * (-len(cleaned) % 4)
    for decoder in (base64.b64decode, base64.urlsafe_b64decode):
        try:
            decoded = decoder(padded).decode("utf-8", errors="ignore")
            if "://" in decoded:
                return decoded
        except Exception:
            continue
    return text


def parse_nodes_from_content(raw_text):
    decoded = decode_subscription_content(raw_text)
    nodes = []
    seen = set()
    for line in decoded.splitlines():
        line = line.strip()
        if not line or line in seen:
            continue
        try:
            parsed = parse_any_link(line)
        except Exception:
            parsed = None
        if not parsed:
            continue
        parsed["name"] = str(parsed.get("name") or "").strip()[:200]
        parsed["id"] = hashlib.sha256(parsed["raw_url"].encode("utf-8")).hexdigest()[:16]
        parsed["ping_ms"] = None
        parsed["http_rtt_ms"] = None
        parsed["resolved_ip"] = ""
        parsed["all_ips"] = []
        seen.add(line)
        nodes.append(parsed)
    return nodes


def http_get(url, timeout=HTTP_TIMEOUT, headers=None):
    request_headers = {"User-Agent": SUBSCRIPTION_UA}
    if headers:
        request_headers.update(headers)
    req = urllib.request.Request(url, headers=request_headers)
    with urllib.request.urlopen(req, timeout=timeout) as response:
        return response.read().decode("utf-8", errors="ignore")


def fetch_subscription_nodes(subscription, old_nodes):
    mode = subscription.get("mode") or "url"
    source = subscription.get("url") or ""
    if not source:
        raise HelperError("not_configured", "No subscription URL is saved")
    if mode == "inline":
        raw_text = source
    else:
        if not (source.startswith("http://") or source.startswith("https://")):
            raise HelperError("invalid_url", "The subscription URL must start with http:// or https://")
        try:
            raw_text = http_get(source, timeout=HTTP_TIMEOUT)
        except Exception as exc:
            detail = str(exc).replace(source, "<subscription>")
            raise HelperError("fetch_failed", "Could not fetch the subscription: %s" % detail)
    nodes = parse_nodes_from_content(raw_text)
    if not nodes:
        raise HelperError("no_nodes", "No supported VLESS or Hysteria2 links were found")
    old_by_id = {}
    for node in old_nodes or []:
        if isinstance(node, dict) and node.get("id"):
            old_by_id[node["id"]] = node
    for node in nodes:
        old = old_by_id.get(node["id"])
        if old:
            for key in ("ping_ms", "http_rtt_ms", "resolved_ip", "all_ips"):
                if key in old:
                    node[key] = old[key]
    return nodes, raw_text


# ---------------------------------------------------------------------------
# Nodes, filters, blacklist
# ---------------------------------------------------------------------------

def derive_sub_name(mode, url, nodes=None):
    if mode == "inline":
        if nodes:
            name = display_name(nodes[0].get("name", ""))
            if name:
                return name[:80]
        try:
            parsed = parse_any_link(url)
            if parsed and parsed.get("name"):
                return display_name(parsed["name"])[:80]
        except Exception:
            pass
        return "Node link"
    try:
        host = (urllib.parse.urlparse(url).hostname or "").strip().lower()
    except Exception:
        host = ""
    if host.startswith("www."):
        host = host[4:]
    return host[:80] or "Subscription"


def sub_host(item):
    if item.get("mode") == "inline":
        return ""
    try:
        return (urllib.parse.urlparse(item.get("url", "")).hostname or "").lower()
    except Exception:
        return ""


def unique_sub_name(items, base):
    names = set(str(item.get("name", "")).strip().lower() for item in items)
    if base.lower() not in names:
        return base
    for index in range(2, 1000):
        candidate = "%s (%d)" % (base, index)
        if candidate.lower() not in names:
            return candidate
    return base


def load_subscriptions(paths):
    data = read_json(paths.subscriptions, None)
    if isinstance(data, dict) and isinstance(data.get("items"), list):
        return data["items"]
    legacy = read_json(paths.subscription, {})
    url = legacy.get("url") if isinstance(legacy, dict) else ""
    if not url:
        return []
    mode = str(legacy.get("mode") or "url")
    old_nodes = read_json(paths.nodes, [])
    if not isinstance(old_nodes, list):
        old_nodes = []
    if not old_nodes and os.path.exists(paths.cached_nodes):
        try:
            with open(paths.cached_nodes, "r", encoding="utf-8", errors="replace") as handle:
                old_nodes = parse_nodes_from_content(handle.read())
        except OSError:
            old_nodes = []
    sub_id = hashlib.sha256((mode + "\n" + url).encode("utf-8")).hexdigest()[:12]
    item = {
        "id": sub_id,
        "mode": mode,
        "url": url,
        "name": unique_sub_name([], derive_sub_name(mode, url, old_nodes)),
        "added_at": legacy.get("updated_at") or now_iso(),
        "updated_at": legacy.get("updated_at", ""),
        "updated_ts": int(legacy.get("updated_ts") or 0),
        "nodes_count": len(old_nodes),
        "last_error": legacy.get("last_error", ""),
        "last_error_at": legacy.get("last_error_at", ""),
    }
    items = [item]
    atomic_write_json(paths.subscriptions, {"items": items}, 0o600)
    atomic_write_json(paths.sub_nodes, {sub_id: old_nodes}, 0o600)
    for legacy_path in (paths.subscription, paths.cached_nodes, paths.nodes):
        try:
            os.unlink(legacy_path)
        except OSError:
            pass
    return items


def save_subscriptions(paths, items):
    atomic_write_json(paths.subscriptions, {"items": items}, 0o600)


def load_sub_nodes(paths):
    data = read_json(paths.sub_nodes, {})
    return data if isinstance(data, dict) else {}


def save_sub_nodes(paths, mapping):
    atomic_write_json(paths.sub_nodes, mapping, 0o600)


def load_nodes(paths):
    items = load_subscriptions(paths)
    mapping = load_sub_nodes(paths)
    merged = []
    seen = set()
    for order, item in enumerate(items):
        if not isinstance(item, dict):
            continue
        sub_id = item.get("id", "")
        for stored in mapping.get(sub_id, []) or []:
            if not isinstance(stored, dict):
                continue
            node_id = stored.get("id")
            if not node_id or node_id in seen:
                continue
            seen.add(node_id)
            node = dict(stored)
            node["sub_id"] = sub_id
            node["sub_name"] = item.get("name", "")
            node["sub_order"] = order
            merged.append(node)
    return merged


def save_nodes(paths, nodes):
    mapping = load_sub_nodes(paths)
    items = load_subscriptions(paths)
    by_id = {}
    for node in nodes or []:
        if isinstance(node, dict) and node.get("id"):
            by_id[node["id"]] = node
    for item in items:
        if not isinstance(item, dict):
            continue
        sub_id = item.get("id", "")
        stored_list = mapping.get(sub_id)
        if not isinstance(stored_list, list):
            continue
        for stored in stored_list:
            if not isinstance(stored, dict):
                continue
            updated = by_id.get(stored.get("id"))
            if not updated:
                continue
            for key in ("ping_ms", "http_rtt_ms", "resolved_ip", "all_ips"):
                if key in updated:
                    stored[key] = updated[key]
        mapping[sub_id] = stored_list
    save_sub_nodes(paths, mapping)


def parse_keywords(value):
    if isinstance(value, (list, tuple)):
        parts = list(value)
    elif value is None:
        parts = []
    else:
        parts = re.split(r"[,;|]", str(value)) if str(value).strip() else []
    result = []
    seen = set()
    for part in parts:
        phrase = re.sub(r"\s+", " ", str(part)).strip().lower()
        if phrase and phrase not in seen:
            seen.add(phrase)
            result.append(phrase)
    return result


def filter_nodes_by_rules(nodes, include_value=None, exclude_value=None):
    includes = parse_keywords(include_value)
    excludes = parse_keywords(exclude_value)
    result = []
    for node in nodes:
        name_lower = str(node.get("name", "")).lower()
        if excludes and any(word in name_lower for word in excludes):
            continue
        if includes and not any(word in name_lower for word in includes):
            continue
        result.append(node)
    return result


def load_blacklist(paths):
    data = read_json(paths.blacklist, [])
    return data if isinstance(data, list) else []


def save_blacklist(paths, items):
    atomic_write_json(paths.blacklist, items, 0o600)


def is_node_blacklisted(node, items):
    server = str(node.get("server", "")).strip().lower()
    port = int(node.get("port", 0) or 0)
    server_port = "%s:%d" % (server, port) if port else server
    name = str(node.get("name", "")).strip().lower()
    raw = str(node.get("raw_url", "")).strip()
    for item in items:
        if not isinstance(item, dict):
            continue
        item_server = str(item.get("server", "")).strip().lower()
        item_port = int(item.get("port", 0) or 0)
        item_server_port = "%s:%d" % (item_server, item_port) if item_port else item_server
        item_key = str(item.get("key", "")).strip().lower()
        item_name = str(item.get("name", "")).strip().lower()
        item_raw = str(item.get("raw_url", "")).strip()
        if server_port and (server_port == item_server_port or server_port == item_key):
            return True, item.get("reason", "") or BLACKLIST_REASON_USER
        if server and server == item_server and (item_port == 0 or item_port == port):
            return True, item.get("reason", "") or BLACKLIST_REASON_USER
        if raw and item_raw and raw == item_raw:
            return True, item.get("reason", "") or BLACKLIST_REASON_USER
        if name and item_name and name == item_name:
            return True, item.get("reason", "") or BLACKLIST_REASON_USER
    return False, ""


def add_node_to_blacklist(paths, node, reason=BLACKLIST_REASON_FAILED):
    items = load_blacklist(paths)
    blocked, _ = is_node_blacklisted(node, items)
    if blocked:
        return False
    entry = {
        "key": "%s:%s" % (node.get("server", ""), node.get("port", "")),
        "server": node.get("server", ""),
        "port": node.get("port", 0),
        "name": node.get("name", ""),
        "protocol": node.get("protocol", ""),
        "reason": reason,
        "added_at": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    items.append(entry)
    save_blacklist(paths, items)
    return True


def blacklist_add_manual(paths, target, reason):
    target = str(target or "").strip()
    if not target:
        raise HelperError("invalid_target", "Enter a node name or server:port")
    items = load_blacklist(paths)
    for item in items:
        if str(item.get("key", "")).lower() == target.lower():
            return False, "already_blocked"
    entry = {
        "key": target[:200],
        "name": target[:200],
        "reason": str(reason or BLACKLIST_REASON_USER).strip()[:200] or BLACKLIST_REASON_USER,
        "added_at": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    if ":" in target:
        host, _, port_part = target.rpartition(":")
        if valid_port(port_part):
            entry["server"] = host
            entry["port"] = int(port_part)
    items.append(entry)
    save_blacklist(paths, items)
    return True, ""


def node_view(node, active_id="", blacklist_items=None, is_filtered=True):
    blocked = False
    reason = ""
    if blacklist_items is not None:
        blocked, reason = is_node_blacklisted(node, blacklist_items)
    return {
        "id": node.get("id", ""),
        "name": display_name(node.get("name", "")),
        "protocol": node.get("protocol", ""),
        "server": node.get("server", ""),
        "port": node.get("port", 0),
        "ping_ms": node.get("ping_ms"),
        "http_rtt_ms": node.get("http_rtt_ms"),
        "is_bl": bool(blocked),
        "bl_reason": reason,
        "is_active": bool(active_id and node.get("id") == active_id),
        "is_filtered": bool(is_filtered),
        "sub_id": node.get("sub_id", ""),
        "sub_name": node.get("sub_name", ""),
    }


def load_active(paths):
    data = read_json(paths.active, {})
    return data if isinstance(data, dict) else {}


def save_active(paths, node, selected_by="manual"):
    data = {
        "id": node.get("id", ""),
        "name": node.get("name", ""),
        "protocol": node.get("protocol", ""),
        "server": node.get("server", ""),
        "port": node.get("port", 0),
        "selected_at": now_iso(),
        "selected_by": selected_by,
    }
    atomic_write_json(paths.active, data, 0o600)
    return data


# ---------------------------------------------------------------------------
# Subscription commands
# ---------------------------------------------------------------------------

def subscription_summary(paths, options):
    items = [item for item in load_subscriptions(paths) if isinstance(item, dict)]
    nodes = load_nodes(paths)
    filtered = filter_nodes_by_rules(nodes, options.get("include_keywords", []), options.get("exclude_keywords", []))
    bl = load_blacklist(paths)
    available = 0
    vless = 0
    hy2 = 0
    for node in filtered:
        blocked, _ = is_node_blacklisted(node, bl)
        if not blocked:
            available += 1
        if node.get("protocol") == "VLESS":
            vless += 1
        elif node.get("protocol") == "Hysteria2":
            hy2 += 1
    mapping = load_sub_nodes(paths)
    views = []
    oldest_ts = None
    incomplete_ts = False
    latest_at = ""
    latest_ts = 0
    first_error = ""
    for item in items:
        node_count = len(mapping.get(item.get("id", ""), []) or [])
        updated_ts = int(item.get("updated_ts") or 0)
        if updated_ts <= 0:
            incomplete_ts = True
        else:
            oldest_ts = updated_ts if oldest_ts is None else min(oldest_ts, updated_ts)
        if updated_ts > latest_ts:
            latest_ts = updated_ts
            latest_at = item.get("updated_at", "")
        if item.get("last_error") and not first_error:
            first_error = item.get("last_error", "")
        views.append({
            "id": item.get("id", ""),
            "name": item.get("name", ""),
            "mode": item.get("mode", "url"),
            "host": sub_host(item),
            "updated_at": item.get("updated_at", ""),
            "updated_ts": updated_ts,
            "nodes_count": node_count,
            "last_error": item.get("last_error", ""),
            "last_error_at": item.get("last_error_at", ""),
        })
    return {
        "configured": bool(items),
        "count": len(items),
        "subscriptions": views,
        "updated_at": latest_at,
        "updated_ts": 0 if (not items or incomplete_ts or oldest_ts is None) else oldest_ts,
        "last_error": first_error,
        "nodes_total": len(nodes),
        "nodes_filtered": len(filtered),
        "nodes_available": available,
        "nodes_blacklisted": len(bl),
        "vless": vless,
        "hysteria2": hy2,
    }


def read_secret_file(file_path):
    deadline = time.time() + 3.0
    secret = ""
    while time.time() < deadline:
        if os.path.exists(file_path):
            try:
                with open(file_path, "r", encoding="utf-8") as handle:
                    secret = handle.read().strip()
            except OSError:
                secret = ""
            if secret:
                break
        time.sleep(0.03)
    try:
        if os.path.exists(file_path):
            os.unlink(file_path)
    except OSError:
        pass
    return secret


def cmd_add_subscription(paths, options, file_path):
    secret = read_secret_file(file_path)
    if not secret:
        raise HelperError("empty_url", "Paste a subscription URL first")
    if len(secret) > 8192:
        raise HelperError("invalid_url", "The subscription URL is too long")
    if secret.startswith("vless://") or secret.startswith("hysteria2://") or secret.startswith("hy2://"):
        mode = "inline"
    elif secret.startswith("http://") or secret.startswith("https://"):
        mode = "url"
    else:
        raise HelperError("invalid_url", "The subscription URL must start with http:// or https://")
    items = [item for item in load_subscriptions(paths) if isinstance(item, dict)]
    for item in items:
        if item.get("mode") == mode and item.get("url") == secret:
            raise HelperError("duplicate_subscription", "This subscription is already in the list")
    nodes, _raw_text = fetch_subscription_nodes({"mode": mode, "url": secret}, [])
    sub_id = hashlib.sha256((mode + "\n" + secret).encode("utf-8")).hexdigest()[:12]
    existing_ids = set(item.get("id") for item in items)
    while sub_id in existing_ids:
        sub_id = hashlib.sha256((sub_id + secret).encode("utf-8")).hexdigest()[:12]
    name = unique_sub_name(items, derive_sub_name(mode, secret, nodes))
    stamp = now_iso()
    item = {
        "id": sub_id,
        "mode": mode,
        "url": secret,
        "name": name,
        "added_at": stamp,
        "updated_at": stamp,
        "updated_ts": now_ts(),
        "nodes_count": len(nodes),
        "last_error": "",
        "last_error_at": "",
    }
    items.append(item)
    mapping = load_sub_nodes(paths)
    mapping[sub_id] = nodes
    save_subscriptions(paths, items)
    save_sub_nodes(paths, mapping)
    return subscription_summary(paths, options)


def cmd_update_subscription(paths, options):
    items = [item for item in load_subscriptions(paths) if isinstance(item, dict)]
    if not items:
        raise HelperError("not_configured", "No subscription URL is saved")
    mapping = load_sub_nodes(paths)
    successes = 0
    failed = []
    for item in items:
        sub_id = item.get("id", "")
        old_nodes = mapping.get(sub_id, []) if isinstance(mapping.get(sub_id), list) else []
        try:
            nodes, _raw_text = fetch_subscription_nodes({"mode": item.get("mode", "url"), "url": item.get("url", "")}, old_nodes)
        except HelperError as exc:
            item["last_error"] = exc.message.replace(str(item.get("url", "")), "<subscription>")
            item["last_error_at"] = now_iso()
            failed.append({"id": sub_id, "name": item.get("name", ""), "error": item["last_error"]})
            continue
        mapping[sub_id] = nodes
        item["nodes_count"] = len(nodes)
        item["updated_at"] = now_iso()
        item["updated_ts"] = now_ts()
        item["last_error"] = ""
        item["last_error_at"] = ""
        successes += 1
    save_subscriptions(paths, items)
    save_sub_nodes(paths, mapping)
    if successes == 0:
        detail = failed[0]["error"] if failed else "unknown error"
        raise HelperError("fetch_failed", "Could not update subscriptions: %s" % detail)
    summary = subscription_summary(paths, options)
    summary["partial"] = bool(failed)
    summary["failed"] = failed
    return summary


def cmd_remove_subscription(paths, options, sub_id):
    items = [item for item in load_subscriptions(paths) if isinstance(item, dict)]
    kept = [item for item in items if item.get("id") != sub_id]
    if len(kept) == len(items):
        raise HelperError("subscription_not_found", "Subscription not found")
    mapping = load_sub_nodes(paths)
    mapping.pop(sub_id, None)
    save_subscriptions(paths, kept)
    save_sub_nodes(paths, mapping)
    return subscription_summary(paths, options)


def cmd_reorder_subscriptions(paths, options, ids_json):
    try:
        ids = json.loads(ids_json)
    except Exception:
        raise HelperError("invalid_order", "The subscription order is invalid")
    if not isinstance(ids, list):
        raise HelperError("invalid_order", "The subscription order is invalid")
    items = [item for item in load_subscriptions(paths) if isinstance(item, dict)]
    by_id = {item.get("id"): item for item in items}
    new_items = []
    seen = set()
    for sub_id in ids:
        item = by_id.get(str(sub_id))
        if item is not None and item.get("id") not in seen:
            seen.add(item.get("id"))
            new_items.append(item)
    for item in items:
        if item.get("id") not in seen:
            new_items.append(item)
    save_subscriptions(paths, new_items)
    return subscription_summary(paths, options)


# ---------------------------------------------------------------------------
# IP database (iplist.opencck.org)
# ---------------------------------------------------------------------------

def load_portal_groups():
    data = read_json(PORTAL_GROUPS_FILE, {})
    return data if isinstance(data, dict) else {}


def normalize_cidr(value):
    try:
        network = ipaddress.ip_network(str(value).strip(), strict=False)
        if network.version != 4:
            return ""
        return str(network)
    except Exception:
        return ""


def load_ipdb(paths):
    data = read_json(paths.ipdb, {})
    if isinstance(data, dict) and isinstance(data.get("portals"), dict):
        return data
    return {}


def cmd_update_ipdb(paths):
    try:
        raw = http_get(IPDB_URL, timeout=IPDB_TIMEOUT, headers={"Accept": "application/json"})
        payload = json.loads(raw)
    except Exception as exc:
        existing = load_ipdb(paths)
        message = "Could not download the IP list: %s" % exc
        if existing:
            raise HelperError("fetch_failed", message + " (cached list kept)")
        raise HelperError("fetch_failed", message)
    if not isinstance(payload, dict) or not payload:
        raise HelperError("invalid_ipdb", "The IP list response has an unexpected format")
    groups_map = load_portal_groups()
    portals = {}
    for site, values in payload.items():
        if not isinstance(site, str) or not isinstance(values, list):
            continue
        site = site.strip()
        if not re.match(r"^[A-Za-z0-9_.-]{1,120}$", site):
            continue
        seen = set()
        cidrs = []
        for value in values:
            normalized = normalize_cidr(value)
            if normalized and normalized not in seen:
                seen.add(normalized)
                cidrs.append(normalized)
        if not cidrs:
            continue
        group = str(groups_map.get(site, "other"))
        if not re.match(r"^[a-z0-9_-]{1,40}$", group):
            group = "other"
        portals[site] = {"group": group, "cidrs": cidrs}
    if not portals:
        raise HelperError("invalid_ipdb", "The IP list contains no IPv4 networks")
    fetched_at = now_iso()
    db = {"fetched_at": fetched_at, "source": IPDB_URL, "portals": portals}
    atomic_write_json(paths.ipdb, db, 0o600)
    meta = build_ipdb_meta(db)
    atomic_write_json(paths.ipdb_meta, meta, 0o600)
    return {"ok": True, "fetched_at": fetched_at, "source": IPDB_URL,
            "portals_total": meta["portals_total"], "groups_total": meta["groups_total"],
            "networks_total": meta["networks_total"]}


def build_ipdb_meta(db):
    portals = db.get("portals", {}) if isinstance(db, dict) else {}
    portal_counts = {}
    groups = {}
    all_cidrs = []
    seen_all = set()
    for site in sorted(portals.keys()):
        info = portals[site] or {}
        cidrs = info.get("cidrs") or []
        group = str(info.get("group") or "other")
        portal_counts[site] = len(cidrs)
        groups.setdefault(group, []).append(site)
        for cidr in cidrs:
            if cidr not in seen_all:
                seen_all.add(cidr)
                all_cidrs.append(cidr)
    return {
        "fetched_at": db.get("fetched_at", ""),
        "source": db.get("source", IPDB_URL),
        "portals_total": len(portal_counts),
        "groups_total": len(groups),
        "networks_total": len(all_cidrs),
        "portal_counts": portal_counts,
        "groups": {name: {"portals": sorted(sites), "count": len(sites)} for name, sites in groups.items()},
    }


def cidrs_for_selection(db, options):
    portals = db.get("portals", {}) if isinstance(db, dict) else {}
    mode = options.get("portals_mode", "all")
    selected = []
    if mode == "all":
        selected = sorted(portals.keys())
    else:
        wanted = set(options.get("portals") or [])
        selected = [site for site in sorted(portals.keys()) if site in wanted]
    seen = set()
    result = []
    for site in selected:
        for cidr in (portals.get(site) or {}).get("cidrs") or []:
            if cidr not in seen:
                seen.add(cidr)
                result.append(cidr)
    return result, selected


def selection_summary(db, options):
    if not db:
        return {"available": False, "fetched_at": "", "portals_total": 0, "groups_total": 0,
                "networks_total": 0, "selected_mode": options.get("portals_mode", "all"),
                "selected_portals": 0, "selected_networks": 0}
    meta = build_ipdb_meta(db)
    cidrs, selected = cidrs_for_selection(db, options)
    return {
        "available": True,
        "fetched_at": meta["fetched_at"],
        "source": meta["source"],
        "portals_total": meta["portals_total"],
        "groups_total": meta["groups_total"],
        "networks_total": meta["networks_total"],
        "selected_mode": options.get("portals_mode", "all"),
        "selected_portals": len(selected),
        "selected_networks": len(cidrs),
    }


def cmd_ipdb(paths):
    db = load_ipdb(paths)
    if not db:
        return {"ok": True, "available": False, "portals": [], "groups": [], "fetched_at": ""}
    meta = build_ipdb_meta(db)
    portals = []
    for site, count in sorted(meta["portal_counts"].items()):
        portals.append({"name": site, "group": str((db["portals"].get(site) or {}).get("group") or "other"), "count": count})
    groups = []
    for name, info in sorted(meta["groups"].items(), key=lambda item: (-item[1]["count"], item[0])):
        groups.append({"name": name, "count": info["count"], "portals": info["portals"]})
    return {"ok": True, "available": True, "fetched_at": meta["fetched_at"], "source": meta["source"],
            "portals": portals, "groups": groups, "networks_total": meta["networks_total"]}


# ---------------------------------------------------------------------------
# Ping and traffic verification
# ---------------------------------------------------------------------------

def resolve_ipv4(host):
    if is_ip_address(host):
        return [host]
    addresses = []
    try:
        for info in socket.getaddrinfo(host, None, socket.AF_INET):
            addresses.append(info[4][0])
    except Exception:
        pass
    return list(dict.fromkeys(addresses))


def measure_node_ping(node, timeout_ms=1500, bind_iface=None):
    host = node.get("server", "")
    port = int(node.get("port", 0) or 0)
    addresses = resolve_ipv4(host)
    node["resolved_ip"] = addresses[0] if addresses else ""
    node["all_ips"] = addresses
    if not addresses:
        return None
    target_ip = addresses[0]
    timeout = max(2.5, float(timeout_ms) / 1000.0)
    best_ms = None
    for _ in range(2):
        started = time.monotonic()
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            if bind_iface:
                try:
                    sock.setsockopt(socket.SOL_SOCKET, 25, bind_iface.encode("utf-8") + b"\0")
                except OSError:
                    pass
            sock.connect((target_ip, port))
            elapsed = (time.monotonic() - started) * 1000.0
            if best_ms is None or elapsed < best_ms:
                best_ms = elapsed
        except Exception:
            pass
        finally:
            sock.close()
    if best_ms is not None:
        return round(best_ms, 1)
    return None


def default_route_info():
    """Read the main IPv4 default route from /proc/net/route without external tools."""
    try:
        with open("/proc/net/route", "r", encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()[1:]
    except OSError:
        return "", ""
    best = None
    for line in lines:
        parts = line.split()
        if len(parts) < 8:
            continue
        iface, destination, gateway, _flags, _ref, _use, metric, mask = parts[:8]
        if destination != "00000000" or mask != "00000000":
            continue
        if iface.startswith("tun"):
            continue
        try:
            ip = socket.inet_ntoa(int(gateway, 16).to_bytes(4, "little"))
            metric_value = int(metric)
        except Exception:
            continue
        if best is None or metric_value < best[0]:
            best = (metric_value, iface, ip)
    if best is None:
        return "", ""
    return best[1], best[2]


def default_interface():
    iface, _gateway = default_route_info()
    return iface


def build_dns_section(version):
    if version_tuple(version) >= (1, 12, 0):
        return {
            "servers": [{"type": "local", "tag": "dns-direct", "detour": "direct"}],
            "final": "dns-direct",
            "strategy": "ipv4_only",
        }
    return {
        "servers": [{"tag": "dns-direct", "address": "local", "detour": "direct"}],
        "final": "dns-direct",
        "strategy": "ipv4_only",
    }


def proxy_head_request(proxy_port, url, timeout=5.0):
    """HTTPS HEAD request through the local mixed inbound; returns (ok, status, ms)."""
    proxy_url = "http://127.0.0.1:%d" % int(proxy_port)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({"http": proxy_url, "https": proxy_url}))
    request = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "Serpantinum-TunSplitter/0.1"})
    started = time.monotonic()
    try:
        with opener.open(request, timeout=timeout) as response:
            status = getattr(response, "status", 0) or response.getcode() or 0
            elapsed = (time.monotonic() - started) * 1000.0
            return (200 <= status < 400), status, round(elapsed, 1)
    except urllib.error.HTTPError as exc:
        elapsed = (time.monotonic() - started) * 1000.0
        return (200 <= int(exc.code) < 400), int(exc.code), round(elapsed, 1)
    except Exception:
        return False, 0, 0.0


def verify_node_with_singbox(core_path, core_ver, node, timeout_ms=1500, test_port=None, tmp_root=None):
    if not core_path:
        return False, 0.0, "core_missing"
    port = test_port or find_free_port()
    outbound = dict(node.get("outbound") or {})
    outbound["tag"] = "proxy"
    outbound.pop("bind_interface", None)
    server_ips = node.get("all_ips") or resolve_ipv4(outbound.get("server", ""))
    if server_ips and not is_ip_address(outbound.get("server", "")):
        outbound["server"] = server_ips[0]
    probe_urls = [
        "https://cp.cloudflare.com/generate_204",
        "https://www.gstatic.com/generate_204",
    ]
    config = {
        "log": {"level": "error"},
        "dns": build_dns_section(core_ver),
        "inbounds": [{"type": "mixed", "tag": "test-in", "listen": "127.0.0.1", "listen_port": port}],
        "outbounds": [outbound, {"type": "direct", "tag": "direct"}],
        "route": {
            "rules": [{"inbound": "test-in", "outbound": "proxy"}],
            "final": "proxy",
            "auto_detect_interface": True,
        },
    }
    if version_tuple(core_ver) >= (1, 12, 0):
        config["route"]["default_domain_resolver"] = "dns-direct"
    if tmp_root:
        try:
            os.makedirs(tmp_root, exist_ok=True)
        except OSError:
            tmp_root = None
    tmp_dir = tempfile.mkdtemp(prefix="tunnel-verify-", dir=tmp_root if tmp_root else None)
    cfg_path = os.path.join(tmp_dir, "config.json")
    proc = None
    try:
        with open(cfg_path, "w", encoding="utf-8") as handle:
            json.dump(config, handle)
        os.chmod(cfg_path, 0o600)
        check = subprocess.run([core_path, "check", "-c", cfg_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
        if check.returncode != 0:
            return False, 0.0, "config_check_failed"
        proc = subprocess.Popen([core_path, "run", "-c", cfg_path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.6)
        if proc.poll() is not None:
            return False, 0.0, "core_exited"
        deadline = time.monotonic() + max(4.0, timeout_ms / 1000.0 + 3.0)
        fallback_rtt = 0.0
        while time.monotonic() < deadline:
            for url in probe_urls:
                ok, status, rtt = proxy_head_request(port, url, timeout=3.0)
                if ok:
                    return True, rtt, ""
                # A target-side HTTP error still proves the tunnel passed TLS traffic.
                if status > 0 and status < 500:
                    fallback_rtt = fallback_rtt or rtt
            if fallback_rtt > 0.0:
                return True, fallback_rtt, ""
            time.sleep(0.2)
        return False, 0.0, "traffic_check_failed"
    except Exception as exc:
        return False, 0.0, str(exc)[:200]
    finally:
        if proc and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except Exception:
                proc.kill()
        shutil.rmtree(tmp_dir, ignore_errors=True)


def write_scan(paths, data):
    write_json_inplace(paths.scan, data, 0o600)


def scan_alive(paths):
    data = read_json(paths.scan, {}) or {}
    if not data.get("running"):
        return data
    pid = int(data.get("pid") or 0)
    if pid > 0:
        try:
            os.kill(pid, 0)
        except OSError:
            data["running"] = False
            data["phase"] = "stopped"
    return data


def cmd_scan(paths, options):
    try:
        if os.path.exists(paths.scan_cancel):
            os.unlink(paths.scan_cancel)
    except OSError:
        pass
    nodes = load_nodes(paths)
    if not nodes:
        raise HelperError("not_configured", "No subscription nodes are loaded")
    filtered = filter_nodes_by_rules(nodes, options.get("include_keywords", []), options.get("exclude_keywords", []))
    if not filtered:
        raise HelperError("no_filtered_nodes", "No nodes match the name filters")
    iface = default_interface()
    timeout_ms = options.get("ping_timeout_ms", 1500)
    workers = max(1, min(64, int(options.get("ping_concurrency", 16))))
    total = len(filtered)
    done = 0
    ok_count = 0
    started_at = time.time()
    cancelled = False
    write_scan(paths, {
        "kind": "ping", "running": True, "phase": "ping", "total": total, "done": 0, "ok": 0,
        "cancelled": False, "started_at": now_iso(), "pid": os.getpid(), "current": "",
    })
    last_write = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        future_map = {pool.submit(measure_node_ping, node, timeout_ms, iface): node for node in filtered}
        for future in concurrent.futures.as_completed(future_map):
            node = future_map[future]
            try:
                node["ping_ms"] = future.result()
            except Exception:
                node["ping_ms"] = None
            if node.get("ping_ms") is not None:
                ok_count += 1
            done += 1
            if os.path.exists(paths.scan_cancel):
                cancelled = True
                for pending in future_map:
                    pending.cancel()
            if cancelled:
                break
            now = time.time()
            if done == total or now - last_write > 0.15:
                write_scan(paths, {
                    "kind": "ping", "running": True, "phase": "ping", "total": total, "done": done, "ok": ok_count,
                    "cancelled": False, "started_at": now_iso(), "pid": os.getpid(), "current": display_name(node.get("name", "")),
                })
                last_write = now
    save_nodes(paths, nodes)
    finished = now_iso()
    write_scan(paths, {
        "kind": "ping", "running": False, "phase": "cancelled" if cancelled else "done", "total": total,
        "done": done, "ok": ok_count, "cancelled": cancelled, "started_at": now_iso(),
        "finished_at": finished, "pid": os.getpid(), "current": "",
    })
    try:
        if os.path.exists(paths.scan_cancel):
            os.unlink(paths.scan_cancel)
    except OSError:
        pass
    return {"ok": True, "total": total, "done": done, "responded": ok_count, "cancelled": cancelled,
            "elapsed_ms": round((time.time() - started_at) * 1000.0)}


def cmd_cancel_scan(paths):
    try:
        with open(paths.scan_cancel, "w", encoding="utf-8") as handle:
            handle.write("1\n")
    except OSError:
        pass
    return {"ok": True}


def cmd_select_best(paths, options):
    core = require_core(options, need_tun=False)
    nodes = load_nodes(paths)
    if not nodes:
        raise HelperError("not_configured", "No subscription nodes are loaded")
    filtered = filter_nodes_by_rules(nodes, options.get("include_keywords", []), options.get("exclude_keywords", []))
    if not filtered:
        raise HelperError("no_filtered_nodes", "No nodes match the name filters")
    bl = load_blacklist(paths)
    candidates = []
    for node in filtered:
        blocked, _ = is_node_blacklisted(node, bl)
        if blocked:
            continue
        ping = node.get("ping_ms")
        if ping is not None:
            sort_key = float(ping)
        elif node.get("protocol") == "Hysteria2":
            sort_key = 900.0
        else:
            sort_key = 99999.0
        candidates.append((sort_key, node))
    if not candidates:
        raise HelperError("all_blacklisted", "Every filtered node is blacklisted")
    candidates.sort(key=lambda item: item[0])
    total_try = min(15, len(candidates))
    write_scan(paths, {
        "kind": "verify", "running": True, "phase": "verify", "total": total_try, "done": 0, "ok": 0,
        "cancelled": False, "started_at": now_iso(), "pid": os.getpid(), "current": "",
    })
    chosen = None
    tested = 0
    blacklisted_names = []
    timeout_ms = options.get("ping_timeout_ms", 1500)
    for sort_key, node in candidates[:total_try]:
        if os.path.exists(paths.scan_cancel):
            write_scan(paths, {"kind": "verify", "running": False, "phase": "cancelled", "total": total_try,
                               "done": tested, "ok": 0, "cancelled": True, "pid": os.getpid(),
                               "finished_at": now_iso()})
            return {"ok": False, "code": "scan_cancelled", "error": "Selection was cancelled",
                    "cancelled": True}
        tested += 1
        write_scan(paths, {
            "kind": "verify", "running": True, "phase": "verify", "total": total_try, "done": tested - 1, "ok": 0,
            "cancelled": False, "started_at": now_iso(), "pid": os.getpid(),
            "current": display_name(node.get("name", "")), "host": node.get("server", ""),
        })
        ok, rtt, err = verify_node_with_singbox(core["path"], core["version"], node, timeout_ms, tmp_root=paths.cache_dir)
        if ok:
            node["http_rtt_ms"] = rtt
            chosen = node
            break
        node["http_rtt_ms"] = None
        if options.get("auto_blacklist", True):
            if add_node_to_blacklist(paths, node, BLACKLIST_REASON_FAILED):
                blacklisted_names.append(node.get("name", ""))
    save_nodes(paths, nodes)
    warning = ""
    if chosen is None:
        reachable = [(key, node) for key, node in candidates if node.get("ping_ms") is not None or node.get("protocol") == "Hysteria2"]
        if not reachable:
            write_scan(paths, {"kind": "verify", "running": False, "phase": "done", "total": total_try, "done": tested,
                               "ok": 0, "cancelled": False, "pid": os.getpid(), "finished_at": now_iso()})
            raise HelperError("no_reachable_nodes", "No node passed the traffic check")
        chosen = reachable[0][1]
        warning = "traffic_unverified"
    save_active(paths, chosen, selected_by="auto")
    write_scan(paths, {"kind": "verify", "running": False, "phase": "done", "total": total_try, "done": tested,
                       "ok": 1, "cancelled": False, "pid": os.getpid(), "finished_at": now_iso(),
                       "current": display_name(chosen.get("name", "")), "chosen": node_view(chosen, chosen.get("id"), load_blacklist(paths))})
    try:
        if os.path.exists(paths.scan_cancel):
            os.unlink(paths.scan_cancel)
    except OSError:
        pass
    return {"ok": True, "chosen": node_view(chosen, chosen.get("id"), load_blacklist(paths)),
            "tested": tested, "blacklisted": blacklisted_names, "warning": warning}


# ---------------------------------------------------------------------------
# Config generation
# ---------------------------------------------------------------------------

def choose_active_node(nodes, options, bl, active):
    filtered = filter_nodes_by_rules(nodes, options.get("include_keywords", []), options.get("exclude_keywords", []))
    if not filtered:
        raise HelperError("no_filtered_nodes", "No nodes match the name filters")
    usable = []
    for node in filtered:
        blocked, _ = is_node_blacklisted(node, bl)
        if not blocked:
            usable.append(node)
    if not usable:
        raise HelperError("all_blacklisted", "Every filtered node is blacklisted")
    by_id = {node.get("id"): node for node in usable}
    if active.get("id") in by_id:
        return by_id[active["id"]], filtered, usable
    # Keep the previous active node only if its server is still usable; otherwise use the first candidate.
    return usable[0], filtered, usable


def build_core_config(paths, options, core_ver, api_port, api_secret):
    nodes = load_nodes(paths)
    if not nodes:
        raise HelperError("not_configured", "Load a subscription first")
    bl = load_blacklist(paths)
    active = load_active(paths)
    active_node, filtered, usable = choose_active_node(nodes, options, bl, active)
    mode = options.get("mode", "selective")
    ipdb = load_ipdb(paths)
    cidrs = []
    if mode == "selective":
        if not ipdb:
            raise HelperError("ipdb_missing", "Update the IP list before connecting in selective mode")
        cidrs, _ = cidrs_for_selection(ipdb, options)
        if cidrs is None:
            cidrs = []

    port = valid_port(options.get("proxy_port"), 2080)
    outbounds = []
    tags = []
    for node in filtered:
        # Blacklisted nodes stay out of the selector so failover and auto-select never land on them.
        blocked, _ = is_node_blacklisted(node, bl)
        if blocked:
            continue
        outbound = json.loads(json.dumps(node.get("outbound") or {}))
        outbound["tag"] = "node-" + node["id"]
        outbound.pop("bind_interface", None)
        server_ips = node.get("all_ips") or resolve_ipv4(outbound.get("server", ""))
        if server_ips and not is_ip_address(outbound.get("server", "")):
            outbound["server"] = server_ips[0]
        outbounds.append(outbound)
        tags.append("node-" + node["id"])
    if not outbounds:
        raise HelperError("all_blacklisted", "Every filtered node is blacklisted")
    active_tag = "node-" + active_node["id"]
    if active_tag not in tags:
        # Active node disappeared after filter/blacklist edits; fall back to the first usable node.
        active_node = usable[0]
        active_tag = "node-" + active_node["id"]

    selector = {
        "type": "selector",
        "tag": "proxy",
        "outbounds": tags,
        "default": active_tag,
        "interrupt_exist_connections": True,
    }
    outbounds.append(selector)
    outbounds.append({"type": "direct", "tag": "direct"})

    # Collect server addresses for direct routing so the tunnel never loops through itself.
    server_ips = []
    for node in usable:
        if node.get("id") == active_node.get("id"):
            for ip in node.get("all_ips") or []:
                server_ips.append(ip)
            if not node.get("all_ips"):
                server_ips.extend(resolve_ipv4(node.get("server", "")))
    if not server_ips:
        server_ips = resolve_ipv4(active_node.get("server", ""))
    server_cidrs = ["%s/32" % ip for ip in sorted(set(ip for ip in server_ips if ip))]

    tun_mode = mode in ("selective", "full")
    if mode == "full":
        route_address = ["0.0.0.0/0"]
    elif mode == "selective":
        route_address = list(cidrs)
    else:
        route_address = []

    bypass = []
    if options.get("bypass_lan", True):
        bypass = ["192.168.0.0/16", "172.16.0.0/12", "10.0.0.0/8"]
    route_exclude = list(dict.fromkeys(bypass + server_cidrs))

    inbounds = [
        {"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": port},
    ]
    tun_addr = ["172.19.0.1/30"]
    use_ipv6_block = options.get("ipv6", "off") == "block"
    if use_ipv6_block:
        tun_addr.append("fdfe:dcba:9876::1/126")
        route_address = route_address + ["::/0"]
    tun_required = tun_mode and (mode == "full" or len(cidrs) > 0 or use_ipv6_block)
    if tun_required:
        tun = {
            "type": "tun",
            "tag": "tun-in",
            "interface_name": options.get("tun_interface", "tun0"),
            "address": tun_addr,
            "mtu": 1400,
            "auto_route": True,
            "strict_route": bool(options.get("strict_route", False)),
            "route_address": route_address,
            "route_exclude_address": route_exclude,
            "stack": options.get("tun_stack", "mixed"),
        }
        inbounds.append(tun)

    rules = []
    if use_ipv6_block:
        rules.append({"ip_version": 6, "action": "reject"})
    if server_cidrs:
        rules.append({"ip_cidr": server_cidrs, "outbound": "direct"})
    rules.append({"inbound": "mixed-in", "outbound": "proxy"})
    if mode == "selective" and cidrs:
        rules.append({"ip_cidr": list(cidrs), "outbound": "proxy"})
    if mode in ("selective", "full") and tun_required:
        rules.insert(0, {"port": 53, "action": "hijack-dns"})

    final_outbound = "proxy" if mode == "full" else "direct"
    if mode == "proxy":
        final_outbound = "proxy"

    route = {
        "rules": rules,
        "final": final_outbound,
        "auto_detect_interface": True,
    }
    if version_tuple(core_ver) >= (1, 12, 0):
        route["default_domain_resolver"] = "dns-direct"

    config = {
        "log": {"level": options.get("log_level", "warn"), "timestamp": True},
        "dns": build_dns_section(core_ver),
        "inbounds": inbounds,
        "outbounds": outbounds,
        "route": route,
        "experimental": {
            "clash_api": {
                "external_controller": "127.0.0.1:%d" % api_port,
                "secret": api_secret,
            }
        },
    }
    meta = {
        "active_node": active_node,
        "active_id": active_node["id"],
        "active_tag": active_tag,
        "tags": tags,
        "filtered_count": len(filtered),
        "usable_count": len(usable),
        "tun_required": tun_required,
        "tun_interface": options.get("tun_interface", "tun0") if tun_required else "",
        "mode": mode,
        "proxy_port": port,
        "cidrs_count": len(cidrs),
        "selector_tags": tags,
    }
    return config, meta


def check_config_file(core_path, config_path, timeout=10):
    try:
        res = subprocess.run([core_path, "check", "-c", config_path], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True, timeout=timeout)
        if res.returncode == 0:
            return True, ""
        output = (res.stderr or res.stdout or "").strip()
        return False, sanitize(output[-400:], [])
    except Exception as exc:
        return False, str(exc)[:300]


def cmd_prepare(paths, options):
    if not socket_alive(paths):
        cleanup_stale(paths)
    mode = options.get("mode", "selective")
    tune_needed = mode in ("selective", "full")
    core = require_core(options, need_tun=tune_needed)
    api_port = find_free_port(19090)
    api_secret = secrets.token_hex(16)
    config, meta = build_core_config(paths, options, core["version"], api_port, api_secret)
    tmp_path = os.path.join(paths.run_dir, "prepare-config.json")
    atomic_write_json(tmp_path, config, 0o600)
    ok, error = check_config_file(core["path"], tmp_path)
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    if not ok:
        raise HelperError("config_invalid", "The generated sing-box config is invalid: %s" % error)
    warnings = []
    if not meta["tun_required"] and tune_needed and mode == "selective":
        warnings.append("selective_empty")
    return {
        "ok": True,
        "mode": mode,
        "tun_required": meta["tun_required"],
        "nodes_in_selector": len(meta["selector_tags"]),
        "cidrs_count": meta["cidrs_count"],
        "active": node_view(meta["active_node"], meta["active_id"], load_blacklist(paths)),
        "warnings": warnings,
        "core": core,
    }


# ---------------------------------------------------------------------------
# State and supervisor
# ---------------------------------------------------------------------------

def state_default():
    return {
        "running": False,
        "phase": "disconnected",
        "mode": "",
        "node": None,
        "since": 0,
        "pid": 0,
        "supervisor_pid": 0,
        "error": "",
        "error_code": "",
        "tun_interface": "",
        "tun_active": False,
        "proxy_port": 0,
        "health": {"ok": True, "failures": 0, "checked_at": 0, "last_ok": 0},
        "failovers": 0,
        "switches": 0,
    }


def load_state(paths):
    state = read_json(paths.state, {}) or {}
    base = state_default()
    if isinstance(state, dict):
        base.update(state)
    return base


def write_state(paths, state):
    state["supervisor_pid"] = os.getpid()
    write_json_inplace(paths.state, state, 0o600)


def socket_alive(paths):
    if not os.path.exists(paths.socket):
        return False
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(0.6)
    try:
        sock.connect(paths.socket)
        return True
    except OSError:
        return False
    finally:
        sock.close()


def pid_alive(pid):
    try:
        pid = int(pid or 0)
    except Exception:
        return False
    if pid <= 1:
        return False
    return os.path.exists("/proc/%d" % pid)


def cleanup_stale(paths, force=False):
    """Stop a sing-box left behind by a supervisor that was killed abruptly."""
    if not force and socket_alive(paths):
        return False
    state = read_json(paths.state, {}) or {}
    pid = int(state.get("pid") or 0)
    if not pid_alive(pid) or pid == os.getpid():
        return False
    try:
        with open("/proc/%d/cmdline" % pid, "rb") as handle:
            cmdline = handle.read().decode("utf-8", errors="replace").replace("\x00", " ")
    except OSError:
        return False
    if "sing-box" not in cmdline or paths.config not in cmdline:
        return False
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return False
    deadline = time.time() + 1.5
    while time.time() < deadline:
        if not pid_alive(pid):
            return True
        time.sleep(0.05)
    try:
        if pid_alive(pid):
            os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
    return True


def send_control(paths, command, timeout=4.0):
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    try:
        sock.connect(paths.socket)
    except OSError:
        sock.close()
        return {"ok": False, "code": "not_running", "error": "The tunnel is not running"}
    try:
        sock.sendall((json.dumps(command, separators=(",", ":")) + "\n").encode("utf-8"))
        chunks = []
        while True:
            data = sock.recv(65536)
            if not data:
                break
            chunks.append(data)
            if b"\n" in data:
                break
        line = b"".join(chunks).split(b"\n", 1)[0].decode("utf-8", errors="replace")
        return json.loads(line) if line else {"ok": False, "code": "empty_response", "error": "No response from supervisor"}
    except Exception as exc:
        return {"ok": False, "code": "control_failed", "error": str(exc)}
    finally:
        sock.close()


def set_pdeathsig():
    try:
        libc = ctypes.CDLL("libc.so.6", use_errno=True)
        PR_SET_PDEATHSIG = 1
        libc.prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
    except Exception:
        pass


def cmd_guard(config_path, core_path, log_path):
    """Own the sing-box process in a separate session.

    sing-box runs with file capabilities, so Linux clears its parent-death
    signal on execve. This small unprivileged guardian keeps the parent-death
    signal and stops sing-box when the supervisor disappears.
    """
    set_pdeathsig()
    parent_pid = os.getppid()
    if parent_pid <= 1:
        return 0
    stop_requested = {"value": False}
    child_holder = {"proc": None}

    def stop_child():
        proc = child_holder.get("proc")
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2.5)
            except Exception:
                try:
                    proc.kill()
                    proc.wait(timeout=1.5)
                except Exception:
                    pass
        child_holder["proc"] = None

    def handle_signal(signum, frame):
        stop_requested["value"] = True

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGHUP, handle_signal)
    try:
        try:
            os.chmod(log_path, 0o600)
        except OSError:
            pass
        log_handle = open(log_path, "a", encoding="utf-8")
        try:
            os.chmod(log_path, 0o600)
        except OSError:
            pass
        log_handle.write("\n--- %s starting sing-box ---\n" % now_iso())
        log_handle.flush()
        proc = subprocess.Popen(
            [core_path, "run", "-c", config_path],
            stdin=subprocess.DEVNULL,
            stdout=log_handle,
            stderr=log_handle,
            close_fds=True,
        )
        log_handle.close()
    except Exception as exc:
        sys.stdout.write(json.dumps({"ok": False, "error": str(exc)[:300]}) + "\n")
        sys.stdout.flush()
        return 1
    child_holder["proc"] = proc
    sys.stdout.write(json.dumps({"ok": True, "pid": proc.pid}) + "\n")
    sys.stdout.flush()
    while True:
        code = proc.poll()
        if code is not None:
            return code
        if stop_requested["value"] or os.getppid() != parent_pid:
            stop_child()
            return 0
        time.sleep(0.2)


class Supervisor:
    def __init__(self, paths, options):
        self.paths = paths
        self.options = options
        self.core = None
        self.core_ver = ""
        self.api_port = 0
        self.api_secret = secrets.token_hex(16)
        self.child = None
        self.singbox_pid = 0
        self.server_sock = None
        self.state = state_default()
        self.quit_requested = False
        self.probe_proc = None
        self.next_probe_at = 0.0
        self.failovers = 0
        self.switches = 0
        self.restart_attempts = 0
        self.log_secrets = []
        self.config_meta = None

    def log(self, text):
        append_log(self.paths.tunnel_log, sanitize(text, self.log_secrets))

    def stop_child(self):
        pid = self.singbox_pid
        if pid_alive(pid):
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
        deadline = time.time() + 2.5
        while time.time() < deadline:
            if not pid_alive(pid):
                break
            if self.child is not None and self.child.poll() is not None:
                break
            time.sleep(0.05)
        if pid_alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        if self.child is not None and self.child.poll() is None:
            try:
                self.child.terminate()
                self.child.wait(timeout=1.0)
            except Exception:
                try:
                    self.child.kill()
                except Exception:
                    pass
        self.child = None
        self.singbox_pid = 0

    def start_child(self, config_path, tun_interface):
        argv = [
            sys.executable, os.path.abspath(__file__),
            "--data-dir", self.paths.data_dir,
            "--run-dir", self.paths.run_dir,
            "--cache-dir", self.paths.cache_dir,
            "guard", config_path, self.core["path"], self.paths.singbox_log,
        ]
        try:
            self.child = subprocess.Popen(
                argv,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                preexec_fn=set_pdeathsig,
                text=True,
                close_fds=True,
            )
        except Exception as exc:
            return False, str(exc)[:200]
        line = ""
        deadline = time.time() + 5.0
        while time.time() < deadline:
            if self.child.poll() is not None:
                break
            try:
                readable, _, _ = select.select([self.child.stdout], [], [], 0.2)
            except Exception:
                readable = []
            if readable:
                line = (self.child.stdout.readline() or "").strip()
                if line:
                    break
        info = None
        if line:
            try:
                info = json.loads(line)
            except Exception:
                info = None
        if not info or info.get("ok") is not True:
            error = (info or {}).get("error") or self.last_log_lines(8) or "sing-box did not start"
            self.stop_child()
            return False, error
        try:
            self.singbox_pid = int(info.get("pid") or 0)
        except Exception:
            self.singbox_pid = 0
        if not pid_alive(self.singbox_pid):
            self.stop_child()
            return False, self.last_log_lines(8) or "sing-box exited"
        # Wait for the process to settle and, in TUN mode, for the interface.
        deadline = time.time() + 2.2
        while time.time() < deadline:
            if self.child.poll() is not None or not pid_alive(self.singbox_pid):
                self.stop_child()
                return False, self.last_log_lines(8) or "sing-box exited"
            if not tun_interface or os.path.exists("/sys/class/net/%s" % tun_interface):
                break
            time.sleep(0.1)
        time.sleep(0.35)
        if self.child.poll() is not None or not pid_alive(self.singbox_pid):
            self.stop_child()
            return False, self.last_log_lines(8) or "sing-box exited"
        if tun_interface and not os.path.exists("/sys/class/net/%s" % tun_interface):
            self.stop_child()
            return False, "TUN interface %s did not appear" % tun_interface
        return True, ""

    def last_log_lines(self, count=8):
        try:
            with open(self.paths.singbox_log, "r", encoding="utf-8", errors="replace") as handle:
                lines = handle.read().splitlines()
            return sanitize("\n".join(lines[-count:]), self.log_secrets)[-800:]
        except Exception:
            return ""

    def rebuild_config(self, keep_api=True, force_active_id=None):
        if not keep_api or not self.api_port:
            self.api_port = find_free_port(19090)
        if force_active_id:
            nodes = load_nodes(self.paths)
            for node in nodes:
                if node.get("id") == force_active_id:
                    save_active(self.paths, node, selected_by="manual")
                    break
        config, meta = build_core_config(self.paths, self.options, self.core_ver, self.api_port, self.api_secret)
        tmp_path = os.path.join(self.paths.data_dir, "config.json.new")
        atomic_write_json(tmp_path, config, 0o600)
        ok, error = check_config_file(self.core["path"], tmp_path)
        if not ok:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise HelperError("config_invalid", "The generated sing-box config is invalid: %s" % error)
        return tmp_path, config, meta

    def install_config(self, tmp_path, meta):
        # Keep a previous copy for rollback if the new config fails to start.
        if os.path.exists(self.paths.config):
            try:
                shutil.copyfile(self.paths.config, self.paths.config_prev)
                os.chmod(self.paths.config_prev, 0o600)
            except OSError:
                pass
        os.replace(tmp_path, self.paths.config)
        os.chmod(self.paths.config, 0o600)
        self.config_meta = meta
        # Persist the active node if the selection had to change.
        active = load_active(self.paths)
        if active.get("id") != meta["active_id"]:
            save_active(self.paths, meta["active_node"], selected_by=active.get("selected_by", "manual") or "manual")
        self.log_secrets = collect_secrets(self.paths)

    def start_tunnel(self):
        self.state = state_default()
        self.state.update({
            "running": False,
            "phase": "connecting",
            "mode": self.options.get("mode", "selective"),
            "since": now_ts(),
            "failovers": self.failovers,
            "switches": self.switches,
            "proxy_port": valid_port(self.options.get("proxy_port"), 2080),
        })
        write_state(self.paths, self.state)
        tmp_path, config, meta = self.rebuild_config(keep_api=False)
        self.install_config(tmp_path, meta)
        ok, error = self.start_child(self.paths.config, meta["tun_interface"])
        if not ok:
            raise HelperError("core_start_failed", "sing-box failed to start: %s" % error)
        self.state.update({
            "running": True,
            "phase": "connected",
            "mode": meta["mode"],
            "node": node_view(meta["active_node"], meta["active_id"], load_blacklist(self.paths)),
            "since": now_ts(),
            "pid": self.singbox_pid or 0,
            "error": "",
            "error_code": "",
            "tun_interface": meta["tun_interface"],
            "tun_active": bool(meta["tun_interface"]) and os.path.exists("/sys/class/net/%s" % meta["tun_interface"]),
            "proxy_port": meta["proxy_port"],
            "health": {"ok": True, "failures": 0, "checked_at": 0, "last_ok": 0},
        })
        write_state(self.paths, self.state)
        self.next_probe_at = time.monotonic() + max(8.0, float(self.options.get("check_interval", 30)))
        self.restart_attempts = 0
        self.log("connected to %s (%s) in %s mode" % (meta["active_node"].get("name", ""), meta["active_node"].get("protocol", ""), meta["mode"]))

    def clash_switch(self, node_id):
        tag = "node-" + str(node_id)
        if not self.config_meta or tag not in (self.config_meta.get("selector_tags") or []):
            return False, "not_in_config"
        url = "http://127.0.0.1:%d/proxies/proxy" % self.api_port
        data = json.dumps({"name": tag}).encode("utf-8")
        request = urllib.request.Request(
            url,
            data=data,
            method="PUT",
            headers={"Authorization": "Bearer " + self.api_secret, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=2.5) as response:
                if 200 <= int(response.status) < 300:
                    return True, ""
                return False, "clash_api_status_%d" % int(response.status)
        except Exception as exc:
            return False, str(exc)[:200]

    def find_node(self, node_id):
        for node in load_nodes(self.paths):
            if node.get("id") == node_id:
                return node
        return None

    def update_active_after_switch(self, node):
        self.state["node"] = node_view(node, node.get("id"), load_blacklist(self.paths))
        self.state["switches"] = self.switches
        write_state(self.paths, self.state)

    def switch_to_node(self, node, reason="manual"):
        if not node:
            return False, "node_not_found"
        ok, error = self.clash_switch(node.get("id"))
        if not ok:
            # Fall back to a full reload with the requested node as default.
            try:
                self.reload(force_active_id=node.get("id"))
                return True, ""
            except HelperError as exc:
                return False, exc.message
        save_active(self.paths, node, selected_by=reason)
        self.switches += 1
        self.update_active_after_switch(node)
        self.log("switched to %s (%s)" % (node.get("name", ""), reason))
        return True, ""

    def next_candidate(self, skip_current=True):
        nodes = load_nodes(self.paths)
        filtered = filter_nodes_by_rules(nodes, self.options.get("include_keywords", []), self.options.get("exclude_keywords", []))
        bl = load_blacklist(self.paths)
        current_id = (self.state.get("node") or {}).get("id", "")
        usable = []
        for node in filtered:
            blocked, _ = is_node_blacklisted(node, bl)
            if blocked:
                continue
            usable.append(node)
        if not usable:
            return None
        def latency_key(node):
            ping = node.get("ping_ms")
            if ping is not None:
                return float(ping)
            if node.get("protocol") == "Hysteria2":
                return 900.0
            return 99999.0
        usable.sort(key=latency_key)
        for node in usable:
            if skip_current and node.get("id") == current_id:
                continue
            return node
        if usable and not skip_current:
            return usable[0]
        return None

    def select_tag_in_config(self, node):
        tags = (self.config_meta or {}).get("selector_tags") or []
        return ("node-" + str(node.get("id"))) in tags

    def reload(self, force_active_id=None):
        old_config = None
        old_meta = self.config_meta
        if os.path.exists(self.paths.config):
            try:
                with open(self.paths.config, "rb") as handle:
                    old_config = handle.read()
            except OSError:
                old_config = None
        tmp_path, config, meta = self.rebuild_config(keep_api=True, force_active_id=force_active_id)
        same = False
        if old_config is not None:
            try:
                old_obj = json.loads(old_config.decode("utf-8"))
                new_obj = json.loads(json.dumps(config))
                same = (old_obj == new_obj)
            except Exception:
                same = False
        if same:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            self.config_meta = meta
            # Active node metadata might have changed even when config is identical.
            if meta["active_node"].get("id") != (self.state.get("node") or {}).get("id"):
                return self.switch_to_node(meta["active_node"], reason="reload")
            return True, ""
        self.install_config(tmp_path, meta)
        self.stop_child()
        ok, error = self.start_child(self.paths.config, meta["tun_interface"])
        if not ok:
            # Roll back to the previous config when possible.
            self.log("reload failed: %s" % error)
            if old_config is not None:
                try:
                    atomic_write_text(self.paths.config, old_config.decode("utf-8", errors="replace"), 0o600)
                    self.config_meta = old_meta
                    ok2, _ = self.start_child(self.paths.config, (old_meta or {}).get("tun_interface", ""))
                    if ok2:
                        self.state.update({"phase": "connected", "pid": self.singbox_pid or 0, "error": "reload_failed_rolled_back", "error_code": "reload_failed"})
                        write_state(self.paths, self.state)
                except Exception:
                    pass
            raise HelperError("core_start_failed", "sing-box failed to start: %s" % error)
        self.state.update({
            "running": True,
            "phase": "connected",
            "mode": meta["mode"],
            "node": node_view(meta["active_node"], meta["active_id"], load_blacklist(self.paths)),
            "pid": self.singbox_pid or 0,
            "error": "",
            "error_code": "",
            "tun_interface": meta["tun_interface"],
            "tun_active": bool(meta["tun_interface"]) and os.path.exists("/sys/class/net/%s" % meta["tun_interface"]),
            "proxy_port": meta["proxy_port"],
            "switches": self.switches,
            "failovers": self.failovers,
        })
        write_state(self.paths, self.state)
        self.next_probe_at = time.monotonic() + max(8.0, float(self.options.get("check_interval", 30)))
        return True, ""

    def start_probe(self):
        port = valid_port((self.state or {}).get("proxy_port"), 2080)
        urls = self.options.get("test_urls") or []
        url = urls[0] if urls else "https://cp.cloudflare.com/generate_204"
        try:
            self.probe_proc = subprocess.Popen(
                [sys.executable, os.path.abspath(__file__),
                 "--data-dir", self.paths.data_dir, "--run-dir", self.paths.run_dir,
                 "--cache-dir", self.paths.cache_dir, "probe", str(port), url],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        except Exception:
            self.probe_proc = None

    def handle_probe_result(self, ok):
        health = self.state.get("health") or {"ok": True, "failures": 0, "checked_at": 0, "last_ok": 0}
        health["checked_at"] = now_ts()
        if ok:
            health["ok"] = True
            health["failures"] = 0
            health["last_ok"] = now_ts()
            self.state["health"] = health
            write_state(self.paths, self.state)
            return
        health["ok"] = False
        health["failures"] = int(health.get("failures", 0) or 0) + 1
        self.state["health"] = health
        threshold = int(self.options.get("failures_before_switch", 2) or 2)
        if health["failures"] < threshold:
            write_state(self.paths, self.state)
            return
        current = self.state.get("node") or {}
        current_id = current.get("id", "")
        current_node = self.find_node(current_id)
        if self.options.get("auto_blacklist", True) and current_node:
            add_node_to_blacklist(self.paths, current_node, BLACKLIST_REASON_HEALTH)
        candidate = self.next_candidate(skip_current=True)
        if candidate:
            ok_switch, error = self.switch_to_node(candidate, reason="failover")
            if ok_switch:
                self.failovers += 1
                self.state["failovers"] = self.failovers
                health = {"ok": True, "failures": 0, "checked_at": now_ts(), "last_ok": now_ts()}
                self.state["health"] = health
                self.log("failover to %s after %d failed checks" % (candidate.get("name", ""), threshold))
                write_state(self.paths, self.state)
                return
            self.log("failover switch failed: %s" % error)
        health["ok"] = False
        self.state["health"] = health
        write_state(self.paths, self.state)

    def handle_command(self, command):
        if not isinstance(command, dict):
            return {"ok": False, "code": "invalid_command", "error": "Command must be an object"}
        cmd = str(command.get("cmd") or "")
        if cmd == "status":
            return {"ok": True, "state": self.state}
        if cmd == "disconnect":
            self.quit_requested = True
            self.state["phase"] = "stopping"
            write_state(self.paths, self.state)
            return {"ok": True}
        if cmd == "switch":
            node_id = str(command.get("id") or "")
            node = self.find_node(node_id)
            if not node:
                return {"ok": False, "code": "node_not_found", "error": "Node not found"}
            ok, error = self.switch_to_node(node, reason="manual")
            code = "" if ok else ("not_in_config" if error == "not_in_config" else "switch_failed")
            return {"ok": ok, "code": code, "error": error, "state": self.state}
        if cmd == "next":
            candidate = self.next_candidate(skip_current=True)
            if not candidate:
                return {"ok": False, "code": "no_alternative", "error": "No other available node"}
            ok, error = self.switch_to_node(candidate, reason="manual")
            return {"ok": ok, "error": error, "state": self.state}
        if cmd == "blacklist-current":
            current = self.state.get("node") or {}
            current_node = self.find_node(current.get("id", ""))
            if not current_node:
                return {"ok": False, "code": "node_not_found", "error": "Active node not found"}
            add_node_to_blacklist(self.paths, current_node, BLACKLIST_REASON_USER)
            candidate = self.next_candidate(skip_current=True)
            if candidate and not is_node_blacklisted(candidate, load_blacklist(self.paths))[0]:
                ok, error = self.switch_to_node(candidate, reason="manual")
                return {"ok": ok, "error": error, "state": self.state, "blacklisted": current_node.get("name", "")}
            return {"ok": True, "state": self.state, "blacklisted": current_node.get("name", ""), "warning": "no_alternative"}
        if cmd == "reload":
            # Pick up the latest options written by the UI.
            self.options = load_options(self.paths)
            try:
                ok, error = self.reload()
                self.restart_attempts = 0
                return {"ok": ok, "error": error, "state": self.state}
            except HelperError as exc:
                return {"ok": False, "code": exc.code, "error": exc.message, "state": self.state}
        if cmd == "restart":
            self.options = load_options(self.paths)
            try:
                tmp_path, config, meta = self.rebuild_config(keep_api=True)
                self.install_config(tmp_path, meta)
                self.stop_child()
                ok, error = self.start_child(self.paths.config, meta["tun_interface"])
                if not ok:
                    raise HelperError("core_start_failed", "sing-box failed to start: %s" % error)
                self.state.update({
                    "running": True, "phase": "connected", "mode": meta["mode"],
                    "node": node_view(meta["active_node"], meta["active_id"], load_blacklist(self.paths)),
                    "pid": self.singbox_pid or 0, "error": "", "error_code": "",
                    "tun_interface": meta["tun_interface"],
                    "tun_active": bool(meta["tun_interface"]) and os.path.exists("/sys/class/net/%s" % meta["tun_interface"]),
                    "proxy_port": meta["proxy_port"], "failovers": self.failovers, "switches": self.switches,
                })
                write_state(self.paths, self.state)
                self.restart_attempts = 0
                self.next_probe_at = time.monotonic() + max(8.0, float(self.options.get("check_interval", 30)))
                return {"ok": True, "state": self.state}
            except HelperError as exc:
                return {"ok": False, "code": exc.code, "error": exc.message, "state": self.state}
        return {"ok": False, "code": "unknown_command", "error": "Unknown command"}

    def serve_command(self, conn):
        try:
            conn.settimeout(1.0)
            chunks = []
            while True:
                data = conn.recv(65536)
                if not data:
                    break
                chunks.append(data)
                if b"\n" in data:
                    break
            line = b"".join(chunks).split(b"\n", 1)[0].decode("utf-8", errors="replace")
            try:
                command = json.loads(line)
            except Exception:
                command = None
            reply = self.handle_command(command)
            conn.sendall((json.dumps(reply, separators=(",", ":")) + "\n").encode("utf-8"))
        except Exception:
            pass
        finally:
            try:
                conn.close()
            except Exception:
                pass

    def run(self):
        set_pdeathsig()
        self.log_secrets = collect_secrets(self.paths)
        cleanup_stale(self.paths, force=True)
        # Keep the sing-box log focused on the current session.
        try:
            if os.path.exists(self.paths.singbox_log):
                backup = self.paths.singbox_log + ".1"
                if os.path.exists(backup):
                    os.unlink(backup)
                os.replace(self.paths.singbox_log, backup)
                os.chmod(backup, 0o600)
        except OSError:
            pass
        try:
            os.unlink(self.paths.socket)
        except OSError:
            pass
        self.server_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            self.server_sock.bind(self.paths.socket)
            os.chmod(self.paths.socket, 0o600)
            self.server_sock.listen(8)
            self.server_sock.setblocking(False)
        except OSError as exc:
            self.log("could not create control socket: %s" % exc)
            return 1
        self.state = state_default()
        self.state["phase"] = "connecting"
        write_state(self.paths, self.state)
        try:
            core = require_core(self.options, need_tun=self.options.get("mode") in ("selective", "full"))
            self.core = core
            self.core_ver = core["version"]
            self.start_tunnel()
        except HelperError as exc:
            self.state.update({"running": False, "phase": "error", "error": exc.message, "error_code": exc.code,
                               "pid": 0, "supervisor_pid": os.getpid()})
            write_state(self.paths, self.state)
            self.log("start failed: %s" % exc.message)
            self.cleanup()
            return 1
        except Exception as exc:
            self.state.update({"running": False, "phase": "error", "error": str(exc)[:300],
                               "error_code": "start_failed", "pid": 0, "supervisor_pid": os.getpid()})
            write_state(self.paths, self.state)
            self.log("start failed: %s" % exc)
            self.cleanup()
            return 1

        while not self.quit_requested:
            try:
                readable, _, _ = select.select([self.server_sock], [], [], 0.2)
            except (OSError, ValueError):
                readable = []
            if readable:
                try:
                    conn, _ = self.server_sock.accept()
                    self.serve_command(conn)
                except OSError:
                    pass
            if self.probe_proc is not None:
                code = self.probe_proc.poll()
                if code is not None:
                    self.probe_proc = None
                    self.handle_probe_result(code == 0)
            if self.child is not None and self.child.poll() is not None:
                if not self.quit_requested:
                    exit_code = self.child.returncode
                    self.log("sing-box exited unexpectedly with code %s" % exit_code)
                    self.stop_child()
                    self.restart_attempts += 1
                    if self.restart_attempts <= 2:
                        self.state["phase"] = "reconnecting"
                        self.state["error"] = self.last_log_lines(4)
                        self.state["error_code"] = "core_exited"
                        write_state(self.paths, self.state)
                        candidate = self.next_candidate(skip_current=True) if self.options.get("auto_failover", True) else None
                        try:
                            if candidate:
                                self.state["node"] = node_view(candidate, candidate.get("id"), load_blacklist(self.paths))
                                ok, error = self.reload(force_active_id=candidate.get("id"))
                                if not ok:
                                    raise HelperError("core_start_failed", error)
                                continue
                            tmp_path, config, meta = self.rebuild_config(keep_api=True)
                            self.install_config(tmp_path, meta)
                            ok, error = self.start_child(self.paths.config, meta["tun_interface"])
                            if not ok:
                                raise HelperError("core_start_failed", error)
                            self.state.update({"running": True, "phase": "connected", "pid": self.singbox_pid or 0,
                                               "node": node_view(meta["active_node"], meta["active_id"], load_blacklist(self.paths)),
                                               "tun_interface": meta["tun_interface"],
                                               "tun_active": bool(meta["tun_interface"]) and os.path.exists("/sys/class/net/%s" % meta["tun_interface"]),
                                               "proxy_port": meta["proxy_port"], "error": "", "error_code": ""})
                            write_state(self.paths, self.state)
                            continue
                        except HelperError as exc:
                            self.log("restart failed: %s" % exc.message)
                    self.state.update({"running": False, "phase": "error", "error": self.last_log_lines(6) or "sing-box stopped",
                                       "error_code": "core_exited", "pid": 0})
                    write_state(self.paths, self.state)
                    break
            if self.probe_proc is None and self.options.get("auto_failover", True) and time.monotonic() >= self.next_probe_at:
                interval = max(5.0, float(self.options.get("check_interval", 30)))
                self.next_probe_at = time.monotonic() + interval
                self.start_probe()
        self.cleanup()
        return 0

    def cleanup(self):
        self.quit_requested = True
        if self.probe_proc is not None:
            try:
                self.probe_proc.terminate()
            except Exception:
                pass
            self.probe_proc = None
        self.stop_child()
        try:
            if self.server_sock is not None:
                self.server_sock.close()
        except Exception:
            pass
        self.server_sock = None
        try:
            if os.path.exists(self.paths.socket):
                os.unlink(self.paths.socket)
        except OSError:
            pass
        if self.state.get("phase") != "error":
            self.state.update({"running": False, "phase": "disconnected", "pid": 0, "supervisor_pid": 0,
                               "tun_active": False, "error": "", "error_code": ""})
            try:
                write_json_inplace(self.paths.state, self.state, 0o600)
            except Exception:
                pass


def cmd_supervise(paths):
    options = load_options(paths)
    supervisor = Supervisor(paths, options)

    def handle_signal(signum, frame):
        supervisor.quit_requested = True

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGHUP, handle_signal)
    if os.getppid() == 1:
        # Parent died before prctl took effect.
        return 0
    try:
        return supervisor.run()
    except Exception as exc:
        append_log(paths.tunnel_log, "supervisor crashed: %s" % exc)
        try:
            supervisor.cleanup()
        except Exception:
            pass
        return 1


# ---------------------------------------------------------------------------
# Status, checks, diagnostics, logs
# ---------------------------------------------------------------------------

def cmd_status(paths):
    options = load_options(paths)
    core = core_info(options)
    sub = subscription_summary(paths, options)
    nodes = load_nodes(paths)
    bl = load_blacklist(paths)
    active = load_active(paths)
    active_node = None
    for node in nodes:
        if node.get("id") == active.get("id"):
            active_node = node
            break
    db = load_ipdb(paths)
    ipdb = selection_summary(db, options)
    alive = socket_alive(paths)
    if not alive:
        cleanup_stale(paths)
    state = load_state(paths)
    if alive:
        reply = send_control(paths, {"cmd": "status"}, timeout=1.2)
        if reply.get("ok") and isinstance(reply.get("state"), dict):
            state = reply["state"]
    else:
        if state.get("phase") in ("connected", "connecting", "reconnecting", "stopping"):
            state = state_default()
            try:
                write_json_inplace(paths.state, state, 0o600)
            except Exception:
                pass
        else:
            state["running"] = False
    if not state.get("node") and active_node:
        state["node"] = node_view(active_node, active.get("id", ""), bl)
    scan = scan_alive(paths)
    return {
        "ok": True,
        "core": core,
        "python": sys.version.split()[0],
        "subscription": sub,
        "nodes": {
            "total": len(nodes),
            "filtered": sub["nodes_filtered"],
            "available": sub["nodes_available"],
            "blacklisted": len(bl),
            "active": node_view(active_node, active.get("id", ""), bl) if active_node else None,
        },
        "ipdb": ipdb,
        "vpn": state,
        "supervisor_alive": alive,
        "scan": scan,
    }


def cmd_nodes(paths):
    options = load_options(paths)
    nodes = load_nodes(paths)
    bl = load_blacklist(paths)
    active = load_active(paths)
    active_id = active.get("id", "")
    views = []
    filtered_count = 0
    for node in nodes:
        filtered = filter_nodes_by_rules([node], options.get("include_keywords", []), options.get("exclude_keywords", []))
        is_filtered = bool(filtered)
        if is_filtered:
            filtered_count += 1
        view = node_view(node, active_id, bl, is_filtered=is_filtered)
        views.append(view)
    return {"ok": True, "total": len(nodes), "filtered": filtered_count, "nodes": views}


def cmd_activate_node(paths, node_id):
    nodes = load_nodes(paths)
    node = None
    for item in nodes:
        if item.get("id") == node_id:
            node = item
            break
    if not node:
        raise HelperError("node_not_found", "Node not found")
    options = load_options(paths)
    filtered = filter_nodes_by_rules([node], options.get("include_keywords", []), options.get("exclude_keywords", []))
    if not filtered:
        raise HelperError("filtered_out", "This node is excluded by the name filters")
    blocked, reason = is_node_blacklisted(node, load_blacklist(paths))
    if blocked:
        raise HelperError("node_blacklisted", "This node is in the blacklist. Remove it from the blacklist first.")
    if socket_alive(paths):
        reply = send_control(paths, {"cmd": "switch", "id": node_id}, timeout=5.0)
        if reply.get("ok"):
            return {"ok": True, "state": reply.get("state")}
        if reply.get("code") == "not_in_config" or reply.get("error") == "not_in_config":
            save_active(paths, node, selected_by="manual")
            reload_reply = send_control(paths, {"cmd": "reload"}, timeout=8.0)
            if reload_reply.get("ok"):
                return {"ok": True, "state": reload_reply.get("state")}
            raise HelperError(reload_reply.get("code", "switch_failed"), reload_reply.get("error", "Could not reload the node"))
        raise HelperError(reply.get("code", "switch_failed"), reply.get("error", "Could not switch node"))
    save_active(paths, node, selected_by="manual")
    return {"ok": True, "active": node_view(node, node.get("id"), load_blacklist(paths)), "blacklisted": False, "bl_reason": ""}


def cmd_verify_node(paths, node_id):
    options = load_options(paths)
    core = require_core(options, need_tun=False)
    node = None
    for item in load_nodes(paths):
        if item.get("id") == node_id:
            node = item
            break
    if not node:
        raise HelperError("node_not_found", "Node not found")
    write_scan(paths, {"kind": "verify", "running": True, "phase": "verify", "total": 1, "done": 0, "ok": 0,
                       "cancelled": False, "started_at": now_iso(), "pid": os.getpid(), "current": display_name(node.get("name", ""))})
    ok, rtt, error = verify_node_with_singbox(core["path"], core["version"], node, options.get("ping_timeout_ms", 1500), tmp_root=paths.cache_dir)
    if ok:
        node["http_rtt_ms"] = rtt
    else:
        node["http_rtt_ms"] = None
    save_nodes(paths, load_nodes_with_replacement(paths, node))
    write_scan(paths, {"kind": "verify", "running": False, "phase": "done", "total": 1, "done": 1, "ok": 1 if ok else 0,
                       "cancelled": False, "pid": os.getpid(), "finished_at": now_iso(), "current": display_name(node.get("name", ""))})
    return {"ok": True, "passed": bool(ok), "rtt_ms": rtt if ok else None, "error": error if not ok else "",
            "blacklisted": False, "node": node_view(node, (load_active(paths) or {}).get("id", ""), load_blacklist(paths))}


def load_nodes_with_replacement(paths, updated_node):
    nodes = load_nodes(paths)
    for index, node in enumerate(nodes):
        if node.get("id") == updated_node.get("id"):
            nodes[index] = updated_node
            break
    return nodes


def cmd_blacklist_list(paths):
    return {"ok": True, "items": blacklist_view(load_blacklist(paths))}


def cmd_blacklist_add(paths, args):
    items = load_blacklist(paths)
    node_id = getattr(args, "node_id", "") or ""
    if node_id:
        node = None
        for item in load_nodes(paths):
            if item.get("id") == node_id:
                node = item
                break
        if not node:
            raise HelperError("node_not_found", "Node not found")
        added = add_node_to_blacklist(paths, node, BLACKLIST_REASON_USER)
        return {"ok": True, "added": added, "items": blacklist_view(load_blacklist(paths))}
    if getattr(args, "current", False):
        if socket_alive(paths):
            reply = send_control(paths, {"cmd": "blacklist-current"}, timeout=6.0)
            if not reply.get("ok"):
                raise HelperError(reply.get("code", "blacklist_failed"), reply.get("error", "Could not block the current node"))
            return {"ok": True, "items": blacklist_view(load_blacklist(paths)), "state": reply.get("state"),
                    "blacklisted": display_name(reply.get("blacklisted", "")), "warning": reply.get("warning", "")}
        active_id = (load_active(paths) or {}).get("id", "")
        node = None
        for item in load_nodes(paths):
            if item.get("id") == active_id:
                node = item
                break
        if not node:
            raise HelperError("no_active_node", "There is no active node to block")
        added = add_node_to_blacklist(paths, node, BLACKLIST_REASON_USER)
        return {"ok": True, "added": added, "items": blacklist_view(load_blacklist(paths)), "blacklisted": display_name(node.get("name", ""))}
    added, reason = blacklist_add_manual(paths, getattr(args, "target", ""), getattr(args, "reason", "") or BLACKLIST_REASON_USER)
    if not added and reason == "already_blocked":
        raise HelperError("already_blocked", "This entry is already in the blacklist")
    return {"ok": True, "added": added, "items": blacklist_view(load_blacklist(paths))}


def cmd_blacklist_remove(paths, key):
    items = load_blacklist(paths)
    keep = [item for item in items if str(item.get("key", "")) != str(key)]
    if len(keep) == len(items):
        raise HelperError("not_found", "Blacklist entry not found")
    save_blacklist(paths, keep)
    return {"ok": True, "items": blacklist_view(keep)}


def cmd_blacklist_clear(paths):
    save_blacklist(paths, [])
    return {"ok": True, "items": []}


def cmd_check(paths):
    options = load_options(paths)
    state = load_state(paths)
    if not socket_alive(paths) or state.get("phase") != "connected":
        raise HelperError("not_connected", "Connect the tunnel first")
    port = valid_port(state.get("proxy_port"), valid_port(options.get("proxy_port"), 2080))
    urls = options.get("test_urls") or []
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, max(1, len(urls)))) as pool:
        future_map = {pool.submit(proxy_head_request, port, url, 6.0): url for url in urls}
        for future in concurrent.futures.as_completed(future_map):
            url = future_map[future]
            try:
                ok, status, rtt = future.result()
            except Exception:
                ok, status, rtt = False, 0, 0.0
            results.append({"url": url, "ok": bool(ok), "status": status, "ms": rtt})
    order = {url: index for index, url in enumerate(urls)}
    results.sort(key=lambda item: order.get(item["url"], 0))
    tun_iface = state.get("tun_interface") or ""
    tun_exists = bool(tun_iface) and os.path.exists("/sys/class/net/%s" % tun_iface)
    all_ok = bool(results) and all(item["ok"] for item in results)
    any_ok = any(item["ok"] for item in results)
    return {
        "ok": True,
        "connected": True,
        "passed": all_ok,
        "any_passed": any_ok,
        "urls": results,
        "node": state.get("node"),
        "mode": state.get("mode", ""),
        "tun": {"interface": tun_iface, "exists": tun_exists, "required": bool(tun_iface)},
    }


def cmd_logs(paths, lines_count=200):
    secrets_list = collect_secrets(paths)
    chunks = []
    for name in ("tunsplitter.log", "sing-box.log"):
        path = os.path.join(paths.logs_dir, name)
        if not os.path.exists(path):
            continue
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as handle:
                lines = handle.read().splitlines()
            tail = lines[-lines_count:]
            chunks.append("== %s ==\n%s" % (name, "\n".join(tail)))
        except OSError:
            continue
    text = sanitize("\n\n".join(chunks), secrets_list).strip()
    return {"ok": True, "text": text[-40000:]}


def doctor_check(code, ok, detail, detail_key="", detail_args=None):
    item = {"code": code, "ok": bool(ok), "detail": detail}
    if detail_key:
        item["detail_key"] = detail_key
        item["detail_args"] = detail_args or {}
    return item


def cmd_doctor(paths):
    options = load_options(paths)
    checks = []
    core = core_info(options)
    if core["installed"]:
        checks.append(doctor_check("core", True, "%s (%s)" % (core["path"], core["version"])))
    else:
        checks.append(doctor_check("core", False, "sing-box not found in PATH", "diag.detail_core_missing"))
    checks.append(doctor_check("python", True, sys.version.split()[0]))
    mode = options.get("mode", "selective")
    needs_tun = mode in ("selective", "full")
    if needs_tun:
        if core["can_tun"]:
            checks.append(doctor_check("tun_permission", True, "cap_net_admin, cap_net_raw available", "diag.detail_caps_ok"))
        elif core["cap_command"]:
            checks.append(doctor_check("tun_permission", False, core["cap_command"], "diag.detail_caps_command", {"command": core["cap_command"]}))
        else:
            checks.append(doctor_check("tun_permission", False, "CAP_NET_ADMIN and CAP_NET_RAW are missing", "diag.detail_caps_missing"))
    else:
        checks.append(doctor_check("tun_permission", True, "Proxy only mode does not need TUN permissions", "diag.detail_tun_proxy"))
    if core["installed"] and os.path.exists(paths.config):
        ok, error = check_config_file(core["path"], paths.config)
        if ok:
            checks.append(doctor_check("config", True, "config.json is valid", "diag.detail_config_ok"))
        else:
            checks.append(doctor_check("config", False, error or "config.json is invalid", "diag.detail_config_invalid", {"error": error or ""}))
    else:
        checks.append(doctor_check("config", False, "No generated config yet", "diag.detail_config_missing"))
    nodes = load_nodes(paths)
    sub_summary = subscription_summary(paths, options)
    if sub_summary["count"] > 0 and nodes:
        stamp = format_timestamp(sub_summary.get("updated_at", ""))
        checks.append(doctor_check(
            "subscription", True,
            "%d subscriptions, %d nodes, updated %s" % (sub_summary["count"], len(nodes), stamp),
            "diag.detail_sub_ok",
            {"count": sub_summary["count"], "nodes": len(nodes), "date": stamp}))
    elif sub_summary["count"] > 0:
        if sub_summary.get("last_error"):
            checks.append(doctor_check("subscription", False, sub_summary.get("last_error")))
        else:
            checks.append(doctor_check("subscription", False, "%d subscriptions, no nodes" % sub_summary["count"],
                                       "diag.detail_sub_no_nodes", {"count": sub_summary["count"]}))
    else:
        checks.append(doctor_check("subscription", False, "No subscription loaded", "diag.detail_sub_none"))
    state = load_state(paths)
    alive = socket_alive(paths)
    active = state.get("node") or None
    if not active:
        saved = load_active(paths)
        if saved.get("id"):
            active = saved
    if active:
        active_name = display_name(active.get("name", ""))
        checks.append(doctor_check("active_node", True, "%s (%s)" % (active_name, active.get("protocol", "")),
                                   "diag.detail_active_ok", {"name": active_name, "protocol": active.get("protocol", "")}))
    else:
        checks.append(doctor_check("active_node", False, "No active node", "diag.detail_active_none"))
    tun_iface = state.get("tun_interface") or options.get("tun_interface", "tun0")
    if needs_tun:
        exists = os.path.exists("/sys/class/net/%s" % tun_iface)
        if exists and alive:
            checks.append(doctor_check("tun_interface", True, "%s is up" % tun_iface, "diag.detail_tun_up", {"iface": tun_iface}))
        else:
            checks.append(doctor_check("tun_interface", False, "%s is not present" % tun_iface, "diag.detail_tun_down", {"iface": tun_iface}))
    else:
        checks.append(doctor_check("tun_interface", True, "Not used in proxy only mode", "diag.detail_tun_not_used"))
    iface_name, gateway_ip = default_route_info()
    if iface_name:
        gateway = gateway_ip or "?"
        checks.append(doctor_check("route", True, "default via %s dev %s" % (gateway, iface_name),
                                   "diag.detail_route", {"gateway": gateway, "iface": iface_name}))
    else:
        checks.append(doctor_check("route", False, "no IPv4 default route", "diag.detail_route_none"))
    dns_detail = "unknown"
    dns_key = "diag.detail_dns_unknown"
    try:
        with open("/etc/resolv.conf", "r", encoding="utf-8", errors="replace") as handle:
            servers = [line.split()[1] for line in handle if line.strip().startswith("nameserver") and len(line.split()) > 1]
        if servers:
            dns_detail = ", ".join(servers[:3])
            dns_key = ""
        else:
            dns_detail = "no nameservers"
            dns_key = "diag.detail_dns_none"
    except Exception:
        pass
    checks.append(doctor_check("dns", True, dns_detail, dns_key))
    ipdb = load_ipdb(paths)
    if ipdb:
        ipdb_summary = selection_summary(ipdb, options)
        stamp = format_timestamp(ipdb_summary["fetched_at"])
        checks.append(doctor_check("ipdb", True, "%d networks, updated %s" % (ipdb_summary["networks_total"], stamp),
                                   "diag.detail_ipdb_ok", {"networks": ipdb_summary["networks_total"], "date": stamp}))
    else:
        checks.append(doctor_check("ipdb", False, "IP list not downloaded yet", "diag.detail_ipdb_none"))
    if alive:
        phase = str(state.get("phase", ""))
        checks.append(doctor_check("tunnel", phase == "connected", "%s, proxy port %s" % (phase, state.get("proxy_port", "")),
                                   "diag.detail_tunnel_on", {"phase": phase, "port": state.get("proxy_port", "")}))
    else:
        checks.append(doctor_check("tunnel", False, "Not connected", "diag.detail_tunnel_off"))
    return {"ok": True, "checks": checks}


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def print_json(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def error_json(exc):
    return {"ok": False, "code": getattr(exc, "code", "error"), "error": str(getattr(exc, "message", exc))}


def parse_args(argv):
    parser = argparse.ArgumentParser(description="TunSplitter plugin helper")
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--run-dir", required=True)
    parser.add_argument("--cache-dir", required=True)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("status")
    sub.add_parser("save-options").add_argument("json")
    p = sub.add_parser("add-subscription")
    p.add_argument("--file", required=True)
    p = sub.add_parser("remove-subscription")
    p.add_argument("--id", required=True)
    p = sub.add_parser("reorder-subscriptions")
    p.add_argument("ids")
    sub.add_parser("update-subscription")
    sub.add_parser("nodes")
    sub.add_parser("scan")
    sub.add_parser("select-best")
    sub.add_parser("cancel-scan")
    p = sub.add_parser("verify-node")
    p.add_argument("id")
    p = sub.add_parser("activate-node")
    p.add_argument("--id", required=True)
    sub.add_parser("next-node")
    sub.add_parser("blacklist-list")
    p = sub.add_parser("blacklist-add")
    p.add_argument("--node-id", default="")
    p.add_argument("--current", action="store_true")
    p.add_argument("--target", default="")
    p.add_argument("--reason", default="")
    p = sub.add_parser("blacklist-remove")
    p.add_argument("--key", required=True)
    sub.add_parser("blacklist-clear")
    sub.add_parser("update-ipdb")
    sub.add_parser("ipdb")
    sub.add_parser("prepare")
    sub.add_parser("install-plan")
    sub.add_parser("install-core")
    sub.add_parser("tun-plan")
    sub.add_parser("grant-tun")
    sub.add_parser("check")
    sub.add_parser("doctor")
    p = sub.add_parser("logs")
    p.add_argument("--lines", type=int, default=200)
    p = sub.add_parser("ctl")
    p.add_argument("json")
    sub.add_parser("supervise")
    p = sub.add_parser("probe")
    p.add_argument("port")
    p.add_argument("url")
    p = sub.add_parser("guard")
    p.add_argument("config")
    p.add_argument("core")
    p.add_argument("log")
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    paths = Paths(args.data_dir, args.run_dir, args.cache_dir)
    command = args.command
    try:
        if command == "supervise":
            return cmd_supervise(paths)
        if command == "guard":
            return cmd_guard(args.config, args.core, args.log)
        if command == "probe":
            port = valid_port(args.port, 0)
            ok, status, _ = proxy_head_request(port, args.url, timeout=5.0)
            return 0 if (ok or (0 < status < 600)) else 1
        if command == "status":
            print_json(cmd_status(paths))
        elif command == "save-options":
            raw = json.loads(args.json)
            clean = sanitize_options(raw)
            existing = load_options(paths)
            merged = dict(DEFAULT_OPTIONS)
            merged.update(existing)
            merged.update(clean)
            merged = sanitize_options(merged, strict=False)
            merged = {key: merged.get(key, DEFAULT_OPTIONS[key]) for key in DEFAULT_OPTIONS}
            atomic_write_json(paths.options, merged, 0o600)
            db = load_ipdb(paths)
            summary = selection_summary(db, merged)
            print_json({"ok": True, "selected_networks": summary["selected_networks"], "selected_portals": summary["selected_portals"]})
        elif command == "add-subscription":
            options = load_options(paths)
            print_json({"ok": True, **cmd_add_subscription(paths, options, args.file)})
        elif command == "remove-subscription":
            options = load_options(paths)
            print_json({"ok": True, **cmd_remove_subscription(paths, options, args.id)})
        elif command == "reorder-subscriptions":
            options = load_options(paths)
            print_json({"ok": True, **cmd_reorder_subscriptions(paths, options, args.ids)})
        elif command == "update-subscription":
            options = load_options(paths)
            print_json({"ok": True, **cmd_update_subscription(paths, options)})
        elif command == "nodes":
            print_json(cmd_nodes(paths))
        elif command == "scan":
            options = load_options(paths)
            print_json(cmd_scan(paths, options))
        elif command == "select-best":
            options = load_options(paths)
            print_json(cmd_select_best(paths, options))
        elif command == "cancel-scan":
            print_json(cmd_cancel_scan(paths))
        elif command == "verify-node":
            print_json(cmd_verify_node(paths, args.id))
        elif command == "activate-node":
            print_json(cmd_activate_node(paths, args.id))
        elif command == "next-node":
            print_json(send_control(paths, {"cmd": "next"}))
        elif command == "blacklist-list":
            print_json(cmd_blacklist_list(paths))
        elif command == "blacklist-add":
            print_json(cmd_blacklist_add(paths, args))
        elif command == "blacklist-remove":
            print_json(cmd_blacklist_remove(paths, args.key))
        elif command == "blacklist-clear":
            print_json(cmd_blacklist_clear(paths))
        elif command == "update-ipdb":
            print_json(cmd_update_ipdb(paths))
        elif command == "ipdb":
            print_json(cmd_ipdb(paths))
        elif command == "prepare":
            options = load_options(paths)
            print_json(cmd_prepare(paths, options))
        elif command == "install-plan":
            options = load_options(paths)
            print_json(cmd_install_plan(paths, options))
        elif command == "install-core":
            options = load_options(paths)
            print_json(cmd_install_core(paths, options))
        elif command == "tun-plan":
            options = load_options(paths)
            print_json(cmd_tun_plan(paths, options))
        elif command == "grant-tun":
            options = load_options(paths)
            print_json(cmd_grant_tun(paths, options))
        elif command == "check":
            print_json(cmd_check(paths))
        elif command == "doctor":
            print_json(cmd_doctor(paths))
        elif command == "logs":
            print_json(cmd_logs(paths, args.lines))
        elif command == "ctl":
            try:
                payload = json.loads(args.json)
            except Exception:
                payload = None
            print_json(send_control(paths, payload))
        else:
            raise HelperError("unknown_command", "Unknown command")
        return 0
    except HelperError as exc:
        print_json(error_json(exc))
        return 1
    except Exception as exc:
        print_json({"ok": False, "code": "internal_error", "error": str(exc)[:500]})
        return 1


if __name__ == "__main__":
    sys.exit(main())
