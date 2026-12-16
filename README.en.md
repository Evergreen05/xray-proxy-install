# xray-proxy-install

<div align="center">

[中文](README.md) · **English**

![Version](https://img.shields.io/badge/version-v4.7.4-blue)
[![GitHub](https://img.shields.io/badge/GitHub-Evergreen05%2Fxray--proxy--install-blue?logo=github)](https://github.com/Evergreen05/xray-proxy-install)
![Platform](https://img.shields.io/badge/platform-Ubuntu%20%7C%20Debian%20%7C%20CentOS%20%7C%20Alpine-lightgrey)
![Xray-core](https://img.shields.io/badge/Xray--core-v26.3.27-green)

Xray installer v4.7.4 with a compact Clash Verge Rev / Mihomo profile, a VLESS subscription and Linux network tuning.

</div>

## Contents

- [Quick Start](#quick-start)
- [Features](#features)
- [Supported Operating Systems](#supported-operating-systems)
- [Important Notes](#important-notes)
- [Installation Process](#installation-process)
- [Node Configuration](#node-configuration)
- [Routing Rules](#routing-rules)
- [DNS Optimization](#dns-optimization)
- [Post-Deployment Management](#post-deployment-management)
- [Required Ports](#required-ports)
- [Client Setup](#client-setup)
- [Troubleshooting](#troubleshooting)
- [File Paths](#file-paths)
- [Version History](#version-history)

---

## Quick Start

### Prerequisites

- A Linux server with **root** access
- Supported OS: Ubuntu 16.04+, Debian 9+, CentOS 7+, RHEL 7+, Rocky/Alma/Anolis 8+, Fedora 29+, openSUSE, Arch, Alpine (bash required)
- Kernel 4.9+ recommended (for BBR)
- Open **443**, **8443** and **8880**. HTTP subscriptions also require **10707** or your custom subscription port.
- Install `curl` before running the script. It checks the public IPv4 address before installing dependencies.

### Update only the subscription

This works with the original node format from v4.5.8 (standard or isolated), v4.6.0 and v4.7.x. **Older scripts ignore unknown arguments.** Check the downloaded script for support first. This command leaves Swap, bandwidth settings and server routing unchanged.

```bash
curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh -o install.sh &&
bash install.sh --help | grep -q -- '--update-subscription' && bash install.sh --update-subscription
```

This updates only `clash.yaml`. It preserves the URL, nodes, keys, VLESS files and manager version without restarting services. The updater stops if managed files are missing, a path is a symlink, or the node block differs from the one reconstructed from VLESS. Isolated installations reject a full reinstall.

The update replaces any custom DNS, groups and rules. When the content changes, the original is saved outside the web root at `/var/lib/xray-proxy/clash.yaml.backup.*` with mode `0600`. Backups contain credentials and survive uninstallation. Protect them and remove them when no longer needed. Refresh the existing subscription in your client. If it remembers your previous selection, choose `Auto` under `Proxy` to enable failover.

### Option 1: One-Click Install (Recommended)

Run this on your server as root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh)
```

Piping the script from `wget` automatically selects unattended mode.

```bash
wget -qO- https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh | bash
```

### Option 2: Unattended Install (-y flag)

Unattended installation skips the system package upgrade and tunes the network for **500 Mbps**. With no Swap configured, it creates `/swapfile` at half of Linux `MemTotal`, rounded down to whole MiB. A machine reporting 2 GiB gets 1 GiB of Swap.

The installer preserves active Swap, entries in `/etc/fstab`, common swap files and detected systemd swap units or zram settings. It skips creation if the root filesystem would have less than 256 MiB free, tools are missing or detection fails. Unregistered inactive files in arbitrary locations may go undetected.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh) -y
```

### Local subscription files

Use `--local-only` with the updated installer to install Xray and generate private files (mode `0600`) without installing or managing Nginx or opening a subscription port. Use `proxy-manager sub` to find the paths. Copy `clash.yaml` via SFTP/SCP and import it in Clash Verge Rev. Repeat the import after an update.

```bash
bash install.sh -y --local-only
```

Reinstallation preserves local mode. The installer stops if a managed HTTP site is still configured to avoid serving new files publicly. For the default HTTP mode you can select a different subscription port at install time with `SUB_PORT=12080 bash install.sh -y`.

### Option 3: Manual Download & Run

If you prefer to inspect the script first:

```bash
# Download
wget https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh

# (Optional) Review the script
# nano install.sh

# Make executable and run
chmod +x install.sh
bash install.sh
```

> **Tip**: After deployment, use `proxy-manager info` to view your subscription URL and node parameters.

## Features

- **Three node types** connect to the same server using Reality + Vision, TLS or XHTTP + Reality.
- **Single-domain, single-port Reality**: Default fronting target is `updates.cdn-apple.com:443`. The server only exposes one real Apple software-update CDN certificate on 443, avoiding the strong active-probing signature of multi-port/multi-site setups
- **Dest preflight at deploy time**: Step 7 uses `openssl s_client -tls1_3 -alpn h2` to verify the target. Failing domains are dropped; if all fail, the script auto-falls back through the backup pool. If the pool also fails, it warns and continues without blocking deployment
- **Client DNS** uses system DNS for local names and retains the existing fake-IP, primary and fallback settings for public names.
- **Auto BBR optimization**: Intelligently calculates TCP buffer and connection queue parameters based on user-input bandwidth (Mbps) using a 100ms RTT formula
- **Swap** preserves existing configurations. If absent, interactive setup prompts first and unattended setup allocates half of RAM.
- **Clash subscriptions** support local files and HTTP downloads via Nginx.
- **VLESS universal subscription**: Also generates base64-encoded `vless://` links (`nodes.txt` / `<sub-path>-vless` endpoint) for clients that do not support Clash Meta YAML (v2rayN/v2rayNG/Shadowrocket legacy versions)
- **Routing** covers LAN and domestic direct traffic, ad blocking and a proxy fallback.
- **Auto certificates**: ECC P-256 self-signed certs (SAN covers all camouflage domains) with secure permission handling
- **Pinned version**: Xray-core installed at a fixed version (v26.3.27), auto-fallback to latest on failure
- **Config pre-check**: jq JSON validation + `xray run -test` semantic check before starting services
- **Clock detection**: Checks NTP sync before deployment (Reality handshake is time-sensitive)
- **Self-healing start**: Auto-repairs certificate permissions and retries if Xray fails to start
- **Cross-platform**: Supports apt/dnf/yum/pacman/zypper/apk (6 package managers). Alpine requires bash pre-installed and its OpenRC path is not fully tested
- **Cross-init**: Supports systemd/sysvinit/OpenRC (3 service managers)
- **Auto firewall**: Configures ufw/firewalld/iptables automatically (with rule persistence)
- **SELinux compatible**: Auto-sets httpd_sys_content_t on CentOS/RHEL/Anolis
- **Rollback** restores managed files and attempts to restore the previous service state. See [rollback limits](#auto-rollback-on-failure).
- **Management CLI**: `proxy-manager` command for post-deploy administration (includes config test & subscription URL query)
- **Key compatibility** covers labeled, JSON and two-line output. Unrecognized output triggers OpenSSL key generation.

## Supported Operating Systems

| Distro | Version | Package Mgr | Init System | Notes |
|--------|---------|-------------|-------------|-------|
| Ubuntu | 16.04+ | apt | systemd | |
| Debian | 9+ | apt | systemd | |
| CentOS | 7+ | yum/dnf | systemd | |
| RHEL | 7+ | yum/dnf | systemd | |
| Rocky Linux | 8+ | dnf | systemd | |
| AlmaLinux | 8+ | dnf | systemd | |
| Anolis OS (龙蜥) | 8+ | dnf | systemd | |
| Fedora | 29+ | dnf | systemd | |
| openSUSE | Leap 15+ / Tumbleweed | zypper | systemd | |
| Arch Linux / Manjaro | Rolling | pacman | systemd | |
| Alpine Linux | 3.12+ | apk | OpenRC | bash required, OpenRC path not fully tested |
| Amazon Linux | 2/2023 | yum/dnf | systemd | |
| openEuler (欧拉) | 20.03+ | dnf | systemd | |

> Container environments (OpenVZ/LXC): Swap creation failure will not abort deployment. Kernel 4.9+ required for BBR.

## Important Notes

- **Subscription is HTTP by default**: The generated subscription URL is `http://IP:10707/random-path`. HTTP is transmitted in plaintext and can be intercepted by middleboxes. Use it only on trusted networks, or download `/var/lib/xray-proxy/subscriptions/clash.yaml` directly via SFTP/SCP. HTTPS requires your own domain and certificate. The safest option is to avoid the public subscription URL entirely and copy the config file locally with SFTP/SCP.
- **TLS nodes need skip-cert-verify**: Port 8443 uses a self-signed certificate; clients must enable `skip-cert-verify`.
- **Reality is the primary node**: The 443 Reality node requires no extra settings and is recommended for daily use; TLS and XHTTP serve as backup/compatibility nodes.

## Installation Process

The script runs through **14 steps** (plus a pre-check and final output):

| Step | Description |
|------|-------------|
| Pre | Root privilege check & distro detection |
| 1 | Acquire public IP + NTP clock sync check |
| 2 | Keep existing Swap. If absent, prompt or create it automatically in unattended mode |
| 3 | Record service state and check port conflicts. Recheck ports used by an active Xray service in step 6. |
| 4 | System update & dependency installation |
| 5 | Network kernel optimization (BBR/TCP/file descriptors; interactive: asks bandwidth for smart calculation; -y: uses defaults) |
| 6 | Download and check the installer, back up the configuration, stop the previous Xray service and install the core |
| 7 | Generate UUID, X25519 keypair, Short ID, subscription path; **preflight Reality dest (TLS1.3 + h2), auto-fallback to backup pool on failure** |
| 8 | Generate Xray config (3 inbounds: Reality + TLS + XHTTP) + config pre-check |
| 9 | Generate self-signed ECC certificates (SAN covers camouflage domains) with secure permissions |
| 10 | Generate Clash subscription config (3 nodes + DNS + routing rules) + VLESS universal subscription (`nodes.txt` / base64) |
| 11 | Configure Nginx in HTTP mode only |
| 12 | Configure systemd limits & start services (with auto cert-permission repair) |
| 13 | Create `proxy-manager` CLI tool |
| 14 | Check services, ports and both subscription responses before enabling services at boot and opening firewall ports |
| Output | Print deployment results, node list, subscription URL |

## Node Configuration

This release uses a **single-domain, single-port Reality** design: the default fronting target `updates.cdn-apple.com:443` maps to one Reality inbound, plus TLS (8443) and XHTTP (8880) backup inbounds — **3 nodes** in total. Node names follow `<Type>-<CDN-Label>` (e.g. `Reality-Apple-Update`).

- If the primary target fails preflight and a fallback domain is adopted, all three nodes share that fallback domain (e.g. `Reality-Microsoft-CDN`, `TLS-Microsoft-CDN`, `XHTTP-Microsoft-CDN`) on different ports;
- To scale, append `domain|port|label` entries to the `REALITY_CDNS` array at the top of the script; the Reality/TLS/XHTTP groups will cascade automatically. Different Reality inbounds must use different ports and cannot all bind to 443.

| Camouflage CDN | Node Label | Reality Port | dest |
|----------------|-----------|--------------|------|
| updates.cdn-apple.com | Apple-Update | 443 | updates.cdn-apple.com:443 |

| Type | Port | Protocol | Transport | Encryption | Purpose |
|------|------|----------|-----------|------------|---------|
| Reality | 443 | VLESS | TCP + Vision | Reality | Primary, anti-detection; subscription includes Fragment |
| TLS | 8443 | VLESS | TCP + Vision | TLS (self-signed) | Backup, SNI = Apple-Update domain |
| XHTTP | 8880 | VLESS | XHTTP | Reality | Direct fallback, incompatible with standard reverse-proxy CDNs |

- **Fragment**: TLS Client Hello fragmentation (100-200 bytes, 10-50ms interval) for enhanced anti-detection; applied by the Clash Meta client from the subscription side, Xray server no longer configures fragment
- **Reality**: Single-domain, single-port — a probe only sees the real Apple software-update CDN certificate on 443. Default dest supports TLS1.3 + h2 with a clean certificate chain (Apple enterprise CA)
- **Vision**: XTLS Vision flow control for high performance
- **XHTTP**: HTTP/2-based XHTTP transport + Reality security layer (no self-signed cert needed), supports CDN relay
- **Node selection** under `Proxy` offers `Auto` and individual nodes.

## Reality Dest Selection & Self-Healing

### Why single-domain, single-port?

The previous release camouflaged 5 different sites (Apple, Microsoft, Bing) on 5 separate ports. In the Reality community this is considered a **strong active-probing signature**:

- A single IP “owning” multiple high-value CDN domains across different companies does not match real server behavior;
- Multi-port + multi-domain combinations are easily fingerprinted;
- Bing and Apple download CDNs are overused in tutorials and already noisy.

The new release converges to one domain on one port: the default dest `updates.cdn-apple.com:443` matches a real-world Apple software-update CDN server — a probe only sees a clean enterprise CDN certificate.

### Dest preflight & fallback pool

During Step 7, `check_reality_dest` verifies each target with `openssl s_client -tls1_3 -alpn h2`:

1. If the primary target `updates.cdn-apple.com` passes, it is used directly;
2. If it fails, the script tries the fallback pool in order: `cdn-dynmedia-1.microsoft.com`, `iosapps.itunes.apple.com`, `download-porter.hoyoverse.com`, `osxapps.itunes.apple.com`, `music.apple.com`, `tv.apple.com`, `www.mi.com`, `buylite.music.apple.com`, `www.lamer.com.hk`; **only the first passing domain is adopted**, multiple fallback domains are not deployed simultaneously;
3. If the fallback pool also fails, the script warns but **continues deployment without blocking** (the server’s outbound may be restricted while the client side might still work), and defaults to the first fallback domain to generate the config.

This mechanism lets the script self-heal when the default domain becomes unavailable, without requiring manual code edits.

## Routing Rules

Import the full YAML profile in Mihomo to use the routing and DNS policies. Clients that import individual VLESS links use their own settings.

| Group | Behavior |
| --- | --- |
| `Proxy` | Defaults to `Auto`. You can select any node manually, including self-signed TLS |
| `Auto` | Checks every 300 seconds while in use, trying Reality nodes first and XHTTP second |

Use rule mode. The profile refreshes the 11 providers used by the [Loyalsoldier whitelist](https://github.com/Loyalsoldier/clash-rules) every 24 hours. Built-in rules send common local names, local addresses, connectivity checks and time services directly, even before providers finish downloading.

| Rule sets | Policy |
| --- | --- |
| `applications`, `private` | Direct for listed processes and private domains |
| `reject` | Block listed ad domains |
| `icloud`, `apple` | Direct |
| `google`, `proxy` | Use `Proxy` |
| `direct`, `lancidr`, `cncidr` | Direct |
| `telegramcidr` | Use `Proxy` |
| `GEOIP,LAN`, `GEOIP,CN` | Direct |
| `MATCH` | Send remaining traffic to `Proxy` |

- Only the initial local network rules use `no-resolve`. Later CIDR and GeoIP rules can still resolve names to check their IPs. Both dashboard domains go direct.
- Clash Verge Rev manages local ports and the controller. If you run standalone Mihomo, configure your own listener.
- The default source is jsDelivr. Set `RULES_CDN_PREFIX=https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release` or specify a trusted HTTPS directory containing the same files when installing or updating.

## DNS Optimization

### Client (Mihomo)

- Primary, bootstrap and proxy host lookups use `223.5.5.5`, `119.29.29.29` and `114.114.114.114`. The original `fallback-filter` selects fallback answers from `1.1.1.1` and `8.8.8.8`. Standard DNS follows routing rules. Direct queries do not use DoH encryption.
- System DNS handles `localhost`, `.lan`, `.local`, `.home.arpa` and names in the `private` provider. The first four suffixes, common Windows, Android and Apple connectivity and time services, `pool.ntp.org` and its subdomains, Apple and iCloud use real addresses.
- New installations default to `CLASH_IPV6=auto`, matching v4.5.7. The profile keeps `dns.ipv6: false` and leaves the top-level `ipv6` setting to the client. Set `true` or `false` to control both settings together.
- Subscription updates preserve the previous settings and rule source. To remove a previous top-level `ipv6: false`, run `CLASH_IPV6=auto bash install.sh --update-subscription` with v4.7.3 or later and refresh your subscription in the client.
- GeoIP and GeoSite data are required. Mihomo v1.19.33 and v1.19.35 accept the original `fallback-filter.geosite` setting with a deprecation warning. Check DNS overrides in Clash Verge Rev if the effective configuration differs from the subscription.

### Server-side (Xray)

- Xray built-in DNS: `https://1.1.1.1/dns-query` + `https://dns.google/dns-query` (DoH)
- Full installation uses `IPOnDemand` to check destination addresses against common private, loopback and link-local ranges before sending remaining traffic to `freedom` over IPv4.

## Post-Deployment Management

After deployment, use the `proxy-manager` command:

```bash
proxy-manager info       # Server info, subscription URL, node parameters
proxy-manager sub        # Subscription URLs or local file paths
proxy-manager status     # Service status and ports
proxy-manager test       # Check managed service configurations
proxy-manager start      # Start all services
proxy-manager stop       # Stop all services
proxy-manager restart    # Restart all services
proxy-manager config     # View Xray config with privateKey redacted
proxy-manager rules      # View Clash rules file path
proxy-manager log        # View last 50 lines of Xray logs
proxy-manager uninstall  # Completely uninstall (configs, certs, rules; add -y to skip confirmation)
```

Management commands handle Xray in local mode and both Xray and Nginx in HTTP mode.

## Required Ports

Ensure these ports are open in your cloud security group/firewall before deployment:

| Port | Protocol | Purpose |
|------|----------|---------|
| 443 | TCP | Reality primary node - Apple-Update (updates.cdn-apple.com) |
| 8443 | TCP | VLESS TLS backup node (self-signed certificate) |
| 8880 | TCP | VLESS XHTTP + Reality direct fallback |
| 10707 | TCP | HTTP mode only. Set `SUB_PORT` during installation to change it |

## Client Setup

The script generates two subscription formats — choose by client type:

### Subscription Endpoints

| Endpoint | Format | Suitable Clients |
|----------|--------|------------------|
| `http://IP:10707/<sub-path>` | Clash Meta YAML | Clash Meta / Mihomo / v2rayN 6.x+ |
| `http://IP:10707/<sub-path>-vless` | VLESS base64 universal subscription | v2rayN/v2rayNG/Shadowrocket legacy versions |

### Recommended Clients

- **Clash Meta / Mihomo**: Import the Clash subscription URL directly
- **v2rayN** (Windows): 6.x+ can import the Clash subscription; legacy versions import the VLESS universal subscription (`-vless` endpoint)
- **Shadowrocket** (iOS): Both subscription formats are supported
- **v2rayNG** (Android): Recent versions can import the Clash subscription; legacy versions import the VLESS universal subscription (`-vless` endpoint)

> **Note**:
> - The Clash subscription is **Clash Meta YAML format** — legacy v2rayN/v2rayNG cannot import it directly; use the VLESS universal subscription endpoint (with `-vless` suffix) instead
> - TLS (8443) nodes use self-signed certificates — enable **skip-cert-verify** in your client (the VLESS link already includes `allowInsecure=1`)
> - XHTTP (8880) requires an XHTTP-capable Mihomo core. Local configuration checks cover v1.19.33 and v1.19.35.
> - Reality (443) nodes require no extra settings

## System Tuning Parameters

Both interactive and unattended installs default to **500 Mbps** for buffer and queue calculations. This setting does not cap or change the actual network speed.

- **BBR congestion control** + `fq` qdisc
- **TCP buffers**: Calculated from bandwidth (formula: bandwidth × 12500 bytes, 100ms RTT), capped at 64MB, floor at 1MB
- **Connection queues**: Scale with bandwidth (≤200M: 8192 / ≤1000M: 16384 / >1000M: 32768)
- **UDP buffers**: Reuse `net.core.rmem_max` / `wmem_max` (scaled in sync with TCP buffers) to reduce UDP relay/QUIC packet loss
- **TCP Fast Open**: Enabled
- **MTU probing**: Automatic PMTU discovery
- **File descriptors**: System-level 1,048,576; service-level 131,072
- **Existing Swap** retains its size and activation state. The installer no longer sets `vm.swappiness` or `vm.vfs_cache_pressure`.
- **Timestamps/SACK/Window scaling**: All enabled
- **Security hardening**: Source routing/redirects disabled, SYN cookies enabled

### Bandwidth Parameter Reference

| Bandwidth | TCP Buffer | Conn Queue | Use Case |
|-----------|-----------|------------|----------|
| 100 Mbps | 1,250,000 B | 8192 | Low bandwidth |
| 200 Mbps | 2,500,000 B | 8192 | Standard |
| **500 Mbps** | **6,250,000 B** | **16384** | **Default** |
| 1000 Mbps | 12,500,000 B | 16384 | Gigabit |
| 2000 Mbps | 25,000,000 B | 32768 | Multi-gigabit |

## Dependencies

Auto-installed packages:

| Package | Purpose |
|---------|---------|
| curl | Downloads, IP lookup |
| unzip | Xray archive extraction |
| jq | JSON parsing |
| openssl | Certificate generation, random bytes |
| nginx | HTTP subscription mode only |
| haveged | Entropy daemon (optional, failure ignored) |

## Security

- **Private key permissions**: 600 when Xray runs as root; 640 + chown for non-root; auto-repairs permissions and retries on startup failure
- **Subscription endpoint**: Random 16-char hex path (16^16 search space, infeasible to brute-force), only allows specific path, others return 404; access_log disabled for privacy; HTTP by default, use only on trusted networks
- **Security headers**: X-Content-Type-Options, X-Frame-Options, X-XSS-Protection
- **SELinux**: Auto-sets file context to prevent 403 Forbidden
- **No hardcoded secrets**: All keys/UUIDs generated randomly at deploy time
- **Clock check**: Verifies NTP sync before deployment (Reality handshake is time-sensitive)
- **Config pre-check**: jq JSON validation + `xray run -test` semantic check; aborts and rolls back on failure; Reality dest is additionally preflighted for TLS1.3 + h2 in Step 7 with automatic fallback

## Version History

### v4.7.4

- Restore direct routing for local networks, connectivity checks and time services. Extend fake-IP exceptions and use system DNS for local names. Retain the IPv6 settings, public DNS servers and GeoIP fallback from v4.7.3.
- Stop downloading the unused `gfw` and `tld-not-cn` providers. DNS still reads the `gfw` category from the local GeoSite database.

### v4.7.3

- Restore the previous default for IPv6 connections so the profile no longer blocks direct connections to IPv6 addresses by default. Existing installations can opt in with `CLASH_IPV6=auto`. Routing rules and nodes are unchanged.

### v4.7.2

- Restored the default `dns`, `rule-providers` and `rules` sections from v4.5.8 while retaining `Proxy` and `Auto`. Server settings are unchanged.

### v4.7.1

- Restored all 11 Loyalsoldier whitelist rule sets and aligned DNS policies. The two selectors remain `Proxy` and `Auto`.

### v4.7.0

- Kept only `Proxy` and `Auto`. Removed service rules, shopping exceptions and fixed client listeners.
- Both modes default to 500 Mbps. Unattended installs create half-RAM Swap only if no Swap is configured.
- Added `--local-only`, `SUB_PORT` and private network restrictions on full installation. Corrected XHTTP + Reality CDN documentation.

### v4.6.0

- Added `--update-subscription` to back up and refresh Clash profiles independently. The installer refuses full reinstalls over isolated deployments and exits on unknown arguments.
- Updated DNS policies, connectivity checks, failover and service selectors. Added an ad switch and removed unused providers and the obsolete global fingerprint setting.
- Added profile parsing, update protection, multiple-node tests and optional Mihomo checks.

### v4.5.8

- Port conflicts stop the installer even in unattended mode. Other web services and default sites stay in place.
- Subscriptions now live in `/var/lib/xray-proxy/subscriptions/`. On upgrade the installer only removes files in the recorded legacy web root that contain the previous node UUID. Check for other copies and update custom backup or download paths.
- Both subscription responses must match the generated files. Configuration, startup or health check failures trigger rollback and a nonzero exit status.
- `proxy-manager info` displays the public key recorded at installation. Uninstall leaves services and configuration intact if downloading or parsing the removal script fails.

### v4.5.7

- **Two-field concurrency lock**: lock content is now `xlock + PID + starttime`, immune to PID reuse and zombie false positives, compatible with `bash <(curl)` execution;
- **Non-interactive stdin auto-fallback**: forces unattended (`-y`) mode when stdin is not a TTY, preventing `curl | bash` from consuming script bytes;
- **Dest fallback keeps the original port**: backup domains inherit the primary Reality port instead of hardcoded 443;
- **Other**: Swap creation extracted into a function with rollback only for fresh files, three-state `limit_req` detection with real error output, single firewalld reload, timestamped logs.

### v4.5.6

- **ShellCheck cleanup**: Swap failure no longer aborts deployment, BusyBox `dd` compatible, tighter permissions on `config.json` / `proxy-manager.env`;
- **`proxy-manager` improvements**: redacted privateKey in `config`, `uninstall -y` flag, `http.d` fallback in `get_sub_url`, cached server IP;
- **Other**: `localhost` fallback in health checks, hidden nginx version, `600` lock file, persistent SELinux labeling via `semanage` when available.

### v4.5.5

- **Clash rules strictly aligned with the official ruleset**: rule-providers now include the `gfw` and `tld-not-cn` sets, matching all 13 providers from the Loyalsoldier/clash-rules official README; `icloud` / `apple` domains are restored to the official default `DIRECT` (previously routed through the proxy); rule entries and order stay identical to the official whitelist mode (the official `PROXY` policy maps to the `Proxy` group defined in this config).

<details>
<summary>History (v4.5.4 and earlier, click to expand)</summary>

### v4.5.4

- **Fixed `limit_req` detection again**: the detection temp file started with a `.`, and nginx include wildcards use libc `glob()` (`*` never matches dotfiles), so the test config was never included and the check always reported the module as available. The file no longer starts with a dot, and stale leftovers are cleaned before each write so a crashed run can't leave a file that breaks `nginx -t` forever on builds without the module.
- **Fixed original site 404 after rollback**: the `restore_nginx_default_vhosts` rollback restored vhost files but never reloaded nginx (process running, site still 404). It now does a `restart`/`start` fallback after restoring.
- **Subscription path persisted**: `SUB_PATH` (random 16-char hex) is now written to `/etc/proxy-manager.env`, so `proxy-manager info`/`sub` can still produce the full subscription URL even if the nginx config is lost.
- **`show_info` subscription recovery**: uses the persisted env `SUB_PORT`/`SUB_PATH` first (falls back to sed extraction), and adds `/etc/nginx/http.d/proxy-sub.conf` to the config lookup.
- **Fixed infinite loop on EOF**: interrupted stdin (EOF) in the custom subscription-name prompt no longer loops forever; it falls back to the default filename.
- **`proxy-manager` gained `disable`**: on non-systemd (sysvinit/OpenRC) systems the `uninstall` `disable` call was silently a no-op; it now properly removes boot auto-start.
- **Fixed false Swap warning**: an already-active `/swapfile` (listed in `/proc/swaps`) no longer reports "cannot enable" because `swapon` returns busy.
- **Uninstall fallback**: restoring default vhosts now explicitly covers `/etc/nginx/http.d/default.conf` (Alpine when env is lost).

### v4.5.3

- **Fixed interrupted deploys leaving no rollback**: Ctrl+C / SIGTERM mid-deploy now triggers a full rollback and releases the concurrency lock (added INT/TERM traps + an idempotence guard so the rollback stack never runs twice when both INT and EXIT traps fire).
- **Fixed `limit_req` detection**: `limit_req` is a default-compiled nginx module, so `nginx -V` configure args never list it and the old grep check silently disabled rate limiting on every standard build. Detection now writes a temp config and verifies with `nginx -t`.
- **Fixed misleading nginx restart failure**: When `nginx -t` passes but the service fails to restart, the script no longer misreports "config error / port in use" and deletes the config — it now reports the service error separately with journal logs.
- **Fixed uninstall deleting user drop-ins**: `/etc/systemd/system/xray.service.d` now only removes the `limits.conf` written by the script (rmdir if empty), no more `rm -rf` of the whole directory (consistent with the nginx handling).
- **Fixed Swap failure leaving disk garbage**: `swapon` failure now removes the fallocate-created file, avoiding wasted disk in container environments.
- **Removed unused dependencies**: `socat` / `wget` are never called by the script and are removed from the auto-install list.
- **Rollback noise reduction**: Early failures (e.g. concurrency lock conflict) no longer print the pointless "deployment failed, rolling back" message with an empty stack.
- **Uninstall fallback**: `proxy-manager uninstall` now explicitly removes `/etc/nginx/http.d/proxy-sub.conf`.

### v4.5.2

- **Fixed Alpine subscription endpoint failure**: Nginx config is now written to `http.d/` (Alpine) or `conf.d/` (other distros) based on the distro layout — the subscription endpoint no longer 404s on Alpine; the default-vhost disable/restore logic now also covers `http.d/default.conf`.
- **Fixed dangling-symlink cleanup dead code**: Residual dangling symlinks in `sites-enabled` are now removed correctly, preventing nginx include emerg errors that broke `nginx -t`.
- **Removed invalid sysctls**: `net.core.rmem_udp_max` / `net.core.wmem_udp_max` do not exist in the Linux kernel (they produced boot warnings and had no effect); UDP buffers now reuse `net.core.rmem_max` / `wmem_max`.
- **Nginx restart after uninstall**: `proxy-manager uninstall` now restarts nginx so default vhosts take effect again and the subscription endpoint is removed.
- **Rollback completeness**: `/etc/security/limits.d/99-proxy.conf` is now added to the rollback stack.
- **Reality dest preflight timeout fallback**: When the `timeout` command is missing, a background process + timed kill is used instead, avoiding infinite hangs on unreachable targets.
- **apt tolerance**: `apt-get update` / `upgrade` failures no longer abort deployment — they warn and continue.
- **Subscription rate limiting**: Nginx `limit_req` enabled (5r/s, burst 10); automatically skipped only on custom nginx builds lacking the limit_req module.
- **Configurable rule source**: New `RULES_CDN_PREFIX` variable — if jsdelivr is unreliable, replace it with GitHub direct or a ghproxy mirror at the top of the script before deploying.
- **Concurrency guard**: A lock file (with stale-lock cleanup) prevents multiple instances from interfering with each other.
- **Other**: IPv4-forced IP detection (`curl -4`), `proxy-manager status` now also checks the subscription port, removed unused sysctl backup logic, README version consistency.

### v4.5.1

- **Added VLESS universal subscription**: Also generates base64-encoded `vless://` links (`nodes.txt` + `<sub-path>-vless` endpoint) for clients that do not support Clash Meta YAML (v2rayN/v2rayNG/Shadowrocket legacy versions).
- **Fixed Xray install fallback**: curl download failure no longer silently succeeds — now downloads to a temp file + non-empty check, with a clear error on failure.
- **Fixed Swap fstab write timing**: `swapon` failure no longer unconditionally writes to fstab, avoiding failed-mount logs on every boot in container environments.
- **Fixed uninstall hardcoded paths**: `proxy-manager uninstall` and `rules` commands now use `$WEB_ROOT` — no more leftover files when paths differ.
- **Fixed uninstall Xray silent success**: Switched to temp-file mode + warn prompt for manual uninstall when download fails.
- **Improved `read` behavior on EOF**: Non-interactive pipe input no longer causes silent exit.
- **Improved Alpine compatibility**: Defensive `mkdir -p` before writing nginx conf.d config.
- **Improved Swap disk-space preflight**: Checks root partition free space before creation; warns if insufficient.
- **Improved Xray version observability**: Prints the actual installed version number after install.
- **Improved rollback-stack eval safety constraint**: Added comment clarifying that only hardcoded strings are allowed.
- **Doc fixes**: Subscription update interval (rolling 24h, not fixed 06:30), low-memory prompt condition (Swap < 2GB, not RAM < 1GB), v2rayN/v2rayNG subscription format notes.

### v4.5

- Removed invalid server-side fragment config; Fragment splitting now takes effect on the Clash subscription side only.
- Improved web-service handling: only stops running nginx/apache2/httpd/caddy processes and automatically restores non-conflicting services after rollback or deployment.
- Improved nginx default-vhost handling: disabling the default site now uses "symlink removal + real-file rename" to avoid dangling symlinks that break `nginx -t`; default vhosts are restored on uninstall.
- XHTTP inbound now includes `quic` / `routeOnly` sniffing settings.
- `pkill` uses `-x` exact matching to avoid accidental kills.
- Config semantic pre-check (`xray run -test`) moved after certificate generation to avoid the inevitable failure caused by missing certs.
- Subscription path generation switched to `openssl rand -hex 8` fixed-length output to avoid the `tr | head` SIGPIPE issue that silently triggered rollback.

</details>

## Troubleshooting

### Auto Rollback on Failure

On a deployment error or INT, TERM or HUP signal, the installer restores backed-up Xray configuration, certificates, subscriptions, Nginx subscription settings, management files and tuning files before releasing the lock. It attempts to restore the previous service state. A failed file restore leaves a private backup directory and prints its location.

Rollback may leave package upgrades, an updated Xray binary, live kernel settings, firewall rules or a replacement swap file in place. Power loss and SIGKILL prevent cleanup. Keep an independent backup before reinstalling.

### Common Issues

**Key generation failure**
```
Ensure xray is installed correctly: xray version; xray x25519
Verify that OpenSSL supports X25519. Keep key output private.
```

**Nginx fails to start**
```bash
ss -tlnp | grep 10707          # Check port conflict
nginx -t                        # Test config
```

**Xray permission error**
```bash
chown nobody:nogroup /etc/xray/server.key
chmod 640 /etc/xray/server.key
proxy-manager restart
```

**Subscription URL unreachable**
```bash
proxy-manager status            # Check Nginx is running
curl -I http://127.0.0.1:10707/<path>
```

**BBR not enabled**
```bash
sysctl net.ipv4.tcp_congestion_control
uname -r  # Kernel must be >=4.9
```

### Logs

```bash
journalctl -u xray -n 50 --no-pager      # Xray logs
journalctl -u nginx -n 50 --no-pager     # Nginx logs
xray run -test -config /usr/local/etc/xray/config.json  # Config test
nginx -t                                  # Nginx config test
```

## File Paths

| File | Path |
|------|------|
| Xray config | `/usr/local/etc/xray/config.json` |
| Xray certs | `/etc/xray/server.crt` / `/etc/xray/server.key` |
| Xray binary | `/usr/local/bin/xray` |
| Clash subscription | `/var/lib/xray-proxy/subscriptions/clash.yaml` |
| VLESS universal subscription | `/var/lib/xray-proxy/subscriptions/nodes.txt` (raw) + `nodes_base64.txt` (base64) |
| Nginx config | `/etc/nginx/conf.d/proxy-sub.conf` (Alpine: `/etc/nginx/http.d/proxy-sub.conf`) |
| Manager CLI | `/usr/local/bin/proxy-manager` |
| Manager CLI env | `/etc/proxy-manager.env` |
| Sysctl config | `/etc/sysctl.d/99-proxy-optimized.conf` |
| Limits config | `/etc/security/limits.d/99-proxy.conf` |
| Systemd limits | `/etc/systemd/system/xray.service.d/limits.conf` |

## Uninstall

```bash
proxy-manager uninstall
```

## Local tests

Run as an unprivileged Linux user with Bash, Python 3.9+, PyYAML, jq, OpenSSL and standard command-line tools. When Nginx is installed, the suite also checks HTTP responses over loopback. When `mihomo` is on PATH, the suite checks both IPv4 and IPv6 profiles with `mihomo -t`. Set `MIHOMO_GEODATA_DIR` to a directory with `Country.mmdb` and `geosite.dat` (default `~/.config/mihomo`). The optional core check is skipped if data is missing.

```bash
bash -n install.sh
python3 tests/test_install.py
```

The suite redirects paths into a temporary directory and simulates package installs, downloads, services and Xray. Back up your existing configuration before a real deployment.

## Disclaimer

This script is for learning and lawful use only. Users must comply with applicable laws and regulations in their jurisdiction. The author assumes no liability for misuse.

## Tech Stack

- **Core**: Xray-core (VLESS + Reality + Vision + XHTTP); Fragment splitting is applied on the Clash subscription side
- **Web server** Nginx in HTTP mode only
- **Config formats**: JSON (Xray), YAML (Clash Meta)
- **Encryption**: X25519 (Reality), ECC P-256 (self-signed TLS)
- **Kernel**: BBR, FQ, TCP Fast Open
