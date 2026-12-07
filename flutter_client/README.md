# p2pRemote Flutter 客户端

桌面界面沿用原客户端的 Fluent 配色、功能侧栏、设备列表和详情分区，远程协助及隧道状态分别显示在独立工作区。设置使用左侧分组。Android 使用原手机端的浅蓝背景、设备卡片和“连接 / 设备 / 我的”底部导航。品牌图标复用桌面客户端资源。

Windows 的逐页对应、实时事件与启动流程见 [Windows 界面对照](../docs/flutter-windows-ui-parity.md)。Windows 使用持久 IPC 接收运行状态，设备资料每分钟刷新；后台服务断开时保留页面并显示重连提示。

Web 管理复用同一套 Flutter 业务页面，通过 HTTP 和 WebSocket 连接 Rust 服务。浏览器支持安全码解锁、首次访问设置、访问范围管理和日志下载。实现与验收说明见 [Flutter Web 管理界面](../docs/flutter-web-migration.md)。

## 开发环境

Windows 7 SP1 x64 发行目标使用 Flutter 3.19.6、Dart 3.3.4 和 Rust 1.77.2。Android JNI 使用 Rust 1.94.1 和 Android NDK 27.0.12077973。Android 最低系统版本为 Android 10，支持 arm64-v8a 和 x86_64。

按桌面仓库的布局，在相邻目录准备 `p2premote-punch-rs` 和 `p2premote-wg-ffi`。Windows 构建还需要 `src-tauri/resources/p2premote-wg.dll`。Android 需要从 WireGuard 仓库的 `build-android-aar.sh` 生成 `libwgmobile.aar`。

## 构建

在本目录执行 Windows 构建脚本。传入对应 Flutter SDK 的可执行文件路径。

```powershell
.\build-windows.ps1 -Flutter C:\sdk\flutter\bin\flutter.bat -Mode release
```

脚本编译 Flutter 程序、Rust 桥接库和后台服务，再复制运行依赖。产物位于 `build/windows/x64/runner/Release`。Flutter 通过本机 IPC 访问服务，设置页可以启用后台服务。

构建脚本会检查 Flutter 和 Rust 的版本。安装包使用 NSIS，包含远程桌面组件、WireGuard 组件和应用所需运行库。默认 `windows-win7-x64` 目标使用 RustDeskTinyLegacy；`-ReleaseTarget windows-x64` 使用普通 Windows 版本的 RustDeskTiny。两个目标目前共用 Flutter 3.19.6 和 Rust 1.77.2 构建基线。

```powershell
.\build-installer.ps1
```

安装包位于 `build/p2premote-1.14.1-windows-win7-x64-setup.exe`，普通 Windows 目标为 `build/p2premote-1.14.1-windows-x64-setup.exe`。打包脚本读取构建目录中的目标记录；显式传入的 `-ReleaseTarget` 必须与构建目标一致。脚本使用仓库原有 Tauri CLI 和 `src-tauri/installer-v1.nsi` 模板，将已编译的 Flutter 程序及依赖交给原打包器，沿用安装向导、升级、快捷方式和卸载数据选项。打包前需安装仓库的 npm 依赖。Windows 窗口关闭后保留托盘入口；收到连接请求时显示通知，点击通知可打开审批位置。已建立的连接可启动 RustDeskTiny，Windows 对端上报 RDP 服务时还可打开系统远程桌面配置。

Windows 图形入口为 `p2premote.exe`。服务、CLI、网络组件和 Web 管理资源位于 `resources/`，机器数据继续使用安装目录中的 `data/`。桌面登录页可保存账号会话并启用自动登录；恢复会话通过后台持有的 refresh token 完成，界面不保存密码。设置页的自启动开关同步更新用户启动项和后台服务的启动方式。

Windows 安装包保留独立的 `resources/p2premote-notifier.exe`。安装后启动通知代理，并为用户登录设置独立启动项；GUI 自启动关闭时仍保留通知代理。后台服务在被动隧道建立后向代理投递通知，因此无需启动 Flutter GUI 即可收到提醒。

桌面启动时，对已登录账号刷新一次本机注册信息，沿用后台保存的设备身份。注册失败时，页面保留原因并提供重试。

Android 构建脚本从 JNI 源码生成两个架构的打洞库和测速库，再构建 APK。

