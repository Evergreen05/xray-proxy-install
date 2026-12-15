#!/bin/bash
set -e -o pipefail
# 统一命令输出语言，保证解析（密钥/IP等）不受系统语言影响
export LC_ALL=C

# ============================================
# Xray Proxy Install Script v4.6.0
# v4.6.0: 订阅单独更新，按域名分配 DNS，增加自动回退、应用策略和广告开关
# Protocol: VLESS + Reality + Vision + Fragment（Fragment 在客户端订阅侧生效）
# v4.5.8: 覆盖安装失败恢复受管文件与服务，隔离订阅目录，健康检查失败返回非零
# v4.5.7: 并发锁改 PID+starttime 双字段判定（免疫 PID 复用与僵尸进程误判，兼容 bash <(curl) 形态）、
#       非交互 stdin 自动转无人值守模式（防 curl|bash 管道执行吞脚本字节）、dest 兜底保留原端口且
#       DEST_FALLBACKS 统一为 3 字段格式、Swap 创建逻辑抽函数并仅全新创建时加回滚项、
#       limit_req 探测三态化并打印探测阶段真实报错、firewalld 批量放行单次 reload、
#       删除无 timeout 的 killer 子 shell 分支（缺 timeout 时跳过咨询性预检）、rp_filter 前提注释
# v4.5.6: ShellCheck 清理 + 审查问题修复：Swap 创建失败不再中止部署、BusyBox dd 兼容、
#       config.json/proxy-manager.env 权限收敛、limit_req 检测改判错误文案、uninstall 默认
#       vhost 恢复清单对齐安装时、健康检查 HTTP 码兜底、预检日志 mktemp、未知参数告警、
#       fs.file-max 只升不降、Xray 回滚卸载由长 eval 字符串改为函数
# v4.5.5: Clash 分流严格对齐 Loyalsoldier/clash-rules 官方白名单模式：补齐 gfw / tld-not-cn
#       两个 rule-providers；icloud / apple 域名由走代理改回官方默认 DIRECT
# v4.5.4: 修复 limit_req 检测失效（测试文件名带点，*.conf 通配永不匹配，检测恒为可用）、
#       回滚后 nginx 不重载导致原站点 404（恢复 vhost 后重启）、SUB_PATH 持久化到 env、
#       show_info 订阅信息 env 优先+http.d 兜底、自定义订阅名 EOF 死循环、
#       proxy-manager 补 disable 分支、swap 已激活误报 busy、uninstall 恢复 http.d 默认 vhost
# v4.5.3: 修复 Ctrl+C/SIGTERM 中断无回滚（INT/TERM trap + 幂等保护）、limit_req 检测失效（改 nginx -t 实测）、
#       nginx 重启失败误报配置错误、uninstall 误删用户 drop-in、Swap 失败残留磁盘文件；
#       移除未使用的 socat/wget 依赖、回滚栈为空时静默退出、uninstall 增加 http.d 兜底清理
# v4.5.2: 修复 Alpine 订阅端点失效（http.d）、悬空链接清理死代码、无效 sysctl、卸载不重启 nginx；
#       加入 Reality dest 预检超时兜底、apt 容错、订阅端点限速、分流规则源可配置、并发锁等
# v4.5.1: 新增 VLESS 通用订阅（nodes.txt + -vless 端点）；修复 curl 静默成功/swap fstab/uninstall 路径等 bug
# v4.5: 移除服务端无效 fragment 配置；仅停止运行中的 Web 服务且回滚/完成后自动恢复；
#       nginx 默认 vhost 卸载时可恢复；XHTTP sniffing 补齐 quic/routeOnly；pkill 锚定防误杀；
#       配置语义预检（xray run -test）移至证书生成之后（原顺序预检必失败：证书尚未生成）；
#       默认 vhost 禁用改为"符号链接删除+真实文件重命名"（旧逻辑留下悬空链接导致 nginx -t 必失败）
# 伪装策略: 单域名单端口 Reality（避免一机多站探测特征）+ TLS/XHTTP 备用组
# Optimization: BBR / TCP / Subscription endpoint / Auto Swap / DNS
# Compatibility: apt/dnf/yum 已验证; pacman/zypper/apk 理论支持（未经充分测试，官方 Xray 安装器依赖 systemd）
# GitHub: https://github.com/Evergreen05/xray-proxy-install
# ============================================

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# 单一版本源：改这里即可同步 install.sh 头部注释与 proxy-manager 输出
SCRIPT_VERSION="v4.6.0"

# 非交互模式支持
AUTO_YES=0
UPDATE_SUB=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes) AUTO_YES=1 ;;
        --update-subscription) UPDATE_SUB=1 ;;
        -h|--help)
            echo "用法: bash install.sh [-y|--yes] [--update-subscription] [-h|--help]"
            echo "  -y, --yes   无人值守模式（自动确认所有提示）"
            echo "  --update-subscription  只更新 Clash 订阅模板，保留节点和服务"
            echo "  -h, --help  显示帮助"
            echo "  可选环境变量: CLASH_IPV6=true|false，RULES_CDN_PREFIX=https://..."
            exit 0
            ;;
        *)
            echo "[ERROR] 未知参数: $arg，请查看 --help" >&2
            exit 2
            ;;
    esac
done

log() { echo -e "${GREEN}[INFO $(date '+%H:%M:%S')]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN $(date '+%H:%M:%S')]${NC} $1"; }
error() { echo -e "${RED}[ERROR $(date '+%H:%M:%S')]${NC} $1"; exit 1; }
info() { echo -e "${BLUE}[INFO $(date '+%H:%M:%S')]${NC} $1"; }

# 非交互 stdin 守卫：curl|bash 管道执行时 bash 增量读取脚本，任何 read 都会把后续
# 脚本文本当作输入吞掉，轻则变量拿到乱值、重则解析错位崩溃。检测到非终端 stdin
# 时强制无人值守模式（AUTO_YES 分支已覆盖全部 read 提示，EOF 场景均有安全默认值）
if (( ! UPDATE_SUB )) && [ ! -t 0 ]; then
    warn "未检测到交互终端（stdin 非终端），自动启用无人值守模式"
    AUTO_YES=1
fi

# 进度提示（STEP_TOTAL 需与下方 step 调用次数保持同步）
STEP_TOTAL=14
STEP_CURRENT=0
step() {
    STEP_CURRENT=$((STEP_CURRENT + 1))
    echo ""
    echo -e "${CYAN}[$STEP_CURRENT/$STEP_TOTAL] $1${NC}"
}

# ============================================
# 回滚机制
# ============================================
[[ $EUID -eq 0 ]] || error "请使用 root 权限运行此脚本"
DEPLOY_SUCCESS=0
WORK_DIR=""
STAGED_SUB=""
SAVED_FILES=()
XRAY_TOUCHED=0
NGINX_TOUCHED=0
XRAY_FRESH_INSTALL=0
SYSCTL_CHANGED=0
SWAP_CREATED=0
FSTAB_ADDED=0
KEEP_BACKUPS=0
CERT_DIR_OWNER=""

# 先备份，后改动。只登记已成功备份的文件，缺失项回滚时仅移除新文件。
# cp -a 同时保存属主、权限和符号链接本身。备份目录仅 root 可访问。
save_files() {
    local path
    for path in "$@"; do
        if [ -e "$path" ] || [ -L "$path" ]; then
            [[ -f "$path" || -L "$path" ]] || error "路径不是普通文件: $path"
            mkdir -p "$WORK_DIR/backup${path%/*}"
            cp -a "$path" "$WORK_DIR/backup$path" || error "备份失败，停止部署: $path"
        fi
    done
    SAVED_FILES+=("$@")
}

# 写入前移除旧目录项，避免沿符号链接或硬链接覆盖其他文件。
prepare_files() {
    local path
    for path in "$@"; do
        [[ ! -L "$path" ]] || error "拒绝覆盖符号链接: $path"
    done
    save_files "$@"
    rm -f -- "$@"
}

restore_files() {
    local path copy
    for path in "${SAVED_FILES[@]}"; do
        copy="$WORK_DIR/backup$path"
        if ! rm -f -- "$path" || { [[ -e "$copy" || -L "$copy" ]] && ! cp -a "$copy" "$path"; }; then
            KEEP_BACKUPS=1
            warn "无法还原 $path"
        fi
    done
}

rollback() {
    if (( ! SWAP_CREATED && ! XRAY_TOUCHED && ! NGINX_TOUCHED && ${#SAVED_FILES[@]} == 0 )); then
        return 0
    fi
    warn "部署中止，正在恢复原有配置..."
    if (( XRAY_TOUCHED )); then
        service_manage stop xray 2>/dev/null || true
        if (( XRAY_FRESH_INSTALL )); then
            # 复用安装时已下载的脚本，断网后仍可尝试卸载。
            bash "$WORK_DIR/install-release.sh" remove || warn "Xray 卸载失败，请手动检查"
        fi
    fi
    if (( NGINX_TOUCHED && ! NGINX_WAS_RUNNING )); then
        service_manage stop nginx 2>/dev/null || true
    fi
    restore_files
    if [[ -n "$CERT_DIR_OWNER" ]]; then
        if ! chown "$CERT_DIR_OWNER" /etc/xray || ! chmod "$CERT_DIR_MODE" /etc/xray; then
            warn "证书目录权限恢复失败"
        fi
    fi
    if (( SYSCTL_CHANGED )); then
        sysctl --system >/dev/null 2>&1 || warn "请检查 sysctl 参数"
    fi
    if command -v systemctl &>/dev/null && (( XRAY_TOUCHED || NGINX_TOUCHED )); then
        systemctl daemon-reload 2>/dev/null || warn "systemd 配置重载失败"
    fi
    if (( XRAY_TOUCHED && XRAY_WAS_RUNNING )); then
        service_manage start xray || warn "原 Xray 服务恢复失败，请检查日志"
    fi
    if (( NGINX_TOUCHED && NGINX_WAS_RUNNING )); then
        service_manage restart nginx || warn "原 Nginx 服务恢复失败，请检查日志"
    fi
    if (( SWAP_CREATED )); then
        if ! grep -qE '^/swapfile[[:space:]]' /proc/swaps || swapoff /swapfile; then
            rm -f /swapfile
            if (( FSTAB_ADDED )); then
                sed -i '\|^/swapfile none swap sw,nofail 0 0$|d' /etc/fstab
            fi
        else
            warn "Swap 仍在使用，已保留 /swapfile"
        fi
    fi
}

# 从 /proc/<pid>/stat 安全提取字段。
# comm(第2字段)可含空格甚至嵌套括号，必须先贪婪剥到最后一个 ")" 再按空格切分：
# 剥离后第 1 字段=state(R/S/D/Z/T...)，第 20 字段=starttime(开机以来时钟滴答，进程化身标识)
proc_stat_field() {
    local pid=$1 n=$2 stat_line
    # 格式为 "<pid> (<comm>) <state> ..."：pid 与 "(" 之间有空格，不可遗漏
    stat_line=$(sed -n 's/^[0-9]\+ (.*) //p' "/proc/${pid}/stat" 2>/dev/null) || return 1
    if [ -z "$stat_line" ]; then
        return 1
    fi
    printf '%s\n' "$stat_line" | awk -v f="$n" '{print $f}'
}

release_lock() {
    # 仅当锁内容与本次实例完全一致（格式头+PID+starttime 三元组）才删除，
    # 防止异常情况下误删其他实例持有的锁；末尾强制成功，避免 trap 列表被 set -e 打断
    local lock_content my_start
    if [ -n "${LOCK_FILE:-}" ] && [ -f "$LOCK_FILE" ]; then
        lock_content=$(cat "$LOCK_FILE" 2>/dev/null) || true
        my_start=$(proc_stat_field "$$" 20) || true
        if [ "$lock_content" = "${LOCK_FORMAT} $$ ${my_start}" ]; then
            rm -f "$LOCK_FILE"
        fi
    fi
    return 0
}

# 仅 EXIT 执行清理，整个恢复期间持有锁。保留失败状态，防止管道传输中断后误报成功。
finish_install() {
    local status=$?
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    if (( ! DEPLOY_SUCCESS )); then
        (( status != 0 )) || status=1
        rollback
    fi
    if [[ -n "$STAGED_SUB" ]]; then rm -f -- "$STAGED_SUB"; fi
    if (( KEEP_BACKUPS )); then
        warn "请从 $WORK_DIR/backup 手动恢复并妥善清理备份"
    elif [[ -n "$WORK_DIR" ]]; then
        rm -rf -- "$WORK_DIR"
    fi
    release_lock
    exit "$status"
}
trap finish_install EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# 并发保护：防止多个实例同时运行互相干扰
# 锁格式: "xlock <pid> <starttime>"（空格分隔单行）
# 仅凭 kill -0 判活无法识别两种陈旧锁：
#   1) 旧实例退出后 PID 被无关进程复用——kill -0 成功但已非当初的进程；
#   2) 旧实例变成僵尸进程——kill -0 对僵尸同样返回成功。
# 因此引入 starttime（/proc/<pid>/stat 第22字段，同一 PID 的不同化身必然不同）做
# 化身校验，并显式读取 state 字段判 Z。方案不依赖 cmdline 形态，
# bash <(curl ...) / curl|bash / 直接执行均可正确判定。
# xlock 格式头仅用于识别同路径脏数据（其他工具误写时直接清除）。
# noclobber 使 > 具备 O_EXCL 原子语义；锁优先放 /run（tmpfs，重启自动清理），无 /run 回退 /tmp
LOCK_DIR="/run"
[ -d "$LOCK_DIR" ] || LOCK_DIR="/tmp"
LOCK_FILE="${LOCK_DIR}/xray-proxy-install.lock"
LOCK_FORMAT="xlock"

lock_is_stale() {
    # 返回 0 = 陈旧锁可清除；返回 1 = 有效锁（存在并发实例）或读取失败需保守保留
    local old_pid=$1 old_start=$2 cur_start cur_state
    # 双字段必须为纯数字，畸形内容一律视为陈旧清除
    case "${old_pid}" in ''|*[!0-9]*) return 0 ;; esac
    case "${old_start}" in ''|*[!0-9]*) return 0 ;; esac
    if ! kill -0 "$old_pid" 2>/dev/null; then
        return 0                       # 进程不存在：陈旧
    fi
    cur_start=$(proc_stat_field "$old_pid" 20) || return 1
    cur_state=$(proc_stat_field "$old_pid" 1) || return 1
    if [ "$cur_start" != "$old_start" ]; then
        return 0                       # starttime 不等：PID 已被复用，陈旧
    fi
    [ "$cur_state" = "Z" ]             # 同化身：僵尸等同已死；否则为活跃实例
}

if [ -f "$LOCK_FILE" ]; then
    OLD_LOCK_LINE=""
    # cat 失败（权限异常/竞态）：保守保留现有锁，宁可误报也不误删他人在用的锁
    if ! OLD_LOCK_LINE=$(cat "$LOCK_FILE" 2>/dev/null); then
        :
    elif [ -z "${OLD_LOCK_LINE}" ]; then
        rm -f "$LOCK_FILE"             # 空文件：脏数据，直接清除
    else
        OLD_FORMAT="${OLD_LOCK_LINE%% *}"
        OLD_PID="${OLD_LOCK_LINE#* }"
        OLD_PID="${OLD_PID%% *}"
        OLD_START="${OLD_LOCK_LINE##* }"
        if [ "$OLD_FORMAT" != "$LOCK_FORMAT" ] || lock_is_stale "$OLD_PID" "$OLD_START"; then
            rm -f "$LOCK_FILE"
        fi
    fi
fi

# || true 先兜住 set -e：读取失败时走下方判空报错，而非静默退出
MY_STARTTIME=$(proc_stat_field $$ 20) || MY_STARTTIME=""
if [ -z "$MY_STARTTIME" ]; then
    error "无法读取自身 /proc/$$/stat（本脚本依赖 procfs），部署中止"
fi
if ! ( set -o noclobber; printf '%s %s %s\n' "$LOCK_FORMAT" "$$" "$MY_STARTTIME" > "$LOCK_FILE" ) 2>/dev/null; then
    error "检测到 install.sh 已在运行（锁文件 ${LOCK_FILE}），本次部署中止"
fi
# 锁文件仅属主可读写，防止其他本地用户伪造锁造成 DoS
chmod 600 "$LOCK_FILE" 2>/dev/null || true
WORK_DIR=$(mktemp -d) || error "无法创建私有临时目录"

# 安装和单独更新共用一份订阅模板。先验证用户可覆盖的选项，再写入任何部署文件。
WEB_ROOT="/var/lib/xray-proxy/subscriptions"
check_subscription_options() {
    RULES_CDN_PREFIX=${RULES_CDN_PREFIX:-https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release}
    RULES_CDN_PREFIX=${RULES_CDN_PREFIX%/}
    [[ "$RULES_CDN_PREFIX" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?(/[a-zA-Z0-9_./@%+~-]+)?$ ]] ||
        error "RULES_CDN_PREFIX 必须是 HTTPS 规则目录地址"
    CLASH_IPV6=${CLASH_IPV6:-false}
    [[ "$CLASH_IPV6" == true || "$CLASH_IPV6" == false ]] || error "CLASH_IPV6 只接受 true 或 false"
}

build_clash_nodes() {
    local entry CDN_DOMAIN CDN_REST CDN_PORT CDN_TAG labels=""
    local -a PROXY_BLOCKS=()
    GROUP_REALITY=""
    GROUP_TLS=""
    GROUP_XHTTP=""
    for entry in "${REALITY_CDNS[@]}"; do
        CDN_DOMAIN="${entry%%|*}"
        CDN_REST="${entry#*|}"
        CDN_PORT="${CDN_REST%%|*}"
        CDN_TAG="${CDN_REST#*|}"
        [[ "$CDN_TAG" =~ ^[a-zA-Z0-9_.-]+$ && " $labels " != *" $CDN_TAG "* ]] || error "节点标签不合法或重复"
        labels="${labels:+$labels }$CDN_TAG"

        PROXY_BLOCKS+=("$(cat <<PROXY
  - name: "Reality-${CDN_TAG}"
    type: vless
    server: ${SERVER_IP}
    port: ${CDN_PORT}
    uuid: ${UUID}
    flow: xtls-rprx-vision
    tls: true
    servername: ${CDN_DOMAIN}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
    tcp-opts:
      fragment:
        packets: "tlshello"
        length: "100-200"
        interval: "10-50"
    udp: true

  - name: "TLS-${CDN_TAG}"
    type: vless
    server: ${SERVER_IP}
    port: 8443
    uuid: ${UUID}
    flow: xtls-rprx-vision
    tls: true
    servername: ${CDN_DOMAIN}
    client-fingerprint: chrome
    skip-cert-verify: true
    udp: true

  - name: "XHTTP-${CDN_TAG}"
    type: vless
    server: ${SERVER_IP}
    port: 8880
    uuid: ${UUID}
    tls: true
    network: xhttp
    servername: ${CDN_DOMAIN}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
    xhttp-opts:
      path: /xhttp
      mode: packet-up
    udp: true
PROXY
)")
        GROUP_REALITY+="      - \"Reality-${CDN_TAG}\""$'\n'
        GROUP_TLS+="      - \"TLS-${CDN_TAG}\""$'\n'
        GROUP_XHTTP+="      - \"XHTTP-${CDN_TAG}\""$'\n'
    done
    CLASH_PROXIES=$(printf "%s\n" "${PROXY_BLOCKS[@]}")
}

render_clash() {
    local provider behavior
    cat << CLASHEOF
# xray-proxy-install ${SCRIPT_VERSION}
mixed-port: 7890
allow-lan: false
bind-address: '*'
mode: rule
log-level: info
ipv6: ${CLASH_IPV6}
external-controller: '127.0.0.1:9090'
# 延迟测试统一计时 + TCP 并发拨号，降低握手延迟
unified-delay: true
tcp-concurrent: true
# 启用进程匹配，applications 规则集中的 PROCESS-NAME 规则才能生效
find-process-mode: strict
# 记住手动选择的节点 + fake-ip 缓存，客户端重启不丢
profile:
  store-selected: true
  store-fake-ip: true

# 仅引导解析和节点解析使用固定 IP。局域网交给系统，DoH 显式指定出口。
dns:
  enable: true
  ipv6: ${CLASH_IPV6}
  use-hosts: true
  use-system-hosts: true
  respect-rules: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - '+.localhost'
    - '+.lan'
    - '+.local'
    - '+.home.arpa'
    - '+.msftconnecttest.com'
    - '+.msftncsi.com'
    - 'captive.apple.com'
    - 'connectivitycheck.gstatic.com'
    - 'connectivitycheck.android.com'
    - '+.pool.ntp.org'
    - 'time.windows.com'
    - 'time.apple.com'
  default-nameserver: [223.5.5.5, 119.29.29.29]
  proxy-server-nameserver: [223.5.5.5, 119.29.29.29]
  nameserver:
    - 'https://1.1.1.1/dns-query#Proxy'
    - 'https://8.8.8.8/dns-query#Proxy'
  direct-nameserver: &domestic
    - 'https://dns.alidns.com/dns-query#DIRECT'
    - 'https://doh.pub/dns-query#DIRECT'
  direct-nameserver-follow-policy: true
  nameserver-policy:
    '+.localhost': system
    '+.lan': system
    '+.local': system
    '+.home.arpa': system
    'rule-set:private': system
    '+.msftconnecttest.com': *domestic
    '+.msftncsi.com': *domestic
    'captive.apple.com': *domestic
    'connectivitycheck.gstatic.com': *domestic
    'connectivitycheck.android.com': *domestic
    '+.pool.ntp.org': *domestic
    'time.windows.com': *domestic
    'time.apple.com': *domestic
    '+.cn': *domestic
    'rule-set:direct': *domestic
    'rule-set:icloud': *domestic
    'rule-set:apple': *domestic
    'rule-set:google': *domestic

proxies:
${CLASH_PROXIES}

proxy-groups:
  - name: Proxy
    type: select
    proxies: [Auto, Reality, XHTTP, TLS]
  # 依次检查实际节点。自签 TLS 仅允许手选。
  - name: Auto
    type: fallback
    url: https://www.gstatic.com/generate_204
    expected-status: 204
    interval: 300
    timeout: 5000
    lazy: true
    proxies:
${GROUP_REALITY}${GROUP_XHTTP}  - name: Reality
    type: select
    proxies:
${GROUP_REALITY}  - name: XHTTP
    type: select
    proxies:
${GROUP_XHTTP}  - name: TLS
    type: select
    proxies:
${GROUP_TLS}
  # PASS 让流量继续匹配后面的业务规则。
  - {name: 广告拦截, type: select, proxies: [REJECT, PASS]}
  - {name: AI, type: select, proxies: &remote [Proxy, Reality, XHTTP, TLS, DIRECT]}
  - {name: Google, type: select, proxies: *remote}
  - {name: YouTube, type: select, proxies: *remote}
  - {name: Telegram, type: select, proxies: *remote}
  - {name: 流媒体, type: select, proxies: *remote}
  - {name: 电商, type: select, proxies: *remote}
  - {name: GitHub, type: select, proxies: *remote}
  - {name: Apple, type: select, proxies: &local [DIRECT, Proxy, Reality, XHTTP, TLS]}
  - {name: Microsoft, type: select, proxies: *local}
  - {name: 游戏下载, type: select, proxies: *local}
  - {name: Google静态, type: select, proxies: *local}
  - {name: 漏网之鱼, type: select, proxies: [Proxy, DIRECT]}

rule-providers:
CLASHEOF
    for provider in reject icloud apple google proxy direct private telegramcidr cncidr lancidr applications; do
        case "$provider" in
            *cidr) behavior=ipcidr ;;
            applications) behavior=classical ;;
            *) behavior=domain ;;
        esac
        cat << PROVIDER
  ${provider}:
    type: http
    behavior: ${behavior}
    url: "${RULES_CDN_PREFIX}/${provider}.txt"
    path: ./ruleset/${provider}.yaml
    interval: 86400
