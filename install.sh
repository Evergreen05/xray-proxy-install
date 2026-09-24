#!/bin/bash
set -e -o pipefail
# 统一命令输出语言，保证解析（密钥/IP等）不受系统语言影响
export LC_ALL=C

# ============================================
# Xray Proxy Install Script v4.5.7
# Protocol: VLESS + Reality + Vision + Fragment（Fragment 在客户端订阅侧生效）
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
SCRIPT_VERSION="v4.5.7"

# 非交互模式支持
AUTO_YES=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes) AUTO_YES=1 ;;
        -h|--help)
            echo "用法: bash install.sh [-y|--yes] [-h|--help]"
            echo "  -y, --yes   无人值守模式（自动确认所有提示）"
            echo "  -h, --help  显示帮助"
            exit 0
            ;;
        *)
            echo "[WARN] 未知参数: $arg（已忽略）"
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
if [ ! -t 0 ]; then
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
ROLLBACK_LOG=()
DEPLOY_SUCCESS=0
ROLLED_BACK=0

rollback() {
    # 幂等保护：INT/TERM trap 与 EXIT trap 可能先后触发，防止回滚栈执行两遍
    if [ "$DEPLOY_SUCCESS" -eq 1 ] || [ "$ROLLED_BACK" -eq 1 ]; then
        return
    fi
    ROLLED_BACK=1
    # 回滚栈为空（并发锁冲突、参数校验等早期失败）时静默退出，不打印空转提示
    if [ ${#ROLLBACK_LOG[@]} -eq 0 ]; then
        exit 1
    fi
    echo ""
    echo -e "${RED}[ERROR]${NC} 部署失败，开始回滚..."
    # 安全约束：ROLLBACK_LOG 中的命令必须是硬编码字符串，禁止拼接外部输入（如用户输入的路径/域名），
    # 否则 eval 会执行注入代码。所有 add_rollback 调用都应使用单引号包裹字面量。
    for step in "${ROLLBACK_LOG[@]}"; do
        eval "$step" 2>/dev/null || true
    done
    echo -e "${YELLOW}回滚完成，请检查错误日志${NC}"
    exit 1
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

# EXIT/INT/TERM 统一走 release_lock + rollback：
# 部署中途 Ctrl+C / kill 时同样回滚并释放锁，避免留下"服务已停、依赖装了一半"的脏状态
trap 'release_lock; rollback' EXIT INT TERM

add_rollback() {
    ROLLBACK_LOG=("$1" "${ROLLBACK_LOG[@]}")
}

# 回滚时卸载 Xray（仅全新安装场景）：先下载官方卸载脚本到临时文件，校验非空后执行。
# 封装为函数，回滚栈只存函数名，避免原先 700 字符多层转义的 eval 长字符串
rollback_uninstall_xray() {
    local rb_tmp
    rb_tmp=$(mktemp 2>/dev/null || echo "/tmp/xray-rb.$$.sh")
    if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 120 "${XRAY_INSTALL_URL}" -o "$rb_tmp" 2>/dev/null && [ -s "$rb_tmp" ]; then
        # 用 bash tmpfile remove（不带 @）：file 成为 $0，remove 成为 $1，避免 bash -c 嵌套引号地狱
        bash "$rb_tmp" remove 2>/dev/null || echo "[WARN] Xray 回滚卸载脚本执行失败，请手动清理"
    else
        echo "[WARN] 无法下载 Xray 卸载脚本（GitHub 不可达），请手动执行: bash -c \"\$(curl -fsSL ${XRAY_INSTALL_URL})\" @ remove"
    fi
    rm -f "$rb_tmp"
}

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
        error "未找到服务管理器"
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

check_port() {
    local port=$1
    if command -v ss &>/dev/null; then
        ss -tlnp | grep -q ":${port} "
    elif command -v netstat &>/dev/null; then
        netstat -tlnp 2>/dev/null | grep -q ":${port} "
    else
        false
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
    if ! grep -qE '^/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
        echo '/swapfile none swap sw,nofail 0 0' >> /etc/fstab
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
[[ $EUID -ne 0 ]] && error "请使用 root 权限运行此脚本"
detect_distro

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

        if [ -f /swapfile ]; then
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
                swapoff /swapfile 2>/dev/null || true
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
            if create_swapfile "$SWAP_SIZE_MB"; then
                setup_swapfile
                # 仅全新创建的 Swap 加回滚项（撤销本脚本的系统级改动）；
                # 已存在的用户 Swap 不在回滚范围内。
                # 注意 sed 备选地址分隔符必须带前导反斜杠（\|re|d）
                if [ "$SWAP_OK" -eq 1 ]; then
                    add_rollback "swapoff /swapfile 2>/dev/null || true; rm -f /swapfile; sed -i '\\|^/swapfile |d' /etc/fstab 2>/dev/null || true"
                fi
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

# 覆盖安装检测：备份旧配置，回滚时还原而不是卸载用户原有环境
XRAY_PREINSTALLED=0
PREV_CONFIG_BACKUP=""
if command -v xray &>/dev/null && [ -f /usr/local/etc/xray/config.json ]; then
    XRAY_PREINSTALLED=1
    warn "检测到已安装 Xray，将进行覆盖安装（原配置已备份，部署失败时自动还原）"
    PREV_CONFIG_BACKUP="/usr/local/etc/xray/config.json.prevbak"
    cp -f /usr/local/etc/xray/config.json "$PREV_CONFIG_BACKUP" 2>/dev/null || PREV_CONFIG_BACKUP=""
    # 备份文件含 UUID / privateKey，权限与原文件保持一致，防止备份扩大密钥暴露面
    [ -n "$PREV_CONFIG_BACKUP" ] && chmod 600 "$PREV_CONFIG_BACKUP" 2>/dev/null || true
    if [ -f /etc/xray/server.crt ]; then
        cp -f /etc/xray/server.crt /etc/xray/server.crt.prevbak 2>/dev/null || true
        chmod 644 /etc/xray/server.crt.prevbak 2>/dev/null || true
    fi
    if [ -f /etc/xray/server.key ]; then
        cp -f /etc/xray/server.key /etc/xray/server.key.prevbak 2>/dev/null || true
        chmod 600 /etc/xray/server.key.prevbak 2>/dev/null || true
    fi
    service_manage stop xray 2>/dev/null || true
    sleep 1
    # 精确匹配进程名，避免误杀命令行中包含 xray 的无关进程
    pkill -x xray 2>/dev/null || true
fi

# 只处理部署前确实在运行的 Web 服务，并记录清单：
# 1) 失败回滚时逐一恢复启动（回滚栈后进先出，此处在端口检测之后执行，恢复的是原始环境）
# 2) 端口检测通过后，恢复与本脚本无冲突的非 nginx 服务
# （nginx 由本脚本接管配置，不在这里恢复，后续步骤统一启动）
WEB_SVCS_WERE_RUNNING=()
for _svc in nginx openresty apache2 httpd caddy; do
    if command -v "$_svc" &>/dev/null && is_service_active "$_svc" 2>/dev/null; then
        WEB_SVCS_WERE_RUNNING+=("$_svc")
        service_manage stop "$_svc" 2>/dev/null || true
        add_rollback "service_manage start $_svc 2>/dev/null || true"
    fi
done
sleep 1
# 精确匹配进程名（pkill -f 宽匹配可能误杀无关进程）
pkill -x nginx 2>/dev/null || true
pkill -x openresty 2>/dev/null || true
pkill -x apache2 2>/dev/null || true
pkill -x httpd 2>/dev/null || true

# 清理本脚本生成的旧 Nginx 配置残留
rm -f /etc/nginx/sites-enabled/proxy-sub-secure 2>/dev/null || true
rm -f /etc/nginx/sites-available/proxy-sub-secure 2>/dev/null || true
rm -f /etc/nginx/sites-enabled/proxy-sub 2>/dev/null || true
rm -f /etc/nginx/conf.d/proxy-sub.conf 2>/dev/null || true
rm -f /etc/nginx/http.d/proxy-sub.conf 2>/dev/null || true
if [ -d /etc/nginx/sites-enabled ]; then
    for link in /etc/nginx/sites-enabled/*; do
        # 悬空符号链接（-L 为真且 -e 为假）必须先删除，否则 nginx include 报 emerg 导致 nginx -t 失败
        if [ -L "$link" ] && [ ! -e "$link" ]; then
            rm -f "$link"
        fi
    done
fi

# 端口冲突检测（放在清理旧服务之后，避免重复部署时对自己的服务误报）
PORT_CONFLICT=0
for port in "${PROXY_PORTS[@]}" "$SUB_PORT"; do
    if check_port "$port"; then
        warn "端口 ${port} 已被占用"
        PORT_CONFLICT=1
    fi
done

if [ "$PORT_CONFLICT" -eq 1 ] && [ "$AUTO_YES" -eq 0 ]; then
    echo -e "${YELLOW}检测到端口冲突，是否继续？${NC}"
    read -r -p "请选择 [y/n]: " CONTINUE || CONTINUE=""
    CONTINUE=${CONTINUE:-n}
    [[ "$CONTINUE" != "y" && "$CONTINUE" != "Y" ]] && error "部署已取消"
fi

# 端口检测已通过，恢复与本脚本无冲突的非 nginx Web 服务
# （若用户选择在端口冲突下继续，后续服务启动失败会触发回滚，回滚栈会再次尝试恢复）
for _svc in "${WEB_SVCS_WERE_RUNNING[@]}"; do
    if [ "$_svc" != "nginx" ]; then
        service_manage start "$_svc" 2>/dev/null || true
    fi
done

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
case "$PKG_MANAGER" in
    apt)    ESSENTIALS=(curl unzip jq openssl nginx); OPTIONAL=(haveged) ;;
    dnf|yum)
        if [[ "$DISTRO_ID" =~ ^(centos|rhel|almalinux|rocky|anolis|alinux|openEuler|euleros|virtuozzo|ol)$ ]]; then
            $PKG_MANAGER install -y -q epel-release 2>/dev/null || true
        fi
        ESSENTIALS=(curl unzip jq openssl nginx); OPTIONAL=(haveged) ;;
    *)      ESSENTIALS=(curl unzip jq openssl nginx); OPTIONAL=(haveged) ;;
esac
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

# 本脚本只新增 /etc/sysctl.d/99-proxy-optimized.conf，不改动 /etc/sysctl.conf，无需备份
add_rollback "rm -f /etc/sysctl.d/99-proxy-optimized.conf; sysctl --system >/dev/null 2>&1 || true"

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
add_rollback "rm -f /etc/security/limits.d/99-proxy.conf"

log "网络优化完成"

# ============================================
# 6. 安装 Xray-core
# ============================================
step "安装 Xray-core"
# 优先安装固定版本（可复现）；失败时回退到最新版
# 注意：不能直接 bash -c "$(curl ...)" —— curl 失败时输出为空，bash -c "" 返回 0，
# 会被误判为安装成功，回退到最新版的逻辑永远不会触发。
# 必须先下载到临时文件，校验非空后再执行。
# 用 bash tmpfile install（不带 @）：file 成为 $0，install 成为 $1。
# install-release.sh 只用 $0 做错误消息前缀，不依赖 $0 做功能性逻辑（官方用 @ 占位也证明此点）。
XRAY_INSTALLER_TMP=$(mktemp 2>/dev/null || echo "/tmp/xray-install.$$.sh")
if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 120 "$XRAY_INSTALL_URL" -o "$XRAY_INSTALLER_TMP" && [ -s "$XRAY_INSTALLER_TMP" ]; then
    if ! bash "$XRAY_INSTALLER_TMP" install --version "${XRAY_VERSION}"; then
        warn "指定版本 ${XRAY_VERSION} 安装失败，回退到最新版本..."
        bash "$XRAY_INSTALLER_TMP" install || { rm -f "$XRAY_INSTALLER_TMP"; error "Xray 安装失败，请检查网络或手动安装"; }
    fi
else
    rm -f "$XRAY_INSTALLER_TMP"
    error "无法下载 Xray 安装脚本，请检查网络连接（GitHub: ${XRAY_INSTALL_URL}）"
fi
rm -f "$XRAY_INSTALLER_TMP"
command -v xray &>/dev/null || error "Xray 安装失败，请检查网络或手动安装"
# 打印实际安装版本，便于排查（XHTTP 需 Xray ≥ v24.9，固定版本 v26.3.27 已满足）
log "已安装: $(xray version 2>/dev/null | head -1)"
# 回滚策略：覆盖安装时还原旧配置；全新安装时才卸载
if [ "$XRAY_PREINSTALLED" -eq 1 ]; then
    if [ -n "$PREV_CONFIG_BACKUP" ]; then
        add_rollback "cp -f '$PREV_CONFIG_BACKUP' /usr/local/etc/xray/config.json 2>/dev/null || true; rm -f '$PREV_CONFIG_BACKUP'; [ -f /etc/xray/server.crt.prevbak ] && mv -f /etc/xray/server.crt.prevbak /etc/xray/server.crt; [ -f /etc/xray/server.key.prevbak ] && mv -f /etc/xray/server.key.prevbak /etc/xray/server.key; service_manage restart xray 2>/dev/null || true"
    else
        add_rollback "service_manage restart xray 2>/dev/null || true"
    fi
else
    # 回滚时 Xray 卸载：GitHub 不可达时无法在线卸载，只能 warn 提示用户手动清理
    add_rollback "rollback_uninstall_xray"
fi

# Xray 安装脚本会自动启动服务，先停止它，等待我们生成配置后再启动
service_manage stop xray 2>/dev/null || true
sleep 1
# 兜底：确保没有残留的 xray 进程占用端口
# 锚定完整路径开头，避免误杀命令行中仅包含该路径的无关进程（如编辑器打开同路径文件）
pkill -f "^/usr/local/bin/xray" 2>/dev/null || true
sleep 1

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

# 模式1: "Private key: xxx" / "PrivateKey: xxx" / "私钥: xxx"
# 注意：$(...) 内管道必须以 || true 收尾，否则 grep 无匹配(返回 1) 在
# set -e + pipefail 下会导致脚本无任何报错静默退出并触发回滚
if [ -z "$PRIVATE_KEY" ]; then
    PRIVATE_KEY=$(echo "$KEYS" | grep -iE '(private|私钥).*(key|密钥)' | sed -n 's/.*:[[:space:]]*//p' | tr -d '\r' | tr -d '[:space:]' | head -1 || true)
fi
if [ -z "$PUBLIC_KEY" ]; then
    PUBLIC_KEY=$(echo "$KEYS" | grep -iE '(public|公钥).*(key|密钥)' | sed -n 's/.*:[[:space:]]*//p' | tr -d '\r' | tr -d '[:space:]' | head -1 || true)
fi

# 模式2: JSON 输出 {"privateKey":"xxx","publicKey":"xxx"}
if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
    JSON_KEYS=$(echo "$KEYS" | grep -oE '\{[^}]*"privateKey"[^}]*\}' || true)
    if [ -n "$JSON_KEYS" ] && command -v jq &>/dev/null; then
        PRIVATE_KEY=$(echo "$JSON_KEYS" | jq -r '.privateKey // empty' 2>/dev/null || true)
        PUBLIC_KEY=$(echo "$JSON_KEYS" | jq -r '.publicKey // empty' 2>/dev/null || true)
    fi
fi

# 模式3: 逐行解析，找看起来像 base64 密钥的字符串（43-44字符，base64字符集）
if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
    # Xray 密钥为 base64url 编码，字符集必须包含 - 和 _
    B64_KEYS=$(echo "$KEYS" | grep -oE '[A-Za-z0-9+/_-]{42,45}={0,2}' | head -2 || true)
    if [ -n "$B64_KEYS" ]; then
        KEY_COUNT=$(echo "$B64_KEYS" | wc -l)
        if [ "$KEY_COUNT" -ge 2 ]; then
            PRIVATE_KEY=$(echo "$B64_KEYS" | sed -n '1p')
            PUBLIC_KEY=$(echo "$B64_KEYS" | sed -n '2p')
        fi
    fi
fi

# 模式4: 使用 openssl 作为最后兜底生成 x25519 密钥
if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
    warn "xray x25519 提取失败，尝试 openssl 生成密钥..."
    if command -v openssl &>/dev/null; then
        # OpenSSL 1.1.1+ 支持 x25519；DER 格式中最后 32 字节是密钥原始值（RFC 8410）
        # 注意：Xray 使用 base64url 无填充格式，需去掉 '=' 并将 '+/' 转为 '-_'
        TMP_PRIV_DER=$(openssl genpkey -algorithm x25519 -outform DER 2>/dev/null | base64 | tr -d '\n' || true)
        if [ -n "$TMP_PRIV_DER" ]; then
            PRIVATE_KEY=$(echo "$TMP_PRIV_DER" | base64 -d 2>/dev/null | tail -c 32 | base64 | tr -d '\n=' | tr '+/' '-_' || true)
            PUBLIC_KEY=$(echo "$TMP_PRIV_DER" | base64 -d 2>/dev/null | openssl pkey -pubout -inform DER -outform DER 2>/dev/null | tail -c 32 | base64 | tr -d '\n=' | tr '+/' '-_' || true)
        fi
        # 如果 openssl x25519 不支持，尝试直接解析 xray 纯文本输出（无 key: 标签格式）
        if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
            PRIVATE_KEY=$(echo "$KEYS" | grep -v '^$' | grep -v '^[[:space:]]*#' | head -1 | tr -d '\r' | tr -d '[:space:]' || true)
            PUBLIC_KEY=$(echo "$KEYS" | grep -v '^$' | grep -v '^[[:space:]]*#' | sed -n '2p' | tr -d '\r' | tr -d '[:space:]' || true)
        fi
    fi
fi

# 模式5: 验证密钥有效性（X25519 密钥为 32 字节原始值，base64 编码后长度 43-44 字符）
if [ -n "$PRIVATE_KEY" ] && [ -n "$PUBLIC_KEY" ]; then
    PRIV_LEN=${#PRIVATE_KEY}
    PUB_LEN=${#PUBLIC_KEY}
    if [ "$PRIV_LEN" -lt 43 ] || [ "$PRIV_LEN" -gt 44 ] || [ "$PUB_LEN" -lt 43 ] || [ "$PUB_LEN" -gt 44 ]; then
        warn "提取的密钥长度异常 (priv=${PRIV_LEN}, pub=${PUB_LEN})，继续尝试其他方法..."
        PRIVATE_KEY=""
        PUBLIC_KEY=""
    fi
fi

if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
    warn "xray x25519 原始输出:"
    echo "$KEYS"
    error "密钥生成失败，请确认 xray 版本支持 x25519（xray version 查看版本）"
fi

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
add_rollback "rm -f /usr/local/etc/xray/config.json"

# JSON 合法性即时校验；语义预检（xray run -test）移到证书生成之后，
# 因为 test 会真实加载 TLS 入站引用的 /etc/xray/server.crt
jq empty /usr/local/etc/xray/config.json 2>/dev/null || error "config.json 不是合法 JSON"

# ============================================
# 9. 生成自签名证书
# ============================================
step "生成自签名证书"
mkdir -p /etc/xray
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
    if chown "$XRAY_USER:$XRAY_GROUP" /etc/xray /etc/xray/server.key /etc/xray/server.crt 2>/dev/null; then
        chmod 750 /etc/xray
        chmod 640 /etc/xray/server.key
    else
        warn "无法设置证书属主为 ${XRAY_USER}:${XRAY_GROUP}，回退为 root:root 600"
        warn "（若 Xray 启动失败，服务启动阶段会自动重试权限修复）"
        XRAY_USER="root"
        XRAY_GROUP="root"
        chmod 600 /etc/xray/server.key
    fi
fi
add_rollback "rm -f /etc/xray/server.crt /etc/xray/server.key"

# 配置语义预检放在证书生成之后：xray run -test 会真实加载 TLS 入站引用的证书文件
# 预检日志用 mktemp，避免 /tmp 固定文件名的符号链接攻击面
XRAY_TEST_LOG=$(mktemp 2>/dev/null || echo "/tmp/xray-test.$$.log")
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

# 确定 Nginx web 根目录（跨发行版）
if [ -d /usr/share/nginx/html ]; then
    WEB_ROOT="/usr/share/nginx/html"
else
    WEB_ROOT="/var/www/html"
fi
mkdir -p "$WEB_ROOT"

# 确定 Nginx 配置目录（Alpine 的 nginx 只 include /etc/nginx/http.d/，其余主流发行版为 conf.d/）
NGINX_CONF_DIR="/etc/nginx/conf.d"
if [ -d /etc/nginx/http.d ]; then
    NGINX_CONF_DIR="/etc/nginx/http.d"
fi

# ============================================
# 循环生成节点：REALITY_CDNS 中每个伪装 CDN x 3 种网络类型（当前默认 1 个 CDN = 3 个节点）
# 节点命名: <类型>-<CDN标签>（如 Reality-Apple-SWDIST），同类型节点归入对应分组
# ============================================
PROXY_BLOCKS=()
GROUP_REALITY=""
GROUP_TLS=""
GROUP_XHTTP=""
for entry in "${REALITY_CDNS[@]}"; do
    CDN_DOMAIN="${entry%%|*}"
    CDN_REST="${entry#*|}"
    CDN_PORT="${CDN_REST%%|*}"
    CDN_TAG="${CDN_REST#*|}"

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

# 分流规则集下载源（默认 jsdelivr CDN）
# 国内网络拉取规则失败时，可在部署前修改此变量为其他源，例如：
#   RULES_CDN_PREFIX="https://raw.githubusercontent.com/Loyalsoldier/clash-rules@release"
#   RULES_CDN_PREFIX="https://mirror.ghproxy.com/https://raw.githubusercontent.com/Loyalsoldier/clash-rules@release"
RULES_CDN_PREFIX="${RULES_CDN_PREFIX:-https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release}"

cat > "$WEB_ROOT/clash.yaml" << CLASHEOF
mixed-port: 7890
allow-lan: false
bind-address: '*'
mode: rule
log-level: info
external-controller: '127.0.0.1:9090'
# 延迟测试统一计时 + TCP 并发拨号，降低握手延迟
unified-delay: true
tcp-concurrent: true
# 全局 uTLS 指纹（无需每个节点单独指定）
global-client-fingerprint: chrome
# 启用进程匹配，applications 规则集中的 PROCESS-NAME 规则才能生效
find-process-mode: strict
# 记住手动选择的节点 + fake-ip 缓存，客户端重启不丢
profile:
  store-selected: true
  store-fake-ip: true

# ============================================
# DNS 优化 (Clash Meta / mihomo)
# - fake-ip 模式加速建连，避免 DNS 污染导致连错 IP
# - 国内域名走阿里/腾讯/114 公共 DNS，解析快
# - fallback 用明文 UDP（1.1.1.1/8.8.8.8）：respect-rules: true 会让 DNS
#   查询的「连接方式」遵循分流规则——1.1.1.1/8.8.8.8 不命中 cncidr/GEOIP,CN
#   → 落到规则链末尾的 MATCH,Proxy → DNS 查询经代理隧道发出，明文被隧道
#   加密保护，无需 DoH 二次加密（省一次 TLS 握手，且无 dns.google 解析依赖）。
#   ⚠ 隐患：此方案依赖 MATCH,Proxy 兜底。切勿将 1.1.1.1/8.8.8.8 加入
#      DIRECT/IP-CIDR 规则，否则 DNS 查询将明文直连被 GFW 投毒，被墙域名
#      会拿到假 IP 导致代理连失败。若改规则后无法保证，请改回 DoH 更稳妥。
# - fallback-filter 按 GeoIP/geosite 判定，被墙域名强制走 fallback
# ============================================
dns:
    enable: true
    ipv6: false
    default-nameserver: [223.5.5.5, 119.29.29.29, 114.114.114.114]
    enhanced-mode: fake-ip
    fake-ip-range: 198.18.0.1/16
    # fake-ip-filter：以下域名返回真实 IP（不走 fake-ip），防止 Windows NCSI
    # 网络连通性检测误判"无法访问 Internet"（TUN 模式关闭后缓存的 fake-ip 失效）
    fake-ip-filter:
      - "*.lan"
      - "*.local"
      - "+.msftconnecttest.com"
      - "+.msftncsi.com"
      - "+.apple.com"
      - "+.icloud.com"
    use-hosts: true
    respect-rules: true
    proxy-server-nameserver: [223.5.5.5, 119.29.29.29, 114.114.114.114]
    nameserver: [223.5.5.5, 119.29.29.29, 114.114.114.114]
    fallback: [1.1.1.1, 8.8.8.8]
    fallback-filter: { geoip: true, geoip-code: CN, geosite: [gfw], ipcidr: [240.0.0.0/4], domain: [+.google.com, +.facebook.com, +.youtube.com] }

proxies:
${CLASH_PROXIES}

proxy-groups:
  # 主入口：在三种网络类型分组之间切换（仅手动选择，无 url-test/fallback）
  - name: Proxy
    type: select
    proxies:
      - Reality
      - TLS
      - XHTTP
  # Reality 主力组（推荐）
  - name: Reality
    type: select
    proxies:
${GROUP_REALITY}  # TLS 备用组（自签证书）
  - name: TLS
    type: select
    proxies:
${GROUP_TLS}  # XHTTP 组（Reality 安全层，CDN 兼容）
  - name: XHTTP
    type: select
    proxies:
${GROUP_XHTTP}

# ============================================
# Rule Providers (Loyalsoldier/clash-rules)
# 与官方 README 完全一致的 13 个规则集（含 gfw / tld-not-cn），自动更新无需手动维护
# URL 前缀可通过 RULES_CDN_PREFIX 覆盖（见上方变量定义），文件结构不变
# ============================================
rule-providers:
  reject:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/reject.txt"
    path: ./ruleset/reject.yaml
    interval: 86400

  icloud:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/icloud.txt"
    path: ./ruleset/icloud.yaml
    interval: 86400

  apple:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/apple.txt"
    path: ./ruleset/apple.yaml
    interval: 86400

  google:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/google.txt"
    path: ./ruleset/google.yaml
    interval: 86400

  proxy:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/proxy.txt"
    path: ./ruleset/proxy.yaml
    interval: 86400

  direct:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/direct.txt"
    path: ./ruleset/direct.yaml
    interval: 86400

  private:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/private.txt"
    path: ./ruleset/private.yaml
    interval: 86400

  gfw:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/gfw.txt"
    path: ./ruleset/gfw.yaml
    interval: 86400

  tld-not-cn:
    type: http
    behavior: domain
    url: "${RULES_CDN_PREFIX}/tld-not-cn.txt"
    path: ./ruleset/tld-not-cn.yaml
    interval: 86400

  telegramcidr:
    type: http
    behavior: ipcidr
    url: "${RULES_CDN_PREFIX}/telegramcidr.txt"
    path: ./ruleset/telegramcidr.yaml
    interval: 86400

  cncidr:
    type: http
    behavior: ipcidr
    url: "${RULES_CDN_PREFIX}/cncidr.txt"
    path: ./ruleset/cncidr.yaml
    interval: 86400

  lancidr:
    type: http
    behavior: ipcidr
    url: "${RULES_CDN_PREFIX}/lancidr.txt"
    path: ./ruleset/lancidr.yaml
    interval: 86400

  applications:
    type: http
    behavior: classical
    url: "${RULES_CDN_PREFIX}/applications.txt"
    path: ./ruleset/applications.yaml
    interval: 86400

# ============================================
# Rules (白名单模式，未命中规则走代理)
# 规则条目与顺序严格对齐 Loyalsoldier 官方白名单模式；
# 官方示例中的 PROXY 对应本配置的 Proxy 分组（上方 proxy-groups 已定义）
# ============================================
rules:
  - RULE-SET,applications,DIRECT
  - DOMAIN,clash.razord.top,DIRECT
  - DOMAIN,yacd.haishan.me,DIRECT
  - RULE-SET,private,DIRECT
  - RULE-SET,reject,REJECT
  - RULE-SET,icloud,DIRECT
  - RULE-SET,apple,DIRECT
  - RULE-SET,google,Proxy
  - RULE-SET,proxy,Proxy
  - RULE-SET,direct,DIRECT
  - RULE-SET,lancidr,DIRECT
  - RULE-SET,cncidr,DIRECT
  - RULE-SET,telegramcidr,Proxy
  - GEOIP,LAN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,Proxy
CLASHEOF
add_rollback "rm -f '$WEB_ROOT/clash.yaml'"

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
# 同时生成 base64 编码版本（通用订阅格式，更多客户端支持）
# 兼容 BusyBox base64（不支持 -w 0，但默认单行输出）和 GNU base64
# 用 || 兜底，避免 set -e 在 -w 0 失败时直接退出
printf '%s' "$VLESS_LINKS" | base64 -w 0 > "$WEB_ROOT/nodes_base64.txt" 2>/dev/null \
    || printf '%s' "$VLESS_LINKS" | base64 | tr -d '\n' > "$WEB_ROOT/nodes_base64.txt"
add_rollback "rm -f '$WEB_ROOT/nodes.txt' '$WEB_ROOT/nodes_base64.txt'"
log "VLESS 通用订阅已生成: ${WEB_ROOT}/nodes.txt"

# ============================================
# 11. 配置 Nginx 订阅端点
# ============================================
step "配置 Nginx 订阅端点"

NGINX_CONF="$NGINX_CONF_DIR/proxy-sub.conf"

# 防御性创建目录：部分发行版（如极简 Alpine）的 nginx 包不一定预创建 conf.d
mkdir -p "$(dirname "$NGINX_CONF")"

# 彻底清理本脚本生成的旧配置
rm -f /etc/nginx/sites-enabled/proxy-sub 2>/dev/null || true
rm -f /etc/nginx/sites-enabled/proxy-sub-secure 2>/dev/null || true
rm -f /etc/nginx/sites-available/proxy-sub 2>/dev/null || true
rm -f /etc/nginx/sites-available/proxy-sub-secure 2>/dev/null || true
rm -f /etc/nginx/http.d/proxy-sub.conf 2>/dev/null || true
# 需要禁用的发行版默认 vhost（覆盖 conf.d / http.d / sites-enabled 布局）
DEFAULT_VHOSTS=(
    "/etc/nginx/conf.d/default.conf"
    "/etc/nginx/sites-available/default"
    "/etc/nginx/sites-enabled/default"
)
[ "$NGINX_CONF_DIR" = "/etc/nginx/http.d" ] && DEFAULT_VHOSTS=("/etc/nginx/http.d/default.conf" "${DEFAULT_VHOSTS[@]}")
# 恢复默认 vhost（供回滚栈 eval 调用；proxy-manager 卸载段有同等实现）
restore_nginx_default_vhosts() {
    for f in "${DEFAULT_VHOSTS[@]}"; do
        if [ -e "${f}.disabled-by-proxy" ] || [ -L "${f}.disabled-by-proxy" ]; then
            mv -f "${f}.disabled-by-proxy" "$f" 2>/dev/null || true
        fi
    done
    # 重建安装时删除的 sites-enabled/default 符号链接（Debian/Ubuntu 布局）
    if [ "${NGINX_DEFAULT_SYMLINK:-0}" = "1" ] && [ -e /etc/nginx/sites-available/default ] && [ ! -e /etc/nginx/sites-enabled/default ] && [ ! -L /etc/nginx/sites-enabled/default ]; then
        ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default 2>/dev/null || true
    fi
}

# Debian/Ubuntu 的 sites-enabled/default 是指向 sites-available/default 的符号链接，
# 若把符号链接与其目标都 mv 重命名，会留下指向不存在目标的悬空链接，
# nginx.conf 的 include /etc/nginx/sites-enabled/* 通配符匹配到它即报 emerg（nginx -t 失败）。
# 因此：符号链接只删除并记录（回滚/卸载时重建），真实文件才重命名为 .disabled-by-proxy。
NGINX_DEFAULT_SYMLINK=0
# 清理历史失败运行遗留的悬空符号链接，避免重复卡在同一处
if [ -L /etc/nginx/sites-enabled/default.disabled-by-proxy ] && [ ! -e /etc/nginx/sites-enabled/default.disabled-by-proxy ]; then
    rm -f /etc/nginx/sites-enabled/default.disabled-by-proxy
    NGINX_DEFAULT_SYMLINK=1
fi
for f in "${DEFAULT_VHOSTS[@]}"; do
    if [ -L "$f" ]; then
        rm -f "$f"
        if [ "$f" = "/etc/nginx/sites-enabled/default" ]; then
            NGINX_DEFAULT_SYMLINK=1
        fi
    elif [ -e "$f" ]; then
        mv -f "$f" "${f}.disabled-by-proxy" 2>/dev/null || true
    fi
done
add_rollback "restore_nginx_default_vhosts; service_manage restart nginx 2>/dev/null || service_manage start nginx 2>/dev/null || true"
service_manage stop nginx 2>/dev/null || true
sleep 1

# WEB_ROOT 已在 Clash 配置步骤中确定，确保目录存在
mkdir -p "$WEB_ROOT"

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
LIMIT_REQ_TEST="$NGINX_CONF_DIR/limit_req_test_$$.conf"
# 清理历史失败运行遗留的测试文件（非点文件名会被 *.conf 通配 include，
# 残留文件在未编译 limit_req 模块的 nginx 上会使后续 nginx -t 永久失败）
rm -f "$NGINX_CONF_DIR"/limit_req_test_*.conf
# shellcheck disable=SC2016  # $binary_remote_addr 是 nginx 变量，必须保持字面量
echo 'limit_req_zone $binary_remote_addr zone=_proxy_limit_req_test:1m rate=1r/s;' > "$LIMIT_REQ_TEST"
# 仅凭 "unknown directive" 判定模块缺失：nginx -t 整体失败也可能由用户其他配置的无关错误引起，
# 若按退出码判定会误判为无模块而静默放弃订阅限速（LC_ALL=C 保证错误文案稳定）
# 三态判定：模块缺失 / 模块可用但有其他配置告警（打印根因）/ 完全通过
LIMIT_REQ_TEST_ERR=$(nginx -t 2>&1 >/dev/null || true)
if echo "$LIMIT_REQ_TEST_ERR" | grep -q 'unknown directive "limit_req_zone"'; then
    NGINX_HAS_LIMIT_REQ=0
elif [ -n "$LIMIT_REQ_TEST_ERR" ]; then
    NGINX_HAS_LIMIT_REQ=1
    # 此前探测输出被吞进变量只做 grep，用户有其他坏配置时根因第一环不可见；
    # 如实打印，避免最终 nginx -t 失败时被误导性的端口占用结论带偏排查方向
    warn "nginx -t 探测发现与本脚本无关的配置问题（原始输出如下，最终测试仍会校验）："
    printf '%s\n' "$LIMIT_REQ_TEST_ERR"
else
    NGINX_HAS_LIMIT_REQ=1
fi
rm -f "$LIMIT_REQ_TEST"
LIMIT_REQ_ZONE=""
LIMIT_REQ_RULE=""
if [ "$NGINX_HAS_LIMIT_REQ" -eq 1 ]; then
    LIMIT_REQ_ZONE="limit_req_zone \$binary_remote_addr zone=proxy_sub_zone:10m rate=5r/s;"
    LIMIT_REQ_RULE="limit_req zone=proxy_sub_zone burst=10 nodelay;"
fi

# 创建订阅配置（使用 root+try_files 替代 alias，避免 Nginx 版本兼容性问题）
cat > "$NGINX_CONF" << NGINXEOF
${LIMIT_REQ_ZONE}

server {
    listen ${SUB_PORT};
    server_name _;

    # 隐藏 nginx 版本号，减少指纹信息
    server_tokens off;

    # 订阅端点不写访问日志，减少日志噪音并保护订阅路径隐私
    access_log off;

    # 安全头
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "DENY" always;
    add_header X-XSS-Protection "1; mode=block" always;

    # 只允许特定路径访问订阅
    location = /${SUB_PATH} {
        ${LIMIT_REQ_RULE}
        root ${WEB_ROOT};
        try_files /clash.yaml =404;
        default_type text/yaml;
        charset utf-8;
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

add_rollback "rm -f '$NGINX_CONF'; service_manage restart nginx 2>/dev/null || true"

if ! nginx -t 2>&1; then
    warn "Nginx 配置测试失败"
    rm -f "$NGINX_CONF"
    service_manage restart nginx 2>/dev/null || true
    error "Nginx 配置错误，请检查端口 ${SUB_PORT} 是否被占用"
fi
if ! service_manage restart nginx 2>/dev/null; then
    warn "Nginx 服务重启失败（配置已写入 ${NGINX_CONF}）"
    journalctl -u nginx --no-pager -n 20 2>/dev/null || true
    error "Nginx 服务重启失败，请检查上方日志"
fi

# ============================================
# 12. 配置服务限制并启动
# ============================================
step "配置服务并启动"

if command -v systemctl &>/dev/null; then
    mkdir -p /etc/systemd/system/xray.service.d
    # 注意：StartLimitBurst/StartLimitIntervalSec 是 [Unit] 段指令，放 [Service] 会被 systemd 忽略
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
    add_rollback "rm -f /etc/systemd/system/xray.service.d/limits.conf"

    mkdir -p /etc/systemd/system/nginx.service.d
    cat > /etc/systemd/system/nginx.service.d/limits.conf << 'SYSTEMD'
[Service]
LimitNOFILE=131072
SYSTEMD
    add_rollback "rm -f /etc/systemd/system/nginx.service.d/limits.conf"

    systemctl daemon-reload 2>/dev/null || true
fi

# 启动失败不在此处中断，交由下方 is_service_active 检查输出 journalctl 诊断后再统一报错
service_manage enable xray 2>/dev/null || true
service_manage restart xray 2>/dev/null || true

sleep 2

if is_service_active xray; then
    log "Xray 服务启动成功"
else
    # 证书权限自动修复重试（无论之前 chown 是否成功，统一以实际属主重设一次）
    if [ "$XRAY_USER_ORIG" != "root" ]; then
        warn "Xray 启动失败，尝试修复证书权限后重试..."
        ORIG_GROUP=$(id -gn "$XRAY_USER_ORIG" 2>/dev/null || echo "$XRAY_USER_ORIG")
        chown "${XRAY_USER_ORIG}:${ORIG_GROUP}" /etc/xray /etc/xray/server.key /etc/xray/server.crt 2>/dev/null || true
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

service_manage enable nginx 2>/dev/null || true
service_manage restart nginx 2>/dev/null || true

# ============================================
# 13. 创建管理脚本
# ============================================
step "创建管理脚本"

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
NGINX_DEFAULT_SYMLINK="${NGINX_DEFAULT_SYMLINK:-0}"
INSTALL_SERVER_IP="${SERVER_IP}"
ENVEOF
# env 含 SUB_PATH（订阅唯一路径，等同访问凭据），禁止其他用户读取
chmod 600 /etc/proxy-manager.env

cat > /usr/local/bin/proxy-manager << 'MGRSCRIPT'
#!/bin/bash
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
[ -f /etc/proxy-manager.env ] && . /etc/proxy-manager.env
PROXY_PORTS=${PROXY_PORTS:-"443 8443 8880"}
REALITY_PORTS=${REALITY_PORTS:-"443"}
CDN_LABELS=${CDN_LABELS:-"Apple-Update"}
NODE_TYPES=${NODE_TYPES:-"Reality TLS XHTTP"}
WEB_ROOT=${WEB_ROOT:-/usr/share/nginx/html}
NGINX_CONF_DIR=${NGINX_CONF_DIR:-/etc/nginx/conf.d}
SUB_PORT=${SUB_PORT:-10707}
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

    NGINX_CONF=""
    for conf in "$NGINX_CONF_DIR/proxy-sub.conf" /etc/nginx/http.d/proxy-sub.conf /etc/nginx/sites-available/proxy-sub-secure; do
        [ -f "$conf" ] && NGINX_CONF="$conf" && break
    done

    # env 值优先（部署时持久化，最可靠）；nginx 配置缺失/旧版 env 无 SUB_PATH 时退回 sed 提取（兼容无 grep -P 的系统）
    SUB_PORT=${SUB_PORT:-$(sed -n 's/.*listen \([0-9]*\).*/\1/p' "$NGINX_CONF" 2>/dev/null | head -1)}
    SUB_PATH=${SUB_PATH:-$(sed -n 's/.*location = \/\([a-zA-Z0-9_-]*\).*/\1/p' "$NGINX_CONF" 2>/dev/null | head -1)}

    PRIVATE_KEY=$(jq -r '.inbounds[0].streamSettings.realitySettings.privateKey' /usr/local/etc/xray/config.json 2>/dev/null)
    if [ -n "$PRIVATE_KEY" ] && [ "$PRIVATE_KEY" != "null" ]; then
        PUB_OUT=$(xray x25519 -i "$PRIVATE_KEY" 2>&1 || true)
        PUBLIC_KEY=$(echo "$PUB_OUT" | grep -iE '(public|公钥).*(key|密钥)' | sed -n 's/.*:[[:space:]]*//p' | tr -d '\r' | tr -d '[:space:]' | head -1)
        if [ -z "$PUBLIC_KEY" ]; then
            PUBLIC_KEY=$(echo "$PUB_OUT" | grep -oE '[A-Za-z0-9+/_-]{42,45}={0,2}' | head -1)
        fi
        [ -z "$PUBLIC_KEY" ] && PUBLIC_KEY="unknown"
    else
        PUBLIC_KEY="unknown"
    fi

    echo -e "${BLUE}========== 服务器信息 ==========${NC}"
    echo -e "${GREEN}IP:${NC}       ${SERVER_IP}"
    echo -e "${GREEN}UUID:${NC}     ${UUID}"
    echo -e "${GREEN}公钥:${NC}     ${PUBLIC_KEY}"
    echo ""
    echo -e "${BLUE}========== 订阅信息 ==========${NC}"
    echo -e "${GREEN}Clash 订阅 (Clash Meta / v2rayN 6.x+):${NC}"
    echo "  http://${SERVER_IP}:${SUB_PORT}/${SUB_PATH}"
    echo ""
    echo -e "${GREEN}VLESS 通用订阅 (v2rayN/v2rayNG/Shadowrocket 旧版):${NC}"
    echo "  http://${SERVER_IP}:${SUB_PORT}/${SUB_PATH}-vless"
    echo ""
    echo -e "${YELLOW}提示: 请确保云服务器安全组已放行端口 ${SUB_PORT}${NC}"
    echo -e "${YELLOW}警告：订阅链接默认走 HTTP 明文，可能被中间人截获。${NC}"
    echo -e "${YELLOW}建议仅在可信网络使用，或通过 SFTP/SCP 直接下载 ${WEB_ROOT:-/usr/share/nginx/html}/clash.yaml 到本地。${NC}"
    echo ""
    echo -e "${BLUE}========== 节点信息 ==========${NC}"
    local _ncount _i _label _port
    _ncount=$(echo $CDN_LABELS | wc -w)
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

port_check() {
    local port=$1
    if command -v ss &>/dev/null; then
        ss -tlnp | grep -q ":${port} "
    elif command -v netstat &>/dev/null; then
        netstat -tlnp 2>/dev/null | grep -q ":${port} "
    else
        false
    fi
}

# 提取订阅地址（供 sub 命令使用）
get_sub_url() {
    local conf=""
    # 查找清单与 show_info() 保持一致（含 Alpine 的 http.d 布局兜底）
    for c in "$NGINX_CONF_DIR/proxy-sub.conf" /etc/nginx/http.d/proxy-sub.conf /etc/nginx/sites-available/proxy-sub-secure; do
        [ -f "$c" ] && conf="$c" && break
    done
    [ -z "$conf" ] && return 1
    local port path ip
    port=$(sed -n 's/.*listen \([0-9]*\).*/\1/p' "$conf" 2>/dev/null | head -1)
    path=$(sed -n 's/.*location = \/\([a-zA-Z0-9_-]*\).*/\1/p' "$conf" 2>/dev/null | head -1)
    ip=$(get_server_ip)
    [ "$ip" = "unknown" ] && ip="<服务器IP>"
    if [ -n "$port" ] && [ -n "$path" ]; then
        echo -e "${GREEN}Clash 订阅 (Clash Meta / v2rayN 6.x+):${NC}"
        echo "  http://${ip}:${port}/${path}"
        echo ""
        echo -e "${GREEN}VLESS 通用订阅 (v2rayN/v2rayNG/Shadowrocket 旧版):${NC}"
        echo "  http://${ip}:${port}/${path}-vless"
        echo ""
        echo -e "${YELLOW}警告：订阅链接默认走 HTTP 明文，可能被中间人截获。${NC}"
        echo -e "${YELLOW}建议仅在可信网络使用，或通过 SFTP/SCP 直接下载 ${WEB_ROOT:-/usr/share/nginx/html}/clash.yaml 到本地。${NC}"
    fi
}

test_config() {
    echo -e "${BLUE}========== 配置测试 ==========${NC}"
    if xray run -test -config /usr/local/etc/xray/config.json >/dev/null 2>&1; then
        echo -e "Xray 配置:  ${GREEN}通过${NC}"
    else
        echo -e "Xray 配置:  ${RED}失败${NC}"
        xray run -test -config /usr/local/etc/xray/config.json 2>&1 | tail -5
    fi
    if nginx -t >/dev/null 2>&1; then
        echo -e "Nginx 配置: ${GREEN}通过${NC}"
    else
        echo -e "Nginx 配置: ${RED}失败${NC}"
        nginx -t 2>&1 | tail -5
    fi
}

case "$1" in
    status)
        echo -e "${GREEN}=== Xray 服务状态 ===${NC}"
        if is_service_active xray; then echo "Xray: 运行中"; else echo "Xray: 未运行"; fi
        echo ""
        echo -e "${GREEN}=== Nginx 服务状态 ===${NC}"
        if is_service_active nginx; then echo "Nginx: 运行中"; else echo "Nginx: 未运行"; fi
        echo ""
        echo -e "${GREEN}=== 端口监听 ===${NC}"
        for port in $PROXY_PORTS; do
            if port_check "$port"; then echo -e "  端口 ${port}: ${GREEN}正常${NC}"; else echo -e "  端口 ${port}: ${RED}未监听${NC}"; fi
        done
        if port_check "$SUB_PORT"; then echo -e "  端口 ${SUB_PORT} (订阅): ${GREEN}正常${NC}"; else echo -e "  端口 ${SUB_PORT} (订阅): ${RED}未监听${NC}"; fi
        ;;
    restart)
        echo -e "${YELLOW}重启服务...${NC}"
        service_manage restart xray
        service_manage restart nginx
        echo -e "${GREEN}服务已重启${NC}"
        ;;
    stop)
        echo -e "${YELLOW}停止服务...${NC}"
        service_manage stop xray
        service_manage stop nginx
        echo -e "${GREEN}服务已停止${NC}"
        ;;
    start)
        echo -e "${YELLOW}启动服务...${NC}"
        service_manage start xray
        service_manage start nginx
        echo -e "${GREEN}服务已启动${NC}"
        ;;
    config)
        echo -e "${GREEN}Xray 配置 (privateKey 已脱敏，完整密钥请用 root 查看原文件):${NC}"
        jq '(.inbounds[] | select(.streamSettings.realitySettings.privateKey) | .streamSettings.realitySettings.privateKey) = "***REDACTED***"' /usr/local/etc/xray/config.json
        ;;
    rules)
        RULES_PATH="${WEB_ROOT:-/usr/share/nginx/html}/clash.yaml"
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
        get_sub_url || echo -e "${RED}未找到订阅配置${NC}"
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
        service_manage stop xray 2>/dev/null || true
        service_manage stop nginx 2>/dev/null || true
        service_manage disable xray 2>/dev/null || true
        rm -f /usr/local/etc/xray/config.json
        rm -f /etc/xray/server.crt /etc/xray/server.key
        rm -f "$NGINX_CONF_DIR/proxy-sub.conf"
        rm -f /etc/nginx/conf.d/proxy-sub.conf 2>/dev/null || true
        rm -f /etc/nginx/http.d/proxy-sub.conf 2>/dev/null || true
        rm -f /etc/nginx/sites-available/proxy-sub-secure
        rm -f /etc/nginx/sites-enabled/proxy-sub-secure
        # 恢复安装时被重命名禁用的发行版默认 vhost（如有）
        # 清单与安装时 DEFAULT_VHOSTS 对齐：显式列出 conf.d/default.conf，
        # 避免 env 丢失导致 NGINX_CONF_DIR 回退 http.d 时漏恢复
        for f in "$NGINX_CONF_DIR/default.conf" /etc/nginx/conf.d/default.conf /etc/nginx/http.d/default.conf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default; do
            if [ -e "${f}.disabled-by-proxy" ] || [ -L "${f}.disabled-by-proxy" ]; then
                mv -f "${f}.disabled-by-proxy" "$f" 2>/dev/null || true
            fi
        done
        # 重建安装时删除的 sites-enabled/default 符号链接（Debian/Ubuntu 布局）
        if [ "${NGINX_DEFAULT_SYMLINK:-0}" = "1" ] && [ -e /etc/nginx/sites-available/default ] && [ ! -e /etc/nginx/sites-enabled/default ] && [ ! -L /etc/nginx/sites-enabled/default ]; then
            ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default 2>/dev/null || true
        fi
        # 删除订阅文件：优先用部署时记录的 WEB_ROOT，回退到两个常见路径兜底
        rm -f "${WEB_ROOT:-/usr/share/nginx/html}/clash.yaml" 2>/dev/null || true
        rm -f /var/www/html/clash.yaml 2>/dev/null || true
        rm -f /usr/share/nginx/html/clash.yaml 2>/dev/null || true
        # 清理 VLESS 通用订阅文件
        rm -f "${WEB_ROOT:-/usr/share/nginx/html}/nodes.txt" 2>/dev/null || true
        rm -f "${WEB_ROOT:-/usr/share/nginx/html}/nodes_base64.txt" 2>/dev/null || true
        rm -f /var/www/html/nodes.txt 2>/dev/null || true
        rm -f /var/www/html/nodes_base64.txt 2>/dev/null || true
        rm -f /usr/share/nginx/html/nodes.txt 2>/dev/null || true
        rm -f /usr/share/nginx/html/nodes_base64.txt 2>/dev/null || true
        rm -f /usr/local/bin/proxy-manager
        rm -f /etc/sysctl.d/99-proxy-optimized.conf
        rm -f /etc/security/limits.d/99-proxy.conf
        # 只删除本脚本写入的 drop-in，目录内若有用户自定义配置则保留（与 nginx 处理一致）
        rm -f /etc/systemd/system/xray.service.d/limits.conf
        rmdir /etc/systemd/system/xray.service.d 2>/dev/null || true
        # 只删除本脚本写入的 drop-in，目录内若有用户自定义配置则保留
        rm -f /etc/systemd/system/nginx.service.d/limits.conf
        rmdir /etc/systemd/system/nginx.service.d 2>/dev/null || true
        rm -f /etc/proxy-manager.env
        if command -v systemctl &>/dev/null; then
            systemctl daemon-reload 2>/dev/null || true
        fi
        # 卸载 Xray：先下载卸载脚本到临时文件，校验非空后执行
        # 避免直接 bash -c "$(curl)" 模式：curl 失败时 bash -c "" 返回 0，会误判为卸载成功
        # 用 bash tmpfile remove（不带 @）：file 成为 $0，remove 成为 $1
        XRAY_UNINSTALL_TMP=$(mktemp 2>/dev/null || echo "/tmp/xray-uninstall.$$.sh")
        if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 120 "https://github.com/XTLS/Xray-install/raw/main/install-release.sh" -o "$XRAY_UNINSTALL_TMP" 2>/dev/null && [ -s "$XRAY_UNINSTALL_TMP" ]; then
            bash "$XRAY_UNINSTALL_TMP" remove 2>/dev/null || warn "Xray 卸载脚本执行失败，请手动清理 /usr/local/bin/xray 和 systemd 服务文件"
        else
            warn "无法下载 Xray 卸载脚本（GitHub 不可达），请手动执行: bash -c \"\$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)\" @ remove"
        fi
        rm -f "$XRAY_UNINSTALL_TMP"
        sysctl --system >/dev/null 2>&1 || true
        # 恢复配置后重启 nginx，使默认 vhost 恢复生效、订阅端点移除
        service_manage restart nginx 2>/dev/null || true
        echo -e "${YELLOW}提示: 内核优化参数已从配置文件移除，已加载到内存的值将在重启后完全恢复${NC}"
        if [ -f /swapfile ]; then
            echo -e "${YELLOW}提示: 本脚本创建的 Swap（/swapfile 及 fstab 对应行）属系统级增强，卸载代理时有意保留；"
            echo -e "如需移除请手动执行 swapoff /swapfile、rm -f /swapfile 并删除 fstab 对应行${NC}"
        fi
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

chmod +x /usr/local/bin/proxy-manager
# 将单一版本源写入已生成的管理脚本（heredoc 为引用 quoted 形态，不做变量展开）
sed -i "s/__MGR_VERSION__/${SCRIPT_VERSION}/g" /usr/local/bin/proxy-manager 2>/dev/null || true
add_rollback "rm -f /usr/local/bin/proxy-manager"

# ============================================
# 14. 防火墙放行与健康检查
# ============================================
step "防火墙放行与健康检查"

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

HEALTH_OK=1
if is_service_active xray; then log "Xray: 运行中"; else warn "Xray: 未运行"; HEALTH_OK=0; fi
if is_service_active nginx; then log "Nginx: 运行中"; else warn "Nginx: 未运行"; HEALTH_OK=0; fi
for port in "${PROXY_PORTS[@]}"; do
    if check_port "$port"; then log "端口 ${port}: 正常"; else warn "端口 ${port}: 未监听"; HEALTH_OK=0; fi
done
# curl 连接失败时自身已输出 000 且退出码非 0，不可再 || echo "000"（会拼接成 000000）
SUB_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${SUB_PORT}/${SUB_PATH}" 2>/dev/null || true)
SUB_HTTP_CODE=${SUB_HTTP_CODE:-000}
# 127.0.0.1 不通时回退 localhost（IPv6-only 或 loopback 特殊配置环境）
if [ "$SUB_HTTP_CODE" != "200" ]; then
    SUB_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${SUB_PORT}/${SUB_PATH}" 2>/dev/null || true)
    SUB_HTTP_CODE=${SUB_HTTP_CODE:-000}
fi
if [ "$SUB_HTTP_CODE" = "200" ]; then
    log "订阅端点 (Clash): 可访问"
else
    warn "订阅端点 (Clash): HTTP ${SUB_HTTP_CODE}（不可访问）"
    HEALTH_OK=0
fi
VLESS_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${SUB_PORT}/${SUB_PATH}-vless" 2>/dev/null || true)
VLESS_HTTP_CODE=${VLESS_HTTP_CODE:-000}
if [ "$VLESS_HTTP_CODE" != "200" ]; then
    VLESS_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${SUB_PORT}/${SUB_PATH}-vless" 2>/dev/null || true)
    VLESS_HTTP_CODE=${VLESS_HTTP_CODE:-000}
fi
if [ "$VLESS_HTTP_CODE" = "200" ]; then
    log "订阅端点 (VLESS): 可访问"
else
    warn "订阅端点 (VLESS): HTTP ${VLESS_HTTP_CODE}（不可访问）"
    HEALTH_OK=0
fi

[ "$HEALTH_OK" -eq 0 ] && warn "部分服务异常，请检查日志: proxy-manager log"

DEPLOY_SUCCESS=1

# 部署成功，清理覆盖安装前的配置备份
rm -f /usr/local/etc/xray/config.json.prevbak /etc/xray/server.crt.prevbak /etc/xray/server.key.prevbak 2>/dev/null || true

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
echo -e "${YELLOW}主组 Proxy 下分 Reality / TLS / XHTTP 三个分组，每组 ${#REALITY_CDNS[@]} 个节点${NC}"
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