```powershell
.\build-android.ps1 -Flutter C:\sdk\flutter\bin\flutter.bat -WireGuardAar C:\deps\libwgmobile.aar
# 正式签名包
.\build-android.ps1 -Flutter C:\sdk\flutter\bin\flutter.bat -WireGuardAar C:\deps\libwgmobile.aar -Mode release -SigningProperties C:\keys\signing.properties
```

APK 位于 `build/app/outputs/flutter-apk`。正式签名通过 `android/signing.properties` 或 `ANDROID_KEYSTORE_PATH`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS` 和 `ANDROID_KEY_PASSWORD` 配置。正式包使用与现有 Android 客户端一致的签名，保留升级后的账号数据。

当前版本为 `1.14.1+1014001`。Android 沿用 `top.p2premote.android` 和原存储键，设备列表、详情与连接状态分别呈现。隧道由 `WgvpnService` 持有，返回设备列表或关闭 Flutter 页面不会主动断开。

Linux 使用 `FLUTTER=/path/to/flutter/bin/flutter bash build-linux.sh` 构建，需要 GTK 3、Ayatana AppIndicator、Rust 1.77.2、Go、Node.js 20 和 WireGuard 构建脚本所需的 musl 编译器等工具。脚本按构建机架构选择 x64 或 ARM64，产物分别位于 `build/linux/x64/release/bundle` 和 `build/linux/arm64/release/bundle`。ARM64 必须在 64 位 ARM Linux 上构建，并使用可在该环境运行的 Flutter SDK；Flutter 3.19.6 不支持从 Linux x64 交叉构建 Linux ARM64。

ARM64 可从 Flutter 源码安装相同版本的 SDK，启动脚本会下载对应的 ARM64 Dart SDK 和 Linux 引擎：

```bash
git clone --depth 1 --branch 3.19.6 https://github.com/flutter/flutter.git /path/to/flutter
/path/to/flutter/bin/flutter config --enable-linux-desktop
/path/to/flutter/bin/flutter precache --linux --web
FLUTTER=/path/to/flutter/bin/flutter P2PREMOTE_WG_CC=musl-gcc bash build-linux.sh
```

在同一 Linux 构建环境执行 `bash build-deb.sh`，生成 `build/p2premote_1.14.1_amd64.deb` 或 `build/p2premote_1.14.1_arm64.deb`，还需安装 `dpkg-dev`。脚本校验程序与 RustDeskTiny 的架构，按实际 ELF 依赖生成运行库要求，并解包合入三方组件。使用 `sudo apt install ./build/p2premote_1.14.1_amd64.deb` 安装；ARM64 使用对应的 `arm64.deb`。

ARM64 的 RustDeskTiny 预编译 DEB 放在 `src-tauri/resources/RustDeskTiny-arm64.deb`，也可通过 `RUSTDESK_TINY_DEB=/path/to/arm64.deb bash build-deb.sh` 指定。自动下载使用 `scripts/rustdesktiny-artifacts.env` 中的 `RUSTDESK_TINY_LINUX_ARM64_VERSION`、`RUSTDESK_TINY_LINUX_ARM64_ASSET` 和 `RUSTDESK_TINY_LINUX_ARM64_SHA256`。正式产物发布后填写这些钉版信息。版本策略服务需同步支持 `linux-gui-aarch64` 目标，并配置对应的 ARM64 下载地址。

树莓派 Debian 13 ARM64 已完成含本地 RustDeskTiny 的调试 DEB 构建、首次安装、覆盖安装、服务和图形验证。调试包默认通过 XWayland 运行，正式三方产物配置保持独立。构建环境、产物和图形限制见 [Linux ARM64 验证记录](../docs/flutter-linux-arm64-validation.md)。

Linux 安装包已在 Ubuntu 20.04.6 x64 编译并验证首次安装、覆盖安装、服务、自启动、GUI 和 Web 资源访问，详见 [Ubuntu 20.04 验证记录](../docs/flutter-ubuntu20-validation.md)。内置 RustDeskTiny 使用 1.5.2 Release 下的 `RustDeskTiny-1.5.1.deb`，由构建脚本解包合入安装包。该三方产物要求 GLIBC 2.28，Ubuntu 18.04 的 glibc 2.27 无法满足。

Linux 安装目录为 `/opt/p2premote`：Flutter 程序和资源在 `gui/`，服务、CLI、WireGuard 和 Web 资源在 `resources/`，机器状态仍在 `data/`。`p2premote` 和 `p2premote-cli` 为启动入口，`/opt/p2premote/p2premote` 保持为用户自启动项可调用的固定路径。覆盖安装保留机器状态和服务自启动设置。普通卸载保留机器数据，purge 删除机器数据。

Linux 的应用 ID 为 `top.p2premote.client`，桌面入口为 `top.p2premote.client.desktop`，并安装同名 D-Bus 服务。系统通知中的 `p2pRemote` 按钮可打开窗口和审批区。桌面入口、应用 ID 和通知动作遵循 [GIO 通知约定](https://docs.gtk.org/gio/class.Notification.html)。

macOS 在 Mac 主机执行 `FLUTTER=/path/to/flutter/bin/flutter bash build-macos.sh --no-sccache --unsigned`，生成 `build/p2premote-1.14.1-macos-universal.pkg`。构建需要 Xcode、Rust、Go 和 Node.js，并编译 x86_64、arm64 两种架构的 Rust 桥接库、服务及 WireGuard 库。脚本复用仓库的 macOS 安装流程，应用安装为 `/Applications/p2pRemote.app`，机器数据仍位于 `/Library/Application Support/p2pRemote`。

`--unsigned` 用于测试包。正式构建去掉该参数，并配置 `APPLE_SIGNING_IDENTITY` 和 `APPLE_NOTARY_KEYCHAIN_PROFILE`，完成应用签名和公证。RustDeskTiny 使用仓库固定版本的两个架构产物，合并后随安装包部署。

## Web 管理构建

在仓库根目录指定 Flutter 3.19.6 后构建：

```powershell
$env:FLUTTER = 'C:\sdk\flutter\bin\flutter.bat'
npm run build:web-admin
```

脚本使用 HTML 渲染器，生成 `flutter_client/build/web`，并整理到 `src-tauri/resources/web`。安装包从此目录复制 Web 资源。Windows、Linux、macOS 和无界面 Linux / Docker 的构建入口均已接入；已有产物可通过 `P2PREMOTE_SKIP_WEB_BUILD=1` 复用。

关闭桌面界面后，Rust 服务仍提供 `http://127.0.0.1:48083`。浏览器管理的是服务所在主机，原生窗口、托盘和远程桌面程序启动由桌面客户端提供。