PROVIDER
    done

    cat << 'RULES'

rules:
  # 局域网与系统联网检查不依赖远程规则是否下载成功。
  - DOMAIN-SUFFIX,localhost,DIRECT
  - DOMAIN-SUFFIX,lan,DIRECT
  - DOMAIN-SUFFIX,local,DIRECT
  - DOMAIN-SUFFIX,home.arpa,DIRECT
  - DOMAIN-SUFFIX,msftconnecttest.com,DIRECT
  - DOMAIN-SUFFIX,msftncsi.com,DIRECT
  - DOMAIN,captive.apple.com,DIRECT
  - DOMAIN,connectivitycheck.gstatic.com,DIRECT
  - DOMAIN,connectivitycheck.android.com,DIRECT
  - DOMAIN-SUFFIX,pool.ntp.org,DIRECT
  - DOMAIN,time.windows.com,DIRECT
  - DOMAIN,time.apple.com,DIRECT
  - DOMAIN,clash.razord.top,DIRECT
  - DOMAIN,yacd.haishan.me,DIRECT
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  - IP-CIDR,169.254.0.0/16,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - IP-CIDR6,::1/128,DIRECT,no-resolve
  - IP-CIDR6,fc00::/7,DIRECT,no-resolve
  - IP-CIDR6,fe80::/10,DIRECT,no-resolve
  - RULE-SET,lancidr,DIRECT,no-resolve
  - RULE-SET,private,DIRECT
  - RULE-SET,applications,DIRECT

  # 只放行指定的购物跳转主机，避免整域放行。
  - DOMAIN,www.googleadservices.com,电商
  - DOMAIN,click.linksynergy.com,电商
  - RULE-SET,reject,广告拦截

  # 细分域名先于所属平台与通用规则。
  - DOMAIN-SUFFIX,openai.com,AI
  - DOMAIN-SUFFIX,chatgpt.com,AI
  - DOMAIN-SUFFIX,oaistatic.com,AI
  - DOMAIN-SUFFIX,oaiusercontent.com,AI
  - DOMAIN-SUFFIX,anthropic.com,AI
  - DOMAIN-SUFFIX,claude.ai,AI
  - DOMAIN-SUFFIX,claude.com,AI
  - DOMAIN-SUFFIX,gemini.google.com,AI
  - DOMAIN-SUFFIX,aistudio.google.com,AI
  - DOMAIN,generativelanguage.googleapis.com,AI
  - DOMAIN,copilot.microsoft.com,AI
  - DOMAIN-SUFFIX,perplexity.ai,AI
  - DOMAIN-SUFFIX,youtube.com,YouTube
  - DOMAIN-SUFFIX,youtu.be,YouTube
  - DOMAIN-SUFFIX,youtube-nocookie.com,YouTube
  - DOMAIN-SUFFIX,googlevideo.com,YouTube
  - DOMAIN-SUFFIX,ytimg.com,YouTube
  - DOMAIN,youtubei.googleapis.com,YouTube
  - DOMAIN,youtube.googleapis.com,YouTube
  - DOMAIN-SUFFIX,telegram.org,Telegram
  - DOMAIN-SUFFIX,telegram.me,Telegram
  - DOMAIN-SUFFIX,t.me,Telegram
  - DOMAIN-SUFFIX,telegra.ph,Telegram
  - RULE-SET,telegramcidr,Telegram,no-resolve
  - DOMAIN-SUFFIX,netflix.com,流媒体
  - DOMAIN-SUFFIX,netflix.net,流媒体
  - DOMAIN-SUFFIX,nflxvideo.net,流媒体
  - DOMAIN-SUFFIX,nflximg.net,流媒体
  - DOMAIN-SUFFIX,disneyplus.com,流媒体
  - DOMAIN-SUFFIX,dssott.com,流媒体
  - DOMAIN-SUFFIX,spotify.com,流媒体
  - DOMAIN-SUFFIX,scdn.co,流媒体
  - DOMAIN-SUFFIX,primevideo.com,流媒体
  - DOMAIN-SUFFIX,amazon.com,电商
  - DOMAIN-SUFFIX,amazon.co.jp,电商
  - DOMAIN-SUFFIX,amazon.co.uk,电商
  - DOMAIN-SUFFIX,amazon.de,电商
  - DOMAIN-SUFFIX,ebay.com,电商
  - DOMAIN-SUFFIX,etsy.com,电商
  - DOMAIN-SUFFIX,shopify.com,电商
  - DOMAIN-SUFFIX,myshopify.com,电商
  - DOMAIN-SUFFIX,paypal.com,电商
  - DOMAIN-SUFFIX,paypalobjects.com,电商
  - DOMAIN-SUFFIX,github.com,GitHub
  - DOMAIN-SUFFIX,github.io,GitHub
  - DOMAIN-SUFFIX,githubassets.com,GitHub
  - DOMAIN-SUFFIX,githubusercontent.com,GitHub
  - DOMAIN-SUFFIX,steamcontent.com,游戏下载
  - DOMAIN-SUFFIX,steamserver.net,游戏下载
  - DOMAIN-SUFFIX,steamusercontent.com,游戏下载
  - DOMAIN-SUFFIX,download.epicgames.com,游戏下载
  - DOMAIN-SUFFIX,windowsupdate.com,Microsoft
  - DOMAIN-SUFFIX,windowsupdate.microsoft.com,Microsoft
  - DOMAIN-SUFFIX,download.microsoft.com,Microsoft
  - DOMAIN-SUFFIX,office.com,Microsoft
  - DOMAIN-SUFFIX,microsoft.com,Microsoft
  - DOMAIN-SUFFIX,microsoftonline.com,Microsoft
  - DOMAIN-SUFFIX,apple.com,Apple
  - DOMAIN-SUFFIX,icloud.com,Apple
  - RULE-SET,icloud,Apple
  - RULE-SET,apple,Apple
  - RULE-SET,google,Google静态
  - DOMAIN-SUFFIX,google.com,Google
  - DOMAIN-SUFFIX,googleapis.com,Google
  - DOMAIN-SUFFIX,gstatic.com,Google
  - DOMAIN-SUFFIX,googleusercontent.com,Google

  - DOMAIN-SUFFIX,cn,DIRECT
  - RULE-SET,proxy,Proxy
  - RULE-SET,direct,DIRECT
  # 已知 IP 才检查网段，避免对剩余每个域名额外发起一次 DNS 查询。
  - RULE-SET,cncidr,DIRECT,no-resolve
  - MATCH,漏网之鱼
RULES
}

