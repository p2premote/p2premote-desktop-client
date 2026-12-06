# Ubuntu 18.04 编译与运行验证

## 结论

Flutter 客户端和 Rust 后端已在 Ubuntu 18.04 上以 root 用户编译，并通过基础运行验证。DEB 已生成，内置 RustDeskTiny 1.5.1。

**当前整包不支持 Ubuntu 18.04 安装和远程桌面运行。** RustDeskTiny 的动态库要求 GLIBC 2.28，Ubuntu 18.04 提供的是 2.27。RustDeskTiny 还声明了系统仓库没有的强制依赖 `gstreamer1.0-pipewire`，APT 因此拒绝安装整包。

## 环境与产物

验证日期为 2026 年 12 月 6 日。使用《测试环境.md》中的 `ubuntu18` 虚拟机，地址为 `10.10.100.201`。全部编译和运行检查均以 root 执行。

| 项目 | 实际环境 |
| --- | --- |
| 系统 | Ubuntu 18.04.1 LTS，x86_64 |
| 内核 | 4.15.0-29-generic |
| glibc | 2.27 |
| Flutter / Dart | 3.19.6 / 3.3.4 |
| Rust | 1.77.2 |
| Node.js | 16.20.2 |
| Go | 1.20.8 |
| 图形会话 | root，Xvfb + Openbox，1440 × 900 |
| 产品版本 | 1.14.1 |
| 产品代码基线 | `eefc51a` |

虚拟机工作目录为 `/root/p2premote-flutter-validation`。仓库和相邻依赖分别放在此目录下的 `p2premote-desktop-client`、`p2premote-punch-rs` 和 `p2premote-wg-ffi`。

DEB 位于仓库的 `flutter_client/build/p2premote_1.14.1_amd64.deb`，大小为 44,933,740 字节。本地副本位于 `flutter_client/build/ubuntu18-validation/p2premote_1.14.1_amd64.deb`。该文件用于记录本轮构建结果，整包安装验收未通过。

## 构建方法

构建环境安装 GTK 3、Ayatana AppIndicator、Clang、CMake、Ninja、OpenSSL、dpkg-dev 和 musl-tools。Flutter 与 Node.js SDK 放在工作目录的 `sdk/` 下。

```bash
root=/root/p2premote-flutter-validation
export PATH="$root/sdk/node-v16.20.2-linux-x64/bin:$root/sdk/flutter/bin:/root/.cargo/bin:/opt/go/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu
export FLUTTER="$root/sdk/flutter/bin/flutter"
export CARGO_BUILD_JOBS=2
export P2PREMOTE_WG_CC=musl-gcc
cd "$root/p2premote-desktop-client"
bash flutter_client/build-linux.sh
bash flutter_client/build-deb.sh
```

`P2PREMOTE_WG_CC` 使用 Ubuntu 的 musl-tools 编译器名称。`LD_LIBRARY_PATH` 让构建工具使用系统 libcurl；虚拟机中 `/usr/local/lib/libcurl.so.4` 的自定义版本未启用 HTTPS。上述设置只作用于本轮构建进程。

## 验证结果

| 检查项 | 结果 |
| --- | --- |
| Flutter Linux release 编译 | 通过 |
| Rust 桥接、服务、CLI 和 notifier 编译 | 通过 |
| Flutter Web、wireguard-go 和静态 wg 构建 | 通过 |
| DEB 生成及 RustDeskTiny 内置 | 通过 |
| GUI、桥接库、服务的动态依赖加载 | 通过 |
| 原生桥接读取状态、登录偏好和连接偏好 | 通过 |
| Web 首页和 `main.dart.js` 读取 | HTTP 200，通过 |
| root X11 会话显示中文登录页 | 通过 |
| 关窗后保留进程，再次启动恢复窗口 | 通过 |
| Flutter 静态分析 | 无问题 |
| Flutter 组件测试 | 47 项通过，8 项 Windows 专用测试跳过 |
| APT 安装依赖预检查 | 失败，缺少 `gstreamer1.0-pipewire` |
| RustDeskTiny 核心动态库加载 | 失败，要求 `GLIBC_2.28` |

测试按实际平台运行。Windows 专有窗口缩放、启动自检和事件恢复用例限定在 Windows 执行。保存会话的测试要求界面只发送 `ResumeSavedSession`，设备注册由后端在发布登录状态前完成。

