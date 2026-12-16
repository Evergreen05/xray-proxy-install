#!/bin/bash
# Offline stand-ins for services, packages, downloads and the Xray binary.
set -eu
case "${0##*/}" in
    df)
        printf 'Filesystem 1M-blocks Used Available Use%% Mounted on\nroot 20000 100 %s 1%% /\n' "${FREE_MB:-19900}"
        ;;
    fallocate|dd|mkswap|swapon|swapoff)
        cmd=${0##*/}
        echo "$cmd $*" >> "$ROOT/swap-actions"
        [[ "$FAIL" != "$cmd" ]] || exit 1
        case "$cmd" in
            fallocate) printf '%s\n' "$2" > "$3" ;;
            dd) printf '%s\n' "$4" > "$ROOT/swapfile" ;;
            swapon) echo "$1 file 1024 0 -2" >> "$ROOT/proc/swaps" ;;
            swapoff) echo "Filename Type Size Used Priority" > "$ROOT/proc/swaps" ;;
        esac
        ;;
    apt-get)
        echo "$*" >> "$ROOT/packages"
        if [[ $1 == install && $FAIL == packages ]]; then exit 1; fi
        ;;
    sysctl)
        case "$1" in
            -n) echo 2097152 ;;
            net.ipv4.tcp_congestion_control) echo bbr ;;
        esac
        ;;
    sleep) ;;
    timeout) echo 'TLSv1.3 X25519 ALPN protocol: h2' ;;
    xray)
        case "$1" in
            version) echo "Xray test" ;;
            uuid) echo '12345678-1234-4321-8765-123456789abc' ;;
            x25519)
                [[ $# -eq 1 ]] || exit 1
                printf 'PrivateKey: %s\nPassword (PublicKey): %s\nHash32: unknown\n' "$PRIVATE" "$PUBLIC"
                ;;
            run) [[ "$FAIL" != config ]] ;;
        esac
        ;;
    nginx)
        [[ "$FAIL" != nginx ]] || exit 1
        echo 'nginx: configuration file test is successful' >&2
        ;;
    systemctl)
        echo "$*" >> "$ROOT/actions"
        case "$1" in
            is-active) [[ -f "$ROOT/$3.active" ]] ;;
            stop)
                rm -f "$ROOT/$2.active"
                if [[ $2 == xray ]]; then : > "$ROOT/proc/net/tcp"; fi
                ;;
            restart|start)
                if [[ "$FAIL" == restart && $2 == nginx ]]; then exit 1; fi
                touch "$ROOT/$2.active"
                if [[ $2 == xray ]]; then
                    jq -r '.inbounds[].port' "$ROOT/usr/local/etc/xray/config.json" |
                        while read -r port; do printf '0: 00000000:%04X 00000000:0000 0A\n' "$port"; done > "$ROOT/proc/net/tcp"
                fi
                ;;
        esac
        ;;
    curl)
        case "$*" in
            *install-release.sh*)
                [[ "$FAIL" != download ]] || exit 1
                while [[ "$1" != -o ]]; do shift; done
                cat > "$2" <<'EOF'
case "$1" in
    install)
        [[ "$FAIL" != core ]] || exit 1
        ln -sf "$ROOT/mock" "$ROOT/bin/xray"
        ;;
    remove)
        [[ "$FAIL" != remove ]] || exit 1
        rm -f "$ROOT/bin/xray" "$ROOT/xray.active"
        ;;
esac
EOF
                ;;
            *http_code*)
                [[ "$*" == *'--noproxy *'* && "$*" == *'--max-time '* ]] || exit 1
                while [[ "$1" != -o ]]; do shift; done
                read -r url
                if [[ "$url" == *-vless* ]]; then
                    file=nodes_base64.txt
                else
                    file=clash.yaml
                fi
                cp "$ROOT/var/lib/xray-proxy/subscriptions/$file" "$2"
                if [[ "$FAIL" == content && $file == nodes_base64.txt ]]; then echo wrong > "$2"; fi
                echo 200
                ;;
            *) echo 192.0.2.1 ;;
        esac
        ;;
    *) exit 1 ;;
esac