# 从同一安装生成的 VLESS 清单重建节点，须与原 YAML 的节点区逐字相同。
# 不 source 旧环境文件，也不调用安装器、包管理器或任何服务命令。
update_subscription() {
    local target="$WEB_ROOT/clash.yaml" nodes="$WEB_ROOT/nodes.txt" env_file=/etc/proxy-manager.env
    local file line pattern existing backup SERVER_IP UUID PUBLIC_KEY SHORT_ID
    local -a REALITY_CDNS=()
    [[ ! -L /var/lib/xray-proxy && ! -L "$WEB_ROOT" ]] || error "订阅目录不能是符号链接"
    for file in "$env_file" "$target" "$nodes"; do
        [[ -f "$file" && ! -L "$file" ]] || error "受管文件缺失或为符号链接: $file"
    done
    grep -Fxq "WEB_ROOT=\"$WEB_ROOT\"" "$env_file" || error "非受管订阅目录"
    grep -Fxq 'NODE_TYPES="Reality TLS XHTTP"' "$env_file" || error "不支持此节点组合"

    # 仅在用户没有显式传入选项时继承旧设置。
    if [[ -z "$RULES_CDN_PREFIX" ]]; then
        RULES_CDN_PREFIX=$(sed -n 's|^    url: "\(https://[^"]*\)/reject.txt"$|\1|p' "$target")
    fi
    if [[ -z "$CLASH_IPV6" ]]; then
        CLASH_IPV6=$(sed -n 's/^ipv6: //p' "$target")
    fi
    check_subscription_options

    pattern='^vless://([0-9a-fA-F-]+)@([0-9.]+):([0-9]+)\?type=tcp&security=reality'
    pattern+='&pbk=([A-Za-z0-9_-]+)&sid=([0-9a-fA-F]+)&sni=([A-Za-z0-9.-]+)&[^#]+#Reality-([a-zA-Z0-9_.-]+)$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ $pattern ]] || continue
        UUID=${BASH_REMATCH[1]}
        SERVER_IP=${BASH_REMATCH[2]}
        PUBLIC_KEY=${BASH_REMATCH[4]}
        SHORT_ID=${BASH_REMATCH[5]}
        REALITY_CDNS+=("${BASH_REMATCH[6]}|${BASH_REMATCH[3]}|${BASH_REMATCH[7]}")
    done < "$nodes"
    (( ${#REALITY_CDNS[@]} )) || error "没有找到支持的节点，原订阅未改动"
    build_clash_nodes
    existing=$(sed -n '/^proxies:$/,/^proxy-groups:$/p' "$target" | sed '1d;$d')
    [[ "$existing" == "$CLASH_PROXIES" ]] || error "Clash 和 VLESS 节点不一致，原订阅未改动"

    umask 077
    render_clash > "$WORK_DIR/clash.yaml"
    if cmp -s "$target" "$WORK_DIR/clash.yaml"; then
        log "订阅已是最新版本 $SCRIPT_VERSION"
        return 0
    fi

    # 在同一文件系统准备文件，避免客户端读到半份订阅。备份置于站点目录外。
    STAGED_SUB=$(mktemp "$WEB_ROOT/.clash.XXXXXXXX")
    cp -p "$target" "$STAGED_SUB"
    cat "$WORK_DIR/clash.yaml" > "$STAGED_SUB"
    backup=$(mktemp "/var/lib/xray-proxy/clash.yaml.backup.XXXXXXXX")
    cat "$target" > "$backup"
    mv -f "$STAGED_SUB" "$target"
    STAGED_SUB=""
    log "Clash 订阅已更新至 $SCRIPT_VERSION，备份: $backup"
    log "请在客户端刷新原订阅。节点和服务未更改。"
}

if (( UPDATE_SUB )); then
    update_subscription
    DEPLOY_SUCCESS=1
    exit 0
fi
if [[ -f /etc/proxy-manager.env ]] && grep -qE '^SCRIPT_VERSION="[^"]+-isolated"$' /etc/proxy-manager.env; then
    error "检测到独立部署，禁止覆盖安装。仅更新订阅请使用 --update-subscription"
fi
check_subscription_options

# ============================================
# 部署参数（单一事实源：端口/域名/节点名全部由此派生）
# 格式: 域名|Reality端口|节点标签
#
# 伪装域名(dest)选型原则（Reality 社区共识）：
#   1. 单域名单端口——一机多端口伪装多个不同公司站点是极强的主动探测特征
#   2. 避开 bing.com / apple 下载 CDN 等被教程用滥的目标（特征库已收录）
#   3. 必须支持 TLS1.3 + h2 + X25519，全球解析行为一致（非地理调度）
#   4. 部署时自动预检（见 step 7），失败自动从备用池替补
# 如需多域名可按格式继续添加行（端口递增），但强烈建议保持单域名
# ============================================
REALITY_CDNS=(
    "updates.cdn-apple.com|443|Apple-Update"
)

# dest 预检失败时的备用候选，按序尝试（格式与 REALITY_CDNS 统一为 域名|Reality端口|节点标签）
DEST_FALLBACKS=(
    "cdn-dynmedia-1.microsoft.com|443|Microsoft-CDN"
    "iosapps.itunes.apple.com|443|Apple-iTunes"
    "download-porter.hoyoverse.com|443|Hoyoverse"
    "osxapps.itunes.apple.com|443|Apple-macOS"
    "music.apple.com|443|Apple-Music"
    "tv.apple.com|443|Apple-TV"
    "www.mi.com|443|Xiaomi"
    "buylite.music.apple.com|443|Apple-Music-Lite"
    "www.lamer.com.hk|443|LaMer"
)

# 固定 Xray 版本，避免上游输出格式变化导致部署不可复现；失败时自动回退到最新版
XRAY_VERSION="v26.3.27"
XRAY_INSTALL_URL="https://github.com/XTLS/Xray-install/raw/main/install-release.sh"

# 从 REALITY_CDNS 派生端口列表与节点标签（step 7 预检替换 dest 后会重新调用）
rebuild_derived_vars() {
    PROXY_PORTS=()
    REALITY_PORTS=()
    CDN_LABELS=""
    local _rest
    for entry in "${REALITY_CDNS[@]}"; do
        _rest="${entry#*|}"
        PROXY_PORTS+=("${_rest%%|*}")
        REALITY_PORTS+=("${_rest%%|*}")
        CDN_LABELS+="${entry##*|} "
    done
    PROXY_PORTS+=(8443 8880)
    CDN_LABELS="${CDN_LABELS% }"
}
rebuild_derived_vars

# 订阅端点
SUB_PORT=10707

# ============================================
# 跨平台支持函数
# ============================================
detect_distro() {
    DISTRO_ID="unknown"
    PKG_MANAGER="unknown"

    if [ -f /etc/os-release ]; then
        # shellcheck source=/dev/null
        . /etc/os-release
        DISTRO_ID="${ID,,}"
    elif [ -f /etc/redhat-release ]; then
        DISTRO_ID="rhel"
    elif [ -f /etc/arch-release ]; then
        DISTRO_ID="arch"
    elif [ -f /etc/alpine-release ]; then
        DISTRO_ID="alpine"
    fi

    if command -v apt-get &>/dev/null; then
        PKG_MANAGER="apt"
    elif command -v dnf &>/dev/null; then
        PKG_MANAGER="dnf"
    elif command -v yum &>/dev/null; then
        PKG_MANAGER="yum"
    elif command -v pacman &>/dev/null; then
        PKG_MANAGER="pacman"
    elif command -v zypper &>/dev/null; then
        PKG_MANAGER="zypper"
    elif command -v apk &>/dev/null; then
        PKG_MANAGER="apk"
    fi

    log "系统: ${DISTRO_ID} | 包管理器: ${PKG_MANAGER}"
}

system_update() {
    case "$PKG_MANAGER" in
        apt)
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq || warn "apt-get update 失败（可能是源或网络问题），继续部署..."
            if [ "$1" = "upgrade" ]; then
                apt-get upgrade -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" || warn "apt-get upgrade 失败（继续部署，后续依赖安装失败会触发回滚）..."
            fi
            ;;
        dnf)
            if [ "$1" = "upgrade" ]; then
                dnf upgrade -y -q
            else
                dnf makecache -q 2>/dev/null || true
            fi
            ;;
        yum)
            if [ "$1" = "upgrade" ]; then
                yum update -y -q
            else
                yum makecache -q 2>/dev/null || true
            fi
            ;;
        pacman)
            if [ "$1" = "upgrade" ]; then
                pacman -Syu --noconfirm
            else
                pacman -Sy --noconfirm
            fi
            ;;
        zypper)
            zypper refresh -q 2>/dev/null || true
            if [ "$1" = "upgrade" ]; then
                zypper update -y -n
            fi
            ;;
        apk)
            apk update 2>/dev/null || true
            if [ "$1" = "upgrade" ]; then
                apk upgrade --no-cache
            fi
            ;;
        *)
            error "不支持的包管理器: ${PKG_MANAGER}"
            ;;
    esac
}

install_packages() {
    local pkgs=("$@")
    case "$PKG_MANAGER" in
        apt)    apt-get install -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" "${pkgs[@]}" ;;
        dnf)    dnf install -y -q "${pkgs[@]}" ;;
        yum)    yum install -y -q "${pkgs[@]}" ;;
        pacman) pacman -S --noconfirm --needed "${pkgs[@]}" ;;
        zypper) zypper install -y -n "${pkgs[@]}" ;;
        apk)    apk add --no-cache "${pkgs[@]}" ;;
        *)      error "不支持的包管理器: ${PKG_MANAGER}" ;;
    esac
}

service_manage() {
    local action=$1
    local service=$2
    if command -v systemctl &>/dev/null; then
        systemctl "$action" "$service"
    elif command -v service &>/dev/null; then
        case "$action" in
            enable)  update-rc.d "$service" defaults 2>/dev/null || chkconfig "$service" on 2>/dev/null || true ;;
            disable) update-rc.d "$service" remove 2>/dev/null || chkconfig "$service" off 2>/dev/null || true ;;
            start)   service "$service" start ;;
            stop)    service "$service" stop ;;
            restart) service "$service" restart ;;
            status)  service "$service" status ;;
        esac
    elif command -v rc-service &>/dev/null; then
        case "$action" in
            enable)  rc-update add "$service" default 2>/dev/null || true ;;
            disable) rc-update del "$service" default 2>/dev/null || true ;;
            start)   rc-service "$service" start ;;
            stop)    rc-service "$service" stop ;;
            restart) rc-service "$service" restart ;;
            status)  rc-service "$service" status ;;
        esac
    else
        warn "未找到服务管理器"
        return 1
    fi
}

is_service_active() {
    if command -v systemctl &>/dev/null; then
        systemctl is-active --quiet "$1"
    elif command -v rc-service &>/dev/null; then
        rc-service "$1" status &>/dev/null
    else
        pgrep -x "$1" &>/dev/null
    fi
}