## 自测试

Windows 测试使用 `测试环境.md` 中的 `win10-2` 虚拟机，包括 Flutter 静态分析、界面测试、Rust 桥接测试、程序运行和安装升级。本机负责构建、打包和远程调度。Android 的 JVM 测试和本机模拟器测试可继续在本机执行。

在测试环境的本目录执行 Flutter 静态分析和界面测试。在仓库根目录执行 Rust 桥接测试。

```text
flutter analyze
flutter test
cargo test -p p2premote-flutter --lib
cd android
gradlew :app:testDebugUnitTest
```

运行验证包括桌面 IPC 状态读取、设备列表、连接任务、隧道内访问和断开清理，以及 Android VPN 授权、前台通知、切网和重新打开界面后的状态恢复。

在已安装本客户端的 Windows 测试虚拟机中，以管理员 PowerShell 执行 `integration_test/windows_native_bridge_test.ps1`，验证邀请解析、自启动切换和日志导出。脚本恢复原启动偏好、注册表启动项和服务启动方式。

随后可运行 `integration_test/windows_target_upgrade_test.ps1 -NormalInstaller C:\test\windows-setup.exe -Win7Installer C:\test\win7-setup.exe`，验证两个发行目标之间的覆盖安装。脚本使用前一步生成的桥接测试程序，加载每次安装后的 DLL，检查账号、设备身份和远程桌面服务。测试结束时恢复普通 Windows 包。

Android 后端的 JVM 测试覆盖 API 调用、会话保存、信令、协议兼容、网络恢复和健康帧。Linux 安装包在隔离测试系统安装后，可用 `sudo python3 integration_test/linux_package_smoke.py build/p2premote_1.14.1_amd64.deb` 验证覆盖安装。该测试会切换服务状态并写入测试配置，应在测试系统运行。

在隔离 Linux 测试系统运行 `desktop_backend_smoke.py` 时，可加 `--restart-service` 验证服务重启后的自动登录和设备身份保留。`linux_startup_smoke.py --library /opt/p2premote/gui/libp2premote_flutter.so` 验证图形自启动项、服务启动方式和保存的偏好是否同步，并确认关闭自启动不会停止正在运行的服务。这些测试需要 root 权限；Dart 设置页的成功和失败反馈另由组件测试覆盖。

