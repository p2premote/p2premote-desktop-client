"""Validate the DEB in an isolated Linux system after installing it as root."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tarfile
import time
from urllib.error import URLError
from urllib.request import urlopen


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("deb")
    args = parser.parse_args()
    if os.geteuid() != 0:
        raise RuntimeError("Run this package test as root in an isolated test system")
    deb = str(Path(args.deb).resolve())
    service = "p2premote-service.service"
    config = Path("/opt/p2premote/data/config.json")
    subprocess.check_call(["p2premote-cli", "config", "set", "log_level", "warn"])
    before = json.loads(config.read_text())
    state = config.with_name("state.json")
    identity = json.loads(state.read_text())["device_uuid"]
    assert identity
    retained = ("log_level", "prefer_ipv6", "prefer_tcp", "wgvpn_lan_access_enabled", "wgvpn_lan_cidrs")
    previous_enabled = run("systemctl", "is-enabled", service) == "enabled"
    archive = subprocess.Popen(["dpkg-deb", "--fsys-tarfile", deb], stdout=subprocess.PIPE)
    with tarfile.open(fileobj=archive.stdout, mode="r|") as files:
        for entry in files:
            assert not entry.name.lstrip("./").startswith("opt/p2premote/data/"), "Package contains mutable machine data"
    assert archive.wait() == 0
    try:
        subprocess.check_call(["systemctl", "disable", "--now", service])
        subprocess.check_call(["dpkg", "-i", deb])
        assert subprocess.run(["systemctl", "is-enabled", "--quiet", service]).returncode != 0
        assert subprocess.run(["systemctl", "is-active", "--quiet", service]).returncode != 0
        after = json.loads(config.read_text())
        assert json.loads(state.read_text())["device_uuid"] == identity
        assert {key: after.get(key) for key in retained} == {key: before.get(key) for key in retained}
        assert config.parent.stat().st_mode & 0o777 == 0o700
        subprocess.check_call(["/usr/sbin/runuser", "-u", "nobody", "--", "test", "-r", "/opt/p2premote/gui/data/icudtl.dat"])
        assert Path("/usr/bin/p2premote").resolve() == Path("/opt/p2premote/p2premote")
        assert "exec /opt/p2premote/gui/p2premote_client" in Path("/opt/p2premote/p2premote").read_text()
        for binary in ("gui/p2premote_client", "gui/libp2premote_flutter.so", "resources/p2premote-service"):
            path = Path("/opt/p2premote") / binary
            assert path.stat().st_mode & 0o022 == 0
            assert "not found" not in run("ldd", str(path))
    finally:
        if previous_enabled:
            subprocess.check_call(["p2premote-cli", "config", "set", "log_level", "info"])
            subprocess.check_call(["systemctl", "enable", "--now", service])
    deadline = time.monotonic() + 30
    while True:
        try:
            with urlopen("http://127.0.0.1:48083/", timeout=1) as response:
                page = response.read().lower()
                assert response.status == 200 and b"flutter.js" in page
            with urlopen("http://127.0.0.1:48083/main.dart.js", timeout=1) as response:
                assert response.status == 200 and len(response.read()) > 100000
            break
        except URLError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.2)
    print("DEB upgrade retained identity, preferences and disabled startup; GUI assets and Web management are accessible")


if __name__ == "__main__":
    main()