# /proc/net/tcp 的第 4 列 0A 表示 LISTEN。可在尚未安装 ss/netstat 的最小系统上运行。
check_port() {
    local port=$1 table
    local tables=()
    for table in /proc/net/tcp /proc/net/tcp6; do
        [[ -r "$table" ]] && tables+=("$table")
    done
    if (( ${#tables[@]} )); then
        awk -v p="$(printf ':%04X' "$port")" '$4 == "0A" && $2 ~ (p "$") { found=1 } END { exit !found }' "${tables[@]}"
    elif command -v ss &>/dev/null; then
        ss -ltn | grep ":$port " >/dev/null
    else
        netstat -ltn 2>/dev/null | grep ":$port " >/dev/null
    fi
}

# 创建 swapfile：fallocate 优先，dd 兜底（BusyBox dd 不支持 status=progress 等 GNU 专有参数）
# 任一步失败返回非零，由调用方兜底处理；Swap 属可选增强，失败不得中止部署
create_swapfile() {
    local size_mb=$1
    { fallocate -l "${size_mb}M" /swapfile 2>/dev/null \
        || dd if=/dev/zero of=/swapfile bs=1M count="$size_mb"; } \
    && chmod 600 /swapfile \
    && mkswap /swapfile >/dev/null 2>&1
}

# 激活新建的 swapfile 并按需写入 fstab；结果经全局变量 SWAP_OK 反馈（1=成功启用）。
# 失败路径清理残留文件（fallocate/dd 已真实占用磁盘），不中止部署
setup_swapfile() {
    SWAP_OK=0
    if swapon /swapfile 2>/dev/null; then
        SWAP_OK=1
    else
        warn "Swap 启用失败（容器环境可能不支持），将继续部署"
        rm -f /swapfile
        return 0
    fi
    # 仅在 swap 实际启用成功时才写入 fstab，避免每次开机产生挂载失败日志；
    # 锚定行首匹配，避免误判其他包含 /swapfile 子串的挂载点
    if ! grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
        echo '/swapfile none swap sw,nofail 0 0' >> /etc/fstab
        FSTAB_ADDED=1
    fi
    return 0
}

# 提取 IP 地址（不使用 grep -P）
extract_ip() {
    # grep 无匹配时返回 1，pipefail 下会使赋值失败触发 set -e 静默退出，需 || true 兜底
    echo "$1" | grep -Eo '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || true
}

# ============================================
# 0. 系统检测与权限检查（预检）
# ============================================
detect_distro
command -v curl &>/dev/null || error "获取公网 IP 需要 curl，请先安装 curl"
if ! command -v systemctl &>/dev/null && ! command -v rc-service &>/dev/null && ! command -v service &>/dev/null; then
    error "未找到服务管理器"
fi

# ============================================
# 1. 获取服务器公网 IP
# ============================================
step "获取服务器公网 IP"

# IP 获取（多源容错，不使用 grep -P）
SERVER_IP=""
for src in ifconfig.me ipinfo.io/ip ip.sb icanhazip.com; do
    RESP=$(curl -s4 --connect-timeout 5 --max-time 10 "https://${src}" 2>/dev/null || true)
    SERVER_IP=$(extract_ip "$RESP")
    [ -n "$SERVER_IP" ] && break
done
[ -z "$SERVER_IP" ] && error "无法获取服务器公网 IPv4 地址（暂不支持纯 IPv6-only 环境）"
log "服务器 IP: ${SERVER_IP}"

# Reality 握手校验时间戳，系统时钟必须准确
if command -v timedatectl &>/dev/null; then
    if ! timedatectl status 2>/dev/null | grep -qE "System clock synchronized: yes|NTP enabled: yes"; then
        warn "系统时钟未同步（Reality 对时间敏感），建议执行: timedatectl set-ntp true"
    fi
fi

# ============================================
# 2. 内存检查与 Swap 配置
# ============================================
step "内存检查与 Swap 配置"

TOTAL_RAM_MB=$(awk '/MemTotal/ {printf "%d", ($2+512)/1024}' /proc/meminfo)
TOTAL_SWAP_MB=$(awk '/SwapTotal/ {printf "%d", ($2+512)/1024}' /proc/meminfo)

echo ""
echo -e "${CYAN}========== 内存检查 ==========${NC}"
echo -e "${GREEN}物理内存:${NC}  ${TOTAL_RAM_MB} MB"
echo -e "${GREEN}Swap 大小:${NC} ${TOTAL_SWAP_MB} MB"
echo ""

if [ "$AUTO_YES" -eq 1 ]; then
    # 无人值守模式：不配置虚拟内存，跳过
    log "无人值守模式，跳过 Swap 配置"
else
    echo -e "${YELLOW}是否配置 Swap 虚拟内存？${NC}"
    echo -e "  ${GREEN}y${NC} - 配置（推荐物理内存 ≤ 2GB 的服务器）"
    echo -e "  ${GREEN}n${NC} - 跳过"
    read -r -p "请选择 [y/n]: " CONFIG_SWAP || CONFIG_SWAP=""
    CONFIG_SWAP=${CONFIG_SWAP:-n}

    if [[ "$CONFIG_SWAP" == "y" || "$CONFIG_SWAP" == "Y" ]]; then
        # 推荐值：物理内存的 2 倍，上限 4096MB，下限 512MB
        RECOMMEND_SWAP=$(( TOTAL_RAM_MB * 2 ))
        [ "$RECOMMEND_SWAP" -gt 4096 ] && RECOMMEND_SWAP=4096
        [ "$RECOMMEND_SWAP" -lt 512 ] && RECOMMEND_SWAP=512
        echo -e "${CYAN}请输入 Swap 大小（MB），推荐 ${RECOMMEND_SWAP} MB：${NC}"
        read -r -p "Swap 大小 [MB]: " SWAP_SIZE_MB || SWAP_SIZE_MB=""
        SWAP_SIZE_MB=${SWAP_SIZE_MB:-$RECOMMEND_SWAP}
        # 校验输入为纯数字，否则回退推荐值
        if ! [[ "$SWAP_SIZE_MB" =~ ^[0-9]+$ ]]; then
            warn "输入无效，使用推荐值 ${RECOMMEND_SWAP} MB"
            SWAP_SIZE_MB=$RECOMMEND_SWAP
        fi
        [ "$SWAP_SIZE_MB" -lt 64 ] && SWAP_SIZE_MB=64

        log "开始配置 ${SWAP_SIZE_MB} MB Swap..."
        SWAP_OK=0

        # 磁盘空间预检（含 mkswap 开销，多留 200MB）
        AVAIL_MB=$(df -m / 2>/dev/null | awk 'NR==2{print $4}')
        if [ -n "$AVAIL_MB" ] && [ "$AVAIL_MB" -lt $((SWAP_SIZE_MB + 200)) ]; then
            warn "根分区剩余空间不足 (${AVAIL_MB} MB < $((SWAP_SIZE_MB + 200)) MB)，Swap 创建可能失败"
        fi

        if [[ -L /swapfile ]]; then
            warn "检测到 /swapfile 为符号链接，跳过 Swap 配置"
        elif [ -f /swapfile ]; then
            warn "检测到已存在 /swapfile"
            SWAP_CUR_SIZE=$(du -h /swapfile 2>/dev/null | awk '{print $1}')
            echo -e "当前大小: ${SWAP_CUR_SIZE}"
            echo -e "${YELLOW}是否重新创建为 ${SWAP_SIZE_MB} MB？(y/n)${NC}"
            read -r -p "请选择: " RECREATE_SWAP || RECREATE_SWAP=""
            RECREATE_SWAP=${RECREATE_SWAP:-n}
            if [[ "$RECREATE_SWAP" != "y" && "$RECREATE_SWAP" != "Y" ]]; then
                log "保留现有 Swap"
                if grep -q '/swapfile' /proc/swaps 2>/dev/null; then
                    # 已激活时 swapon 会报 busy，直接视为可用，避免误报
                    SWAP_OK=1
                elif swapon /swapfile 2>/dev/null; then
                    SWAP_OK=1
                else
                    warn "现有 Swap 无法启用（容器环境可能不支持）"
                fi
            else
                # 用户已确认替换旧 Swap：旧文件无法复原，回滚时保留新文件是损失最小的终态，
                # 因此重建场景不加回滚项（仅全新创建才回滚，见下方分支）
                if grep -qE '^/swapfile[[:space:]]' /proc/swaps && ! swapoff /swapfile; then
                    error "无法停用现有 Swap，已保留原文件"
                fi
                rm -f /swapfile
                log "创建 ${SWAP_SIZE_MB} MB Swap 文件..."
                if create_swapfile "$SWAP_SIZE_MB"; then
                    setup_swapfile
                else
                    warn "Swap 文件创建失败（文件系统/容器可能不支持），跳过 Swap 继续部署"
                    rm -f /swapfile
                fi
                [ "$SWAP_OK" -eq 1 ] && log "${SWAP_SIZE_MB} MB Swap 创建成功"
            fi
        else
            log "创建 ${SWAP_SIZE_MB} MB Swap 文件..."
            SWAP_CREATED=1
            if create_swapfile "$SWAP_SIZE_MB"; then
                setup_swapfile
            else
                warn "Swap 文件创建失败（文件系统/容器可能不支持），跳过 Swap 继续部署"
                rm -f /swapfile
            fi
            [ "$SWAP_OK" -eq 1 ] && log "${SWAP_SIZE_MB} MB Swap 创建成功"
        fi

        TOTAL_SWAP_MB=$(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo)
        echo ""
        echo -e "${GREEN}内存配置完成:${NC}"
        echo -e "  物理内存: ${TOTAL_RAM_MB} MB"
        echo -e "  Swap 大小: ${TOTAL_SWAP_MB} MB"
        echo -e "  总可用: $((TOTAL_RAM_MB + TOTAL_SWAP_MB)) MB"
    else
        log "已跳过 Swap 配置"
    fi
fi

# ============================================
# 3. 环境检查与端口冲突检测
# ============================================
step "环境检查与端口冲突检测"

# 不按进程名终止服务。下载和安装依赖期间保持原服务在线。
XRAY_PREINSTALLED=0
XRAY_WAS_RUNNING=0
NGINX_WAS_RUNNING=0
is_service_active xray 2>/dev/null && XRAY_WAS_RUNNING=1
is_service_active nginx 2>/dev/null && NGINX_WAS_RUNNING=1
if command -v xray &>/dev/null || (( XRAY_WAS_RUNNING )) || [[ -e /usr/local/etc/xray/config.json ]]; then
    XRAY_PREINSTALLED=1
    warn "检测到已有 Xray，覆盖前将备份配置"
fi
NGINX_CONFIGS=(
    /etc/nginx/conf.d/proxy-sub.conf /etc/nginx/http.d/proxy-sub.conf
    /etc/nginx/sites-enabled/proxy-sub /etc/nginx/sites-enabled/proxy-sub-secure
    /etc/nginx/sites-available/proxy-sub /etc/nginx/sites-available/proxy-sub-secure
)
HAS_OLD_SUB=0
for conf in "${NGINX_CONFIGS[@]}"; do
    if [[ -f "$conf" ]]; then HAS_OLD_SUB=1; fi
done
if check_port "$SUB_PORT" && ! (( NGINX_WAS_RUNNING && HAS_OLD_SUB )); then
    error "订阅端口 $SUB_PORT 已被占用，请先处理端口冲突"
fi
check_proxy_ports() {
    local port
    for port in "${PROXY_PORTS[@]}"; do
        if check_port "$port"; then
            error "端口 $port 已被占用，请先处理端口冲突（不会终止其他服务）"
        fi
    done
}
# 已有 Xray 可能正在使用这些端口，延后至停服后检查。
if (( ! XRAY_WAS_RUNNING )); then check_proxy_ports; fi

# ============================================
# 4. 系统更新与依赖安装
# ============================================
step "系统更新与依赖安装"

# 无人值守模式默认不做全量系统升级，避免生产服务器因内核/依赖升级意外中断
if [ "$AUTO_YES" -eq 1 ]; then
    UPDATE_SYSTEM="n"
else
    echo -e "${CYAN}是否更新系统包？${NC}"
    echo -e "  ${GREEN}y${NC} - 更新（推荐首次部署）"
    echo -e "  ${GREEN}n${NC} - 跳过（已部署过的服务器）"
    # 区分"用户回车"（默认 y）和"EOF/非交互"（默认 n，安全起见不更新）
    if read -r -p "请选择 [y/n]: " UPDATE_SYSTEM; then
        UPDATE_SYSTEM=${UPDATE_SYSTEM:-y}  # 用户回车，默认 y
    else
        UPDATE_SYSTEM="n"  # EOF（非交互），默认 n 避免意外更新生产系统
        echo ""
        warn "非交互模式检测到，跳过系统更新"
    fi
fi

if [[ "$UPDATE_SYSTEM" == "y" || "$UPDATE_SYSTEM" == "Y" ]]; then
    log "更新系统包..."
    system_update "upgrade"
else
    log "跳过系统更新"
    system_update "refresh"
fi

log "安装依赖..."
# 部分包管理器安装 nginx 后会立即启动服务。
if (( ! NGINX_WAS_RUNNING )); then NGINX_TOUCHED=1; fi
if [[ "$PKG_MANAGER" =~ ^(dnf|yum)$ && "$DISTRO_ID" =~ ^(centos|rhel|almalinux|rocky|anolis|alinux|openeuler|euleros|virtuozzo|ol)$ ]]; then
    "$PKG_MANAGER" install -y -q epel-release 2>/dev/null || true
fi
ESSENTIALS=(curl unzip jq openssl nginx)
command -v cmp &>/dev/null || ESSENTIALS+=(diffutils)
OPTIONAL=(haveged)
install_packages "${ESSENTIALS[@]}"
# 可选包：安装失败不中断部署
for pkg in "${OPTIONAL[@]}"; do
    install_packages "$pkg" 2>/dev/null || warn "可选包 ${pkg} 安装失败，跳过（不影响核心功能）"
done

# ============================================
# 5. 网络内核优化
# ============================================
step "网络内核优化"

# 根据内存动态计算 tcp_mem（单位：页，1页=4KB）
# low=物理内存*25%, pressure=50%, high=75%
TCP_MEM_LOW=$(( TOTAL_RAM_MB * 256 / 4 ))
TCP_MEM_PRESSURE=$(( TOTAL_RAM_MB * 512 / 4 ))
TCP_MEM_HIGH=$(( TOTAL_RAM_MB * 768 / 4 ))

# 根据用户带宽智能计算 TCP 缓冲区和连接队列
# 公式：缓冲区 = 带宽(Mbps) × 1000000 / 8 × 0.1s(100ms RTT) = 带宽 × 12500 字节
if [ "$AUTO_YES" -eq 1 ]; then
    # 无人值守模式：使用默认参数（200Mbps 基准，4MB 缓冲区为预设默认值）
    BANDWIDTH_MBPS=200
    TCP_BUF_MAX=4194304
    QUEUE_SIZE=8192
    log "无人值守模式，使用默认网络参数（200Mbps 基准）"
else
    echo ""
    echo -e "${CYAN}请输入服务器带宽（用于智能计算 TCP 缓冲区）：${NC}"
    echo -e "  常见值: ${GREEN}100${NC}(百兆) / ${GREEN}200${NC} / ${GREEN}500${NC} / ${GREEN}1000${NC}(千兆)"
    read -r -p "带宽 [Mbps，默认 200]: " BANDWIDTH_MBPS || BANDWIDTH_MBPS=""
    BANDWIDTH_MBPS=${BANDWIDTH_MBPS:-200}
    if ! [[ "$BANDWIDTH_MBPS" =~ ^[0-9]+$ ]]; then
        warn "输入无效，使用默认 200 Mbps"
        BANDWIDTH_MBPS=200
    fi
    [ "$BANDWIDTH_MBPS" -lt 10 ] && BANDWIDTH_MBPS=10
    [ "$BANDWIDTH_MBPS" -gt 10000 ] && BANDWIDTH_MBPS=10000

    # 缓冲区 = 带宽 × 12500 字节（100ms RTT），上限 64MB，下限 1MB
    TCP_BUF_MAX=$(( BANDWIDTH_MBPS * 12500 ))
    [ "$TCP_BUF_MAX" -gt 67108864 ] && TCP_BUF_MAX=67108864
    [ "$TCP_BUF_MAX" -lt 1048576 ] && TCP_BUF_MAX=1048576

    # 连接队列随带宽缩放
    if [ "$BANDWIDTH_MBPS" -le 200 ]; then
        QUEUE_SIZE=8192
    elif [ "$BANDWIDTH_MBPS" -le 1000 ]; then
        QUEUE_SIZE=16384
    else
        QUEUE_SIZE=32768
    fi

    TCP_BUF_MB=$(( TCP_BUF_MAX / 1048576 ))
    log "带宽: ${BANDWIDTH_MBPS} Mbps → TCP 缓冲区: ${TCP_BUF_MB} MB, 连接队列: ${QUEUE_SIZE}"
fi

prepare_files /etc/sysctl.d/99-proxy-optimized.conf
SYSCTL_CHANGED=1

cat > /etc/sysctl.d/99-proxy-optimized.conf << 'SYSCTL'
# ============================================
# 网络内核优化 (适配 __BANDWIDTH__Mbps 带宽, 100ms RTT)
# ============================================

# --- BBR 拥塞控制 ---
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr

# --- TCP 缓冲区 (根据带宽智能计算) ---
net.core.rmem_default=262144
net.core.wmem_default=262144
net.core.rmem_max=__TCP_BUF_MAX__
net.core.wmem_max=__TCP_BUF_MAX__
net.ipv4.tcp_rmem=4096 87380 __TCP_BUF_MAX__
net.ipv4.tcp_wmem=4096 65536 __TCP_BUF_MAX__
net.ipv4.tcp_mem=__TCP_MEM_DYNAMIC__

# --- TCP Fast Open ---
net.ipv4.tcp_fastopen=3

# --- MTU 探测 ---
net.ipv4.tcp_mtu_probing=1

# --- 低延迟 ---
net.ipv4.tcp_notsent_lowat=16384

# --- 连接复用 ---
net.ipv4.tcp_tw_reuse=1
net.ipv4.tcp_fin_timeout=15
net.ipv4.tcp_max_tw_buckets=5000

# --- Keepalive (代理场景缩短到 5 分钟) ---
net.ipv4.tcp_keepalive_time=300
net.ipv4.tcp_keepalive_intvl=15
net.ipv4.tcp_keepalive_probes=5

# --- 窗口优化 ---
net.ipv4.tcp_window_scaling=1
net.ipv4.tcp_timestamps=1
net.ipv4.tcp_sack=1
net.ipv4.tcp_dsack=1

# --- 连接队列 (随带宽缩放) ---
net.core.netdev_max_backlog=__QUEUE_SIZE__
net.core.somaxconn=__QUEUE_SIZE__
net.ipv4.tcp_max_orphans=__QUEUE_SIZE__
net.ipv4.tcp_max_syn_backlog=__QUEUE_SIZE__

# --- SYN flood 防护 ---
net.ipv4.tcp_syncookies=1

# --- 本地端口范围扩大 ---
net.ipv4.ip_local_port_range=1024 65535

# --- 禁用空闲后慢启动 ---
net.ipv4.tcp_slow_start_after_idle=0

# --- 文件描述符上限 ---
fs.file-max=1048576

# --- 安全加固 ---
# 注意: rp_filter=1 为严格反向路径校验。单网卡 VPS 保持默认即可；
#       多网卡/策略路由(非对称回程)环境可能导致断网，此类拓扑请改为 0 或 2(松散模式)
net.ipv4.conf.all.rp_filter=1
net.ipv4.conf.default.rp_filter=1
net.ipv4.conf.all.accept_redirects=0
net.ipv4.conf.default.accept_redirects=0
net.ipv4.conf.all.send_redirects=0
net.ipv4.conf.default.send_redirects=0
net.ipv4.conf.all.accept_source_route=0
net.ipv4.conf.default.accept_source_route=0
net.ipv4.icmp_echo_ignore_broadcasts=1
net.ipv4.icmp_ignore_bogus_error_responses=1

# --- UDP 缓冲区（复用 net.core.rmem_max/wmem_max，代理 UDP 中继/QUIC 时减少丢包）---

# --- Swap 优化 ---
vm.swappiness=10
vm.vfs_cache_pressure=50
SYSCTL

# 替换动态计算值
sed -i "s/__TCP_MEM_DYNAMIC__/${TCP_MEM_LOW} ${TCP_MEM_PRESSURE} ${TCP_MEM_HIGH}/" /etc/sysctl.d/99-proxy-optimized.conf
sed -i "s/__TCP_BUF_MAX__/${TCP_BUF_MAX}/g" /etc/sysctl.d/99-proxy-optimized.conf
sed -i "s/__QUEUE_SIZE__/${QUEUE_SIZE}/g" /etc/sysctl.d/99-proxy-optimized.conf
sed -i "s/__BANDWIDTH__/${BANDWIDTH_MBPS}/g" /etc/sysctl.d/99-proxy-optimized.conf

# fs.file-max 仅在当前值更小时才写入，避免在大内存机器上把已有的更高系统默认值调低
CUR_FILE_MAX=$(sysctl -n fs.file-max 2>/dev/null || echo 0)
if [[ "$CUR_FILE_MAX" =~ ^[0-9]+$ ]] && [ "$CUR_FILE_MAX" -ge 1048576 ]; then
    sed -i '/^fs.file-max=/d' /etc/sysctl.d/99-proxy-optimized.conf
fi

if ! sysctl --system >/dev/null 2>&1; then
    warn "部分 sysctl 参数应用失败（可手动执行 sysctl --system 查看详情，不影响部署）"
fi

# 验证 BBR 是否生效（内核 < 4.9 或 OpenVZ 可能不支持）
if ! sysctl net.ipv4.tcp_congestion_control 2>/dev/null | grep -q bbr; then
    warn "BBR 未生效（内核可能 < 4.9 或为 OpenVZ 容器），网络优化效果受限"
fi

# 配置文件描述符限制（注意：仅对 PAM 登录会话生效，systemd 服务通过 override 配置）
log "配置文件描述符限制..."
mkdir -p /etc/security/limits.d
prepare_files /etc/security/limits.d/99-proxy.conf
cat > /etc/security/limits.d/99-proxy.conf << 'LIMITS'
# 代理服务器文件描述符限制 (1G内存适配)
# 注意: systemd 服务的限制通过 /etc/systemd/system/*.service.d/limits.conf 配置
* soft nofile 131072
* hard nofile 131072
root soft nofile 131072
root hard nofile 131072
* soft nproc 32768
* hard nproc 32768
root soft nproc 32768
root hard nproc 32768
LIMITS

log "网络优化完成"

# ============================================
# 6. 安装 Xray-core
# ============================================
step "安装 Xray-core"
XRAY_INSTALLER_TMP="$WORK_DIR/install-release.sh"
if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 120 \
        "$XRAY_INSTALL_URL" -o "$XRAY_INSTALLER_TMP" || [[ ! -s "$XRAY_INSTALLER_TMP" ]]; then
    error "无法下载 Xray 安装脚本，请检查网络连接（GitHub: ${XRAY_INSTALL_URL}）"
fi
bash -n "$XRAY_INSTALLER_TMP" || error "Xray 安装脚本不完整"

# 官方安装器也可能写 config.json，须在调用前备份。旧服务只通过服务管理器停止。
[[ ! -L /usr/local/etc/xray/config.json ]] || error "拒绝覆盖符号链接 config.json"
save_files /usr/local/etc/xray/config.json
XRAY_TOUCHED=1
if (( XRAY_WAS_RUNNING )); then
    service_manage stop xray || error "原 Xray 服务无法停止"
fi
check_proxy_ports
if ! bash "$XRAY_INSTALLER_TMP" install --version "$XRAY_VERSION"; then
    warn "指定版本 ${XRAY_VERSION} 安装失败，回退到最新版本..."
    bash "$XRAY_INSTALLER_TMP" install || error "Xray 安装失败，请检查网络或手动安装"
fi
if (( ! XRAY_PREINSTALLED )); then XRAY_FRESH_INSTALL=1; fi
command -v xray &>/dev/null || error "Xray 安装失败，请检查网络或手动安装"
log "已安装: $(xray version 2>/dev/null | head -1)"

# 官方脚本可能自动启动服务，生成配置前先停止。
if is_service_active xray; then
    service_manage stop xray || error "无法停止 Xray 服务"
fi

# ============================================
# 7. 生成配置参数
# ============================================
step "生成配置参数"
UUID=$(xray uuid 2>/dev/null || true)
# 兜底：内核随机源 / openssl 生成 UUID
if [ -z "$UUID" ]; then
    UUID=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || true)
fi
if [ -z "$UUID" ]; then
    UUID=$(openssl rand -hex 16 2>/dev/null | sed 's/\(.\{8\}\)\(.\{4\}\)\(.\{4\}\)\(.\{4\}\)\(.\{12\}\)/\1-\2-\3-\4-\5/' || true)
fi
[ -z "$UUID" ] && error "UUID 生成失败，请检查 xray 是否正确安装"

# 生成 X25519 密钥对（兼容多种 Xray 版本输出格式）
PRIVATE_KEY=""
PUBLIC_KEY=""
KEYS=$(xray x25519 2>&1 || true)

# 明确匹配字段名。新版可能使用 Password 或 Password (PublicKey)，不可把第一个
# Base64 串当作公钥（它通常是私钥），也不要把原始命令输出写入日志。
valid_key_pair() {
    [[ "$PRIVATE_KEY" =~ ^[A-Za-z0-9_-]{43}$ && "$PUBLIC_KEY" =~ ^[A-Za-z0-9_-]{43}$ && "$PRIVATE_KEY" != "$PUBLIC_KEY" ]]
}

if [[ "$KEYS" == *'"privateKey"'* ]]; then
    PRIVATE_KEY=$(jq -r '.privateKey // empty' <<< "$KEYS" 2>/dev/null || true)
    PUBLIC_KEY=$(jq -r '.publicKey // .password // empty' <<< "$KEYS" 2>/dev/null || true)
else
    while IFS=: read -r label value; do
        label=${label//[[:space:]]/}
        value=${value//[[:space:]]/}
        case "${label,,}" in
            privatekey|私钥) PRIVATE_KEY="$value" ;;
            publickey|password|password\(publickey\)|公钥) PUBLIC_KEY="$value" ;;
        esac
    done <<< "$KEYS"
fi
if ! valid_key_pair; then
    # 旧版无标签时只接受严格的两行密钥，拒绝从错误信息中猜测字段。
    mapfile -t raw_keys <<< "$KEYS"
    if (( ${#raw_keys[@]} == 2 )); then
        PRIVATE_KEY="${raw_keys[0]}"
        PUBLIC_KEY="${raw_keys[1]}"
    fi
fi
if ! valid_key_pair; then
    warn "无法识别 xray x25519 输出，尝试 OpenSSL"
    # RFC 8410 的 DER 编码末尾为 32 字节密钥，转换为无填充 base64url。
    openssl genpkey -algorithm x25519 -outform DER -out "$WORK_DIR/key.der" 2>/dev/null \
        || error "X25519 密钥生成失败，请检查 Xray 和 OpenSSL 版本"
    PRIVATE_KEY=$(tail -c 32 "$WORK_DIR/key.der" | base64 | tr -d '\n=' | tr '+/' '-_')
    PUBLIC_KEY=$(openssl pkey -pubout -inform DER -in "$WORK_DIR/key.der" -outform DER 2>/dev/null \
        | tail -c 32 | base64 | tr -d '\n=' | tr '+/' '-_')
fi
valid_key_pair || error "无效的 X25519 密钥对"

SHORT_ID=$(openssl rand -hex 8 2>/dev/null || true)
[ -z "$SHORT_ID" ] && error "Short ID 生成失败"

# 订阅路径
# 根因修复：原写法 tr -dc ... < /dev/urandom | head -c 16 中，head 取满 16 字节后退出并
# 关闭管道，tr 继续写入收到 SIGPIPE(141)；在 set -e + pipefail 下该赋值失败会让脚本
# 无任何报错静默退出并触发回滚。改用 openssl 定长输出，无管道截断问题；失败时回退到内核 UUID。
SUB_PATH=$(openssl rand -hex 8 2>/dev/null || true)
[ -z "$SUB_PATH" ] && SUB_PATH=$(tr -dc 'a-f0-9' < /proc/sys/kernel/random/uuid 2>/dev/null | head -c 16 || true)
[ -z "$SUB_PATH" ] && error "订阅路径生成失败"

# 询问是否自定义订阅显示名称（客户端导入后显示的名称，来自 Content-Disposition filename）
# 无人值守模式跳过，使用默认值 clash.yaml / nodes.txt
SUB_DISPLAY_NAME=""
if [ "$AUTO_YES" -eq 0 ]; then
    echo ""
    echo -e "${YELLOW}是否自定义订阅显示名称？${NC}"
    echo -e "  ${GREEN}y${NC} - 自定义（客户端导入后显示该名称，如 MyProxy）"
    echo -e "  ${GREEN}n${NC} - 使用默认（clash.yaml / nodes.txt）"
    read -r -p "请选择 [y/n]: " CUSTOM_NAME_CHOICE || CUSTOM_NAME_CHOICE=""
    CUSTOM_NAME_CHOICE=${CUSTOM_NAME_CHOICE:-n}

    if [[ "$CUSTOM_NAME_CHOICE" == "y" || "$CUSTOM_NAME_CHOICE" == "Y" ]]; then
        while true; do
            echo -e "${YELLOW}请输入订阅显示名称（纯英文/数字/连字符/下划线，2-32 字符，无需扩展名）:${NC}"
            read -r -p "订阅名称: " SUB_NAME_INPUT || { warn "输入中断，使用默认订阅文件名"; break; }
            # 校验：只允许 a-zA-Z0-9_-，长度 2-32
            if [ -n "$SUB_NAME_INPUT" ] && \
               echo "$SUB_NAME_INPUT" | grep -qE '^[a-zA-Z0-9_][a-zA-Z0-9_-]{1,31}$'; then
                SUB_DISPLAY_NAME="$SUB_NAME_INPUT"
                log "订阅显示名称已设置为: ${SUB_DISPLAY_NAME}"
                break
            else
                warn "输入无效，请使用纯英文/数字/连字符/下划线，2-32 字符，不以连字符开头"
            fi
        done
    fi
fi

# ============================================
# Reality 伪装目标(dest)预检：必须支持 TLS1.3 + h2(ALPN) + X25519
# 不可用的域名直接剔除；全部失败时从备用池自动替补；
# 仍失败则恢复默认并告警（可能是服务器出网受限，客户端侧未必不可用），不阻断部署
# ============================================
check_reality_dest() {
    local domain="$1" out
    # 调用方已确保 timeout 可用（六大发行版家族标配，Alpine 由 BusyBox 提供）。
    # 单次连接同时验证 TLS1.3 + h2 + X25519，减少对目标服务器的请求
    out=$(timeout 12 openssl s_client -connect "${domain}:443" -servername "${domain}" -tls1_3 -alpn h2 -curves X25519 </dev/null 2>/dev/null || true)
    echo "$out" | grep -q "ALPN protocol: h2" && \
    echo "$out" | grep -q "TLSv1.3" && \
    # OpenSSL 1.1.1 输出 "Server Temp Key: X25519"，3.x 输出 "Server Temp Key: ECDH, X25519, ..."
    echo "$out" | grep -q "X25519"
}

log "预检 Reality 伪装目标 (TLS1.3 + h2 + X25519)..."
# 记录主条目原始 Reality 端口：兜底替换域名时必须沿用该端口而非写死 443，
# 否则用户自定义端口会被静默丢弃，且替换后的端口从未经过第 3 步的冲突检测
REALITY_PORT_PRIMARY="$(cut -d'|' -f2 <<<"${REALITY_CDNS[0]:-}|443|")"
case "${REALITY_PORT_PRIMARY}" in ''|*[!0-9]*) REALITY_PORT_PRIMARY=443 ;; esac
OK_CDNS=()
if command -v timeout &>/dev/null; then
    for entry in "${REALITY_CDNS[@]}"; do
        _d="${entry%%|*}"
        if check_reality_dest "$_d"; then
            log "  ${_d}: 可用"
            OK_CDNS+=("$entry")
        else
            warn "  ${_d}: 不可用，已剔除（不支持 h2/TLS1.3/X25519 或无法访问）"
        fi
    done
else
    # 预检属咨询性步骤（全失败也继续部署），缺 timeout 时跳过比引入后台 killer 进程更稳，
    # 也避免无超时的 openssl s_client 对不可达目标无限挂起
    warn "缺少 timeout 命令，跳过伪装目标预检（不影响部署继续）"
fi
REALITY_CDNS=("${OK_CDNS[@]}")

if [ ${#REALITY_CDNS[@]} -eq 0 ] && command -v timeout &>/dev/null; then
    for fb in "${DEST_FALLBACKS[@]}"; do
        _fb_d="${fb%%|*}"; _fb_t="${fb##*|}"
        if check_reality_dest "$_fb_d"; then
            warn "主伪装目标不可用，自动替换为: ${_fb_d}:${REALITY_PORT_PRIMARY}"
            REALITY_CDNS=("${_fb_d}|${REALITY_PORT_PRIMARY}|${_fb_t}")
            break
        fi
    done
fi
if [ ${#REALITY_CDNS[@]} -eq 0 ]; then
    warn "所有伪装目标均不可用（可能是服务器出网受限），继续部署，但 Reality 节点可能无法握手"
    _fb_d="${DEST_FALLBACKS[0]%%|*}"; _fb_t="${DEST_FALLBACKS[0]##*|}"
    REALITY_CDNS=("${_fb_d}|${REALITY_PORT_PRIMARY}|${_fb_t}")
fi
rebuild_derived_vars

# 伪装域名池 REALITY_CDNS 与端口列表 PROXY_PORTS 已在脚本头部统一定义（预检后已重建）
log "UUID: ${UUID}"
log "公钥: ${PUBLIC_KEY}"
log "伪装 CDN: ${#REALITY_CDNS[@]} 个域名 x 3 种网络类型 = $(( ${#REALITY_CDNS[@]} * 3 )) 个节点"

# ============================================
# 8. 生成 Xray 配置
# ============================================
step "生成 Xray 配置"
mkdir -p /usr/local/etc/xray

# 检测 Xray 服务运行用户（用于后续证书权限设置）
XRAY_USER="root"
XRAY_GROUP="root"
XRAY_USER_ORIG="root"
if command -v systemctl &>/dev/null; then
    for svc_file in /etc/systemd/system/xray.service /usr/lib/systemd/system/xray.service /lib/systemd/system/xray.service; do
        if [ -f "$svc_file" ]; then
            # 官方 xray.service 只有 User= 没有 Group= 行，grep 无匹配返回 1 会在
            # set -e + pipefail 下静默杀死脚本，必须 || true 兜底
            SVC_USER=$(grep -E '^User=' "$svc_file" 2>/dev/null | head -1 | cut -d= -f2 || true)
            SVC_GROUP=$(grep -E '^Group=' "$svc_file" 2>/dev/null | head -1 | cut -d= -f2 || true)
            [ -n "$SVC_USER" ] && XRAY_USER="$SVC_USER"
            [ -n "$SVC_GROUP" ] && XRAY_GROUP="$SVC_GROUP"
            break
        fi
    done
fi
# 验证用户存在，否则回退 root
if ! id "$XRAY_USER" &>/dev/null; then
    XRAY_USER="root"
    XRAY_GROUP="root"
fi
# 如果没有组，取用户的主组
if [ "$XRAY_USER" != "root" ] && [ -z "$SVC_GROUP" ]; then
    XRAY_GROUP=$(id -gn "$XRAY_USER" 2>/dev/null || echo "$XRAY_USER")
fi
XRAY_USER_ORIG="$XRAY_USER"
log "Xray 运行用户: ${XRAY_USER}:${XRAY_GROUP}"

# ============================================
# 循环生成 Reality 入站：每个伪装 CDN 独立端口 + 独立 dest
# dest 与 serverNames 一致，探测时返回对应 CDN 的真实证书
# ============================================
INBOUND_BLOCKS=()
ALL_INBOUND_TAGS=()
for entry in "${REALITY_CDNS[@]}"; do
    CDN_DOMAIN="${entry%%|*}"
    CDN_REST="${entry#*|}"
    CDN_PORT="${CDN_REST%%|*}"
    CDN_TAG="${CDN_REST#*|}"
    ALL_INBOUND_TAGS+=("reality-${CDN_TAG}")

    INBOUND_BLOCKS+=("$(cat <<INBOUND
        {
            "listen": "0.0.0.0",
            "port": ${CDN_PORT},
            "protocol": "vless",
            "settings": {
                "clients": [
                    {
                        "id": "${UUID}",
                        "flow": "xtls-rprx-vision"
                    }
                ],
                "decryption": "none"
            },
            "streamSettings": {
                "network": "tcp",
                "security": "reality",
                "realitySettings": {
                    "show": false,
                    "dest": "${CDN_DOMAIN}:443",
                    "xver": 0,
                    "serverNames": [
                        "${CDN_DOMAIN}"
                    ],
                    "privateKey": "${PRIVATE_KEY}",
                    "shortIds": [
                        "${SHORT_ID}"
                    ]
                },
                "tcpSettings": {
                    "header": {
                        "type": "none"
                    }
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": [
                    "http",
                    "tls",
                    "quic"
                ],
                "routeOnly": true
            },
            "tag": "reality-${CDN_TAG}"
        }
INBOUND
)")
done
# 用逗号连接各入站 JSON 块（去掉最后一个块尾部的逗号）
REALITY_INBOUNDS=$(printf "%s,\n" "${INBOUND_BLOCKS[@]}" | sed '$ s/,$//')
ALL_INBOUND_TAGS+=("vless-tls" "vless-xhttp")

# 路由规则标签列表（JSON 数组格式）
ROUTING_TAGS_JSON=""
for tag in "${ALL_INBOUND_TAGS[@]}"; do
    ROUTING_TAGS_JSON+="\"${tag}\", "
done
ROUTING_TAGS_JSON="${ROUTING_TAGS_JSON%, }"

# XHTTP+Reality 入站：serverNames 覆盖全部伪装域名，dest 用首个域名做反代落地
XHTTP_SERVER_NAMES=""
for entry in "${REALITY_CDNS[@]}"; do
    XHTTP_SERVER_NAMES+="\"${entry%%|*}\", "
done
XHTTP_SERVER_NAMES="${XHTTP_SERVER_NAMES%, }"
XHTTP_DEST_DOMAIN="${REALITY_CDNS[0]%%|*}"

rm -f /usr/local/etc/xray/config.json
(umask 077; : > /usr/local/etc/xray/config.json)
cat > /usr/local/etc/xray/config.json << EOF
{
    "log": {
        "loglevel": "warning"
    },
    "dns": {
        "servers": [
            "https://1.1.1.1/dns-query",
            "https://dns.google/dns-query"
        ],
        "queryStrategy": "UseIPv4"
    },
    "inbounds": [
${REALITY_INBOUNDS},
        {
            "listen": "0.0.0.0",
            "port": 8443,
            "protocol": "vless",
            "settings": {
                "clients": [
                    {
                        "id": "${UUID}",
                        "flow": "xtls-rprx-vision"
                    }
                ],
                "decryption": "none"
            },
            "streamSettings": {
                "network": "tcp",
                "security": "tls",
                "tlsSettings": {
                    "certificates": [
                        {
                            "certificateFile": "/etc/xray/server.crt",
                            "keyFile": "/etc/xray/server.key"
                        }
                    ]
                },
                "tcpSettings": {
                    "header": {
                        "type": "none"
                    }
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": [
                    "http",
                    "tls",
                    "quic"
                ],
                "routeOnly": true
            },
            "tag": "vless-tls"
        },
        {
            "listen": "0.0.0.0",
            "port": 8880,
            "protocol": "vless",
            "settings": {
                "clients": [
                    {
                        "id": "${UUID}"
                    }
                ],
                "decryption": "none"
            },
            "streamSettings": {
                "network": "xhttp",
                "security": "reality",
                "realitySettings": {
                    "show": false,
                    "dest": "${XHTTP_DEST_DOMAIN}:443",
                    "xver": 0,
                    "serverNames": [
                        ${XHTTP_SERVER_NAMES}
                    ],
                    "privateKey": "${PRIVATE_KEY}",
                    "shortIds": [
                        "${SHORT_ID}"
                    ]
                },
                "xhttpSettings": {
                    "path": "/xhttp",
                    "mode": "packet-up"
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": [
                    "http",
                    "tls",
                    "quic"
                ],
                "routeOnly": true
            },
            "tag": "vless-xhttp"
        }
    ],
    "outbounds": [
        {
            "protocol": "freedom",
            "settings": {
                "domainStrategy": "UseIPv4"
            },
            "tag": "direct"
        },
        {
            "protocol": "blackhole",
            "tag": "block"
        }
    ],
    "routing": {
        "rules": [
            {
                "type": "field",
                "inboundTag": [${ROUTING_TAGS_JSON}],
                "outboundTag": "direct"
            }
        ]
    }
}
EOF
# config.json 含 UUID 与 privateKey，禁止其他本地用户读取（同时保持 xray 运行用户可读）
if [ "$XRAY_USER" != "root" ]; then
    chown "$XRAY_USER:$XRAY_GROUP" /usr/local/etc/xray/config.json 2>/dev/null || true
    chmod 640 /usr/local/etc/xray/config.json
else
    chmod 600 /usr/local/etc/xray/config.json
fi

# JSON 合法性即时校验；语义预检（xray run -test）移到证书生成之后，
# 因为 test 会真实加载 TLS 入站引用的 /etc/xray/server.crt
jq empty /usr/local/etc/xray/config.json 2>/dev/null || error "config.json 不是合法 JSON"

# ============================================
# 9. 生成自签名证书
# ============================================
step "生成自签名证书"
[[ ! -L /etc/xray ]] || error "拒绝覆盖证书目录符号链接"
mkdir -p /etc/xray
CERT_DIR_MODE=$(stat -c '%a' /etc/xray)
CERT_DIR_OWNER=$(stat -c '%u:%g' /etc/xray)
prepare_files /etc/xray/server.crt /etc/xray/server.key
# 证书 SAN 覆盖所有伪装域名，TLS/XHTTP 节点任意 SNI 均匹配
# CN 和 SAN 首项动态取首个伪装域名，避免残留旧版硬编码
CERT_CN="${REALITY_CDNS[0]%%|*}"
SAN_LIST=""
for entry in "${REALITY_CDNS[@]}"; do
    [ -n "$SAN_LIST" ] && SAN_LIST+=","
    SAN_LIST+="DNS:${entry%%|*}"
done

openssl ecparam -genkey -name prime256v1 -out /etc/xray/server.key 2>/dev/null || error "私钥生成失败"
if ! openssl req -new -x509 -days 3650 -key /etc/xray/server.key \
    -out /etc/xray/server.crt \
    -subj "/CN=${CERT_CN}" \
    -addext "subjectAltName=${SAN_LIST}" 2>/dev/null; then
    # 旧版 OpenSSL (<1.1.1) 不支持 -addext，回退为无 SAN 证书（客户端 skip-cert-verify 不受影响）
    warn "当前 OpenSSL 不支持 -addext，回退为无 SAN 证书"
    openssl req -new -x509 -days 3650 -key /etc/xray/server.key \
        -out /etc/xray/server.crt \
        -subj "/CN=${CERT_CN}" 2>/dev/null || error "证书生成失败"
fi

# 安全设置证书权限
# 公钥可读
chmod 644 /etc/xray/server.crt
# 私钥：根据 xray 运行用户设置权限，避免 644 导致任意用户可读私钥
if [ "$XRAY_USER" = "root" ]; then
    chmod 600 /etc/xray/server.key
else
    if chown "root:$XRAY_GROUP" /etc/xray /etc/xray/server.key /etc/xray/server.crt 2>/dev/null; then
        chmod 750 /etc/xray
        chmod 640 /etc/xray/server.key
    else
        warn "无法设置证书属主为 root:${XRAY_GROUP}，回退为 root:root 600"
        warn "（若 Xray 启动失败，服务启动阶段会自动重试权限修复）"
        XRAY_USER="root"
        XRAY_GROUP="root"
        chmod 600 /etc/xray/server.key
    fi
fi

# 配置语义预检放在证书生成之后：xray run -test 会真实加载 TLS 入站引用的证书文件
XRAY_TEST_LOG="$WORK_DIR/xray-test.log"
if ! xray run -test -config /usr/local/etc/xray/config.json >"$XRAY_TEST_LOG" 2>&1; then
    cat "$XRAY_TEST_LOG"
    rm -f "$XRAY_TEST_LOG"
    error "Xray 配置预检失败，已中止（详见上方输出）"
fi
rm -f "$XRAY_TEST_LOG"
log "Xray 配置预检通过"

# ============================================
# 10. 生成 Clash 订阅配置
# ============================================
step "生成 Clash 订阅配置"

# 订阅不能放在其他站点的文档根目录。仅 Nginx 工作进程组可读两个 HTTP 响应文件。
[[ ! -L /var/lib/xray-proxy && ! -L "$WEB_ROOT" ]] || error "订阅目录不能是符号链接"
(umask 022; mkdir -p "$WEB_ROOT")
# user 指令可指定额外的组，省略时使用该用户的主组。
read -r NGINX_USER NGINX_GROUP < <(
    awk -F '[[:space:];]+' '/^[[:space:]]*user[[:space:]]/ { sub(/^[[:space:]]+/, ""); print $2, $3; exit }' /etc/nginx/nginx.conf
) || true
if [[ -z "$NGINX_USER" ]]; then
    NGINX_USER=$(nginx -V 2>&1 | sed -n 's/.*--user=\([^ ]*\).*/\1/p')
fi
NGINX_GROUP=${NGINX_GROUP:-$(id -gn "${NGINX_USER:-nobody}")}
prepare_files "$WEB_ROOT/clash.yaml" "$WEB_ROOT/nodes.txt" "$WEB_ROOT/nodes_base64.txt"
(umask 077; touch "$WEB_ROOT/clash.yaml" "$WEB_ROOT/nodes.txt" "$WEB_ROOT/nodes_base64.txt")

# 确定 Nginx 配置目录（Alpine 的 nginx 只 include /etc/nginx/http.d/，其余主流发行版为 conf.d/）
NGINX_CONF_DIR="/etc/nginx/conf.d"
if [ -d /etc/nginx/http.d ]; then
    NGINX_CONF_DIR="/etc/nginx/http.d"
fi

build_clash_nodes
render_clash > "$WEB_ROOT/clash.yaml"

# ============================================
# 生成 VLESS 通用订阅（nodes.txt）
# 兼容旧版 v2rayN/v2rayNG/Shadowrocket 等不支持 Clash Meta YAML 的客户端
# 格式: 每行一个 vless:// 链接，用 base64 编码整文件后可被客户端作为"通用订阅"导入
# ============================================
VLESS_LINKS=""
for entry in "${REALITY_CDNS[@]}"; do
    CDN_DOMAIN="${entry%%|*}"
    CDN_REST="${entry#*|}"
    CDN_PORT="${CDN_REST%%|*}"
    CDN_TAG="${CDN_REST#*|}"

    # Reality 节点（Vision + Reality）
    # vless://uuid@server:port?type=tcp&security=reality&pbk=xxx&sid=xxx&sni=xxx&fp=chrome&flow=xtls-rprx-vision#name
    VLESS_LINKS+="vless://${UUID}@${SERVER_IP}:${CDN_PORT}?type=tcp&security=reality&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&sni=${CDN_DOMAIN}&fp=chrome&flow=xtls-rprx-vision#Reality-${CDN_TAG}"$'\n'

    # TLS 节点（Vision + 自签 TLS，需客户端 skip-cert-verify）
    # vless://uuid@server:8443?type=tcp&security=tls&sni=xxx&fp=chrome&allowInsecure=1&flow=xtls-rprx-vision#name
    VLESS_LINKS+="vless://${UUID}@${SERVER_IP}:8443?type=tcp&security=tls&sni=${CDN_DOMAIN}&fp=chrome&allowInsecure=1&flow=xtls-rprx-vision#TLS-${CDN_TAG}"$'\n'

    # XHTTP 节点（XHTTP + Reality）
    # vless://uuid@server:8880?type=xhttp&security=reality&path=/xhttp&host=xxx&pbk=xxx&sid=xxx&sni=xxx&fp=chrome#name
    VLESS_LINKS+="vless://${UUID}@${SERVER_IP}:8880?type=xhttp&security=reality&path=%2Fxhttp&host=${CDN_DOMAIN}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&sni=${CDN_DOMAIN}&fp=chrome#XHTTP-${CDN_TAG}"$'\n'
done

# 写入原始 vless:// 链接文件（每行一个，部分客户端直接支持）
printf '%s' "$VLESS_LINKS" > "$WEB_ROOT/nodes.txt"
# GNU 与 BusyBox 的默认换行宽度不同，统一去掉换行。
base64 < "$WEB_ROOT/nodes.txt" | tr -d '\n' > "$WEB_ROOT/nodes_base64.txt"
chgrp "$NGINX_GROUP" "$WEB_ROOT/clash.yaml" "$WEB_ROOT/nodes_base64.txt"
chmod 640 "$WEB_ROOT/clash.yaml" "$WEB_ROOT/nodes_base64.txt"
log "VLESS 通用订阅已生成: ${WEB_ROOT}/nodes.txt"

# ============================================
# 11. 配置 Nginx 订阅端点
# ============================================
step "配置 Nginx 订阅端点"

NGINX_CONF="$NGINX_CONF_DIR/proxy-sub.conf"

# 防御性创建目录：部分发行版（如极简 Alpine）的 nginx 包不一定预创建 conf.d
mkdir -p "$NGINX_CONF_DIR"

# 仅替换订阅配置，不移动默认站点，不删除用户的悬空链接。
# 兼容旧版禁用的默认站点，重复安装时保留原有卸载标记。
NGINX_DEFAULT_SYMLINK=0
LEGACY_VHOSTS=0
if [[ -f /etc/proxy-manager.env ]]; then
    grep -qx 'NGINX_DEFAULT_SYMLINK="1"' /etc/proxy-manager.env && NGINX_DEFAULT_SYMLINK=1
    if grep -qxE 'LEGACY_VHOSTS="1"|WEB_ROOT="(/usr/share/nginx/html|/var/www/html)"' /etc/proxy-manager.env; then
        LEGACY_VHOSTS=1
    fi
fi
save_files "${NGINX_CONFIGS[@]}"
rm -f -- "${NGINX_CONFIGS[@]}"

# 旧版使用公共目录。仅清理旧 env 指定目录中包含原节点 UUID 的文件，失败时一并恢复。
cleanup_legacy_subscriptions() {
    local root path uuid
    [[ -f /etc/proxy-manager.env && -f "$WORK_DIR/backup/usr/local/etc/xray/config.json" ]] || return 0
    root=$(sed -n 's/^WEB_ROOT="\([^"]*\)"$/\1/p' /etc/proxy-manager.env)
    [[ "$root" == /usr/share/nginx/html || "$root" == /var/www/html ]] || return 0
    uuid=$(jq -r '.inbounds[0].settings.clients[0].id // empty' \
        "$WORK_DIR/backup/usr/local/etc/xray/config.json" 2>/dev/null) || return 0
    [[ "$uuid" =~ ^[A-Fa-f0-9-]{36}$ ]] || return 0
    for path in "$root/clash.yaml" "$root/nodes.txt" "$root/nodes_base64.txt"; do
        [[ -f "$path" && ! -L "$path" ]] || continue
        if [[ "$path" == */nodes_base64.txt ]]; then
            base64 -d < "$path" 2>/dev/null | grep -F -- "$uuid" >/dev/null || continue
        else
            grep -Fq -- "$uuid" "$path" || continue
        fi
        prepare_files "$path"
    done
}
cleanup_legacy_subscriptions

# 订阅显示名称：自定义则用纯名称（不带扩展名，客户端按 Content-Type/内容识别格式），
# 否则用默认文件名（带扩展名，兼容性最佳）
if [ -n "$SUB_DISPLAY_NAME" ]; then
    CLASH_SUB_FILENAME="${SUB_DISPLAY_NAME}"
    VLESS_SUB_FILENAME="${SUB_DISPLAY_NAME}"
else
    CLASH_SUB_FILENAME="clash.yaml"
    VLESS_SUB_FILENAME="nodes.txt"
fi

# 订阅端点限速（limit_req 是 nginx 默认编译模块，`nginx -V` 的 configure 参数里不会列出，
# 无法用 grep 检测；改写入临时配置后用 nginx -t 实测，避免在未编译该模块的自定义构建上
# 写配置导致 nginx -t 失败）
# 注意：测试文件名不能以 . 开头——nginx include 走 libc glob()，`*` 不匹配 dot 文件，
# 点开头文件永不生效，检测会恒为可用（自定义精简构建上误报导致部署失败）
NGINX_HAS_LIMIT_REQ=0
LIMIT_REQ_TEST="$NGINX_CONF_DIR/limit_req_test_${WORK_DIR##*/}.conf"
( set -o noclobber; : > "$LIMIT_REQ_TEST" ) || error "无法创建 Nginx 测试配置"
SAVED_FILES+=("$LIMIT_REQ_TEST")
# shellcheck disable=SC2016  # $binary_remote_addr 是 nginx 变量，必须保持字面量
echo 'limit_req_zone $binary_remote_addr zone=_proxy_limit_req_test:1m rate=1r/s;' > "$LIMIT_REQ_TEST"
# nginx -t 成功时也写 stderr，必须先看退出状态。
if LIMIT_REQ_TEST_ERR=$(nginx -t 2>&1); then
    NGINX_HAS_LIMIT_REQ=1
elif [[ "$LIMIT_REQ_TEST_ERR" == *'unknown directive "limit_req_zone"'* ]]; then
    warn "Nginx 缺少 limit_req 模块，跳过订阅限速"
else
    printf '%s\n' "$LIMIT_REQ_TEST_ERR" >&2
    error "Nginx 配置检查失败，请检查上述错误"
fi
rm -f "$LIMIT_REQ_TEST"
LIMIT_REQ_ZONE=""
LIMIT_REQ_RULE=""
if [ "$NGINX_HAS_LIMIT_REQ" -eq 1 ]; then
    LIMIT_REQ_ZONE="limit_req_zone \$binary_remote_addr zone=proxy_sub_zone:10m rate=5r/s;"
    LIMIT_REQ_RULE="limit_req zone=proxy_sub_zone burst=10 nodelay;"
fi

# 创建订阅配置（使用 root+try_files 替代 alias，避免 Nginx 版本兼容性问题）
(umask 077; : > "$NGINX_CONF")
cat > "$NGINX_CONF" << NGINXEOF
${LIMIT_REQ_ZONE}

server {
    listen ${SUB_PORT};
    server_name _;

    # 隐藏 nginx 版本号，减少指纹信息
    server_tokens off;

    # 订阅端点不写访问日志，减少日志噪音并保护订阅路径隐私
    access_log off;

    # 两个 location 都设置 add_header，需分别声明安全响应头。
    location = /${SUB_PATH} {
        ${LIMIT_REQ_RULE}
        root ${WEB_ROOT};
        try_files /clash.yaml =404;
        default_type text/yaml;
        charset utf-8;
        add_header Cache-Control "private, no-store" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        add_header X-XSS-Protection "1; mode=block" always;
        add_header Content-Disposition 'attachment; filename=${CLASH_SUB_FILENAME}' always;
    }

    # VLESS 通用订阅端点（base64 编码，兼容旧版 v2rayN/v2rayNG/Shadowrocket）
    # 路径与 Clash 订阅共享相同前缀，加 -vless 后缀区分
    location = /${SUB_PATH}-vless {
        ${LIMIT_REQ_RULE}
        root ${WEB_ROOT};
        try_files /nodes_base64.txt =404;
        default_type text/plain;
        charset utf-8;
        add_header Cache-Control "private, no-store" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        add_header X-XSS-Protection "1; mode=block" always;
        add_header Content-Disposition 'attachment; filename=${VLESS_SUB_FILENAME}' always;
    }

    # 拒绝所有其他请求
    location / {
        return 404;
    }
}
NGINXEOF

# 设置 SELinux 上下文（CentOS/RHEL/Fedora），防止 403 Forbidden
if command -v chcon &>/dev/null && command -v selinuxenabled &>/dev/null; then
    if selinuxenabled 2>/dev/null; then
        # semanage 持久化优先（chcon 重打标签后重启失效）；无 semanage 时回退 chcon 即时生效
        if command -v semanage &>/dev/null; then
            semanage fcontext -a -t httpd_sys_content_t "${WEB_ROOT}(/.*)?" 2>/dev/null || true
            restorecon -Rv "$WEB_ROOT" 2>/dev/null || chcon -Rt httpd_sys_content_t "$WEB_ROOT" 2>/dev/null || true
        else
            chcon -Rt httpd_sys_content_t "$WEB_ROOT" 2>/dev/null || true
        fi
    fi
fi

nginx -t || error "Nginx 配置错误，请检查上方日志"
# ============================================
# 12. 配置服务限制并启动
# ============================================
step "配置服务并启动"

if command -v systemctl &>/dev/null; then
    mkdir -p /etc/systemd/system/xray.service.d
    # 注意：StartLimitBurst/StartLimitIntervalSec 是 [Unit] 段指令，放 [Service] 会被 systemd 忽略
    prepare_files /etc/systemd/system/xray.service.d/limits.conf
    cat > /etc/systemd/system/xray.service.d/limits.conf << 'SYSTEMD'
[Unit]
StartLimitBurst=3
StartLimitIntervalSec=60

[Service]
LimitNOFILE=131072
LimitNPROC=32768
Restart=always
RestartSec=5
SYSTEMD

    mkdir -p /etc/systemd/system/nginx.service.d
    prepare_files /etc/systemd/system/nginx.service.d/limits.conf
    cat > /etc/systemd/system/nginx.service.d/limits.conf << 'SYSTEMD'
[Service]
LimitNOFILE=131072
SYSTEMD

    systemctl daemon-reload 2>/dev/null || true
fi

# 先加载服务限制，再重启一次 Nginx。
NGINX_TOUCHED=1
if ! service_manage restart nginx 2>/dev/null; then
    warn "Nginx 服务重启失败（配置已写入 ${NGINX_CONF}）"
    journalctl -u nginx --no-pager -n 20 2>/dev/null || true
    error "Nginx 服务重启失败，请检查上方日志"
fi

# 启动失败不在此处中断，交由下方 is_service_active 检查输出 journalctl 诊断后再统一报错
service_manage restart xray 2>/dev/null || true

sleep 2

if is_service_active xray; then
    log "Xray 服务启动成功"
else
    # 证书权限自动修复重试（无论之前 chown 是否成功，统一以实际属主重设一次）
    if [ "$XRAY_USER_ORIG" != "root" ]; then
        warn "Xray 启动失败，尝试修复证书权限后重试..."
        ORIG_GROUP=$(id -gn "$XRAY_USER_ORIG" 2>/dev/null || echo "$XRAY_USER_ORIG")
        chown "root:${ORIG_GROUP}" /etc/xray /etc/xray/server.key /etc/xray/server.crt 2>/dev/null || true
        chmod 750 /etc/xray 2>/dev/null || true
        chmod 640 /etc/xray/server.key 2>/dev/null || true
        service_manage restart xray 2>/dev/null || true
        sleep 2
    fi
    if is_service_active xray; then
        log "Xray 服务启动成功（证书权限已自动修复）"
    else
        warn "Xray 服务启动失败，查看日志:"
        journalctl -u xray --no-pager -n 20 2>/dev/null || true
        error "Xray 服务启动失败"
    fi
fi

# ============================================
# 13. 创建管理脚本
# ============================================
step "创建管理脚本"

prepare_files /etc/proxy-manager.env /usr/local/bin/proxy-manager
(umask 077; : > /etc/proxy-manager.env)
cat > /etc/proxy-manager.env << ENVEOF
# proxy-manager 运行参数（由 install.sh 生成，重装时自动更新）
SCRIPT_VERSION="${SCRIPT_VERSION}"
PROXY_PORTS="${PROXY_PORTS[*]}"
REALITY_PORTS="${REALITY_PORTS[*]}"
CDN_LABELS="${CDN_LABELS}"
NODE_TYPES="Reality TLS XHTTP"
WEB_ROOT="${WEB_ROOT}"
NGINX_CONF_DIR="${NGINX_CONF_DIR}"
SUB_PORT="${SUB_PORT}"
SUB_PATH="${SUB_PATH}"
NGINX_DEFAULT_SYMLINK="${NGINX_DEFAULT_SYMLINK}"
LEGACY_VHOSTS="${LEGACY_VHOSTS}"
INSTALL_SERVER_IP="${SERVER_IP}"
XRAY_PUBLIC_KEY="${PUBLIC_KEY}"
ENVEOF
# env 含 SUB_PATH（订阅唯一路径，等同访问凭据），禁止其他用户读取
chmod 600 /etc/proxy-manager.env

# 复用安装阶段的端口检查，精简系统无需额外安装 ss/netstat。
cat > /usr/local/bin/proxy-manager << MGRHEADER
#!/bin/bash
$(declare -f check_port)
MGRHEADER
cat >> /usr/local/bin/proxy-manager << 'MGRSCRIPT'
# Xray Proxy Manager __MGR_VERSION__
# https://github.com/Evergreen05/xray-proxy-install

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 日志函数（proxy-manager 是独立脚本，不继承 install.sh 的函数定义）
log() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

# 部署参数（由 install.sh 写入，缺失时回退默认值）
# shellcheck source=/dev/null
[ -f /etc/proxy-manager.env ] && . /etc/proxy-manager.env
PROXY_PORTS=${PROXY_PORTS:-"443 8443 8880"}
REALITY_PORTS=${REALITY_PORTS:-"443"}
CDN_LABELS=${CDN_LABELS:-"Apple-Update"}
NODE_TYPES=${NODE_TYPES:-"Reality TLS XHTTP"}
WEB_ROOT=${WEB_ROOT:-/var/lib/xray-proxy/subscriptions}
NGINX_CONF_DIR=${NGINX_CONF_DIR:-/etc/nginx/conf.d}
SUB_PORT=${SUB_PORT:-}
SUB_PATH=${SUB_PATH:-}
NGINX_DEFAULT_SYMLINK=${NGINX_DEFAULT_SYMLINK:-0}
INSTALL_SERVER_IP=${INSTALL_SERVER_IP:-}

service_manage() {
    local action=$1
    local service=$2
    if command -v systemctl &>/dev/null; then
        systemctl "$action" "$service"
    elif command -v service &>/dev/null; then
        case "$action" in
            enable)  update-rc.d "$service" defaults 2>/dev/null || chkconfig "$service" on 2>/dev/null || true ;;
            disable) update-rc.d "$service" remove 2>/dev/null || chkconfig "$service" off 2>/dev/null || true ;;
            start)   service "$service" start ;;
            stop)    service "$service" stop ;;
            restart) service "$service" restart ;;
            status)  service "$service" status ;;
        esac
    elif command -v rc-service &>/dev/null; then
        case "$action" in
            enable)  rc-update add "$service" default 2>/dev/null || true ;;
            disable) rc-update del "$service" default 2>/dev/null || true ;;
            start)   rc-service "$service" start ;;
            stop)    rc-service "$service" stop ;;
            restart) rc-service "$service" restart ;;
            status)  rc-service "$service" status ;;
        esac
    else
        return 1
    fi
}

