# p2pRemote Desktop Client

English | [简体中文](README_zh.md)

The p2pRemote desktop client provides P2P remote access, remote desktop control, and a WireGuard virtual LAN. Remote traffic flows directly between peers without passing through the server.

**Point-to-network access without per-device client installs.** Install p2pRemote on one remote device, enable LAN access, and configure allowed subnets to reach NAS boxes, printers, cameras, and other computers on those subnets. Keep the remote gateway device online.

![p2pRemote desktop client showing devices and an active LAN tunnel](docs/images/client-preview-en.png)

## Official Links

- Website: <https://www.p2premote.top>
- Downloads: <https://www.p2premote.top/#download>
- GitHub organization: <https://github.com/p2premote>
  - Android client: [p2premote-android-client](https://github.com/p2premote/p2premote-android-client)

## Overview

The p2pRemote desktop client can both initiate connections and accept them as a remote host. It supports connections between desktop clients and from Android to desktop clients (Desktop ↔ Desktop, Android → Desktop).

Remote data travels through a P2P tunnel. The NAT traversal engine establishes an AES-encrypted direct UDP tunnel, with WireGuard VPN running inside it. The server handles only account authentication, device management, and connection signaling.

For product documentation, see [docs/client-product-spec.md](docs/client-product-spec.md).

## Features

- P2P connections: establish encrypted tunnels across NAT using UDP hole punching and STUN, with TCP as a fallback.
- Virtual LAN: create a point-to-point WireGuard tunnel. Each peer receives a virtual IP address and can access the other through that address.
- Remote desktop: control a remote desktop using the embedded RustDeskTiny component.
- Remote assistance: connect using invite codes or one-time device connection passwords.
- LAN access: expose the local LAN subnet to the peer through the tunnel (subnet router).
- TCP service forwarding: access RDP, SSH, and other TCP services through the peer's virtual IP address.
- Web administration: manage the client in a browser. Initialization uses trust on first use (TOFU), with support for security codes and source IP allowlists.
- Speed tests: use the built-in iperf3 protocol implementation. See [vendor/riperf3](vendor/riperf3) for the code.
- System integration: background service, CLI, desktop notifications, startup at boot, and system tray.
- Interface: built with Flutter, with Simplified Chinese and English support and a dark theme.

## Supported Platforms

| Platform | Package |
| --- | --- |
| Windows 7 SP1 / 10 / 11 (x64) | NSIS installer |
| macOS (Intel and Apple Silicon) | Universal PKG installer |
| Linux desktop | DEB / RPM package (x86_64 / arm64) |
| Headless Linux server | tar.gz / DEB / RPM / Docker image (x86_64 / aarch64) |

## Ports and Networking

### Local Listening Ports

| Port | Protocol | Default binding | Purpose |
| --- | --- | --- | --- |
| 48083 | TCP | `127.0.0.1`. Binds to `0.0.0.0` when a remote access IP allowlist is configured or TOFU initialization is pending | Browser-based web administration. Override the listening address with `P2PREMOTE_WEB_ADMIN_ADDR` |
| 41119 | TCP | `0.0.0.0` | Tunnel health checks and control traffic, accessed by the peer through the tunnel's virtual IP address (in-tunnel traffic) |
| 48082 | TCP | `0.0.0.0` | Health-check port for compatibility with older clients. Listens alongside the new port |
| 48084 | TCP | `0.0.0.0` | Built-in speed-test server (riperf3 protocol). Listens only during speed tests |
| 41118 | UDP | The Windows userspace engine binds to `127.0.0.1` (loopback) and receives data from the outer NAT traversal tunnel. Linux kernel WireGuard uses this port as its `ListenPort` | WireGuard data-plane port, exchanged with the peer during connection setup (51820 in older versions) |
| 21121 | TCP | — | RustDeskTiny's direct-connection listener. Remote control connects to this port on the peer's virtual IP address |
| Dynamic | UDP | — | The outer encrypted NAT traversal tunnel and probe sockets for each round use ephemeral ports assigned by the operating system |

The GUI communicates with the background service through Windows named pipes or Unix domain sockets, without using network ports.

### Outbound Connections

| Destination | Port | Purpose |
| --- | --- | --- |
| `cli.p2premote.top` | 443/TCP | Server APIs for account authentication, device management, and connection signaling |
| `www.p2premote.top` | 443/TCP | Update checks and website navigation |
| Public MQTT brokers (HiveMQ, EMQX, Mosquitto, and `mqtt.gonc.cc`) | 1883/TCP | Legacy peer compatibility in the 1.14 transition build. Capable peers exchange encrypted configuration and punch signals over the existing server WebSocket. Override the legacy broker list with `P2PREMOTE_MQTT_BROKERS` |
| STUN servers (`stun.gonc.cc`, `stun.hitv.com`, Cloudflare, Google, and Twilio) | UDP 3478 / 19302, TCP 80, UDP 53 | Detect the NAT type and discover the public address. Override the server list with `P2PREMOTE_STUN_SERVERS` |
| Peer public address | Dynamic UDP (TCP fallback) | Transfer data through the AES-encrypted outer tunnel after successful hole punching |

The transition client negotiates `ws-v1` or `mqtt-legacy` for each attempt before
configuration exchange. Missing fields from older clients retain MQTT behavior.
There is no automatic MQTT fallback after WebSocket selection. To diagnose a
regression, start the service with `P2PREMOTE_SIGNAL_TRANSPORT=mqtt`; this affects
new attempts only. WebSocket delivery uses the existing server queue ACK and the
original exchange responses, without a separate peer ACK. MQTT remains required
when connecting to legacy peers; minimum-version policy is unchanged.

Once the tunnel is established, the local client can initiate connections to services on the peer's virtual IP address (in the `100.99.71.0/24` subnet):

- Health checks: 41119.
- Speed tests: 48084.
- Remote desktop: 21121.
- RDP, SSH, and other TCP services exposed by the user.

All of this traffic travels directly through the P2P tunnel without passing through the server.

## Repository Structure

```text
flutter_client/ Flutter desktop client (Windows, macOS, Linux, Android) and Web management UI
core/           Rust core library: authentication, devices, P2P tunnels, WireGuard, web administration
service/ cli/ notifier/   Background service, CLI, and notification helper
resources/      Shared runtime resources: default configuration, wintun.dll, icons, Web management assets
scripts/        Platform build scripts (see BUILD.md)
packaging/      Linux and macOS packaging files
vendor/ third_party/      Bundled third-party code (riperf3, wireguard-tools)
```

## Building

The desktop version comes from `flutter_client/pubspec.yaml`. Building requires Flutter 3.19.6, Rust 1.77.2, Go, Node.js, and NSIS 3 for the Windows installer. Place these two source dependencies in sibling directories:

- `../p2premote-punch-rs`: NAT traversal library.
- `../p2premote-wg-ffi`: WireGuard FFI.

The remote desktop component RustDeskTiny is downloaded on demand and is not part of the packages. See [BUILD.md](BUILD.md) for Linux cross-compilation and macOS signing and notarization instructions.

```powershell
# Windows (PowerShell): bundle, then NSIS installer
.\flutter_client\build-windows.ps1 -Flutter C:\sdk\flutter\bin\flutter.bat -Mode release
.\flutter_client\build-installer.ps1
```

```bash
# macOS (add --unsigned for internal testing without a certificate)
./flutter_client/build-macos.sh --no-sccache --unsigned

# Linux desktop: bundle, DEB and RPM
FLUTTER=/path/to/flutter/bin/flutter bash flutter_client/build-linux.sh
bash flutter_client/build-deb.sh
bash flutter_client/build-rpm.sh

# Linux Headless: tar.gz / DEB / RPM / Docker image; run on Linux / WSL, only Docker is required locally
./scripts/build-linux.sh -v 1.14.1
```

## Local Development

```bash
# Desktop app (Windows, macOS or Linux)
cd flutter_client
flutter pub get
flutter run -d windows
flutter analyze
flutter test

# Web management UI (outputs resources/web); run from the repository root
npm run build:web-admin
```

## Download and Install

Release packages: <https://www.p2premote.top/#download>