macOS 可用 `python3 integration_test/macos_native_bridge_test.py` 验证已安装应用的桥接库加载和中英文邀请解析。也可用 `--library` 指定应用包中 `Contents/MacOS/libp2premote_flutter.dylib` 的路径，WireGuard 库须位于同一应用包的 `Contents/Resources/resources/`。

桌面原生通知可用 `integration_test/desktop_notification_probe.dart` 验证。执行 `flutter build windows --release --target integration_test/desktop_notification_probe.dart` 或 `flutter build linux --debug --target integration_test/desktop_notification_probe.dart`，在测试系统的图形会话运行生成的 bundle。点击 `Notify` 后关窗，再点击 Windows 通知正文或 Linux 通知中的 `p2pRemote` 按钮；窗口重新打开后应显示 `Approvals opened`。探针不访问账号或后台服务。

Android 集成测试使用临时 JSON 文件传入 `P2P_TEST_IDENTIFIER` 和 `P2P_TEST_PASSWORD`，隧道测试还需传入 `P2P_TEST_PEER_DEVICE_ID`。JSON 文件放在仓库外，测试结束后删除。测试 APK 包含账号信息，测试后删除；分发 APK 必须重新运行普通 release 构建。

测试账号需有可注册的设备名额。首次连接时，在模拟器中允许系统 VPN 授权。

```text
flutter test integration_test/android_backend_test.dart -d emulator-5554 --dart-define-from-file=/path/to/test-account.json
flutter test integration_test/android_tunnel_test.dart -d emulator-5554 --dart-define-from-file=/path/to/test-account.json
```

## 验证结果与待验证事项

Windows 验证使用 `win10-2`（Windows 10 LTSC，build 17763）。Flutter 分析无问题，55 项界面与资源测试通过，覆盖中英文邀请复制和粘贴、取消任务、失败重试、桌面启动注册刷新、远程桌面能力判断、工作区切换、通知去重与审批定位、弹窗草稿、启动重试、实时断线恢复、窗口边缘指针捕获、SVG 图标解码和 125% 缩放布局。原生桌面版 1.12.4 覆盖升级到 Flutter 1.14.1 后，账号、设备身份和启动偏好保留，服务重启后恢复自动登录。Rust 桥接已验证两种语言的邀请解析、自启动切换、日志导出、事件读取取消及服务重启恢复。无边框窗口已验证标题栏拖动、最大化、最小化、托盘恢复和边缘缩放。

完整 Web 页面已在 `win10-2` 的浏览器和 Win7 SP1 的 Firefox 115.46 ESR 中验证。浏览器测试覆盖解锁、设备列表、页面切换、偏好保存、主题恢复、日志 ZIP 下载、修改安全码、锁定和实时事件。首次本地使用在真实 Rust 服务上验证；首次信任界面的确认与请求参数通过模拟认证端点验证。Rust Web 管理模块的 17 项测试通过。Web 真实建连、健康检查和断开测试按要求跳过。

普通 Windows 包与 Win7 目标包已在 `win10-2` 上完成双向覆盖安装。每次安装后加载对应的 Rust 桥接 DLL，账号和设备身份保持不变。安装器移除另一目标的 RustDeskTiny 服务和主程序，只保留当前目标的远程桌面组件。此项验证覆盖安装包组装和升级行为，Win7 兼容性仍需在 Win7 SP1 上验收。

`win10-2` 与 Ubuntu 22.04 测试虚拟机的旧版 1.13.6 客户端已双向建连并通过健康检查。Windows 主动连接的测速结果为下载约 583 Mbps、上传约 505 Mbps。本机安卓模拟器连接 `win10-2` 的集成测试通过，覆盖 VPN 建连、隧道内 TCP 访问、双向测速和断开清理。测试结束后，Windows 活动会话为 0。

Windows 主动端已通过远端 LAN 访问验证：协商并安装远端测试地址的路由，通过隧道访问 HTTP 服务，断开后释放路由。运行中的连接任务可取消，取消后无残留隧道。

新版 Windows 与 Linux 后台在隧道回程流量中断 80 秒后可恢复原会话。中断期间显示网络异常，恢复流量后健康检查重新通过。Android 集成测试还覆盖关闭并重新打开 Flutter 页面：VPN 保持运行，列表顶部可进入原会话，恢复后的隧道访问和测速通过。