is_service_active() {
    if command -v systemctl &>/dev/null; then
        systemctl is-active --quiet "$1"
    elif command -v rc-service &>/dev/null; then
        rc-service "$1" status &>/dev/null
    else
        pgrep -x "$1" &>/dev/null
    fi
}

# 获取公网 IP（多源容错，与 install.sh 源列表保持一致）
# 优先使用部署时写入 env 的缓存 IP（即时返回，避免每次 info/sub 都触发 4 源外网探测）；
# 若服务器 IP 已变更，删除 /etc/proxy-manager.env 中的 INSTALL_SERVER_IP 行后会自动重新探测
get_server_ip() {
    if [ -n "${INSTALL_SERVER_IP:-}" ]; then
        echo "$INSTALL_SERVER_IP"
        return 0
    fi
    local src resp ip=""
    for src in ifconfig.me ipinfo.io/ip ip.sb icanhazip.com; do
        resp=$(curl -s4 --connect-timeout 3 --max-time 6 "https://${src}" 2>/dev/null || true)
        ip=$(echo "$resp" | grep -Eo '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || true)
        [ -n "$ip" ] && break
    done
    [ -z "$ip" ] && ip="unknown"
    echo "$ip"
}

show_info() {
    SERVER_IP=$(get_server_ip)
    UUID=$(jq -r '.inbounds[0].settings.clients[0].id' /usr/local/etc/xray/config.json 2>/dev/null || echo "unknown")

    # 仅展示部署时记录的公钥，不再把 privateKey 放入进程参数或解析未知输出。
    PUBLIC_KEY=${XRAY_PUBLIC_KEY:-unknown}
    echo -e "${BLUE}========== 服务器信息 ==========${NC}"
    echo -e "${GREEN}IP:${NC}       ${SERVER_IP}"
    echo -e "${GREEN}UUID:${NC}     ${UUID}"
    echo -e "${GREEN}公钥:${NC}     ${PUBLIC_KEY}"
    echo ""
    echo -e "${BLUE}========== 订阅信息 ==========${NC}"
    get_sub_url "$SERVER_IP" || warn "未找到订阅配置"
    echo -e "${YELLOW}提示: 请确保云服务器安全组已放行端口 ${SUB_PORT:-10707}${NC}"
    echo ""
    echo -e "${BLUE}========== 节点信息 ==========${NC}"
    local _ncount _i _label _port
    _ncount=$(wc -w <<< "$CDN_LABELS")
    echo -e "${YELLOW}共 $((_ncount * 3)) 个节点 = ${_ncount} 个伪装 CDN x 3 组 (Reality/TLS/XHTTP)${NC}"
    for _type in $NODE_TYPES; do
        echo ""
        case "$_type" in
            Reality) echo -e "${GREEN}[Reality 组 - 主力推荐]${NC}" ;;
            TLS)     echo -e "${GREEN}[TLS 组 - 备用，自签证书，端口 8443]${NC}" ;;
            XHTTP)   echo -e "${GREEN}[XHTTP 组 - Reality 安全层，端口 8880]${NC}" ;;
            *)       echo -e "${GREEN}[${_type} 组]${NC}" ;;
        esac
        _i=1
        for _label in $CDN_LABELS; do
            if [ "$_type" = "Reality" ]; then
                _port=$(echo "$REALITY_PORTS" | cut -d' ' -f$_i)
                printf "  %-24s %s:%s\n" "${_type}-${_label}" "${SERVER_IP}" "${_port}"
            else
                echo "  ${_type}-${_label}"
            fi
            _i=$((_i + 1))
        done
    done
}

