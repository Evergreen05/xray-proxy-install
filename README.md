# xray-proxy-install

<div align="center">

**中文** · [English](README.en.md)

![Version](https://img.shields.io/badge/version-v4.7.4-blue)
[![GitHub](https://img.shields.io/badge/GitHub-Evergreen05%2Fxray--proxy--install-blue?logo=github)](https://github.com/Evergreen05/xray-proxy-install)
![Platform](https://img.shields.io/badge/platform-Ubuntu%20%7C%20Debian%20%7C%20CentOS%20%7C%20Alpine-lightgrey)
![Xray-core](https://img.shields.io/badge/Xray--core-v26.3.27-green)

Xray 一键安装脚本 v4.7.4，提供精简的 Clash Verge Rev / Mihomo 配置、VLESS 通用订阅和 Linux 网络参数配置。

</div>

## 目录

- [快速开始](#快速开始)
- [功能特性](#功能特性)
- [支持的操作系统](#支持的操作系统)
- [重要提示](#重要提示)
- [部署流程](#部署流程)
- [节点配置](#节点配置)
- [分流规则](#分流规则)
- [DNS 优化](#dns-优化)
- [部署后管理](#部署后管理)
- [端口要求](#端口要求)
- [客户端配置](#客户端配置)
- [系统优化参数](#系统优化参数)
- [故障排查](#故障排查)
- [文件路径](#文件路径)
- [卸载](#卸载)
- [版本更新说明](#版本更新说明)

---

## 快速开始

### 前置条件

- 拥有 **root** 权限的 Linux 服务器
- 支持的操作系统：Ubuntu 16.04+、Debian 9+、CentOS 7+、RHEL 7+、Rocky/Alma/Anolis 8+、Fedora 29+、openSUSE、Arch、Alpine（需预装 bash）
- 内核建议 4.9+（启用 BBR 拥塞控制）
- 放行 **443**、**8443**、**8880**。HTTP 订阅还需要 **10707** 或自定义订阅端口。
- 系统需预装 `curl`，脚本在安装依赖之前就会用它获取公网 IPv4 地址

### 已安装用户只更新订阅

适用于 v4.5.8 标准版、独立版、v4.6.0 和 v4.7.x 的原始节点格式。**旧脚本会忽略未知参数**，请先检查新版帮助。此命令只更新订阅，不会调整 Swap、带宽或服务端路由。

```bash
curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh -o install.sh &&
bash install.sh --help | grep -q -- '--update-subscription' && bash install.sh --update-subscription
```

此模式只替换 `clash.yaml`，保留订阅地址、节点、密钥、VLESS 文件和管理脚本版本，无需重启服务。它会核对两份订阅里的节点。缺少受管文件、节点不一致或发现符号链接时退出。独立版会拒绝普通覆盖安装。

更新会覆盖手改的 DNS、分组和规则。内容有变化时，脚本先将原文件备份到站点目录之外的 `/var/lib/xray-proxy/clash.yaml.backup.*`，权限为 `0600`。备份含节点凭据，卸载后仍会保留，请妥善保管并按需清理。完成后在客户端刷新原订阅，若客户端记住了上次选择，请手动将 `Proxy` 切到 `Auto`。

### 方式一：一键安装（推荐）

在服务器上以 root 身份执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh)
```

也可使用 `wget` 下载。管道运行会自动进入无人值守模式。

```bash
wget -qO- https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh | bash
```

### 方式二：无人值守安装（-y 参数）

无人值守安装会跳过系统包升级，按 **500 Mbps** 配置网络参数。如果没有配置 Swap，脚本会按 Linux 报告的物理内存（`MemTotal`）的一半创建 `/swapfile`，向下取整到 MiB。例如 2 GiB 内存对应 1 GiB Swap。

以下情况将保留现状：已有启用的 Swap、`/etc/fstab` 中的 Swap 条目、常见 Swap 文件、检测到的 systemd Swap 单元或 zram 配置。根分区空间不足以额外保留 256 MiB，或缺少工具、无法判断现状时也会跳过。自定义位置的未挂载文件如果没有登记，脚本无法自动识别。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh) -y
```

### 仅生成本地订阅文件

使用新版脚本安装时可选 `--local-only`。此模式仍安装 Xray，仅在本机生成订阅文件（权限 `0600`），不安装或管理 Nginx，也不开放订阅端口。用 `proxy-manager sub` 查看路径，再通过 SFTP/SCP 取回 `clash.yaml`，导入 Clash Verge Rev。文件有更新时需要重新导入。

```bash
bash install.sh -y --local-only
```

重装会保留本地模式。检测到已有 HTTP 订阅站点时，脚本会阻止直接切换，避免新文件继续对外可见。使用默认 HTTP 模式时，若订阅端口冲突，可在安装时传入 `SUB_PORT=12080 bash install.sh -y`。

### 方式三：手动下载运行

如果想先审查脚本内容再执行：

```bash
# 下载
wget https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh

# （可选）审查脚本内容
# nano install.sh

# 赋予执行权限并运行
chmod +x install.sh
bash install.sh
```

> **提示**：部署完成后，执行 `proxy-manager info` 查看订阅地址和节点参数。

## 功能特性

- **三种节点** 可选 Reality + Vision、TLS 或 XHTTP + Reality。它们都连接同一台服务器。
- **单域名单端口 Reality**：默认伪装目标为 `updates.cdn-apple.com:443`，一机仅暴露一个真实存在的苹果系统更新 CDN 证书，避免多端口/多公司站点被主动探测识别
- **dest 部署时自动预检**：Step 7 用 `openssl s_client -tls1_3 -alpn h2` 实测目标，不满足则剔除；全部失败时从备用池自动替补；仍失败则告警继续部署不阻断
- **客户端 DNS** 局域网名称使用系统 DNS，公网保留原有 fake-IP、主解析和备用解析策略。
- **自动 BBR 优化**：根据用户输入的带宽（Mbps）智能计算 TCP 缓冲区和连接队列参数（100ms RTT 公式）
- **Swap** 保留已有配置。缺少 Swap 时，交互安装会先询问，无人值守安装自动按内存的一半创建。
- **Clash 订阅** 支持本地文件和 Nginx HTTP 下载两种方式。
- **VLESS 通用订阅**：同时生成 `vless://` 链接的 base64 订阅（`nodes.txt` / `<sub-path>-vless` 端点），兼容 v2rayN/v2rayNG/Shadowrocket 旧版等不支持 Clash Meta YAML 的客户端
- **基础分流** 保留局域网、国内直连、广告拦截和代理兜底。
- **自动证书**：ECC P-256 自签名证书（SAN 覆盖全部伪装域名），安全权限设置
- **版本固定**：Xray-core 固定版本安装（v26.3.27），失败自动回退最新版
- **配置预检**：部署时 jq 验证 JSON + `xray run -test` 语义校验，不合格不启动
- **时钟检测**：部署前检查 NTP 同步状态（Reality 握手对时间敏感）
- **启动自愈**：Xray 启动失败时自动修复证书权限并重试
- **跨平台兼容**：支持 apt/dnf/yum/pacman/zypper/apk 六大包管理器（Alpine 需预先安装 bash，且未经充分测试）
- **跨服务管理**：支持 systemd/sysvinit/OpenRC 三种服务管理器
- **防火墙自动放行**：自动配置 ufw/firewalld/iptables（含规则持久化）
- **SELinux 兼容**：CentOS/RHEL/Anolis 自动设置 httpd_sys_content_t 上下文
- **失败自动回滚**会恢复脚本接管的配置文件，并尝试恢复原有服务状态。具体范围见[故障排查](#部署失败自动回滚)。
- **管理脚本**：部署后提供 `proxy-manager` 命令管理服务（含配置测试、订阅地址查询）
- **密钥兼容性**支持带标签、JSON 和双行格式。无法识别时使用 OpenSSL 生成 X25519 密钥对。

## 支持的操作系统

| 发行版 | 版本要求 | 包管理器 | 服务管理器 | 备注 |
|-------|---------|---------|-----------|------|
| Ubuntu | 16.04+ | apt | systemd | |
| Debian | 9+ | apt | systemd | |
| CentOS | 7+ | yum/dnf | systemd | |
| RHEL | 7+ | yum/dnf | systemd | |
| Rocky Linux | 8+ | dnf | systemd | |
| AlmaLinux | 8+ | dnf | systemd | |
| Anolis OS（龙蜥） | 8+ | dnf | systemd | |
| Fedora | 29+ | dnf | systemd | |
| openSUSE | Leap 15+ / Tumbleweed | zypper | systemd | |
| Arch Linux / Manjaro | 滚动版 | pacman | systemd | |
| Alpine Linux | 3.12+ | apk | OpenRC | 需预装 bash，OpenRC 路径未经充分测试 |
| Amazon Linux | 2/2023 | yum/dnf | systemd | |
| openEuler（欧拉） | 20.03+ | dnf | systemd | |

> 容器环境（OpenVZ/LXC）下 Swap 创建失败不会中断部署；内核需 4.9+ 以支持 BBR。

## 重要提示

- **订阅默认走 HTTP**：部署完成后生成的订阅链接是 `http://IP:10707/随机路径`。HTTP 明文传输可能被中间人截获，建议仅在可信网络使用，或通过 SFTP/SCP 直接下载 `/var/lib/xray-proxy/subscriptions/clash.yaml` 到本地。如需 HTTPS 必须自备域名和证书。最安全的做法是不通过公网订阅链接，直接用 SFTP/SCP 把配置文件拉到本地。
- **TLS 节点需跳过证书校验**：8443 端口使用自签名证书，客户端必须开启 `skip-cert-verify`。
- **Reality 是主力节点**：443 端口 Reality 节点无需额外设置，推荐日常使用；TLS 与 XHTTP 作为备用/兼容性节点。

## 部署流程

脚本共执行 **14 个步骤**（另有预检和结果输出）：

| 步骤 | 内容 |
|-----|------|
| 预检 | 系统检测与权限检查（必须 root） |
| 1 | 获取服务器公网 IP + NTP 时钟同步检测 |
| 2 | 检查并保留已有 Swap。无 Swap 时交互询问或无人值守创建 |
| 3 | 记录原有服务状态并检查端口冲突。已有 Xray 使用的端口在第 6 步复查 |
| 4 | 系统更新与依赖安装 |
| 5 | 网络内核优化（BBR/TCP/文件描述符，交互模式询问带宽智能计算参数，-y 用默认值） |
| 6 | 下载并检查安装脚本，备份配置，停止已有 Xray 并安装核心（固定版本失败时回退最新版） |
| 7 | 生成 UUID、X25519 密钥对、Short ID、订阅路径；**预检 Reality dest（TLS1.3 + h2），失败自动从备用池替补** |
| 8 | 生成 Xray 配置文件（3 个入站：Reality + TLS + XHTTP）+ 配置预检 |
| 9 | 生成自签名 ECC 证书（SAN 覆盖伪装域名）并设置安全权限 |
| 10 | 生成 Clash 订阅配置文件（3 节点 + DNS + 分流规则）+ VLESS 通用订阅（`nodes.txt` / base64） |
| 11 | HTTP 模式配置 Nginx，本地模式跳过 |
| 12 | 配置 systemd 服务限制并启动服务（含证书权限自动修复） |
| 13 | 创建 `proxy-manager` 管理脚本 |
| 14 | 检查服务、端口及两份订阅内容，通过后设置开机启动并放行防火墙 |
| 输出 | 打印部署结果、节点清单、订阅地址 |

## 节点配置

当前采用**单域名单端口 Reality**设计：默认伪装目标 `updates.cdn-apple.com:443` 对应一个 Reality 入站，再搭配 TLS（8443）与 XHTTP（8880）两个备用入站，共 **3 个节点**。节点命名格式为 `<网络类型>-<CDN标签>`（如 `Reality-Apple-Update`）。

- 若主目标预检失败并从备用池自动替补，则三个节点会共享同一个 fallback 域名（如 `Reality-Microsoft-CDN`、`TLS-Microsoft-CDN`、`XHTTP-Microsoft-CDN`），仅端口不同；
- 如需扩展，往脚本头部 `REALITY_CDNS` 数组添加 `域名|端口|标签` 即可自动级联生成 Reality/TLS/XHTTP 三组节点。不同 Reality 入站必须使用不同端口，不可同时占用 443。

| 伪装 CDN | 节点标签 | Reality 端口 | dest |
|---------|---------|-------------|------|
| updates.cdn-apple.com | Apple-Update | 443 | updates.cdn-apple.com:443 |

| 网络类型 | 端口 | 协议 | 传输 | 加密 | 用途 |
|---------|------|------|------|------|------|
| Reality | 443 | VLESS | TCP + Vision | Reality | 主力推荐，防探测；订阅配置含 Fragment 分片 |
| TLS | 8443 | VLESS | TCP + Vision | TLS（自签） | 备用节点，SNI 为 Apple-Update 域名 |
| XHTTP | 8880 | VLESS | XHTTP | Reality | 直连备用，不支持普通反向代理 CDN |

- **Fragment**：TLS Client Hello 分片（100-200字节，间隔10-50ms），增强抗检测能力；由 Clash Meta 客户端在订阅侧生效，服务端 Xray 不再配置 fragment
- **Reality**：单域名单端口，探测者只能看到 443 上苹果系统更新 CDN 的真实证书；默认 dest 支持 TLS1.3 + h2，证书链干净（Apple 企业 CA）
- **Vision**：XTLS Vision 流控，提供高性能代理
- **XHTTP**：基于 HTTP/2 的 XHTTP 传输 + Reality 安全层（无需自签证书），支持 CDN 中转
- **节点选择** 在 `Proxy` 中选择 `Auto` 或直接点选节点。

## Reality dest 选型与自愈

### 为什么改为单域名单端口？

旧版脚本在同一台服务器上同时伪装 Apple、Microsoft、Bing 等多家公司的 5 个站点，并开放 5 个不同端口。这在 Reality 社区共识中属于**极强的主动探测特征**：

- 同一 IP 同时“持有”多个不同公司的高价值 CDN，与真实服务器形态不符；
- 多端口 + 多域名组合容易被特征库收录；
- Bing、Apple 下载 CDN 等目标已被大量教程用滥，指纹嘈杂。

新版收敛为单域名单端口：默认 dest `updates.cdn-apple.com:443`，对应真实世界中存在的苹果系统更新 CDN 服务器形态，探测者只能看到一个干净的企业级 CDN 证书。

### dest 预检与备用池

部署 Step 7 会调用 `check_reality_dest`，用 `openssl s_client -tls1_3 -alpn h2` 实测每个目标：

1. 主目标 `updates.cdn-apple.com` 通过预检则直接使用；
2. 主目标失败时，按序尝试备用池：`cdn-dynmedia-1.microsoft.com` → `iosapps.itunes.apple.com` → `download-porter.hoyoverse.com` → `osxapps.itunes.apple.com` → `music.apple.com` → `tv.apple.com` → `www.mi.com` → `buylite.music.apple.com` → `www.lamer.com.hk`；**只会采用第一个通过预检的域名**，不会同时部署多个；
3. 备用池全部失败时，脚本会告警但**继续部署不阻断**（可能是服务器出网受限，客户端侧未必不可用），并默认使用备用池第一个域名继续生成配置。

这套机制让脚本在默认域名失效时仍能自愈，无需手动修改代码。

## 分流规则

完整规则适用于 Mihomo 整份 YAML 配置。只导入 VLESS 链接时，客户端使用自己的 DNS 和分流设置。

| 分组 | 用途 |
| --- | --- |
| `Proxy` | 默认选择 `Auto`，可以手选任一节点，包括自签证书 TLS |
| `Auto` | 使用期间每 300 秒检查一次，优先选择可用的 Reality 节点，其次是 XHTTP |

使用规则模式。订阅每 24 小时更新一次 [Loyalsoldier 白名单](https://github.com/Loyalsoldier/clash-rules)实际使用的 11 个规则集。常用局域网名称和地址、系统联网检测及校时服务优先直连，匹配这些内置规则无需等待远程列表下载。

| 规则集 | 动作 |
| --- | --- |
| `applications`、`private` | 列表内的应用进程和私有域名直连 |
| `reject` | 拒绝广告域名 |
| `icloud`、`apple` | 直连 |
| `google`、`proxy` | 使用 `Proxy` |
| `direct`、`lancidr`、`cncidr` | 直连 |
| `telegramcidr` | 使用 `Proxy` |
| `GEOIP,LAN`、`GEOIP,CN` | 直连 |
| `MATCH` | 其余流量走 `Proxy` |

- 只有前置的本地网段规则使用 `no-resolve`。后续网段和 GeoIP 规则仍可解析域名后匹配 IP。保留两个管理面板域名的直连规则。
- Clash Verge Rev 管理本地端口和控制器。模板不再指定监听端口，独立运行 Mihomo 时需自行配置本地入口。
- 默认通过 jsDelivr 下载规则。可在安装或更新前设置 `RULES_CDN_PREFIX=https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release`，也可以指定提供相同文件的可信 HTTPS 目录。

## DNS 优化

### 客户端（Mihomo）

- 主解析、引导解析和节点解析使用 `223.5.5.5`、`119.29.29.29`、`114.114.114.114`。备用解析使用 `1.1.1.1` 和 `8.8.8.8`，并按原版 `fallback-filter` 筛选。客户端使用普通 DNS，查询连接遵循分流规则，直连查询没有 DoH 加密。
- `localhost`、`.lan`、`.local`、`.home.arpa` 和 `private` 规则集中的名称交给系统 DNS 解析。前四类名称、Windows、Android 和 Apple 的常用联网检测及校时域名、`pool.ntp.org` 及其子域名、Apple 和 iCloud 域名使用真实地址。
- 新安装默认使用 `CLASH_IPV6=auto`，与 v4.5.7 一致。订阅保留 `dns.ipv6: false`，省略顶层 `ipv6`，由客户端决定能否连接 IPv6 地址。设为 `true` 或 `false` 可同时开启或关闭两个开关。
- 仅更新订阅会沿用现有开关和规则源。如果旧订阅写有顶层 `ipv6: false`，可用 v4.7.3 或更高版本执行 `CLASH_IPV6=auto bash install.sh --update-subscription`，再在客户端刷新订阅。
- 需要可用的 GeoIP 和 GeoSite 数据。Mihomo v1.19.33 和 v1.19.35 仍支持原版 `fallback-filter.geosite`，但会显示弃用警告。若 DNS 表现与订阅不一致，请检查 Clash Verge Rev 当前配置中的 DNS 覆写。

### 服务端（Xray）

- Xray 内置 DNS：`https://1.1.1.1/dns-query` + `https://dns.google/dns-query`（DoH）
- 完整安装使用 `IPOnDemand` 在路由阶段检查目标 IP，先阻止常用私网、回环和链路本地网段，再由 `freedom` 通过 IPv4 出站。

## 部署后管理

部署完成后使用 `proxy-manager` 命令管理服务：

```bash
proxy-manager info       # 查看服务器信息、订阅地址、节点参数
proxy-manager sub        # 订阅地址或本地文件路径
proxy-manager status     # 查看受管服务状态和端口
proxy-manager test       # 测试受管服务配置
proxy-manager start      # 启动所有服务
proxy-manager stop       # 停止所有服务
proxy-manager restart    # 重启所有服务
proxy-manager config     # 查看 Xray 配置（隐藏 privateKey）
proxy-manager rules      # 查看 Clash 规则文件路径
proxy-manager log        # 查看 Xray 最近 50 行日志
proxy-manager uninstall  # 完全卸载代理服务（含配置文件和证书，加 -y 跳过确认）
```

本地模式下管理命令只管理 Xray，HTTP 模式还会管理 Nginx。

## 端口要求

部署前请确保以下端口未被占用，并在云服务器控制台安全组放行：

| 端口 | 协议 | 用途 |
|-----|------|------|
| 443 | TCP | Reality 主力节点 - Apple-Update（updates.cdn-apple.com） |
| 8443 | TCP | VLESS TLS 备用节点（自签证书） |
| 8880 | TCP | VLESS XHTTP + Reality 直连备用 |
| 10707 | TCP | 仅 HTTP 模式，安装时可通过 `SUB_PORT` 修改 |

## 客户端配置

本脚本同时生成两种订阅格式，按客户端类型选择：

### 订阅端点

| 端点 | 格式 | 适用客户端 |
|------|------|-----------|
| `http://IP:10707/<sub-path>` | Clash Meta YAML | Clash Meta / Mihomo / v2rayN 6.x+ |
| `http://IP:10707/<sub-path>-vless` | VLESS base64 通用订阅 | v2rayN/v2rayNG/Shadowrocket 旧版等 |

### 推荐客户端

- **Clash Meta / Mihomo**：直接导入 Clash 订阅链接
- **v2rayN**（Windows）：6.x+ 可导入 Clash 订阅；旧版导入 VLESS 通用订阅（`-vless` 端点）
- **Shadowrocket**（iOS）：两种订阅均支持
- **v2rayNG**（Android）：较新版本可导入 Clash 订阅；旧版导入 VLESS 通用订阅（`-vless` 端点）

> **注意**：
> - Clash 订阅为 **Clash Meta YAML 格式**，旧版 v2rayN/v2rayNG 无法直接导入，请用 VLESS 通用订阅端点（`-vless` 后缀）
> - TLS（8443）组节点使用自签名证书，客户端需启用 **skip-cert-verify**（VLESS 链接中已带 `allowInsecure=1`）
> - XHTTP（8880）组需要支持 XHTTP 的 Mihomo 内核。已用 v1.19.33 和 v1.19.35 做本地配置检查。
> - Reality（443）组无需额外设置

## 系统优化参数

交互和无人值守安装默认都按 **500 Mbps** 计算缓冲区和队列。带宽值只用于参数计算，不限制或改变 VPS 实际带宽。

- **BBR 拥塞控制** + `fq` 队列调度
- **TCP 缓冲区**：根据带宽智能计算（公式：带宽 × 12500 字节，100ms RTT），上限 64MB，下限 1MB
- **连接队列**：随带宽缩放（≤200M: 8192 / ≤1000M: 16384 / >1000M: 32768）
- **UDP 缓冲区**：复用 `net.core.rmem_max` / `wmem_max`（随 TCP 同步放大），减少 UDP 中继/QUIC 丢包
- **TCP Fast Open**：启用 TFO
- **MTU 探测**：自动 PMTU 发现
- **文件描述符**：系统级 1048576，服务级 131072
- **已有 Swap** 保留容量和启用状态，不再写入 `vm.swappiness` 和 `vm.vfs_cache_pressure`。
- **时间戳/SACK/窗口缩放**：全部启用
- **安全加固**：禁用源路由、重定向，启用 SYN Cookie

### 带宽参数对照表

| 带宽 | TCP 缓冲区 | 连接队列 | 适用场景 |
|------|-----------|---------|----------|
| 100 Mbps | 1,250,000 B | 8192 | 低带宽 |
| 200 Mbps | 2,500,000 B | 8192 | 常规 |
| **500 Mbps** | **6,250,000 B** | **16384** | **默认** |
| 1000 Mbps | 12,500,000 B | 16384 | 千兆 |
| 2000 Mbps | 25,000,000 B | 32768 | 多千兆 |

## 安装依赖

脚本自动安装以下依赖包：

| 包 | 用途 |
|---|------|
| curl | 文件下载、IP 获取 |
| unzip | Xray 压缩包解压 |
| jq | JSON 解析（配置管理） |
| openssl | 证书生成、随机数 |
| nginx | 仅 HTTP 订阅模式安装 |
| haveged | 随机数生成（可选，失败不中断） |

## 安全说明

- **私钥权限**：当 Xray 以 root 运行时私钥权限 `600`，非 root 用户时 `640` + `chown`；启动失败自动修复权限并重试
- **订阅端点**：随机 16 字符十六进制路径（取值空间 16^16，暴力穷举不可行），仅允许访问指定路径，其他路径返回 404；订阅端点关闭 access_log 保护隐私；默认 HTTP，建议仅在可信网络使用
- **安全响应头**：Nginx 添加 `X-Content-Type-Options`、`X-Frame-Options`、`X-XSS-Protection`
- **SELinux**：自动设置文件上下文，避免 403 Forbidden
- **无硬编码密码/密钥**：所有密钥和 UUID 在部署时随机生成
- **时钟校验**：部署前检测 NTP 同步（Reality 握手对时间敏感）
- **配置预检**：jq 验证 JSON 合法性 + `xray run -test` 语义校验，不合格中止部署并回滚；Reality dest 在 Step 7 额外进行 TLS1.3 + h2 预检并自动替补

## 版本更新说明

### v4.7.4

- 恢复局域网、联网检测和校时直连，补充 fake-IP 例外和局域网 DNS 策略。保留 v4.7.3 的 IPv6 设置、公网 DNS 上游和 GeoIP 兜底。
- 取消下载未引用的 `gfw` 和 `tld-not-cn` 规则集。DNS 仍使用本地 GeoSite 数据库中的 `gfw` 分类。

### v4.7.3

- 恢复旧版默认的 IPv6 连接行为，避免强制禁用 IPv6 导致直连 IPv6 地址失败。已有订阅可显式选择 `CLASH_IPV6=auto`，分流规则和节点保持不变。

### v4.7.2

- 将订阅的 `dns`、`rule-providers` 和 `rules` 恢复到 v4.5.8 的默认配置。保留 `Proxy` 和 `Auto` 两个分组，服务端配置不变。

### v4.7.1

- 恢复 Loyalsoldier 白名单中的 11 个规则集，并同步调整 DNS 策略。分组仍然只有 `Proxy`、`Auto`。

### v4.7.0

- 订阅仅保留 `Proxy` 和 `Auto`，移除业务规则、购物跳转例外及固定监听端口。
- 默认 500 Mbps。无人值守仅在缺少 Swap 时按物理内存的一半创建。
- 新增 `--local-only` 和 `SUB_PORT`，纠正 XHTTP + Reality 的 CDN 说明。完整安装增加服务端私网访问限制。

### v4.6.0

- 增加 `--update-subscription`，可单独备份并更新 Clash 订阅。独立版默认阻止覆盖安装。未知参数会终止脚本。
- 调整 DNS 策略、联网检测、自动切换和业务分组，加入广告开关，删除未引用的规则源和已移除的全局指纹选项。
- 增加配置解析、更新保护、多节点及可选的 Mihomo 内核测试。

### v4.5.8

- 安装前检查端口冲突，保留现有 Web 服务与默认站点。即使使用 `-y`，端口冲突也会中止部署。
- 订阅文件改存到 `/var/lib/xray-proxy/subscriptions/`。旧版升级时，脚本只清理原环境文件指定目录里包含旧节点 UUID 的订阅文件。请检查其他旧副本，并更新自行维护的下载或备份路径。
- 两个订阅地址的响应内容必须与本地生成的文件一致。配置错误、服务未启动或订阅校验失败时，安装返回非零退出码并尝试恢复。
- `proxy-manager info` 只显示安装时记录的公钥。卸载脚本下载或语法检查失败时，原配置和服务保持不变。

### v4.5.7

- **并发锁双字段判定**：锁内容改为 `xlock + PID + starttime` 三元组，免疫 PID 复用与僵尸进程误判，兼容 `bash <(curl)` 执行形态；
- **非交互 stdin 自动转无人值守**：检测到 stdin 非终端时自动启用 `-y` 模式，防止 `curl | bash` 管道执行吞脚本字节；
- **dest 兜底保留原端口**：备用域名替换时沿用主条目原始 Reality 端口，不再写死 443；
- **其他**：Swap 创建逻辑抽函数且仅全新创建时加回滚项、`limit_req` 探测三态化并打印真实报错、firewalld 批量放行单次 reload、日志输出带时间戳。

### v4.5.6

- **ShellCheck 清理与审查修复**：Swap 创建失败不再中止部署、BusyBox `dd` 兼容、`config.json` / `proxy-manager.env` 权限收敛；
- **`proxy-manager` 增强**：`config` 命令脱敏显示 privateKey、`uninstall` 支持 `-y` 跳过确认、`get_sub_url` 补齐 `http.d` 兜底、IP 缓存优先减少外网探测；
- **其他**：健康检查 `localhost` 回退、Nginx 隐藏版本号、锁文件 `600` 权限、SELinux 尝试 `semanage` 持久化。

### v4.5.5

- **Clash 分流严格对齐官方规则**：rule-providers 补齐 `gfw` / `tld-not-cn` 两个规则集，与 Loyalsoldier/clash-rules 官方 README 的 13 个 provider 完全一致；`icloud` / `apple` 域名由走代理改回官方默认的 `DIRECT`；rules 条目与顺序保持与官方白名单模式逐条一致（官方示例中的 `PROXY` 策略对应本配置的 `Proxy` 分组）。

<details>
<summary>历史版本（v4.5.4 及更早，点击展开）</summary>

### v4.5.4

- **修复 `limit_req` 检测失效**：检测用临时配置文件名以 `.` 开头，而 nginx include 走 libc `glob()`（`*` 不匹配 dot 文件），测试文件永不生效导致检测恒为可用；改为非点文件名并在写入前清理历史残留，未编译该模块的自定义构建上不再误报；
- **修复回滚后原站点 404**：回滚时 `restore_nginx_default_vhosts` 恢复 vhost 文件后 nginx 未重载（进程在跑但站点 404），恢复后补一次 `restart/start` 兜底；
- **订阅路径持久化**：`SUB_PATH`（随机 16 位 hex）现在写入 `/etc/proxy-manager.env`，nginx 配置丢失后 `proxy-manager info/sub` 仍能恢复完整订阅地址；
- **`show_info` 订阅信息恢复**：优先使用 env 持久化的 `SUB_PORT`/`SUB_PATH`（缺失时退回 sed 提取），并补充 `/etc/nginx/http.d/proxy-sub.conf` 查找兜底；
- **修复自定义订阅名 EOF 死循环**：stdin 输入中断（EOF）时不再无限循环提示，自动回退默认文件名；
- **proxy-manager 补 `disable` 分支**：非 systemd（sysvinit/OpenRC）系统上 `uninstall` 的 `disable` 调用此前静默无效，现可正确移除开机自启；
- **修复 Swap 已激活误报**：`/swapfile` 已在 `/proc/swaps` 中激活时不再因 `swapon` 报 busy 而误报"无法启用"；
- **卸载兜底**：`proxy-manager uninstall` 恢复默认 vhost 时显式覆盖 `/etc/nginx/http.d/default.conf`（env 丢失的 Alpine 场景）。

### v4.5.3

- **修复中断无回滚**：部署中途 Ctrl+C / SIGTERM 中断现在会触发完整回滚并释放并发锁（新增 INT/TERM trap + 幂等保护，防止 EXIT/INT 双触发重复回滚）；
- **修复 `limit_req` 检测失效**：`limit_req` 是 nginx 默认编译模块，`nginx -V` 的 configure 参数不包含模块名，原 grep 检测恒不命中导致限速静默失效；改为写入临时配置 + `nginx -t` 实测检测；
- **修复 nginx 重启失败误报**：`nginx -t` 通过但服务重启失败时，不再误报"配置错误/端口占用"并删除配置，改为单独提示服务错误并输出日志；
- **修复 uninstall 误删用户配置**：`/etc/systemd/system/xray.service.d` 改为只删除脚本写入的 `limits.conf` 再 rmdir，不再 `rm -rf` 整个目录（与 nginx 处理一致）；
- **修复 Swap 失败残留磁盘文件**：`swapon` 启用失败时删除 fallocate 创建的文件，避免容器环境白占磁盘；
- **移除未使用的依赖**：`socat` / `wget` 脚本内零调用，从自动安装列表移除；
- **回滚噪音优化**：并发锁冲突等早期失败不再打印空转的"部署失败，开始回滚"提示；
- **卸载兜底**：`proxy-manager uninstall` 增加 `/etc/nginx/http.d/proxy-sub.conf` 显式清理。

### v4.5.2

- **修复 Alpine 订阅端点失效**：Nginx 配置按发行版写入 `http.d/`（Alpine）或 `conf.d/`（其他发行版），Alpine 上订阅端点不再 404；默认 vhost 禁用/恢复逻辑同步覆盖 `http.d/default.conf`；
- **修复悬空符号链接清理死代码**：`sites-enabled` 中残留的悬空链接现在会被正确删除，避免 nginx include 报 emerg 导致 `nginx -t` 失败；
- **移除无效 sysctl**：`net.core.rmem_udp_max` / `net.core.wmem_udp_max` 在 Linux 内核中不存在（会产生开机告警且不生效），UDP 缓冲复用 `net.core.rmem_max` / `wmem_max`；
- **卸载后重启 Nginx**：`proxy-manager uninstall` 现在会重启 nginx，使默认 vhost 恢复生效、订阅端点移除；
- **回滚补齐**：`/etc/security/limits.d/99-proxy.conf` 加入回滚栈；
- **Reality dest 预检超时兜底**：`timeout` 命令缺失时改用后台进程 + 定时 kill，避免对不可达目标无限挂起；
- **apt 源更新容错**：`apt-get update` / `upgrade` 失败不再直接中止部署，改为告警后继续；
- **订阅端点限速**：Nginx 启用 `limit_req`（5r/s，burst 10），未编译该模块的自定义 nginx 构建自动跳过；
- **分流规则源可配置**：新增 `RULES_CDN_PREFIX` 变量，jsdelivr 不可用时可在脚本头部替换为 GitHub 直连或 ghproxy 镜像；
- **并发保护**：新增锁文件（含陈旧锁清理），防止多个实例同时运行互相干扰；
- **其他**：IP 检测强制 IPv4（`curl -4`）、`proxy-manager status` 增加订阅端口检查、移除无用 sysctl 备份逻辑、README 版本号统一。

### v4.5.1

- **新增 VLESS 通用订阅**：同时生成 `vless://` 链接的 base64 订阅（`nodes.txt` + `<sub-path>-vless` 端点），兼容 v2rayN/v2rayNG/Shadowrocket 旧版等不支持 Clash Meta YAML 的客户端；
- **修复 Xray 安装回退机制**：curl 下载失败时不再静默成功，改为下载到临时文件 + 非空校验，失败时清晰报错；
- **修复 Swap fstab 写入时机**：`swapon` 失败后不再无条件写 fstab，避免容器环境每次开机产生失败挂载日志；
- **修复 uninstall 硬编码路径**：`proxy-manager uninstall` 和 `rules` 命令改用 `$WEB_ROOT`，路径不一致时不再残留文件；
- **修复 uninstall Xray 卸载静默成功**：改为临时文件模式 + 下载失败时 warn 提示手动卸载；
- **改进 `read` 在 EOF 下的行为**：非交互管道输入时不再静默退出；
- **改进 Alpine 兼容性**：nginx conf.d 目录写配置前防御性 `mkdir -p`；
- **改进 Swap 磁盘空间预检**：创建前检查根分区剩余空间，不足时 warn；
- **改进 Xray 版本可观测性**：安装后打印实际版本号；
- **改进回滚栈 eval 安全约束**：添加注释明确仅限硬编码字符串；
- **修正文档**：订阅更新间隔描述（滚动 24h 而非固定 06:30）、低内存提示条件（Swap < 2GB 而非 RAM < 1GB）、v2rayN/v2rayNG 订阅格式说明。

### v4.5

- 移除服务端无效 fragment 配置，Fragment 分片改在 Clash 订阅侧生效；
- 优化 Web 服务处理：仅停止运行中的 nginx/apache2/httpd/caddy，并在回滚或部署完成后自动恢复非冲突服务；
- 改进 nginx 默认 vhost 处理：禁用默认站点时采用“符号链接删除 + 真实文件重命名”，避免残留悬空链接导致 `nginx -t` 失败；卸载时自动恢复默认 vhost；
- XHTTP inbound 补齐 `quic` / `routeOnly` 等 sniffing 配置；
- `pkill` 使用 `-x` 精确匹配，防止误杀其他进程；
- 配置语义预检（`xray run -test`）调整至证书生成之后，避免证书尚未生成时预检必然失败；
- 订阅路径生成改用 `openssl rand -hex 8` 定长输出，避免 `tr | head` 管道被 SIGPIPE 截断导致静默回滚。

</details>

## 故障排查

### 部署失败自动回滚

安装报错或收到 INT、TERM、HUP 信号后，脚本会在释放安装锁前恢复已备份的 Xray 配置、证书、订阅、Nginx 订阅配置、管理脚本和系统调优文件，并尝试恢复原有服务状态。恢复文件失败时会打印保留的备份目录，该目录含敏感信息。

软件包升级、已有 Xray 的二进制版本、已加载的内核参数、防火墙规则和用户确认替换的 Swap 不保证还原。断电或 SIGKILL 会阻止清理逻辑运行。请在覆盖安装前保留独立备份。

### 常见问题

**密钥生成失败**
```
确保 xray 正确安装：xray version；xray x25519
请检查 OpenSSL 是否支持 X25519，排查时避免分享密钥输出。
```

**Nginx 启动失败**
```bash
ss -tlnp | grep 10707          # 检查端口冲突
nginx -t                        # 测试配置
```

**Xray 权限错误**
```bash
chown nobody:nogroup /etc/xray/server.key
chmod 640 /etc/xray/server.key
proxy-manager restart
```

**无法访问订阅链接**
```bash
proxy-manager status            # 检查 Nginx 是否运行
curl -I http://127.0.0.1:10707/<path>
```

**BBR 未启用**
```bash
sysctl net.ipv4.tcp_congestion_control
uname -r  # 内核需 ≥4.9
```

### 日志查看

```bash
journalctl -u xray -n 50 --no-pager      # Xray 日志
journalctl -u nginx -n 50 --no-pager     # Nginx 日志
xray run -test -config /usr/local/etc/xray/config.json  # 配置测试
nginx -t                                  # Nginx 配置测试
```

## 文件路径

| 文件 | 路径 |
|-----|------|
| Xray 配置 | `/usr/local/etc/xray/config.json` |
| Xray 证书 | `/etc/xray/server.crt` / `/etc/xray/server.key` |
| Xray 程序 | `/usr/local/bin/xray` |
| Clash 订阅文件 | `/var/lib/xray-proxy/subscriptions/clash.yaml` |
| VLESS 通用订阅 | `/var/lib/xray-proxy/subscriptions/nodes.txt`（原始）+ `nodes_base64.txt`（base64） |
| Nginx 配置 | `/etc/nginx/conf.d/proxy-sub.conf`（Alpine 为 `/etc/nginx/http.d/proxy-sub.conf`） |
| 管理脚本 | `/usr/local/bin/proxy-manager` |
| 管理脚本参数 | `/etc/proxy-manager.env` |
| 系统优化配置 | `/etc/sysctl.d/99-proxy-optimized.conf` |
| 文件描述符配置 | `/etc/security/limits.d/99-proxy.conf` |
| systemd 限制 | `/etc/systemd/system/xray.service.d/limits.conf` |

## 卸载

```bash
proxy-manager uninstall
```

## 本地测试

在 Linux 上以普通用户运行。需要 Bash、Python 3.9+、PyYAML、jq、OpenSSL 和常用命令行工具。安装 Nginx 后还会在本机回环端口测试真实 HTTP 响应。若 PATH 中有 `mihomo`，还会对 IPv4 和 IPv6 两种配置执行 `mihomo -t`。请将 `MIHOMO_GEODATA_DIR` 指向含有 `Country.mmdb` 和 `geosite.dat` 的目录（默认 `~/.config/mihomo`）。缺少数据时会跳过内核检查。

```bash
bash -n install.sh
python3 tests/test_install.py
```

测试将系统路径重定向到临时目录，模拟软件包安装、网络下载、服务管理和 Xray。真实部署前请另行备份现有配置。

## 免责声明

本脚本仅供学习和合法用途。使用本脚本部署代理服务需遵守所在国家/地区的法律法规，用户需自行承担使用风险。

## 技术栈

- **核心**：Xray-core（VLESS + Reality + Vision + XHTTP）；Fragment 分片在 Clash 订阅侧生效
- **Web 服务** 仅 HTTP 模式使用 Nginx
- **配置格式**：JSON（Xray）、YAML（Clash Meta）
- **加密**：X25519（Reality）、ECC P-256（自签 TLS）
- **内核优化**：BBR、FQ、TCP Fast Open