Android 模拟器已验证蜂窝网络切换到 Wi-Fi，再切回蜂窝网络。后台自动重建隧道，健康检查恢复后测速下载约 32 Mbps、上传约 26 Mbps。系统 VPN 授权取消后，页面显示取消原因并保留连接入口；再次连接并允许授权后，隧道健康检查通过。

正式签名 APK 已在模拟器验证登录、设备注册、实际隧道连接、测速，以及关闭和重新打开 Activity 后的会话恢复。release 测速下载约 49 Mbps、上传约 26 Mbps。JNI 和 gomobile 的入口及回调通过 R8 保留规则保持原名称。

原生 Android 1.14.0-signing-check 使用相同签名覆盖升级到 Flutter 1.14.1 后，登录会话、设备 ID、设备 UUID 和已选对端保持不变。旧 Android 连接新版 Windows 的测速结果为下载约 50 Mbps、上传约 26 Mbps。新版 Android 连接旧版 Linux 1.13.6 后通过健康检查，测速结果为下载约 31 Mbps、上传约 26 Mbps。

Windows 交互会话已验证 RustDeskTiny 启动，并通过实际隧道连接 Linux 的隔离 X11 桌面。远端窗口画面可见，键盘输入的测试标记与 Linux 接收内容完全一致，`Ctrl+A` 和回车可用。测试使用独立的临时远程桌面配置，结束后断开隧道并恢复已安装的远程桌面服务。系统 RDP 在同一交互会话启动，生成的连接配置保留目标地址。

Windows 原生通知探针已在 `win10-2` 的普通用户图形会话验证中文展示、关窗隐藏和托盘菜单恢复。窗口隐藏后点击系统通知，窗口恢复并收到 `OpenApprovals` 回调。测试期间临时延长通知展示时间，结束后恢复系统原值。

Win7 SP1 的整包运行仍需实机验证。Linux 已在 Ubuntu 22.04 的 WSL 测试系统完成编译、DEB 安装、覆盖安装、CLI、Web 管理和 Rust 桥接验证。Ubuntu 22.04 测试虚拟机还验证了原生 1.13.6 到 Flutter 1.14.1 的覆盖升级、账号和设备身份保留，以及服务重启后的自动登录。

Linux 图形程序已在虚拟机的普通用户 X11 会话中验证启动、设备列表读取、关窗保留进程，以及通过托盘菜单重新打开。`gapplication launch top.p2premote.client` 已验证安装包的 D-Bus 启动入口，启动后可读取账号设备列表。

系统通知探针已验证中文提示展示、通知按钮恢复窗口，以及原生动作回调到 Flutter。图形测试使用 Xvfb、Openbox、trayer 和 Xfce 通知服务，通过 PAM 注册用户会话。Ubuntu 测试虚拟机上的静态分析和 32 项页面测试通过，新界面 DEB 的覆盖安装、身份和配置保留、运行依赖及 Web 管理检查通过。较早发行版和 GNOME 尚未验证；树莓派 Wayland 会话中的运行方式与限制见 Linux ARM64 验证记录。

macOS 14.8.9 测试虚拟机已完成 x86_64、arm64 的 Rust 桥接库、后台服务、CLI 和 WireGuard 库编译，并合并为 Universal 产物。x86_64 下的服务和 CLI 版本检查通过。桥接库按应用包目录布局加载，中英文邀请解析通过。Flutter 静态分析无问题，31 项页面测试通过。

macOS 已接入系统连接请求通知和审批区定位。完整 GUI 和 PKG 构建需要完整 Xcode，当前测试环境仅有 Command Line Tools。GUI 运行、系统通知展示与点击、安装升级和 arm64 运行尚未验收。iOS 仍需接入 Packet Tunnel 扩展和原生隧道后端。

Android 登录、设备注册、偏好读取和页面导航集成测试通过。Android 使用交换载荷上报的健康端口，未上报或为 0 时使用旧端口 48082。健康通道确认之前，界面显示“正在确认连接”，远端服务和测速入口保持禁用。与旧版 Linux 1.13.6 被动端互连时，健康连接超时会导致旧端销毁隧道，原会话无法恢复；被动端升级到本次后台后，中断恢复测试通过。

不同账号之间的审批、拒绝实测按要求跳过。现有测试账号内的设备互连会自动放行。