# info、sub 和 status 共享同一来源，兼容缺少 SUB_PATH 的旧版环境文件。
load_subscription() {
    local conf
    if [[ -n "$SUB_PORT" && -n "$SUB_PATH" ]]; then return 0; fi
    for conf in "$NGINX_CONF_DIR/proxy-sub.conf" /etc/nginx/conf.d/proxy-sub.conf \
            /etc/nginx/http.d/proxy-sub.conf /etc/nginx/sites-available/proxy-sub-secure; do
        [[ -r "$conf" ]] || continue
        SUB_PORT=${SUB_PORT:-$(sed -n 's/.*listen \([0-9]*\).*/\1/p' "$conf" | head -1)}
        SUB_PATH=${SUB_PATH:-$(sed -n 's/.*location = \/\([a-zA-Z0-9_-]*\).*/\1/p' "$conf" | head -1)}
        [[ -n "$SUB_PATH" ]] && break
    done
    SUB_PORT=${SUB_PORT:-10707}
    [[ -n "$SUB_PATH" ]]
}

get_sub_url() {
    local ip
    load_subscription || return 1
    ip=${1:-$(get_server_ip)}
    [[ "$ip" == "unknown" ]] && ip="<服务器IP>"
    echo -e "${GREEN}Clash 订阅 (Clash Meta / v2rayN 6.x+):${NC}"
    echo "  http://${ip}:${SUB_PORT}/${SUB_PATH}"
    echo ""
    echo -e "${GREEN}VLESS 通用订阅 (v2rayN/v2rayNG/Shadowrocket 旧版):${NC}"
    echo "  http://${ip}:${SUB_PORT}/${SUB_PATH}-vless"
    echo ""
    echo -e "${YELLOW}警告：订阅链接默认走 HTTP 明文，可能被中间人截获。${NC}"
    echo -e "${YELLOW}建议仅在可信网络使用，或通过 SFTP/SCP 直接下载 ${WEB_ROOT}/clash.yaml 到本地。${NC}"
}

