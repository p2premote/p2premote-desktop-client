"""Run against an installed service in an isolated Linux test system."""
import argparse
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from desktop_backend_smoke import bridge_commands


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", required=True)
    args = parser.parse_args()
    command = bridge_commands(args.library)
    previous_preference = command("GetLoginPreferences")["auto_start"]
    previous_service = command("GetBackgroundService")
    previous_xdg = os.environ.get("XDG_CONFIG_HOME")
    with TemporaryDirectory(prefix="p2premote-startup-") as directory:
        os.environ["XDG_CONFIG_HOME"] = directory
        entry = Path(directory) / "autostart/p2premote-gui.desktop"
        try:
            command("SetAutoStart", {"enabled": True})
            assert "Exec=/usr/bin/p2premote\n" in entry.read_text()
            assert command("GetLoginPreferences")["auto_start"] is True
            assert command("GetBackgroundService")["enabled"] is True
            command("SetAutoStart", {"enabled": False})
            assert not entry.exists()
            assert command("GetLoginPreferences")["auto_start"] is False
            state = command("GetBackgroundService")
            assert state["enabled"] is False
            assert state["running"] == previous_service["running"]
            print("GUI startup entry, service startup and saved preference changed together; running service was retained")
        finally:
            command("SetAutoStart", {"enabled": previous_preference})
            subprocess.check_call(["systemctl", "enable" if previous_service["enabled"] else "disable", "p2premote-service.service"])
            if previous_xdg is None:
                os.environ.pop("XDG_CONFIG_HOME", None)
            else:
                os.environ["XDG_CONFIG_HOME"] = previous_xdg


if __name__ == "__main__":
    main()
