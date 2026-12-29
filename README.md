# TunSplitter

**VLESS/Hysteria2 • Automatic server search • Server filters • Smart tunneling**

TunSplitter is a VPN and selective-proxy plugin for
[Serpantinum](https://serpantinum.dev) built on the
[sing-box](https://sing-box.sagernet.org/) core. It adds a **TunSplitter** tab to
the settings window, an optional bar module and a compact popup with subscription
management, node selection, latency scanning, real traffic checks, auto-select,
auto-failover, a blacklist and an IP list editor modelled after
[iplist.opencck.org](https://iplist.opencck.org).

> **A VPN service subscription is required.** TunSplitter does not provide VPN
> servers or access: add your own subscription URL or single-node link from a
> VPN provider that supports VLESS and/or Hysteria2.

![TunSplitter settings and popup](preview.png)

English | [Russian](README.ru.md)

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Permissions and privacy](#permissions-and-privacy)
- [How it works](#how-it-works)
- [Settings reference](#settings-reference)
- [Data and files](#data-and-files)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [License and credits](#license-and-credits)

## Features

### Connection modes

| Mode | What goes through the tunnel | TUN interface | `CAP_NET_ADMIN` / `CAP_NET_RAW` |
| --- | --- | --- | --- |
| **Selected IPs only** (default) | Only addresses that belong to the selected portals; everything else connects directly. | Yes, when at least one IP network is selected (or IPv6 is blocked). | Required |
| **Whole PC** | Every connection from the computer. | Yes. | Required |
| **Local proxy only** | Apps configured to use the local SOCKS/HTTP proxy on `127.0.0.1`. | No. | Not required |

- The local mixed SOCKS/HTTP inbound on `127.0.0.1` (default port `2080`) is
  available in every mode. Connection checks use it, and any app can use it as a
  proxy.
- **Selected IPs only** resolves the selected portals to an IPv4 CIDR list and
  routes only those networks through the tunnel. If no networks are selected,
  the plugin warns you and does not create a TUN interface.
- **Whole PC** proxies all traffic; the IP list is ignored.
- **Local proxy only** does not touch system routes and works without network
  capabilities. It is also offered on the setup card when TUN permissions are
  missing.

### Subscriptions and protocols

- Add as many subscriptions as you need: an `http://` or `https://` subscription
  URL, or a single `vless://`, `hysteria2://` or `hy2://` link.
- Subscription contents may be a plain list of links or a Base64-encoded list.
  Unsupported lines are ignored, duplicate lines are removed, and the same node
  link from several subscriptions is kept once (the higher-priority subscription
  wins).
- Change subscription priority with the drag handle or the up/down arrow buttons.
  The order also determines the node list order, the default selector order and
  which duplicate wins.
- **Update all** refreshes every subscription. If one fails, its old nodes are
  kept and the error is shown on that subscription's row; other subscriptions
  still update.
- **Auto-update subscriptions** (off by default) refreshes subscriptions on
  plugin load (shell start) or when the TunSplitter tab opens, if the chosen
  interval (`1`, `3`, `6`, `12` or `24` hours) has passed.
- **Update subscription** in the popup updates all subscriptions and always
  rescans and selects the best working node, even when Auto-select best is off.

Supported link parameters:

- **VLESS**: UUID, server and port, `flow`, security `none` / `tls` /
  `reality`, SNI, uTLS fingerprint (`fp`; `random` falls back to `chrome`),
  ALPN, Reality `pbk` and `sid`, TLS `insecure`, and transports TCP, WebSocket
  (`ws`), gRPC, HTTPUpgrade and HTTP/2 (`http`/`h2`). The `xhttp` / `splithttp`
  transport is not supported and such links are skipped.
- **Hysteria2** (`hysteria2://` and `hy2://`): authentication password (or
  `auth` query parameter), port hopping (`server_ports` from a port list or
  `mport`), obfuscation (`obfs` and `obfs-password`), TLS SNI/peer, ALPN and
  `insecure`.
- Other protocols (VMess, Trojan, Shadowsocks, TUIC and so on) are not parsed.

### Nodes, filters and selection

- **Include keywords**: keep only nodes whose name contains any of these
  phrases. **Exclude keywords**: skip nodes containing any of these phrases.
  Matching is case-insensitive substring matching; exclude wins over include.
  Both lists are empty by default. Phrases are added with `+`, shown as compact
  chips with a delete button, capped at 100 phrases of 80 characters each. The
  placeholder examples in the input (`e.g. DE, NL`, `e.g. LTE, Relay, Slow`) are
  only hints and do not filter anything.
- **Choose node** opens a modal with search by name/server/protocol, sorting by
  default order, lowest latency, protocol or name, and an option to show
  filtered and blocked nodes. Each row shows the protocol, name, server:port,
  latency and Active / Blocked / Filtered badges.
- **Scan ping** measures TCP connect latency to each filtered node's
  server:port (two attempts, best result) using the configured timeout
  (300–10000 ms, default 1500 ms) and concurrency (1–64, default 16). It is a
  TCP latency probe, not ICMP. The scan can be cancelled and shows progress in
  the Choose node modal. Hysteria2 uses UDP for VPN traffic, so a TCP probe may
  miss a working Hysteria2 node.
- **Use node** first tests real HTTPS traffic through the selected node with a
  temporary sing-box instance. If the test passes, the node is activated. If it
  fails, you can still press **Use anyway** or pick another node.
- **Manual selection** is saved in `active-node.json` with
  `selected_by: manual` and survives disconnect, reconnect, plugin reload and
  reboot. It is kept until:
  - you choose another node (Use node or **Next** while connected, which picks
    the next lowest-latency available node);
  - **Auto-select best** runs after a subscription update while enabled (or you
    press **Update subscription** in the popup, which always forces it);
  - **Auto-failover** reaches the failure threshold and switches to the next
    available node;
  - the node is excluded by filters, added to the blacklist or removed from the
    subscription — the next config then uses the first available node.
- **Blocked nodes** cannot be activated manually until they are removed from the
  blacklist.
- When connected, a node switch uses the local Clash API selector and does not
  restart sing-box. If the requested node is not in the running configuration,
  the plugin saves the selection and reloads the configuration instead.

### Auto-select, failover and blacklist

- **Auto-select best** (on by default) runs after a subscription update when
  enabled, or whenever the popup's Update subscription button is pressed. It
  sorts filtered, non-blocked nodes by known latency (untested Hysteria2 nodes
  are considered around 900 ms, other untested nodes last), tests up to 15
  fastest candidates with a temporary sing-box and HTTPS requests to
  `cp.cloudflare.com/generate_204` / `www.gstatic.com/generate_204`, and picks
  the first node that passes. Candidates that fail the traffic test are added to
  the blacklist when **Block failed nodes** is on. If no candidate passes the
  traffic test, the lowest-latency reachable candidate is selected with an
  unverified warning; if none responded at all, an error is shown.
- **Auto-failover** (on by default) probes the active tunnel through the local
  proxy every **Health check interval** (`10`, `15`, `30` or `60` seconds,
  default 30) using the first configured test URL. After **Failures before
  switching** consecutive failures (`2`, `3` or `5`, default 2), the current node
  is added to the blacklist when **Block failed nodes** is on, and the plugin
  switches to the next available node (lowest latency, excluding the current
  one). If there is no alternative, the failed state is kept for the next probe.
  If sing-box exits unexpectedly, the supervisor tries up to two restarts and,
  when Auto-failover is on, switches to the next candidate instead of retrying
  the same node.
- **Blacklist** lets you block a node by name or `server:port` with an optional
  reason, block the current node (while connected it also switches to the next
  available node), remove entries one by one, or clear the list after
  confirmation. Entries match nodes by raw link, server:port, server or name.
  Built-in reasons are translated in the UI: Blocked by user, Failed traffic
  check, Health check failed. Blacklisted nodes are left out of the generated
  selector, auto-select and failover.

### IP list and selective routing

- The plugin downloads the public IPv4 portal list from
  `https://iplist.opencck.org/?format=json&data=cidr4`. It is fetched
  automatically on first load when the network permission is granted, and can be
  refreshed with **Update** or from the IP list modal. The last downloaded list
  is cached; if a later download fails, the cached list is kept and the error is
  shown.
- The IP list modal has two views:
  - **Portals**: search, select all, clear, toggle individual portals, with the
    selected count (`All N portals selected` or `N of M portals selected`).
  - **Groups**: portals grouped by category using the bundled
    `portal_groups.json` mapping (unknown portals fall under `other`). A group
    checkbox toggles all of its portals; the group count shows
    `selected / total portals`.
- **Apply** saves either **all portals** or a custom portal selection.
  Selections are stored as `portals_mode` (`all` / `custom`) and
  `selected_portals`; the helper converts them to the deduplicated union of
  IPv4 CIDRs.
- In Selected IPs mode the selected CIDRs become TUN `route_address` entries
  and `ip_cidr` proxy rules; all other destinations use the `direct` outbound.
  Whole PC ignores the selection (the modal shows a notice). Use **Update** in
  the IP list row or **Download IP list** in the modal to refresh the list.
- The IP list row shows the selected portal/network count and the update date in
  `dd.MM.yyyy HH:mm` format.

### Routing and TUN options

- **Proxy whole PC** / **Selected IPs only** / **Local proxy only** modes as
  described above.
- **Bypass local networks** (on by default): excludes `10.0.0.0/8`,
  `172.16.0.0/12`, `192.168.0.0/16` and the resolved active server IPv4
  addresses from the TUN route, so LAN and the VPN server stay outside the
  tunnel. The generated sing-box config also adds a direct rule for the active
  server's IPv4 addresses.
- **IPv6** (`Off (IPv4 only)` by default, or `Block IPv6`): with **Block**, the
  TUN interface gets an IPv6 address, `::/0` is routed into the tunnel and IPv6
  traffic is rejected to prevent leaks. DNS uses `ipv4_only` strategy.
- **TUN interface** name (default `tun0`), **TUN stack** (`mixed`, `system`,
  `gvisor`; default `mixed`), **Strict route** (off by default) and fixed MTU
  `1400`.
- **Local proxy port** (`1024`–`65535`, default `2080`): the mixed SOCKS/HTTP
  port on `127.0.0.1` used in local proxy mode, for connection checks and
  optionally by apps in any mode.
- The generated config uses a local Clash API on a random `127.0.0.1` port with
  a random secret, a `selector` outbound named `proxy` containing every filtered
  non-blocked node, a `direct` outbound, system DNS via the `direct` outbound
  with `ipv4_only` strategy, and `hijack-dns` for port 53 in TUN modes. On
  sing-box 1.12+ it uses the newer DNS schema and `default_domain_resolver`;
  older supported versions use the legacy DNS section format.
- Every generated config is checked with `sing-box check` before it replaces
  the active config. If reloading or starting fails, the supervisor restores the
  previous config when possible.

### Bar module and popup

- Enable the **TunSplitter** module in **Settings → Bar**. In **Settings → Bar
  → Modules** you can pick its **Button** or **Icon** style. Both are icon-only
  with no hover tooltip, coloured by state: accent when connected, red on error,
  yellow while connecting/disconnecting/restarting, muted when disconnected.
  Clicking the icon toggles the popup.
- The popup is a `400×242` native-style base panel with wallpaper blur,
  matching Serpantinum's own popups:
  - header with icon, name and a status line (state, active node name or mode);
  - **Proxy whole PC** row with a switch that switches between Whole PC and
    Selected IPs only;
  - **Choose node** and **Update subscription** buttons side by side;
  - a full-width **Connect / Disconnect** button with a play icon when
    disconnected and a stop icon when connected.
- **Choose node** in the popup asks the main plugin to select a node, opens
  Settings directly on the **TunSplitter** tab and automatically opens the
  **Choose node** modal. If the internal settings router is unavailable, it
  falls back to `serpantinum settings open plugins
  nathant.tunsplitter/tunsplitter` and closes the popup. The button is disabled
  without exec permission, a subscription or loaded nodes.
- **Update subscription** in the popup requires exec and network permissions, a
  subscription, and no ongoing update/scan/connect transition. It runs **Update
  all** and then forces the scan + Auto-select best flow.
- The popup refreshes status whenever it opens and animates in with a short
  scale/fade transition.

### Settings tab, diagnostics and service tools

- Setup cards appear when the `exec` or `network` permission is off, when
  `sing-box` is not found, or when TUN capabilities are missing. The TUN card
  shows the exact `sudo setcap cap_net_admin,cap_net_raw+ep <path>` command and
  the **Grant permissions**, **Recheck** and **Use local proxy / Use TUN**
  buttons in one row. **Grant permissions** shows the command in a dialog with
  selectable text and can open your terminal emulator with it; **Use TUN**
  switches back from Local proxy only to Selected IPs (TUN) mode, or you can
  turn off **Local proxy only** in the Routing section. The card stays visible
  in Local proxy mode while TUN permissions are missing and explains the hint.
  The core card has **Install** and **Recheck** buttons: **Install** asks the
  helper for the package-manager command for your system (pacman, apt, dnf,
  zypper or apk), shows it in a dialog with selectable text, and can open your
  terminal emulator with that command. The plugin does not run `sudo` or
  `pkexec` itself; you review the command and enter your password in the
  terminal, then press **Recheck**. If no package manager or terminal is found,
  the dialog shows the command so you can run it manually.
- Header row shows connection status with the active node, protocol, latency and
  mode, plus **Connect / Disconnect** (disconnect asks for confirmation in the
  settings tab).
- Inline cards for error, warning and success notices, all dismissible.
- Subscription editor with add field, per-subscription node count, update time,
  error row, priority drag handle, up/down arrows and delete with confirmation.
- Node controls: Choose node, Scan ping, Next (when connected), keyword filters,
  Auto-select best, Auto-failover, interval, failure threshold, Block failed
  nodes, and Blacklist management.
- Routing controls: Proxy whole PC, Local proxy only, IP list (Choose IPs /
  Update), Bypass local networks, IPv6, TUN interface, TUN stack, Strict route
  and Local proxy port.
- **Diagnostics** modal checks 11 items: core binary and version, Python version,
  TUN permission, generated config validity, subscription status, active node,
  TUN interface state, default IPv4 route, DNS servers, IP list status and tunnel
  state. The modal shows a passed/total summary and refresh button.
- **Logs** modal shows the tail of `tunsplitter.log` and `sing-box.log` (up to
  300 lines requested by the UI). Subscription URLs, query strings, raw node
  links, UUIDs and passwords are replaced with `***`; ANSI escape codes are
  stripped and the output is capped at 40,000 characters.
- **Check connection** tests every configured test URL through the local proxy
  with HTTPS HEAD requests (6 s timeout, up to 6 in parallel), shows OK or
  failed/HTTP status and latency per URL, reports whether the TUN interface is
  present (or that local proxy mode does not use one), and summarizes as
  “TunSplitter works”, “partially working” or “not passing traffic”.
- **Restart core** asks for confirmation and restarts sing-box / reloads the
  configuration from the supervisor (the tunnel reconnects briefly).
- **Advanced** section: sing-box log level (`error`, `warn`, `info`, `debug`),
  ping timeout, ping concurrency, test URLs, core binary path and **Reset
  settings** (restores option defaults; saved subscriptions, nodes, active node,
  blacklist and cached IP list stay).
- **Connect on login** starts the tunnel when Serpantinum starts (off by
  default). Turning off the plugin or restarting the shell stops the tunnel.

### Localization and UI

- The plugin interface is translated into English (`i18n/en.json`) and Russian
  (`i18n/ru.json`). Unknown keys fall back to English.
- All UI uses Serpantinum theme colours, font, icon font and scaling (`Scaler`),
  native settings cards/rows and SDK controls. Dates are displayed as
  `dd.MM.yyyy HH:mm` everywhere. Modals with a Cancel button do not show a
  separate close X.
- The bar module registers itself as `TunSplitter` (without the
  “TunSplitter: TunSplitter” prefix that Serpantinum adds to plugin modules) via
  `BarModuleRegistry`.

## Requirements

- **A VPN service subscription** (or single-node links) from your VPN provider
  with VLESS and/or Hysteria2 nodes. TunSplitter has no built-in servers and
  does not sell or provide VPN access.
- **Serpantinum 2.8.1 or newer** (Linux / Wayland; developed and tested on
  Serpantinum 2.8.2/2.8.3, Arch Linux, Hyprland). The helper uses Linux `/proc`,
  `/sys`, `prctl` parent-death signals and file capabilities.
- **`python3`** with the standard library only. No pip packages are needed.
- **`sing-box` 1.11 or newer**, installed with your package manager and
  available in `PATH`, or configured in **Advanced → Core binary**. The plugin
  does not bundle or download sing-box itself; the optional **Install** button
  in the setup card prepares the distro package-manager command and can open it
  in your terminal, where you confirm the install and enter your password.
  - Arch Linux example: `sudo pacman -S sing-box`.
  - The **Install** dialog detects `pacman`, `apt`, `dnf`, `zypper` or `apk`
    and a terminal emulator (`xdg-terminal-exec`, `kitty`, `foot`, `ghostty`,
    `alacritty`, `wezterm`, `konsole`, `gnome-terminal`, `kgx` or `xterm`).
- **`setcap`** (from `libcap`; on Debian/Ubuntu `libcap2-bin`) is only needed
  once to give the sing-box binary the capabilities required by TUN modes:
  `CAP_NET_ADMIN` and `CAP_NET_RAW`. Use for example:

  ```sh
  sudo setcap cap_net_admin,cap_net_raw+ep "$(command -v sing-box)"
  ```

  After a package update replaces the sing-box binary, the capabilities may be
  lost; run the command again. The plugin checks the capability and shows the
  exact command in its setup card and Diagnostics; the card's **Grant
  permissions** button can prepare the command and open it in a terminal. Both
  the `setcap` command and the optional **Install** terminal are run by you in a
  terminal with your own password; **the plugin never invokes `sudo` or
  `pkexec` directly**. **Local proxy only** works without capabilities and can
  be switched back with **Use TUN** or by turning off **Local proxy only** in
  Routing.

Besides issuing the optional package-manager command through the **Install**
dialog, the plugin does not install or update any software.

## Installation

### From the marketplace

Once TunSplitter is listed in the Serpantinum marketplace, install it from the
website or with:

```sh
serpantinum plugin install nathant.tunsplitter
```

### From the repository / for development

```sh
git clone https://github.com/Nathant16/serpantinum-tunsplitter
serpantinum plugin link ./serpantinum-tunsplitter
```

An unlisted repository can also be installed with:

```sh
serpantinum plugin install Nathant16/serpantinum-tunsplitter
```

Unchecked plugins require double confirmation in the terminal. Open **Settings
→ Plugins → TunSplitter**, grant the **exec** and **network** permissions, and
check that `sing-box` is detected. The plugin reloads when linked files change.

### First run

1. Install `sing-box` 1.11+ (and grant TUN capabilities if you want Whole PC or
   Selected IPs modes).
2. Open **Settings → Plugins → TunSplitter** and grant **exec** and **network**.
3. Add a subscription URL or a single node link under **Subscriptions**.
4. Wait for the IP list to download (or press **Update** / update from
   **Choose IPs**), then choose portals, or enable **Proxy whole PC**.
5. Pick a node with **Choose** / **Scan ping** / **Auto-select best**, or let the
   connection select one.
6. Optionally enable the **TunSplitter** module in **Settings → Bar** and pick
   the **Button** or **Icon** style.
7. Press **Connect**. Use **Check connection**, **Diagnostics** and **Logs** if
   something does not work.

## Permissions and privacy

### Permissions

| Permission | Why TunSplitter needs it |
| --- | --- |
| `exec` | Runs `python3 helper/tunsplitter_helper.py` subcommands and the installed `sing-box` binary (`version`, `check`, `run`). The helper re-invokes itself for its supervisor, guardian and probe subprocesses. As a fallback only, the popup may run `serpantinum settings open ...` when the internal settings router is unavailable. When you press **Open terminal** in the Install or Grant permissions dialog, the helper starts your terminal emulator with the fixed package-manager or `setcap` command; the terminal runs that command and you enter your password there. No other programs are started by the plugin. |
| `network` | Communicates internet use to the user and gates subscription/IP-list actions and checks in the UI. The helper downloads the subscription URLs you add and the public IP list with Python's `urllib`, and verifies nodes/test URLs through the tunnel. The installer terminal, if used, lets your package manager download sing-box from your distro repositories; the plugin itself does not fetch sing-box. |

No `shell-settings`, `power`, `ipc`, `clipboard` or other permissions are used.
Plugin options are stored through the plugin settings API (no permission
needed); all other data stays in the plugin's data/run/cache directories.

### What is sent over the network

- **Subscription URLs you add**: fetched over HTTP/HTTPS when you add them,
  press Update all / Update subscription, or enable Auto-update. The request
  uses User-Agent `v2rayNG/1.8.23 (sing-box; Linux x86_64)`.
- **`https://iplist.opencck.org/?format=json&data=cidr4`**: downloaded
  automatically on first load when the IP list is missing, when you press
  Update, or by the IP list modal. The cached list is used if a later download
  fails.
- **Configured test URLs**: default `https://x.com`, `https://discord.com`,
  `https://www.google.com` (up to 10 comma/newline-separated HTTP/HTTPS URLs).
  They are used for failover health probes (first URL) and for **Check
  connection** (HEAD requests through the local proxy). You can replace them in
  **Advanced → Test URLs**.
- **Fixed verification endpoints**: `https://cp.cloudflare.com/generate_204` and
  `https://www.gstatic.com/generate_204` are contacted through a temporary
  sing-box instance during node traffic verification and Auto-select.
- **DNS**: node hostnames and test URLs use the system resolver; while
  connected, sing-box uses the system DNS via the `direct` outbound.
- **Optional TUN permissions**: the Grant permissions dialog only opens your
  terminal with the fixed `sudo setcap` command; it does not use the network
  itself.
- **Optional sing-box installation**: if you press **Open terminal** in the
  Install dialog, your terminal runs the distro package manager
  (`sudo pacman -S --needed sing-box`, `sudo apt install sing-box`,
  `sudo dnf install sing-box`, `sudo zypper install sing-box` or
  `sudo apk add sing-box`). The package manager then contacts your configured
  repositories and installs sing-box; the plugin itself downloads no code and
  does not execute package-manager or sudo commands directly.
- No telemetry, analytics, update checks, ads or other background requests are
  made. Plugin code is never downloaded or executed from the network.

### Local data and secrets

- Subscription URLs, query strings, raw node links, UUIDs and passwords are
  stored only in the plugin's private data directory with file mode `0600`
  (folders `0700`).
- The subscription link you paste into the add field is written to a temporary
  file in the plugin run directory (`secret_input.txt`) so it does not appear in
  process arguments; the helper reads and deletes it immediately.
- Logs and diagnostics never show subscription URLs, UUIDs, passwords or raw
  node links: the helper replaces collected secrets and `vless://` /
  `hysteria2://` / `hy2://` links with `***`, and strips ANSI escape codes.
- The plugin does not modify system files, shell startup files, compositor
  configs or services. The only system-level setup is the optional `setcap`
  command you run yourself for the sing-box binary.

## How it works

- `Main.qml` is a `PluginMain` that bridges the UI and
  `helper/tunsplitter_helper.py`. It passes options and commands to short-lived
  helper processes, watches `state.json` and `scan.json` in the plugin run
  directory with `FileView`, and exposes plugin IPC methods (`state`, `status`,
  `reloadData`, `connectTunnel`, `disconnectTunnel`, `restartTunnel`,
  `updateSubscriptionNow`, `updateIpdbNow`, `scanNow`, `selectBestNow`,
  `scanAndSelectNow`, `checkNow` and `saveOptionsNow`).
- While connected, the helper runs as a `supervise` process and owns one
  sing-box process through a small `guard` helper. The supervisor sets a Linux
  parent-death signal; the guard keeps it across sing-box's capability exec and
  stops sing-box if the supervisor disappears. Turning off the plugin, reloading
  the shell or exiting the shell therefore stops the tunnel and its TUN
  interface; stale sing-box processes from an abrupt kill are detected and
  cleaned up on the next helper run.
- The supervisor writes a sing-box config with all filtered, non-blacklisted
  nodes as outbounds, a selector named `proxy`, a direct outbound, a mixed
  inbound on `127.0.0.1:<port>` and (in TUN modes) a TUN inbound. Node switching
  uses the local Clash API with a random port and secret; if that is not
  possible it reloads the config with the selected node. The config is
  validated by `sing-box check` before installation and the previous config is
  kept for rollback.
- Ping scanning runs TCP connects concurrently bound to the default interface
  when possible. Manual verification and Auto-select verify traffic with a
  temporary sing-box mixed inbound and HTTPS requests; temporary files live in
  the plugin cache directory and are removed afterwards.
- The supervisor runs periodic health probes (a helper `probe` subprocess making
  an HTTPS HEAD request through the local proxy). Failover and unexpected
  sing-box exits choose the next latency-sorted, non-blacklisted node.
- The IP list is validated and cached in the data directory. Portal selections
  become `route_address` / `ip_cidr` entries for sing-box. The helper reads
  `/proc/net/route` for the default route, `/etc/resolv.conf` for DNS details,
  `/sys/class/net/<iface>` for TUN interface state and checks the binary's
  `security.capability` extended attribute for TUN capabilities — read-only
  diagnostics, no system modification.
- The Install and Grant permissions dialogs use helper commands `install-plan`
  and `tun-plan` to detect a package manager/terminal or the `setcap` command
  without running anything. **Open terminal** calls `install-core` or
  `grant-tun`, which starts the terminal emulator detached with the fixed
  command; the plugin waits for nothing and does not invoke `sudo` itself.

## Settings reference

| Setting | Default | Values / notes |
| --- | --- | --- |
| Connection mode | `selective` | `selective` (Selected IPs only), `full` (Whole PC), `proxy` (Local proxy only) |
| IP list selection | all portals | `all` or `custom` portal list; stored in `portals_mode` / `selected_portals` |
| Include keywords | empty | Up to 100 phrases, 80 chars each; OR matching inside the list |
| Exclude keywords | empty | Up to 100 phrases, 80 chars each; exclude wins |
| Auto-select best | on | Latency scan + traffic verification after subscription updates |
| Auto-failover | on | Periodic health probes and node switching |
| Health check interval | `30` s | `10`, `15`, `30`, `60` |
| Failures before switching | `2` | `2`, `3`, `5` consecutive failed probes |
| Block failed nodes | on | Adds failed nodes to the blacklist during auto-select/failover |
| Bypass local networks | on | Excludes private IPv4 ranges and active server IPs from TUN |
| IPv6 | `off` | `off` (IPv4 only) or `block` (route to TUN and reject) |
| TUN interface | `tun0` | Interface name, 1–15 characters |
| TUN stack | `mixed` | `mixed`, `system`, `gvisor` |
| Strict route | off | sing-box TUN `strict_route` |
| Local proxy port | `2080` | `1024`–`65535`; SOCKS/HTTP on `127.0.0.1` |
| Log level | `warn` | `error`, `warn`, `info`, `debug` |
| Ping timeout | `1500` ms | `300`–`10000`, step `100` |
| Ping concurrency | `16` | `1`–`64` |
| Test URLs | x.com, discord.com, google.com | Up to 10 HTTP/HTTPS URLs, comma or newline separated |
| Core binary | empty (auto-detect) | Command name or full path to `sing-box` |
| Auto-update subscriptions | off | Refresh when the shell starts or this tab opens, if due |
| Update interval | `12` h | `1`, `3`, `6`, `12`, `24` hours |
| Connect on login | off | Start the tunnel when Serpantinum starts |

**Reset settings** restores all options above to defaults but keeps saved
subscriptions, nodes, active node, blacklist and cached IP list.

## Data and files

Default paths for plugin id `nathant.tunsplitter` (respecting
`XDG_DATA_HOME`, `XDG_CACHE_HOME` and `XDG_RUNTIME_DIR`):

- **Plugin data**: `~/.local/share/serpantinum/plugin-data/nathant.tunsplitter/`
  - `options.json` — sanitized copy of options used by the helper
  - `subscriptions.json` — subscription list, names, timestamps and errors
  - `sub_nodes.json` — parsed nodes per subscription (links, UUIDs/passwords,
    latency results)
  - `active-node.json` — last selected node and `selected_by`
  - `blacklist.json` — blocked entries and reasons
  - `ipdb.json`, `ipdb-meta.json` — cached portal list and metadata
  - `config.json`, `config.prev.json` — generated sing-box config and rollback
    copy
  - `logs/tunsplitter.log`, `logs/sing-box.log` — helper and sing-box logs
    (rotated to `.1` when large)
- **Run directory**: `$XDG_RUNTIME_DIR/serpantinum/plugins/nathant.tunsplitter/`
  (default `/run/user/<uid>/serpantinum/plugins/nathant.tunsplitter/`)
  - `state.json`, `scan.json`, `scan.cancel`, `ctl.sock`, `secret_input.txt`
    (removed immediately after reading), temporary prepare config
- **Cache directory**: `~/.cache/serpantinum/plugins/nathant.tunsplitter/`
  - temporary `tunnel-verify-*` folders for node traffic verification, removed
    after each check
- **Plugin options** are also stored by Serpantinum in its settings under
  `plugins.nathant.tunsplitter.settings`.

To remove all plugin data, disable and remove the plugin with
`serpantinum plugin remove nathant.tunsplitter --purge` (or delete the data
directory after uninstalling).

## Limitations

- Linux only; it relies on Linux TUN capabilities, `/proc`, `/sys` and
  `prctl`.
- Only VLESS and Hysteria2 links from plain or Base64 subscription text. No
  VMess/Trojan/Shadowsocks/TUIC, no JSON subscription format. VLESS
  `xhttp`/`splithttp` is not supported.
- TUN modes require `sing-box` with `CAP_NET_ADMIN` and `CAP_NET_RAW`;
  `setcap` must be re-applied after package updates that replace the binary.
- Selected IPs mode only routes IPv4 CIDRs from the downloaded IP list; it does
  not use domain rules. If no CIDRs are selected, system traffic is not
  tunneled.
- IPv6 is either off (IPv4 only) or blocked in TUN modes; there is no IPv6
  proxy routing.
- The local mixed proxy on `127.0.0.1` has no authentication and is intended for
  local apps only. The plugin does not configure a system proxy or environment
  variables for you.
- The TCP ping scan may not measure Hysteria2 UDP reachability accurately; the
  traffic check / Auto-select is the authoritative test.
- The **Install** dialog in the core setup card only prepares a command for
  `pacman`, `apt`, `dnf`, `zypper` or `apk` and can hand it to a terminal; the
  package must exist in your configured repositories and be version 1.11+.
  Package availability and updates are managed by your distribution, not by
  the plugin. If no supported package manager or terminal is found, run the
  command manually from the dialog or set **Advanced → Core binary**.
- Temporary config/DNS details are tuned for typical desktop setups; `sing-box`
  must accept the generated config (checked with `sing-box check`).

## Troubleshooting

- **“sing-box is not installed”** — press **Install** next to **Recheck** to see
  the package-manager command and optionally open it in a terminal, enter your
  password there, finish the install and press **Recheck**. You can also run the
  command manually or set the binary path in **Advanced → Core binary**. Use
  **Local proxy only** if you do not need TUN.
- **“TUN permission required”** — press **Grant permissions** in the card, then
  **Open terminal**, enter your password in the terminal, finish the command and
  press **Recheck** (or run the shown `sudo setcap cap_net_admin,cap_net_raw+ep
  <path>` command manually). If a package update replaced sing-box, run it
  again. To leave Local proxy only, press **Use TUN** on the card or turn off
  **Local proxy only** in the Routing section. Diagnostics shows whether the
  capability is detected.
- **“The IP list is not downloaded yet” / IP list update fails** — check your
  internet connection and the `network` permission; the plugin keeps the cached
  list if a refresh fails. Press **Update** in the IP list row or modal.
- **No nodes / no nodes match the include and exclude keywords** — update the
  subscription, clear filters, or check that the subscription contains
  supported VLESS/Hysteria2 links.
- **“Every matching node is in the blacklist”** — open **Blacklist → Manage** and
  remove an entry or clear the list.
- **No IP networks are selected** — in Selected IPs mode, open **Choose IPs** and
  select at least one portal, or enable **Proxy whole PC** / **Local proxy
  only**.
- **Subscription update failed** — the old nodes are kept; the failed
  subscription row shows the error. Check the link, network and `network`
  permission and try Update again.
- **Connection error / config invalid / start timeout** — open **Logs** and
  **Diagnostics**, check that sing-box runs and the config validates, then use
  **Restart core**. If the node is down, pick another node or let Auto-select /
  Auto-failover switch.
- **Permission cards** — grant `exec` and `network` in **Settings → Plugins →
  TunSplitter**; the cards disappear after the permissions are granted and data
  refreshes.
- **Bar icon missing** — enable the module in **Settings → Bar** and choose the
  Button or Icon style in **Settings → Bar → Modules**.

## Development

Plugin structure:

| File | Role |
| --- | --- |
| `serpantinum-plugin.json` | Manifest: id `nathant.tunsplitter`, permissions `exec` and `network`, bar module, popup and settings tab contributions |
| `Main.qml` | PluginMain bridge: settings sync, helper calls, state watchers, IPC, bar module name fix |
| `TunSplitterTab.qml` | Settings tab with all cards, controls and modal wiring |
| `TunSplitterPopup.qml` | 400×242 bar popup |
| `BarTunSplitter.qml` | Bar face with Button and Icon styles |
| `SubscriptionsEditor.qml` | Priority-ordered subscription list, drag reorder, add/remove |
| `NodesModal.qml` | Choose node modal, search/sort, ping scan, traffic verification |
| `IpListModal.qml` | Portal/group selection modal |
| `BlacklistModal.qml` | Blacklist management modal |
| `CheckModal.qml`, `DiagnosticsModal.qml`, `LogsModal.qml`, `ConfirmModal.qml` | Service and confirmation modals |
| `InstallCoreModal.qml` | Install dialog with the detected package-manager command and optional **Open terminal** action |
| `TunPermissionModal.qml` | Grant TUN permissions dialog with the `setcap` command and optional **Open terminal** action |
| `KeywordChips.qml`, `KeywordInput.qml` | Keyword filter chips and input |
| `helper/tunsplitter_helper.py` | Python standard-library helper: parsing, scanning, verification, config generation, supervisor, diagnostics |
| `portal_groups.json` | Portal-to-group mapping used by the IP list modal |
| `i18n/en.json`, `i18n/ru.json` | English and Russian translations |
| `preview.png` | Marketplace/settings preview screenshot |
| `README.md`, `README.ru.md`, `LICENSE` | Documentation and AGPL-3.0-or-later license |

Useful commands from the repository root:

```sh
serpantinum plugin validate .
serpantinum plugin link .
```

The linked plugin reloads when files change. The helper can also be run
directly for debugging; for example:

```sh
python3 helper/tunsplitter_helper.py \
  --data-dir /tmp/tunsplitter-data \
  --run-dir /tmp/tunsplitter-run \
  --cache-dir /tmp/tunsplitter-cache \
  status
```

## License and credits

- TunSplitter is licensed under **AGPL-3.0-or-later** (the same license family
  as Serpantinum). See [`LICENSE`](LICENSE).
- Built for [Serpantinum](https://serpantinum.dev); VPN core is
  [sing-box](https://sing-box.sagernet.org/), installed separately and not
  bundled.
- IP list data comes from [iplist.opencck.org](https://iplist.opencck.org/).
  `portal_groups.json` maps portal names to groups for the IP list editor.
- Special thanks to the Serpantinum plugin SDK, controls and theme.