基础运行验证使用独立的机器数据和运行目录，没有覆盖安装到 `/opt/p2premote`。验证期间临时停止旧服务，结束后恢复旧版 1.11.2 服务。原机器数据另存于虚拟机工作目录的 `pre-upgrade-data.tgz`。

登录页截图位于本地 `flutter_client/build/ubuntu18-gui.png`，窗口恢复截图位于 `flutter_client/build/ubuntu18-gui-reopened.png`。本地 `flutter_client/build/ubuntu18-validation/` 保存构建、运行、分析和测试日志。

## 指定三方安装包的依赖

下载来源为 [RustDeskTiny 1.5.2 Release 的 DEB](https://github.com/p2premote/RustDeskTiny/releases/download/1.5.2/RustDeskTiny-1.5.1.deb)。该资产的包内版本仍为 1.5.1，架构为 amd64。

在 Ubuntu 18 上解包后，检查全部 13 个 ELF 文件的版本依赖，并用包内动态库搜索路径执行 `ldd`。结果如下。

| ABI 要求 | 包内最高要求 | Ubuntu 18 结果 |
| --- | --- | --- |
| glibc | `GLIBC_2.28` | 不满足，系统为 2.27 |
| libstdc++ | `GLIBCXX_3.4.21` | 满足，系统最高提供 `GLIBCXX_3.4.25` |
| C++ ABI | `CXXABI_1.3.5` | 满足 |
| libgcc_s | `GCC_4.2.0` | 满足，系统最高提供 `GCC_7.0.0` |

这些是运行库的 ABI 要求，安装目标机器无需安装 GCC 编译器。系统的 libstdc++6 和 libgcc1 均为 Ubuntu 18 的 8.4.0 软件包版本。

加载失败的文件为 `usr/share/rustdesktiny/lib/librustdesk.so`。其动态符号表包含 `statx@GLIBC_2.28`，Ubuntu 18 的加载器报告 `version 'GLIBC_2.28' not found`。其余 ELF 文件的依赖可解析。DEB 的强制依赖仍包含 `gstreamer1.0-pipewire`。

下载文件保存在虚拟机的 `/root/p2premote-flutter-validation/rustdesk-1.5.2-release/RustDeskTiny-1.5.1.deb`。解包内容位于同目录的 `unpacked/`，本地检查记录为 `flutter_client/build/ubuntu18-rustdesk-1.5.2-abi-report.txt`。

## APT 更新后的验证

测试虚拟机已通过 Ubuntu 官方 bionic 软件源完成更新，并重启到 Ubuntu 18.04.6 LTS。运行内核为 `4.15.0-213-generic`，`dpkg --audit` 无输出，APT 无待升级的软件包。原 `p2premote-service` 服务正常运行。

更新后 `libc6` 为 `2.27-3ubuntu1.6`，`getconf GNU_LIBC_VERSION` 返回 `glibc 2.27`。libgcc1 和 libstdc++6 的软件包版本均为 `8.4.0-1ubuntu1~18.04`。

再次检查指定的 RustDeskTiny 1.5.2 Release 资产，`librustdesk.so` 仍报告 `version 'GLIBC_2.28' not found`。Ubuntu 18.04.6 的官方软件源也没有 `gstreamer1.0-pipewire`。

[Ubuntu 18.04.6 官方镜像包清单](https://releases.ubuntu.com/18.04/ubuntu-18.04.6-desktop-amd64.manifest)列出的 `libc6:amd64` 为 `2.27-3ubuntu1.4`。该版本与 APT 更新后的版本同属 glibc 2.27，不能满足 `GLIBC_2.28`。

更新日志及复查记录保存在本地 `flutter_client/build/ubuntu18-validation/apt-full-upgrade.log` 和 `flutter_client/build/ubuntu18-validation/abi-report-after-upgrade.txt`。

## 已知问题与验证范围

指定的三方发布包仍无法在 glibc 2.27 上加载。直接移除 DEB 依赖不能解决这一问题。Ubuntu 18 整包支持需要三方提供兼容的发布包，并核实其 X11 和 PipeWire 依赖。客户端工程只下载、解包和内置三方产物，不编译 RustDeskTiny。

本轮未验证整包覆盖安装、卸载、真实账号登录、隧道建连和远程桌面控制。GNOME、Wayland、托盘交互及通知展示也未验收。
