# Ubuntu 20.04 编译与安装验证

## 结果

p2pRemote 1.14.1 已在 Ubuntu 20.04.6 x64 上完成 release 编译、首次安装和覆盖安装验证。Flutter GUI、Rust 后端、Web 资源及内置 RustDeskTiny 均可启动和加载。

RustDeskTiny 使用指定的 [1.5.2 Release 安装包](https://github.com/p2premote/RustDeskTiny/releases/download/1.5.2/RustDeskTiny-1.5.1.deb)。构建脚本解包三方 DEB，并将文件合入 p2pRemote 安装包。包内版本为 1.5.1，客户端工程不编译 RustDeskTiny。

## 环境

验证日期为 2026 年 12 月 6 日。使用测试虚拟机 `10.10.100.204`，普通用户为 `lin`。编译以普通用户执行，安装和系统服务测试使用 sudo。

| 项目 | 版本或配置 |
| --- | --- |
| Ubuntu | 20.04.6 LTS，amd64 |
| 内核 | 5.15.0-139-generic |
| glibc | 2.31 |
| GCC | 9.4.0 |
| Flutter / Dart | 3.19.6 / 3.3.4 |
| Rust | 1.77.2 |
| Node.js | 20.19.0 |
| Go | 1.20.8 |
| GUI 测试 | lin，Xvfb + Openbox，复用 GNOME 用户 D-Bus |

APT 使用用户指定的中科大镜像站。原软件源备份为 `/etc/apt/sources.list.before-p2premote-ustc`，当前源如下。

```text
deb https://mirrors.ustc.edu.cn/ubuntu/ focal main restricted universe multiverse
deb https://mirrors.ustc.edu.cn/ubuntu/ focal-updates main restricted universe multiverse
deb https://mirrors.ustc.edu.cn/ubuntu/ focal-backports main restricted universe multiverse
deb https://mirrors.ustc.edu.cn/ubuntu/ focal-security main restricted universe multiverse
```

工作目录为 `/home/lin/p2premote-flutter-validation`。仓库与相邻的 `p2premote-punch-rs`、`p2premote-wg-ffi` 均放在此目录下。SDK 位于 `sdk/`，Rust 工具链位于用户的 `.cargo/` 和 `.rustup/`。

## 构建

系统已安装 GTK 3、Ayatana AppIndicator、Clang、CMake、Ninja、OpenSSL、dpkg-dev 和 musl-tools。Rust 依赖使用 rsproxy 稀疏索引。Git 依赖通过约定的代理下载。

```bash
root=/home/lin/p2premote-flutter-validation
export PATH="$root/sdk/node-v20.19.0-linux-x64/bin:$root/sdk/flutter/bin:$HOME/.cargo/bin:$root/sdk/go/bin:$PATH"
export FLUTTER="$root/sdk/flutter/bin/flutter"
export CARGO_BUILD_JOBS=2
export CARGO_NET_GIT_FETCH_WITH_CLI=true
export P2PREMOTE_WG_CC=musl-gcc
export no_proxy=localhost,127.0.0.1,::1
export NO_PROXY="$no_proxy"
cd "$root/p2premote-desktop-client"
bash flutter_client/build-linux.sh
bash flutter_client/build-deb.sh
```

使用 HTTP 代理时，保留上述本机地址排除列表，供 Flutter 编译器访问本机服务。Linux 的三方下载配置使用 `RUSTDESK_TINY_LINUX_VERSION=1.5.2`，资产文件名仍为 `RustDeskTiny-1.5.1.deb`。

## 验证范围与结果

| 检查项 | 结果 |
| --- | --- |
| Rust release 后端、CLI、桥接库和 notifier | 编译通过 |
| Flutter Linux release、Web 和 WireGuard 组件 | 构建通过 |
| Flutter 分析 | 无问题 |
| Flutter 组件测试 | 47 项通过，8 项 Windows 专用测试跳过 |
| RustDeskTiny 全部 13 个 ELF 文件 | 动态依赖可解析，GLIBC 2.28 要求已满足 |
| DEB 首次安装 | APT 正常解析和安装依赖 |
| p2pRemote、RustDeskTiny 系统服务 | 均正常运行 |
| RustDeskTiny 版本命令 | 输出 1.5.1 |
| 覆盖安装 | 保留设备 UUID、配置和禁用的服务自启动状态 |
| 安装权限和核心 ELF 依赖 | 检查通过 |
| GUI 自启动设置 | 启动项、服务启动方式和偏好同步；禁用时保留运行中的服务 |
| 普通用户 IPC | 可读取状态、登录偏好和连接偏好 |
| Web 静态资源 | 首页和 `main.dart.js` 均返回 HTTP 200 |
| Flutter GUI | 中文登录页可见；关窗保留进程，再次启动恢复窗口 |
| RustDeskTiny GUI | 窗口可见 |
| 包管理状态 | `dpkg --audit` 无输出 |

原生 Python 桥接测试使用与安装启动器相同的安装根目录。

```bash
sudo env P2PREMOTE_INSTALL_ROOT=/opt/p2premote python3 \
  flutter_client/integration_test/linux_package_smoke.py \
  flutter_client/build/p2premote_1.14.1_amd64.deb
sudo env P2PREMOTE_INSTALL_ROOT=/opt/p2premote python3 \
  flutter_client/integration_test/linux_startup_smoke.py \
  --library /opt/p2premote/gui/libp2premote_flutter.so
```

## GNOME 托盘图标

Linux 托盘使用原客户端的 `src-tauri/icons/32x32.png`。构建时将图标放入 bundle 的 `data/tray_icon.png`，DEB 安装为 `/opt/p2premote/gui/data/tray_icon.png`。AppIndicator 从程序目录定位该文件。

在实际 GNOME 桌面确认托盘显示 p2pRemote 橙色图标。StatusNotifier 的 `IconName` 为上述安装路径。DEB 中的图标与原版资源逐字节一致，安装后的图形程序与 DEB 内容一致。

验证时已有登录账号和一条活动隧道。只更新并重启图形界面后，后台服务 PID 保持不变，登录状态和活动会话保留。截图为本地 `flutter_client/build/ubuntu20-validation/gnome-tray.png`。

## 产物

虚拟机安装包为 `/home/lin/p2premote-flutter-validation/p2premote-desktop-client/flutter_client/build/p2premote_1.14.1_amd64.deb`，大小为 44,929,072 字节。

本地安装包、日志和截图位于 `flutter_client/build/ubuntu20-validation/`。其中 `install-test-final.log` 记录安装和自启动测试，`gui-test-final.log` 记录普通用户 GUI 测试。自动化 GUI 测试进程已退出，GNOME 中的客户端界面已恢复，系统服务保留运行。

## 已知问题与未验收项

RustDeskTiny 在测试会话显示 “Login screen using Wayland is not supported”。本轮只确认其动态库、版本命令和 GUI 启动；真实远程桌面、锁屏及登录屏幕控制未验收。

真实账号登录、隧道建连、审批和拒绝、完整 Web 管理交互、托盘点击及通知动作未验收。

Linux 的 `core/build.rs` 会跟踪本平台不需要且不存在的 WireGuard 共享库路径。重复执行原生构建会触发 Rust 重编译，影响构建耗时。
