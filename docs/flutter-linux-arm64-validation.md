# Linux ARM64 编译与验证

## 安装包

已在树莓派完成 Flutter 桌面客户端的原生 ARM64 构建、首次安装、覆盖安装和桌面运行验证。安装包内置本地编译的 RustDeskTiny，仅供调试。

| 内容 | 本地产物 |
| --- | --- |
| 客户端整包，约 39.3 MB | `flutter_client/build/arm64-validation/p2premote_1.14.1~arm64debug1_arm64.deb` |
| 独立三方调试包 | `flutter_client/build/arm64-validation/RustDeskTiny_1.5.1+arm64debug1_arm64.deb` |

在目标设备安装客户端整包即可，无需另装 RustDeskTiny。构建盘上的整包位于 `/mnt/p2premote-build/p2premote-desktop-client/flutter_client/build/`。

## 环境

使用 `10.10.100.101` 树莓派真机，账号为 `lin`。构建和图形测试以普通用户执行，系统依赖及安装操作使用 sudo。

| 项目 | 配置 |
| --- | --- |
| 硬件 | Raspberry Pi 4 Model B Rev 1.2，4 GB 内存 |
| 系统 | Debian GNU/Linux 13.8，arm64 |
| glibc / GCC | 2.41 / 14.2.0 |
| 客户端 Flutter / Dart | 3.19.6 / 3.3.4 |
| Rust | 1.77.2 |
| Node.js / Go | 20.19.2 / 1.20.8 |
| GTK / AppIndicator | 3.24.49 / 0.5.94 |
| 图形驱动 | Mesa 26.2.8，Broadcom V3D 4.2.14.0 |
| 桌面 | labwc Wayland 会话，客户端通过 XWayland 运行 |
| 构建盘 | 外置 USB，ext4，约 58.6 GiB，挂载到 `/mnt/p2premote-build` |

U 盘按 UUID 自动挂载。源码、SDK、Cargo、Rustup、Pub 和 Go 缓存均位于构建盘。构建环境配置为 `/mnt/p2premote-build/environment.sh`。

## 构建方式

客户端在原生 ARM64 Linux 上编译，输出为 `flutter_client/build/linux/arm64/release/bundle`。Rust、Flutter、WireGuard Go 和静态 `wg` 使用同一目标架构。发行目标为 `linux-gui-aarch64`，设备类型为 `linux-gui`。

```bash
source /mnt/p2premote-build/environment.sh
cd /mnt/p2premote-build/p2premote-desktop-client
bash flutter_client/build-linux.sh
```

RustDeskTiny 调试源码独立放在 `/mnt/p2premote-build/rustdesktiny-debug`，提交为 `a4d0ac0fb5f8b88cd13c99ecf9bbb6038efa8850`。使用 Flutter 3.24.5、Rust 1.77.2 和系统编解码库，启用 `rustdesk-tiny,flutter,unix-file-copy-paste,linux-pkg-config`。

该三方调试构建使用软件编解码，Rust release 优化级别为 1，关闭 LTO，codegen units 为 16，并行任务数为 2。ARM64 输出目录、服务停止进程名和图形后端配置保存在独立调试源码中。

调试 DEB 使用 `RUSTDESK_TINY_DEB` 指定三方包，经原有 DEB 组装流程解包合入。打包器检查双方架构，并从客户端和 RustDeskTiny 的 ELF 生成运行依赖。中文字体由 `fonts-noto-cjk` 提供，桌面字体后备列表包含 `Noto Sans CJK SC`。

安装后的客户端托盘使用桌面主题中注册的 `p2premote` 图标名，适配树莓派的 wf-panel-pi 面板。

调试版客户端包使用 `~arm64debug1` 版本后缀，并默认选择 X11 后端。RustDeskTiny 调试程序也默认选择 X11，调用者仍可通过 `GDK_BACKEND` 指定后端。正式三方下载配置保持独立。

## 已验证结果

| 检查项 | 结果 |
| --- | --- |
| Rust 后端、CLI、通知程序和桥接库 | ARM64 release 编译通过 |
| 后端、CLI 版本命令 | 真机输出 `1.14.1`，ELF 为 AArch64 |
| Flutter Linux、Web 和 WireGuard | 构建通过 |
| RustDeskTiny Rust 库 | ARM64 构建通过，首次构建耗时 208 分 34 秒 |
| RustDeskTiny Flutter 界面和 DEB | 构建通过，程序输出 `1.5.1` |
| RustDeskTiny ELF 依赖 | 13 个 AArch64 ELF 文件，运行依赖均可解析 |
| Flutter 分析 | 无问题 |
| Flutter 组件测试 | 47 项通过，8 项 Windows 专用测试跳过 |
| 字体样式复测 | 3 项通过 |
| 普通用户 Rust 桥接 | 状态、登录偏好和连接偏好可读 |
| Web 静态资源 | 首页及 `main.dart.js` 返回 HTTP 200 |
| 实际桌面窗口 | XWayland 中中文登录页正常显示 |
| 内置三方组件 | 实际桌面可打开 RustDeskTiny，服务监听 `21121` |
| 首次安装 | APT 依赖解析和安装通过，两项服务均运行 |
| 覆盖安装 | 设备身份和配置保留，关闭的服务自启动保持关闭 |
| 自启动联动 | GUI 启动项、服务启动方式和保存的偏好同步，正在运行的服务保持运行 |
| 关窗及重复启动 | 关窗保留进程，再次启动恢复同一窗口 |
| 客户端托盘 | StatusNotifier 注册为 Active，品牌图标在实际面板正常显示，菜单打开和退出有效 |
| 无界面运行 | 退出已安装的 GUI 后服务 PID 不变，Web 首页仍返回 HTTP 200 |

截图和日志保存在构建盘，本地产物位于 `flutter_client/build/arm64-validation/`。图形验证同时使用隔离 X11 会话和实际 labwc 桌面。实际 Wayland 桌面使用 `grim` 截图，三方界面等待初始化完成后检查。

## 已知问题与未验收项

树莓派上的 GTK 在选择 Wayland EGL 配置时未指定渲染 API。使用其原始属性查询返回 0 个配置，显式指定 OpenGL 或 GLES2 后均返回 20 个配置。调试包使用现有 XWayland 路径。原生 Wayland 的 GTK 修复需要单独验证。

当前图形栈存在偶发的顶栏重绘异常，表现为窗口切换后顶栏文字和图标缺失。改变窗口尺寸后可恢复，底层原因尚未定位。现象见[重绘截图](../flutter_client/build/arm64-validation/known-titlebar-repaint.png)。

RustDeskTiny 的独立托盘图标在 wf-panel-pi 中未显示。三方程序仍上报绝对路径图标，其服务与主窗口正常运行。

构建期间检测到 `get_throttled=0x50005`，CPU 频率约为 600 MHz。系统有欠压和限速标志。标志含义见[树莓派官方说明](https://www.raspberrypi.com/documentation/computers/os.html#get_throttled)。

本记录的构建基线为 Debian 13 ARM64。真实账号登录、隧道建连、远程桌面控制和 Wayland 无人值守采集尚未验收。正式发布前，版本策略服务需提供 `linux-gui-aarch64` 目标，三方下载配置需指定正式 ARM64 产物。
