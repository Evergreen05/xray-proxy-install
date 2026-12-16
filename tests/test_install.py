"""Exercise the installer in a temporary tree with no network or system services."""
import base64
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import time
import unittest

import yaml


HERE = Path(__file__).resolve().parent
SOURCE = (HERE.parent / "install.sh").read_text()
PRIVATE = "A" * 43
PUBLIC = "B" * 43


class InstallerTest(unittest.TestCase):
    def setUp(self):
        self.assertNotEqual(os.geteuid(), 0, "Run tests as an unprivileged Linux user")
        tmp = tempfile.TemporaryDirectory(prefix="installer-", dir="/tmp")
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name)
        self.env = dict(PATH=str(root / "bin"), ROOT=str(root), TMPDIR=str(root / "tmp"),
                        PRIVATE=PRIVATE, PUBLIC=PUBLIC, LD_LIBRARY_PATH=os.getenv("LD_LIBRARY_PATH", ""))
        for folder in ("bin", "tmp", "run", "proc/net", "etc/sysctl.d", "etc/nginx/conf.d",
                       "etc/nginx/sites-enabled", "usr/local/bin", "var/www/html"):
            (root / folder).mkdir(parents=True)
        # Restrict PATH so an unmocked service or package command can never reach the host.
        for name in ("awk base64 bash cat chgrp chmod chown cmp cp cut date grep head id jq ln mkdir "
                     "mktemp mv openssl printf rm rmdir sed stat tail touch tr wc").split():
            tool = shutil.which(name)
            self.assertIsNotNone(tool, name)
            (root / "bin" / name).symlink_to(tool)
        shutil.copyfile(HERE / "mock.sh", root / "mock")
        (root / "mock").chmod(0o700)
        for name in ("apt-get curl nginx sleep sysctl systemctl timeout "
                     "df fallocate dd mkswap swapon swapoff").split():
            (root / "bin" / name).symlink_to(root / "mock")
        (root / "proc/net/tcp").touch()
        self.meminfo = root / "proc/meminfo"
        self.meminfo.write_text("MemTotal: 2097152 kB\nSwapTotal: 0 kB\n")
        self.swaps = root / "proc/swaps"
        self.swaps.write_text("Filename Type Size Used Priority\n")
        self.fstab = root / "etc/fstab"
        self.fstab.write_text("# mounted filesystems\n")
        self.swapfile = root / "swapfile"
        self.swap_events = root / "swap-actions"
        self.sysctl = root / "etc/sysctl.d/99-proxy-optimized.conf"
        (root / "etc/nginx/nginx.conf").write_text(f"user test {os.getgid()};\n")
        (root / "etc/nginx/sites-enabled/default").symlink_to("../my-default")
        (root / "etc/nginx/my-default").write_text("# existing site\n")
        (root / "var/www/html/nodes.txt").write_text("unrelated")
        self.env_file = root / "etc/proxy-manager.env"
        self.config = root / "usr/local/etc/xray/config.json"
        self.nginx = root / "etc/nginx/conf.d/proxy-sub.conf"
        self.manager = root / "usr/local/bin/proxy-manager"
        self.sub = root / "var/lib/xray-proxy/subscriptions"
        self.script = root / "install.sh"
        paths = r'/usr/local/|/usr/share/nginx/|/etc/|/var/|/proc/net/|/run"|/tmp"|/usr/lib/systemd/|/lib/systemd/'
        paths += r'|/proc/meminfo|/proc/swaps|/swapfile|/swap\.img'
        script = re.sub(paths, lambda m: str(root) + m[0], SOURCE)
        script = script.replace('HEALTH_OK=1', 'if [[ $FAIL == signal ]]; then kill -TERM "$$"; fi\nHEALTH_OK=1')
        self.script.write_text(script.replace('[[ $EUID -eq 0 ]]', 'true'))

    def invoke(self, *args, fail="", status=0):
        result = subprocess.run(["bash", *args], cwd=self.root, env=dict(self.env, FAIL=fail),
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=20)
        self.assertEqual(result.returncode, status, result.stdout)
        self.assertNotIn(PRIVATE, result.stdout)
        self.assertNotIn("command not found", result.stdout)
        self.assertFalse(list((self.root / "tmp").iterdir()))
        self.assertFalse(list((self.root / "run").iterdir()))
        return result.stdout

    def install(self):
        out = self.invoke(self.script, "-y")
        self.assertIn("部署完成", out)
        self.assertNotIn("配置问题", out)
        self.assertTrue((self.root / "etc/nginx/sites-enabled/default").is_symlink())

    def test_swap_and_network_defaults(self):
        self.meminfo.write_text("MemTotal: 2099072 kB\nSwapTotal: 0 kB\n")
        self.install()
        self.assertEqual(self.swapfile.read_text(), "1024M\n")
        self.assertEqual(self.swapfile.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.fstab.read_text().count(" none swap "), 1)
        actions = self.swap_events.read_bytes()
        previous = self.fstab.read_bytes()
        settings = self.sysctl.read_text()
        self.assertIn("500Mbps", settings)
        self.assertIn("net.core.rmem_max=6250000", settings)
        self.assertIn("net.core.somaxconn=16384", settings)
        self.assertNotIn("vm.swappiness", settings)
        self.install()
        self.assertEqual(self.fstab.read_bytes(), previous)
        self.assertEqual(self.swap_events.read_bytes(), actions)
        # Exercise interactive defaults with EOF at the prompts.
        self.script.write_text(self.script.read_text().replace("&& [ ! -t 0 ]", "&& false"))
        self.invoke(self.script)
        self.assertEqual(self.sysctl.read_text(), settings)
        self.assertEqual(self.swap_events.read_bytes(), actions)

    def test_existing_swap_is_never_modified(self):
        cases = [
            (self.meminfo, "MemTotal: 2097152 kB\nSwapTotal: 256 kB\n"),
            (self.swaps, "Filename Type Size Used Priority\n/dev/zram0 partition 10000 0 10\n"),
            (self.fstab, "# boot\nUUID=abc none swap noauto 0 0\n"),
            (self.swapfile, "existing, inactive"),
            (self.root / "swap.img", "existing, inactive"),
            (self.root / "etc/systemd/system/swap-test.swap", "[Swap]\n"),
        ]
        for path, content in cases:
            with self.subTest(path=path):
                old = path.read_text() if path.exists() else None
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content)
                fstab = self.fstab.read_bytes()
                self.assertIn("保持原配置", self.invoke(self.script, "-y", fail="packages", status=1))
                self.assertFalse(self.swap_events.exists())
                self.assertEqual(path.read_text(), content)
                self.assertEqual(self.fstab.read_bytes(), fstab)
                if old is None:
                    path.unlink()
                else:
                    path.write_text(old)
        self.swapfile.symlink_to("missing")
        self.invoke(self.script, "-y", fail="packages", status=1)
        self.assertTrue(self.swapfile.is_symlink())
        self.assertFalse(self.swap_events.exists())

    def test_swap_failures_and_rollback(self):
        original = self.fstab.read_bytes()
        self.env["FREE_MB"] = "1150"
        self.assertIn("空间不足", self.invoke(self.script, "-y", fail="packages", status=1))
        self.assertFalse(self.swap_events.exists())
        self.env.pop("FREE_MB")
        for failure in ("mkswap", "swapon"):
            with self.subTest(failure=failure):
                self.assertIn("部署完成", self.invoke(self.script, "-y", fail=failure))
                self.assertFalse(self.swapfile.exists())
                self.assertEqual(self.fstab.read_bytes(), original)
        self.invoke(self.script, "-y", fail="packages", status=1)
        self.assertIn("swapoff ", self.swap_events.read_text())
        self.assertFalse(self.swapfile.exists())
        self.assertEqual(self.fstab.read_bytes(), original)

    def test_local_only_no_web_service(self):
        (self.root / "bin/nginx").unlink()
        (self.root / "proc/net/tcp").write_text(f"0: 00000000:{10707:04X} 00000000:0000 0A\n")
        out = self.invoke(self.script, "--local-only", "-y")
        self.assertNotIn("http://192.0.2.1:", out)
        self.assertFalse(self.nginx.exists())
        self.assertNotIn("nginx", (self.root / "packages").read_text())
        for name in ("nodes.txt", "nodes_base64.txt", "clash.yaml"):
            self.assertEqual((self.sub / name).stat().st_mode & 0o777, 0o600)
        self.assertIn("clash.yaml", self.invoke(self.manager, "sub"))
        self.assertNotIn("10707", self.invoke(self.manager, "info"))
        self.assertIn('SUB_PATH=""', self.env_file.read_text())
        self.assertNotIn("Nginx", self.invoke(self.manager, "status"))
        self.invoke(self.manager, "test")
        self.invoke(self.manager, "restart")
        self.invoke(self.script, "--update-subscription")
        self.invoke(self.script, "-y")
        self.assertFalse(self.nginx.exists())
        self.invoke(self.manager, "uninstall", "-y")
        self.assertNotIn("nginx", (self.root / "actions").read_text())
        self.assertTrue(self.swapfile.exists())

    def test_subscription_port_and_private_routing(self):
        for port in ("0", "65536", "0443", "8443", "abc"):
            self.env["SUB_PORT"] = port
            self.assertIn("SUB_PORT", self.invoke(self.script, "-y", status=1))
        self.env["SUB_PORT"] = "12080"
        self.install()
        self.assertIn("listen 12080;", self.nginx.read_text())
        self.assertIn(":12080/", self.invoke(self.manager, "sub"))
        self.env.pop("SUB_PORT")
        self.install()
        self.assertIn("listen 12080;", self.nginx.read_text())
        config = json.loads(self.config.read_text())
        self.assertEqual(config["routing"]["domainStrategy"], "IPOnDemand")
        block, direct = config["routing"]["rules"]
        self.assertEqual(block["outboundTag"], "block")
        self.assertEqual(direct["outboundTag"], "direct")
        for prefix in ("127.0.0.0/8", "169.254.0.0/16", "10.0.0.0/8", "::1/128", "fc00::/7"):
            self.assertIn(prefix, block["ip"])
        self.assertIn("旧端点", self.invoke(self.script, "--local-only", status=1))

    def test_install_and_manager(self):
        self.install()
        self.assertEqual(json.loads(self.config.read_text())["inbounds"][0]
                         ["streamSettings"]["realitySettings"]["privateKey"], PRIVATE)
        self.assertEqual(base64.b64decode((self.sub / "nodes_base64.txt").read_bytes()),
                         (self.sub / "nodes.txt").read_bytes())
        for path in (self.config, self.env_file, self.nginx, self.sub / "nodes.txt"):
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.sub / "clash.yaml").stat().st_mode & 0o777, 0o640)
        self.assertIn(PUBLIC, self.invoke(self.manager, "info"))
        self.invoke(self.manager, "config")
        self.assertIn("正常", self.invoke(self.manager, "status"))
        self.invoke(self.manager, "test")
        for err in ("config", "nginx"):
            self.invoke(self.manager, "test", fail=err, status=1)
        self.invoke(self.manager, "restart", fail="restart", status=1)
        urls = self.invoke(self.manager, "sub")
        self.assertIn("http://192.0.2.1:10707/", urls)
        self.nginx.unlink()
        self.assertEqual(urls, self.invoke(self.manager, "sub"))
        self.env_file.unlink()
        self.invoke(self.manager, "sub", status=1)

    def test_clash_routing_and_dns(self):
        self.install()
        cfg = yaml.safe_load((self.sub / "clash.yaml").read_text())
        nodes = [n["name"] for n in cfg["proxies"]]
        groups = {g["name"]: g for g in cfg["proxy-groups"]}
        self.assertEqual(len(groups), len(cfg["proxy-groups"]))
        self.assertEqual(groups["Proxy"]["proxies"][0], "Auto")
        auto = groups["Auto"]
        self.assertEqual(auto["type"], "fallback")
        self.assertEqual(set(groups), {"Proxy", "Auto"})
        self.assertCountEqual(groups["Proxy"]["proxies"][1:], nodes)
        self.assertEqual(auto["proxies"], [n for n in nodes if not n.startswith("TLS-")])
        for key in ("global-client-fingerprint", "mixed-port", "external-controller",
                    "allow-lan"):
            self.assertNotIn(key, cfg)
        self.assertEqual(cfg["find-process-mode"], "strict")
        targets = set(nodes) | groups.keys() | {"REJECT", "DIRECT"}
        for group in groups.values():
            self.assertTrue(set(group["proxies"]) <= targets, group)

        # Local traffic and system probes must work before providers finish loading.
        lan = ["localhost", "lan", "local", "home.arpa"]
        probes = ["msftconnecttest.com", "msftncsi.com"]
        android = ["connectivitycheck.gstatic.com", "connectivitycheck.android.com"]
        ipv4 = ["127.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16",
                "172.16.0.0/12", "192.168.0.0/16"]
        ipv6 = ["::1/128", "fc00::/7", "fe80::/10"]
        rules = cfg["rules"]
        self.assertEqual(rules, [
            *(f"DOMAIN-SUFFIX,{domain},DIRECT" for domain in lan + probes),
            "DOMAIN,captive.apple.com,DIRECT",
            *(f"DOMAIN,{domain},DIRECT" for domain in android),
            "DOMAIN-SUFFIX,pool.ntp.org,DIRECT",
            "DOMAIN,time.windows.com,DIRECT",
            "DOMAIN,time.apple.com,DIRECT",
            "DOMAIN,time.android.com,DIRECT",
            *(f"IP-CIDR,{net},DIRECT,no-resolve" for net in ipv4),
            *(f"IP-CIDR6,{net},DIRECT,no-resolve" for net in ipv6),
            # Keep the original provider order, IP resolution and GeoIP fallback.
            "RULE-SET,applications,DIRECT",
            "DOMAIN,clash.razord.top,DIRECT",
            "DOMAIN,yacd.haishan.me,DIRECT",
            "RULE-SET,private,DIRECT",
            "RULE-SET,reject,REJECT",
            "RULE-SET,icloud,DIRECT",
            "RULE-SET,apple,DIRECT",
            "RULE-SET,google,Proxy",
            "RULE-SET,proxy,Proxy",
            "RULE-SET,direct,DIRECT",
            "RULE-SET,lancidr,DIRECT",
            "RULE-SET,cncidr,DIRECT",
            "RULE-SET,telegramcidr,Proxy",
            "GEOIP,LAN,DIRECT",
            "GEOIP,CN,DIRECT",
            "MATCH,Proxy",
        ])
        providers = cfg["rule-providers"]
        referenced = {r.split(",")[1] for r in rules if r.startswith("RULE-SET,")}
        self.assertEqual(set(providers), referenced)
        prefix = "https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release"
        for name, provider in providers.items():
            expected = "ipcidr" if name.endswith("cidr") else "domain"
            if name == "applications":
                expected = "classical"
            self.assertEqual(provider["behavior"], expected)
            self.assertEqual(provider["url"], f"{prefix}/{name}.txt")
            self.assertEqual(provider["interval"], 86400)
            self.assertEqual(provider["path"], f"./ruleset/{name}.yaml")

        self.assertNotIn("ipv6", cfg)
        primary = ["223.5.5.5", "119.29.29.29", "114.114.114.114"]
        self.assertEqual(cfg["dns"], {
            "enable": True, "ipv6": False,
            "enhanced-mode": "fake-ip", "fake-ip-range": "198.18.0.1/16",
            "fake-ip-filter": [*(f"+.{domain}" for domain in lan + probes),
                               "+.apple.com", "+.icloud.com", *android,
                               "+.pool.ntp.org", "time.windows.com", "time.android.com"],
            "nameserver-policy": {**{f"+.{domain}": "system" for domain in lan},
                                  "rule-set:private": "system"},
            "use-hosts": True, "respect-rules": True,
            "default-nameserver": primary, "proxy-server-nameserver": primary,
            "nameserver": primary, "fallback": ["1.1.1.1", "8.8.8.8"],
            "fallback-filter": {
                "geoip": True, "geoip-code": "CN", "geosite": ["gfw"],
                "ipcidr": ["240.0.0.0/4"],
                "domain": ["+.google.com", "+.facebook.com", "+.youtube.com"],
            },
        })

    def test_ipv6_compatibility(self):
        self.install()
        path = self.sub / "clash.yaml"
        default = path.read_bytes()
        # v4.7.2 wrote a global false even with no environment override.
        previous = default.replace(b"mode: rule\n", b"mode: rule\nipv6: false\n")
        path.write_bytes(previous)
        self.invoke(self.script, "--update-subscription")
        self.assertFalse(yaml.safe_load(path.read_text())["ipv6"])
        for mode in ("auto", "true", "false", "auto"):
            self.env["CLASH_IPV6"] = mode
            self.invoke(self.script, "--update-subscription")
            cfg = yaml.safe_load(path.read_text())
            self.assertIs(cfg["dns"]["ipv6"], mode == "true")
            if mode == "auto":
                self.assertEqual(path.read_bytes(), default)
            else:
                self.assertIs(cfg["ipv6"], mode == "true")
            self.env.pop("CLASH_IPV6")
            self.assertIn("已是最新", self.invoke(self.script, "--update-subscription"))

    def test_subscription_update(self):
        self.script.write_text(self.script.read_text().replace(
            '"updates.cdn-apple.com|443|Apple-Update"', '"test.example|444|Test"\n    "example.org|443|Other"'))
        self.install()
        path = self.sub / "clash.yaml"
        original = yaml.safe_load(path.read_text())
        self.assertEqual(len(original["proxies"]), 6)
        # v4.5.8 stored IPv6 only in the DNS section. Both installers used the same node block.
        legacy = "mixed-port: 7890\ndns:\n    ipv6: false\nproxies:\n" + path.read_text().split(
            "\nproxies:\n")[1].split("\nproxy-groups:")[0] + "\nproxy-groups: []\n"
        path.write_text(legacy)
        mode = path.stat().st_mode
        self.env_file.write_text(re.sub(r'^SCRIPT_VERSION=.*', 'SCRIPT_VERSION="v4.5.8-isolated"',
                                        self.env_file.read_text(), flags=re.M))
        protected = [self.env_file, self.manager, self.nginx, self.config, self.root / "actions",
                     self.sub / "nodes.txt", self.sub / "nodes_base64.txt"]
        before = {p: p.read_bytes() for p in protected}
        self.assertIn("独立部署", self.invoke(self.script, "-y", status=1))
        self.env.update(CLASH_IPV6="true", RULES_CDN_PREFIX="https://rules.example/release/")
        self.invoke(self.script, "--update-subscription")
        after = yaml.safe_load(path.read_text())
        self.assertEqual(after["proxies"], original["proxies"])
        self.assertEqual(after["proxy-groups"], original["proxy-groups"])
        self.assertEqual(len(next(g for g in after["proxy-groups"] if g["name"] == "Auto")["proxies"]), 4)
        self.assertCountEqual(next(g for g in after["proxy-groups"] if g["name"] == "Proxy")["proxies"],
                              ["Auto"] + [n["name"] for n in original["proxies"]])
        self.assertTrue(after["ipv6"] and after["dns"]["ipv6"])
        for name, provider in after["rule-providers"].items():
            self.assertEqual(provider["url"], f"https://rules.example/release/{name}.txt")
        self.assertEqual(path.stat().st_mode, mode)
        self.env.pop("CLASH_IPV6")
        self.env.pop("RULES_CDN_PREFIX")
        self.assertIn("已是最新", self.invoke(self.script, "--update-subscription"))
        self.assertEqual(before, {p: p.read_bytes() for p in protected})
        backup, = self.sub.parent.glob("clash.yaml.backup.*")
        self.assertEqual(backup.stat().st_mode & 0o777, 0o600)
        self.assertEqual(backup.read_text(), legacy)
        self.assertEqual(sorted(p.name for p in self.sub.iterdir()), ["clash.yaml", "nodes.txt", "nodes_base64.txt"])

    def test_subscription_errors_leave_files_intact(self):
        self.invoke(self.script, "--update-subscriptio", status=2)
        self.invoke(self.script, "--update-subscription", status=1)
        self.assertFalse((self.root / "actions").exists())
        self.install()
        path = self.sub / "clash.yaml"
        original = path.read_bytes()
        for key, value in [("CLASH_IPV6", "maybe"), ("RULES_CDN_PREFIX", 'https://example.org/"\nmalformed')]:
            self.env[key] = value
            self.invoke(self.script, "--update-subscription", status=1)
            self.env.pop(key)
            self.assertEqual(path.read_bytes(), original)
        # Simulate a failure of the final atomic rename. Keep the original and clean the staging file.
        move = self.root / "bin/mv"
        move.unlink()
        move.symlink_to(self.root / "mock")
        self.env["CLASH_IPV6"] = "true"
        self.invoke(self.script, "--update-subscription", status=1)
        self.assertEqual(original, path.read_bytes())
        self.assertFalse(list(self.sub.glob(".clash.*")))
        backup, = self.sub.parent.glob("clash.yaml.backup.*")
        self.assertEqual(backup.read_bytes(), original)
        self.env.pop("CLASH_IPV6")
        path.write_bytes(original.replace(b"port: 8443", b"port: 9443"))
        edited = path.read_bytes()
        self.assertIn("节点不一致", self.invoke(self.script, "--update-subscription", status=1))
        self.assertEqual(path.read_bytes(), edited)
        path.unlink()
        path.symlink_to(self.config)
        self.assertIn("符号链接", self.invoke(self.script, "--update-subscription", status=1))
        self.assertTrue(path.is_symlink())
        self.assertEqual(list(self.sub.parent.glob("clash.yaml.backup.*")), [backup])

    @unittest.skipUnless(shutil.which("mihomo"), "Mihomo binary is optional")
    def test_mihomo_config(self):
        # Supply local data so the optional core check never downloads databases.
        data = Path(os.environ.get("MIHOMO_GEODATA_DIR", Path.home() / ".config/mihomo"))
        for filename in ("Country.mmdb", "geosite.dat"):
            if not (data / filename).is_file():
                self.skipTest(f"Set MIHOMO_GEODATA_DIR to a directory containing {filename}")
            shutil.copyfile(data / filename, self.root / filename)
        self.install()
        for ipv6 in ("auto", "false", "true"):
            self.env["CLASH_IPV6"] = ipv6
            self.invoke(self.script, "--update-subscription")
            result = subprocess.run(["mihomo", "-t", "-d", self.root, "-f", self.sub / "clash.yaml"],
                                    capture_output=True, text=True, timeout=15)
            logs = result.stdout + result.stderr
            self.assertEqual(result.returncode, 0, logs)
            self.assertNotIn("level=error", logs)

    @unittest.skipUnless(shutil.which("nginx"), "nginx binary is optional")
    def test_nginx_on_loopback(self):
        self.install()
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        generated = self.nginx.read_text().replace("listen 10707;", f"listen 127.0.0.1:{port};")
        self.assertIn(f"listen 127.0.0.1:{port};", generated)
        path = re.search(r'^SUB_PATH="([^"]+)"', self.env_file.read_text(), re.M)[1]
        config = self.root / "nginx.conf"
        config.write_text("daemon off;\npid nginx.pid;\nerror_log stderr;\nevents {}\nhttp {\n"
                          "access_log off;\nclient_body_temp_path body;\nproxy_temp_path proxy;\n"
                          "fastcgi_temp_path fcgi;\nuwsgi_temp_path uwsgi;\nscgi_temp_path scgi;\n"
                          + generated + "\n}\n")
        proc = subprocess.Popen(["nginx", "-p", str(self.root), "-c", str(config)],
                                cwd=self.root, stderr=subprocess.PIPE, text=True)
        try:
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
            for _ in range(100):
                if proc.poll() is not None:
                    self.fail(proc.stderr.read())
                try:
                    conn.connect()
                    break
                except ConnectionRefusedError:
                    time.sleep(0.02)
            for suffix, filename in (("", "clash.yaml"), ("-vless", "nodes_base64.txt")):
                conn.request("GET", "/" + path + suffix)
                response = conn.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(response.getheader("Cache-Control"), "private, no-store")
                self.assertEqual(response.getheader("X-Content-Type-Options"), "nosniff")
                self.assertEqual(response.read(), (self.sub / filename).read_bytes())
            for filename in ("clash.yaml", "nodes.txt", "nodes_base64.txt"):
                conn.request("GET", "/" + filename)
                response = conn.getresponse()
                self.assertEqual(response.status, 404)
                response.read()
            conn.close()
        finally:
            proc.terminate()
            proc.communicate(timeout=5)

    def test_reinstall_rollback(self):
        self.install()
        paths = [self.config, self.nginx, self.manager, self.env_file, *self.sub.iterdir(),
                 *self.root.glob("etc/xray/*"), *self.root.glob("etc/sysctl.d/*"),
                 *self.root.glob("etc/systemd/system/*/limits.conf")]
        self.env_file.write_text(self.env_file.read_text() + "# original settings\n")
        self.manager.chmod(0o750)
        before = {p: (p.read_bytes(), p.stat().st_mode) for p in paths}
        for failure in ("packages", "download", "core", "config", "nginx", "content", "signal"):
            with self.subTest(failure=failure):
                out = self.invoke(self.script, "-y", fail=failure, status=143 if failure == "signal" else 1)
                self.assertNotIn("部署完成", out)
                if failure in ("config", "nginx", "content", "signal"):
                    self.assertIn("正在恢复原有配置", out)
                self.assertEqual(before, {p: (p.read_bytes(), p.stat().st_mode) for p in paths})
                for svc in ("xray", "nginx"):
                    self.assertTrue((self.root / f"{svc}.active").exists())
                self.assertFalse(list(self.nginx.parent.glob("limit_req_test_*")))

    def test_bad_subscription_on_fresh_install(self):
        out = self.invoke(self.script, "-y", fail="content", status=1)
        self.assertIn("健康检查未通过", out)
        for path in (self.config, self.nginx, self.env_file, self.manager, self.sub / "clash.yaml",
                     self.root / "nginx.active", self.root / "bin/xray"):
            self.assertFalse(path.exists(), path)
        self.assertNotIn("enable", (self.root / "actions").read_text())

    def test_existing_lock_is_preserved(self):
        lock = self.root / "run/xray-proxy-install.lock"
        start = Path("/proc/self/stat").read_text().rsplit(")", 1)[1].split()[19]
        lock.write_text(f"xlock {os.getpid()} {start}\n")
        result = subprocess.run(["bash", self.script, "-y"], cwd=self.root, env=dict(self.env, FAIL=""),
                                capture_output=True, text=True, timeout=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("已在运行", result.stdout)
        self.assertTrue(lock.exists())
        self.assertFalse((self.root / "actions").exists())

    def test_port_conflict(self):
        (self.root / "proc/net/tcp").write_text("0: 00000000:01BB 00000000:0000 0A\n")
        self.assertIn("443", self.invoke(self.script, "-y", status=1))
        self.assertNotIn("stop", (self.root / "actions").read_text())
        self.assertFalse(self.swap_events.exists())

    def test_legacy_upgrade_and_uninstall(self):
        self.install()
        old = self.root / "var/www/html"
        self.env_file.write_text(self.env_file.read_text().replace(str(self.sub), str(old)))
        for file in ("clash.yaml", "nodes_base64.txt"):
            shutil.move(self.sub / file, old / file)
        self.invoke(self.script, "-y", fail="content", status=1)
        self.assertTrue((old / "clash.yaml").is_file())
        self.install()
        self.assertFalse((old / "clash.yaml").exists())
        self.assertFalse((old / "nodes_base64.txt").exists())
        self.invoke(self.manager, "uninstall", "-y", fail="download", status=1)
        self.invoke(self.manager, "uninstall", "-y", fail="remove", status=1)
        self.assertTrue(self.config.exists())
        self.invoke(self.manager, "uninstall", "-y")
        self.assertFalse(self.sub.exists())
        self.assertEqual((old / "nodes.txt").read_text(), "unrelated")
        self.assertTrue((self.root / "etc/nginx/sites-enabled/default").is_symlink())


if __name__ == "__main__":
    unittest.main(verbosity=2)