test_config() {
    local result=0 output
    echo -e "${BLUE}========== 配置测试 ==========${NC}"
    if output=$(xray run -test -config /usr/local/etc/xray/config.json 2>&1); then
        echo -e "Xray 配置:  ${GREEN}通过${NC}"
    else
        echo -e "Xray 配置:  ${RED}失败${NC}"
        tail -5 <<< "$output"
        result=1
    fi
    if output=$(nginx -t 2>&1); then
        echo -e "Nginx 配置: ${GREEN}通过${NC}"
    else
        echo -e "Nginx 配置: ${RED}失败${NC}"
        tail -5 <<< "$output"
        result=1
    fi
    return "$result"
}

case "$1" in
    status)
        load_subscription || true
        echo -e "${GREEN}=== Xray 服务状态 ===${NC}"
        if is_service_active xray; then echo "Xray: 运行中"; else echo "Xray: 未运行"; fi
        echo ""
        echo -e "${GREEN}=== Nginx 服务状态 ===${NC}"
        if is_service_active nginx; then echo "Nginx: 运行中"; else echo "Nginx: 未运行"; fi
        echo ""
        echo -e "${GREEN}=== 端口监听 ===${NC}"
        for port in $PROXY_PORTS; do
            if check_port "$port"; then echo -e "  端口 ${port}: ${GREEN}正常${NC}"; else echo -e "  端口 ${port}: ${RED}未监听${NC}"; fi
        done
        if check_port "$SUB_PORT"; then echo -e "  端口 ${SUB_PORT} (订阅): ${GREEN}正常${NC}"; else echo -e "  端口 ${SUB_PORT} (订阅): ${RED}未监听${NC}"; fi
        ;;
    start|stop|restart)
        result=0
        for svc in xray nginx; do
            if service_manage "$1" "$svc"; then
                log "$svc $1 成功"
            else
                warn "$svc $1 失败"
                result=1
            fi
        done
        exit "$result"
        ;;
    config)
        echo -e "${GREEN}Xray 配置 (privateKey 已脱敏，完整密钥请用 root 查看原文件):${NC}"
        jq '(.inbounds[] | select(.streamSettings.realitySettings.privateKey) | .streamSettings.realitySettings.privateKey) = "***REDACTED***"' /usr/local/etc/xray/config.json
        ;;
    rules)
        RULES_PATH="${WEB_ROOT:-/var/lib/xray-proxy/subscriptions}/clash.yaml"
        # 回退兜底：WEB_ROOT 为空或路径不存在时，尝试两个常见发行版默认路径
        [ -f "$RULES_PATH" ] || RULES_PATH="/usr/share/nginx/html/clash.yaml"
        [ -f "$RULES_PATH" ] || RULES_PATH="/var/www/html/clash.yaml"
        echo -e "${GREEN}Clash 规则文件:${NC}"
        echo "$RULES_PATH"
        echo ""
        echo -e "${YELLOW}修改后即时生效，客户端重新拉取订阅即可${NC}"
        ;;
    log)
        echo -e "${GREEN}Xray 日志 (最近50行):${NC}"
        journalctl -u xray --no-pager -n 50 2>/dev/null || cat /var/log/xray/*.log 2>/dev/null | tail -50 || echo "无法读取日志"
        ;;
    info)
        show_info
        ;;
    sub)
        get_sub_url || { warn "未找到订阅配置"; exit 1; }
        ;;
    test)
        test_config
        ;;
    uninstall)
        echo -e "${RED}即将卸载代理服务!${NC}"
        # 非交互支持：proxy-manager uninstall -y/--yes 跳过确认（与 install.sh -y 语义一致）
        if [ "${2:-}" != "-y" ] && [ "${2:-}" != "--yes" ]; then
            read -r -p "确认卸载？(y/n): " CONFIRM || CONFIRM=""
            if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
                echo "已取消"
                exit 0
            fi
        fi
        [[ $EUID -eq 0 ]] || { warn "请使用 root 权限卸载"; exit 1; }
        XRAY_UNINSTALL_TMP=$(mktemp) || { warn "无法创建临时文件"; exit 1; }
        trap 'rm -f "$XRAY_UNINSTALL_TMP"' EXIT
        if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 120 \
                "https://github.com/XTLS/Xray-install/raw/main/install-release.sh" -o "$XRAY_UNINSTALL_TMP" ||
                [[ ! -s "$XRAY_UNINSTALL_TMP" ]] || ! bash -n "$XRAY_UNINSTALL_TMP"; then
            warn "无法获取 Xray 卸载脚本，已取消卸载并保留原配置"
            exit 1
        fi
        if ! bash "$XRAY_UNINSTALL_TMP" remove; then
            warn "Xray 卸载脚本执行失败，已保留本项目的配置和管理脚本，请检查服务状态"
            exit 1
        fi
        rm -f /usr/local/etc/xray/config.json
        rm -f /etc/xray/server.crt /etc/xray/server.key
        rm -f "$NGINX_CONF_DIR/proxy-sub.conf"
        rm -f /etc/nginx/conf.d/proxy-sub.conf 2>/dev/null || true
        rm -f /etc/nginx/http.d/proxy-sub.conf 2>/dev/null || true
        rm -f /etc/nginx/sites-available/proxy-sub-secure
        rm -f /etc/nginx/sites-enabled/proxy-sub-secure
        # 仅处理旧版安装标记的备份。保留用户后来创建的同名站点。
        if [[ "${LEGACY_VHOSTS:-0}" == 1 ]]; then
            for f in /etc/nginx/conf.d/default.conf /etc/nginx/http.d/default.conf \
                    /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default; do
                if [[ -e "${f}.disabled-by-proxy" || -L "${f}.disabled-by-proxy" ]]; then
                    if [[ -e "$f" || -L "$f" ]]; then
                        warn "$f 已存在，保留旧备份 ${f}.disabled-by-proxy"
                    else
                        mv "${f}.disabled-by-proxy" "$f" || warn "恢复 $f 失败"
                    fi
                fi
            done
            if [[ "$NGINX_DEFAULT_SYMLINK" == 1 && -f /etc/nginx/sites-available/default &&
                  ! -e /etc/nginx/sites-enabled/default && ! -L /etc/nginx/sites-enabled/default ]]; then
                ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
            fi
        fi
        # 不清理公共站点根目录中的同名文件。
        rm -f /var/lib/xray-proxy/subscriptions/{clash.yaml,nodes.txt,nodes_base64.txt}
        rmdir /var/lib/xray-proxy/subscriptions /var/lib/xray-proxy 2>/dev/null || true
        rm -f /etc/sysctl.d/99-proxy-optimized.conf
        rm -f /etc/security/limits.d/99-proxy.conf
        # 只删除本脚本写入的 drop-in，目录内若有用户自定义配置则保留（与 nginx 处理一致）
        rm -f /etc/systemd/system/xray.service.d/limits.conf
        rmdir /etc/systemd/system/xray.service.d 2>/dev/null || true
        # 只删除本脚本写入的 drop-in，目录内若有用户自定义配置则保留
        rm -f /etc/systemd/system/nginx.service.d/limits.conf
        rmdir /etc/systemd/system/nginx.service.d 2>/dev/null || true
        rm -f /etc/proxy-manager.env /usr/local/bin/proxy-manager
        if command -v systemctl &>/dev/null; then
            systemctl daemon-reload 2>/dev/null || true
        fi
        result=0
        sysctl --system >/dev/null 2>&1 || true
        # 恢复配置后重启 nginx，使默认 vhost 恢复生效、订阅端点移除
        service_manage restart nginx || { warn "重启 Nginx 失败"; result=1; }
        echo -e "${YELLOW}提示: 内核优化参数已从配置文件移除，已加载到内存的值将在重启后完全恢复${NC}"
        if [ -f /swapfile ]; then
            echo -e "${YELLOW}提示: 本脚本创建的 Swap（/swapfile 及 fstab 对应行）属系统级增强，卸载代理时有意保留；"
            echo -e "如需移除请手动执行 swapoff /swapfile、rm -f /swapfile 并删除 fstab 对应行${NC}"
        fi
        (( result == 0 )) || exit 1
        echo -e "${GREEN}卸载完成${NC}"
        ;;
    *)
        echo -e "${BLUE}Xray Proxy Manager __MGR_VERSION__${NC}"
        echo -e "GitHub: https://github.com/Evergreen05/xray-proxy-install"
        echo ""
        echo "用法: proxy-manager <命令>"
        echo ""
        echo "命令:"
        echo "  status    - 查看服务状态和端口"
        echo "  restart   - 重启所有服务"
        echo "  stop      - 停止所有服务"
        echo "  start     - 启动所有服务"
        echo "  config    - 查看 Xray 配置"
        echo "  rules     - 查看 Clash 规则路径"
        echo "  log       - 查看 Xray 日志"
        echo "  info      - 查看服务器和订阅信息"
        echo "  sub       - 仅输出订阅地址"
        echo "  test      - 测试 Xray 与 Nginx 配置"
        echo "  uninstall - 卸载代理服务 (加 -y 跳过确认)"
        ;;
esac
MGRSCRIPT

chmod 755 /usr/local/bin/proxy-manager
# 将单一版本源写入已生成的管理脚本（heredoc 为引用 quoted 形态，不做变量展开）
sed -i "s/__MGR_VERSION__/${SCRIPT_VERSION}/g" /usr/local/bin/proxy-manager 2>/dev/null || true

# ============================================
# 14. 防火墙放行与健康检查
# ============================================
step "健康检查与防火墙放行"

# 先验证本地服务和订阅内容，再开放防火墙。忽略代理环境变量和 .curlrc，
# 通过 stdin 传入 URL，避免随机订阅路径出现在 curl 的命令行中。
check_subscription() {
    local name=$1 suffix=$2 expected=$3 host code
    for host in 127.0.0.1 localhost; do
        if code=$(curl -q --noproxy '*' --connect-timeout 2 --max-time 5 -sS \
                -o "$WORK_DIR/response" -w '%{http_code}' -K - \
                <<< "url = \"http://${host}:${SUB_PORT}/${SUB_PATH}${suffix}\"") &&
                [[ "$code" == 200 && -s "$expected" ]] && cmp -s "$WORK_DIR/response" "$expected"; then
            log "订阅端点 ($name): 内容校验通过"
            return 0
        fi
    done
    warn "订阅端点 ($name): HTTP ${code:-000} 或内容不匹配"
    return 1
}

HEALTH_OK=1
for svc in xray nginx; do
    if ! is_service_active "$svc"; then warn "$svc 未运行"; HEALTH_OK=0; fi
done
for port in "${PROXY_PORTS[@]}"; do
    if ! check_port "$port"; then warn "端口 $port 未监听"; HEALTH_OK=0; fi
done
check_subscription Clash "" "$WEB_ROOT/clash.yaml" || HEALTH_OK=0
check_subscription VLESS "-vless" "$WEB_ROOT/nodes_base64.txt" || HEALTH_OK=0
(( HEALTH_OK )) || error "健康检查未通过，取消部署"
service_manage enable xray 2>/dev/null || warn "无法设置 Xray 开机启动"
service_manage enable nginx 2>/dev/null || warn "无法设置 Nginx 开机启动"

FIREWALLD_PENDING_RELOAD=0
open_firewall_port() {
    local port=$1 opened=0
    # ufw (Debian/Ubuntu)：已启用时优先
    if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "$port/tcp" >/dev/null 2>&1 && { log "ufw: 放行 ${port}"; opened=1; }
    fi
    # firewalld (RHEL/CentOS/Fedora)：仅在服务实际运行时尝试。
    # 只做 permanent 登记，--reload 统一移到循环后单次执行（避免 N 个端口 N 次重载）
    if [ "$opened" -eq 0 ] && command -v firewall-cmd &>/dev/null; then
        if systemctl is-active --quiet firewalld 2>/dev/null || service firewalld status >/dev/null 2>&1; then
            if firewall-cmd --permanent --add-port="${port}/tcp" >/dev/null 2>&1; then
                log "firewalld: 登记放行 ${port}"
                FIREWALLD_PENDING_RELOAD=1
                opened=1
            else
                warn "firewalld: 登记放行 ${port} 失败（将尝试 iptables 兜底）"
            fi
        fi
    fi
    # iptables 通用回退（含规则持久化）
    if [ "$opened" -eq 0 ] && command -v iptables &>/dev/null; then
        if iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
            log "iptables: 端口 ${port} 已放行"
        elif iptables -I INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
            log "iptables: 放行 ${port}"
        fi
        if command -v netfilter-persistent &>/dev/null; then
            netfilter-persistent save >/dev/null 2>&1 || true
        elif command -v iptables-save &>/dev/null && [ -d /etc/iptables ]; then
            iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
        elif command -v service &>/dev/null && service iptables status >/dev/null 2>&1; then
            service iptables save >/dev/null 2>&1 || true
        fi
    fi
}

for port in "${PROXY_PORTS[@]}" "$SUB_PORT"; do
    open_firewall_port "$port"
done

# firewalld 登记的规则统一生效（单次 reload）
if [ "$FIREWALLD_PENDING_RELOAD" -eq 1 ]; then
    if firewall-cmd --reload >/dev/null 2>&1; then
        log "firewalld: 规则已统一生效"
    else
        warn "firewalld reload 失败，请手动执行: firewall-cmd --reload"
    fi
fi

DEPLOY_SUCCESS=1

# ============================================
# 输出部署结果
# ============================================
echo ""
echo -e "${BLUE}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║${NC}           ${GREEN}跨境电商网络代理部署完成!${NC}                          ${BLUE}║${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${CYAN}========== 服务器信息 ==========${NC}"
echo -e "${GREEN}服务器 IP:${NC}    ${SERVER_IP}"
echo -e "${GREEN}UUID:${NC}          ${UUID}"
echo -e "${GREEN}公钥:${NC}          ${PUBLIC_KEY}"
echo -e "${GREEN}Short ID:${NC}      ${SHORT_ID}"
echo ""
echo -e "${CYAN}========== 订阅地址 ==========${NC}"
echo -e "${GREEN}Clash 订阅（Clash Meta / v2rayN 6.x+）:${NC}"
echo ""
echo -e "${YELLOW}  http://${SERVER_IP}:${SUB_PORT}/${SUB_PATH}${NC}"
echo ""
echo -e "${GREEN}VLESS 通用订阅（v2rayN/v2rayNG/Shadowrocket 旧版）:${NC}"
echo ""
echo -e "${YELLOW}  http://${SERVER_IP}:${SUB_PORT}/${SUB_PATH}-vless${NC}"
echo ""
echo -e "${RED}  警告：订阅链接默认走 HTTP 明文，可能被中间人截获。${NC}"
echo -e "${RED}  建议仅在可信网络使用，或执行以下命令把配置文件拉到本地：${NC}"
echo -e "${YELLOW}  scp root@${SERVER_IP}:${WEB_ROOT}/clash.yaml ./clash.yaml${NC}"
echo -e "${YELLOW}  scp root@${SERVER_IP}:${WEB_ROOT}/nodes.txt ./nodes.txt${NC}"
echo ""
echo -e "${GREEN}订阅文件:${NC}  ${WEB_ROOT}/clash.yaml"
echo -e "${GREEN}VLESS 文件:${NC}  ${WEB_ROOT}/nodes.txt"
echo ""
echo -e "${CYAN}========== 节点信息 (共 $(( ${#REALITY_CDNS[@]} * 3 )) 个) ==========${NC}"
echo -e "${YELLOW}Proxy 默认 Auto（Reality → XHTTP），可手选 Reality / XHTTP / 自签 TLS，每组 ${#REALITY_CDNS[@]} 个节点${NC}"
echo ""
echo -e "${GREEN}[Reality 组 - 主力推荐]${NC}"
for entry in "${REALITY_CDNS[@]}"; do
    _d="${entry%%|*}"; _r="${entry#*|}"; _p="${_r%%|*}"; _t="${_r#*|}"
    printf "  %-24s 端口 %-5s CDN: %s\n" "Reality-${_t}" "${_p}" "${_d}"
done
echo ""
echo -e "${GREEN}[TLS 组 - 备用，端口 8443，自签证书]${NC}"
_tls_nodes=""
for entry in "${REALITY_CDNS[@]}"; do _tls_nodes+="TLS-${entry##*|} / "; done
echo "  ${_tls_nodes%/ }"
echo ""
echo -e "${GREEN}[XHTTP 组 - Reality 安全层，端口 8880]${NC}"
_xhttp_nodes=""
for entry in "${REALITY_CDNS[@]}"; do _xhttp_nodes+="XHTTP-${entry##*|} / "; done
echo "  ${_xhttp_nodes%/ }"
echo ""
echo -e "${CYAN}========== 一键部署 ==========${NC}"
echo -e "${GREEN}快速安装命令:${NC}"
echo ""
echo -e "${YELLOW}  bash <(curl -fsSL https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh) -y${NC}"
echo ""
echo -e "${GREEN}或手动下载:${NC}  wget https://raw.githubusercontent.com/Evergreen05/xray-proxy-install/main/install.sh && bash install.sh -y"
echo ""
echo -e "${CYAN}========== 管理命令 ==========${NC}"
echo -e "${GREEN}proxy-manager info${NC}     - 查看服务器和订阅信息"
echo -e "${GREEN}proxy-manager sub${NC}      - 仅输出订阅地址"
echo -e "${GREEN}proxy-manager status${NC}   - 查看服务状态"
echo -e "${GREEN}proxy-manager test${NC}     - 测试 Xray 与 Nginx 配置"
echo -e "${GREEN}proxy-manager restart${NC}  - 重启服务"
echo -e "${GREEN}proxy-manager log${NC}      - 查看日志"
echo -e "${GREEN}proxy-manager uninstall${NC} - 卸载代理服务"
echo ""
echo -e "${CYAN}GitHub:${NC} https://github.com/Evergreen05/xray-proxy-install"
echo ""
echo -e "${RED}重要提醒:${NC}"
echo -e "1. 请在云服务器控制台安全组放行端口: ${YELLOW}${PROXY_PORTS[*]} ${SUB_PORT}${NC}"
echo -e "2. 请保存以上信息，用于配置客户端"
echo -e "3. 请勿将订阅链接分享给他人"
echo -e "4. TLS(8443) 组节点使用自签证书，客户端需启用 skip-cert-verify（Reality/XHTTP 组无需此项）"
echo -e "5. XHTTP(8880) 组使用 Reality 安全层，需较新版本 mihomo/Clash Meta 内核"
echo -e "6. 订阅链接为 HTTP 明文传输，建议在可信网络环境下载"
echo -e "${BLUE}============================================================${NC}"
