import argparse
import ctypes
import json
import os
import time
import subprocess
from pathlib import Path


def bridge_commands(library_path):
    library_path = Path(library_path).resolve()
    if os.name == "nt":
        os.add_dll_directory(str(library_path.parent))
    library = ctypes.CDLL(str(library_path))
    library.p2premote_command.argtypes = [ctypes.c_char_p]
    library.p2premote_command.restype = ctypes.c_void_p
    library.p2premote_free.argtypes = [ctypes.c_void_p]

    def command(name, content=None):
        request = {"t": name}
        if content is not None:
            request["c"] = content
        pointer = library.p2premote_command(json.dumps(request).encode())
        try:
            envelope = json.loads(ctypes.string_at(pointer))
            if "error" in envelope:
                raise RuntimeError(envelope["error"])
            response = json.loads(envelope["response"])
            body = response["c"]
            if body["ok"] is not True:
                raise RuntimeError(body["message"])
            return body.get("data") or body.get("status")
        finally:
            library.p2premote_free(pointer)

    return command


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", required=True)
    parser.add_argument("--credentials", required=True)
    parser.add_argument("--wait-for-peer", type=int, default=0, help="Wait this many seconds for a passive tunnel and its disconnect")
    parser.add_argument("--peer-id-file", help="Write this test service's device ID after registration")
    parser.add_argument("--restart-service", action="store_true", help="Test saved-session recovery by restarting the isolated Linux system service")
    args = parser.parse_args()
    command = bridge_commands(args.library)

    credentials = json.loads(Path(args.credentials).read_text(encoding="utf-8-sig"))
    initial = command("Status")
    if initial["logged_in"]:
        raise RuntimeError("Run this test against an isolated, signed-out service")
    preferences_before = command("GetLoginPreferences") if args.restart_service else None
    try:
        command("Login", {
            "identifier": credentials["P2P_TEST_IDENTIFIER"],
            "password": credentials["P2P_TEST_PASSWORD"],
        })
        if args.restart_service:
            command("SaveLoginSettings", {
                "identifier": credentials["P2P_TEST_IDENTIFIER"],
                "remember_me": True,
                "auto_login": True,
            })
        command("RegisterDevice")
        status = command("Status")
        assert status["logged_in"] is True
        assert status["device_id"] > 0
        devices = command("GetDeviceList")["data"]
        assert any(device["device_id"] == status["device_id"] for device in devices)
        preferences = command("GetConnectionPreferences")
        assert isinstance(preferences["prefer_ipv6"], bool)
        assert isinstance(preferences["prefer_tcp"], bool)
        print("Desktop IPC login, registration, device list and preferences passed")
        if args.restart_service:
            saved = command("GetSavedLogin")
            assert saved["identifier"] == credentials["P2P_TEST_IDENTIFIER"]
            assert saved["auto_login"] is True
            subprocess.check_call(["systemctl", "restart", "p2premote-service.service"])
            deadline = time.monotonic() + 60
            restored = None
            while time.monotonic() < deadline:
                try:
                    snapshot = command("Status")
                    if snapshot["logged_in"] and snapshot["device_id"]:
                        restored = snapshot
                        break
                except RuntimeError:
                    pass
                time.sleep(0.5)
            assert restored is not None, "Saved session did not recover after restarting the service"
            assert restored["device_id"] == status["device_id"]
            assert restored["device_uuid"] == status["device_uuid"]
            print("Service restart restored the saved account and retained device identity")
        if args.peer_id_file:
            Path(args.peer_id_file).write_text(str(status["device_id"]))
        if args.wait_for_peer:
            print(f"Passive test device: {status['device_id']}", flush=True)
            deadline = time.monotonic() + args.wait_for_peer
            healthy_peer_seen = False
            while time.monotonic() < deadline:
                sessions = command("Status")["wgvpn_sessions"]
                if any(not session["is_active"] and session.get("latency_ms") is not None for session in sessions):
                    healthy_peer_seen = True
                if healthy_peer_seen and not sessions:
                    print("Passive health channel and peer disconnect observed", flush=True)
                    break
                time.sleep(1)
            else:
                raise TimeoutError("Passive tunnel did not complete a healthy connection and disconnect")
    finally:
        command("Logout")
        if preferences_before is not None:
            command("SaveLoginSettings", {
                "identifier": "",
                "remember_me": preferences_before["remember_me"],
                "auto_login": preferences_before["auto_login"],
            })


if __name__ == "__main__":
    main()
