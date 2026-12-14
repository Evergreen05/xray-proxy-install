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
        for name in "apt-get curl nginx sleep sysctl systemctl timeout".split():
            (root / "bin" / name).symlink_to(root / "mock")
        (root / "proc/net/tcp").touch()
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
