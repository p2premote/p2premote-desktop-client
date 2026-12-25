# 桌面客户端编译说明

本文覆盖 Windows、macOS、Linux 桌面安装包，以及 Linux Headless 的四种交付格式。

桌面端的版本号只有一个来源：`flutter_client/pubspec.yaml` 里的三段式 SemVer，例如 `1.14.1`。Linux Headless 用 `-v` 传入同一个版本号，脚本会把 Git 短提交号追加到内部构建版本中。

## 产物总览

| 产物 | 架构 | 编译入口 |
| --- | --- | --- |
| Windows GUI 安装包（Windows 7 SP1、10、11 通用） | x64 | `build/build-windows.ps1` |
| macOS GUI PKG | Universal（x86_64、arm64） | `flutter_client/build-macos.sh` |
| Linux GUI DEB、RPM | x86_64、arm64 | `flutter_client/build-linux.sh`、`build-deb.sh`、`build-rpm.sh` |
| Linux Headless 裸压缩包、DEB、RPM、Docker 镜像 tar | x86_64、aarch64 | `scripts/build-linux.sh` |

发布物的位置：

```text
flutter_client/build/p2premote-<version>-windows-x64-setup.exe
flutter_client/build/p2premote-<version>-macos-universal.pkg
flutter_client/build/p2premote_<version>_<amd64|arm64>.deb
flutter_client/build/p2premote-<version>-1.<x86_64|aarch64>.rpm
artifacts/linux-headless/
artifacts/linux-docker/
```

Cargo 缓存的位置：Windows 和 Linux GUI 在 `flutter_client/build/native`，macOS 在 `target/macos-universal`，Headless 在 `RUST_CACHE_ROOT`（默认 `/mnt/n/rust-cache`）下的 `wsl/` 和 `docker-<arch>/`。缓存可以随时清理，发布物不放在缓存目录里。

Linux Headless 图形安装入口明确支持 Deepin/UOS（DDE）和银河麒麟、
Ubuntu Kylin、openKylin（UKUI）的桌面版本，支持 x86_64
与 aarch64。用户完整解压压缩包后，可双击 `安装-p2pRemote.desktop`，
通过系统 Polkit 密码窗口完成安装；无桌面服务器仍使用
`sudo ./install-service.sh`。

## Windows GUI

在仓库根目录的 PowerShell 中执行，必填参数 `-v` 使用三段版本号。

```powershell
.\build\build-windows.ps1 -v 1.15.0
```

`scripts\build-windows.ps1` 也可直接调用。脚本编译 Flutter 客户端、Rust 组件和 Web 管理页，再生成 `artifacts\windows-x64\p2pRemote_1.15.0_x64-setup.exe`。用 `-SkipBuild` 可重新打包同版本的程序目录。用 `-Flutter` 指定 Flutter 3.19.6 的 `flutter.bat`。

分步构建使用以下命令，默认读取 `flutter_client/pubspec.yaml` 中的版本号。

```powershell
.\flutter_client\build-windows.ps1 -Flutter C:\sdk\flutter\bin\flutter.bat -Mode release
.\flutter_client\build-installer.ps1
```

第一个脚本编译 Flutter 程序、Rust 桥接库和后台服务（service、CLI、notifier），产物在 `flutter_client\build\windows\x64\runner\Release`。第二个脚本用 NSIS 3 编译 `flutter_client/packaging/windows/installer.nsi`，安装包输出到 `flutter_client\build\p2premote-<version>-windows-x64-setup.exe`。脚本依次在 PATH、`NSISDIR`、`%LOCALAPPDATA%\Programs\NSIS` 和 Program Files 里查找 `makensis.exe`，也可以用 `-NsisPath` 指定。

构建要求 Flutter 3.19.6、Rust 1.77.2、Go、Node.js 和 MSVC 工具链。相邻目录 `../p2premote-punch-rs` 与 `../p2premote-wg-ffi` 必须存在：Punch 由 Cargo 以源码依赖集成，Go 侧只构建 WireGuard FFI。设置 `P2PREMOTE_WG_FFI_DIR` 指向 wg-ffi 仓库后，core 的构建脚本会生成 `resources/p2premote-wg.dll`。缺少任何必需的工具、源码或资源时，构建直接失败。

Windows 7 SP1、10 和 11 共用这一个安装包，运行时按系统选择远程桌面组件。远程桌面组件 RustDeskTiny 默认按需下载，不随包分发。加 `-BundleDesktopEngine` 才会把引擎安装器打进包里。本地已有 `resources/RustDeskTiny-install.exe` 时直接复用；没有时按 `scripts/rustdesktiny-artifacts.env` 的钉版从 GitHub Release 下载，并校验 SHA-256。也可以用 `-EngineInstaller` 指定其他安装包。`-ReleaseTarget windows-win7-x64` 仍可打出只面向 Win7 的包，内置引擎时使用 RustDeskTinyLegacy 仓库发布的 `RustDeskTinyLegacy-install.exe`。

## macOS GUI

正式发布必须在 macOS 主机配置 Developer ID Application 证书和 Apple 公证凭据后执行：

```bash
export APPLE_SIGNING_IDENTITY='Developer ID Application: ...'
export APPLE_NOTARY_KEYCHAIN_PROFILE='p2premote-notary'
./flutter_client/build-macos.sh --no-sccache
```

脚本构建 x86_64 和 arm64 两种架构的 service、CLI、WireGuard 数据面动态库（`libp2premote-wg.dylib`）、Rust 桥接库和 Flutter GUI，合并成 Universal App，再签名、公证，最后生成 `flutter_client/build/p2premote-<version>-macos-universal.pkg`。构建需要完整 Xcode，用 `FLUTTER` 环境变量指定 Flutter SDK。没有发布证书时可以加 `--unsigned`，生成 ad-hoc 签名、未经公证的 PKG。这种包只用于测试，不要对外分发：

```bash
./flutter_client/build-macos.sh --no-sccache --unsigned
```

与 Windows/Linux 一致，Punch/Exchange 由 `../p2premote-punch-rs` 以 Cargo 源码依赖集成，Go 侧只从 `../p2premote-wg-ffi` 构建 wgonly 的 userspace WireGuard 数据面（产物 `libp2premote-wg.dylib`，与 Windows 的 `p2premote-wg.dll` 同源同参数）；相邻目录这两个仓库必须存在。

RustDeskTiny 默认按需下载。设置 `RUSTDESK_TINY_APP` 指向一个已合成的 Universal `RustDeskTiny.app`，才会把它打进包里。首次远程控制前，用户需要在“系统设置 → 隐私与安全性”里为 RustDeskTiny 授予屏幕录制、辅助功能和输入监控权限。

## Linux GUI

在 Linux 主机上执行。x64 和 ARM64 必须在对应架构的主机上构建，Flutter 3.19.6 不支持交叉编译 Linux ARM64：

```bash
FLUTTER=/path/to/flutter/bin/flutter bash flutter_client/build-linux.sh
bash flutter_client/build-deb.sh
bash flutter_client/build-rpm.sh
```

`build-linux.sh` 生成 `flutter_client/build/linux/<arch>/release/bundle`，`build-deb.sh` 和 `build-rpm.sh` 生成同架构的 DEB 与 RPM。构建需要 GTK 3、Ayatana AppIndicator、Rust 1.77.2、Go、Node.js 20 和 musl 编译器。CI 在 Debian 10 / glibc 2.28 的编译容器里构建，产物兼容 Debian 10、Ubuntu 20.04、Kylin V10 和 UOS V20 及更新的版本。

RustDeskTiny 不随包分发。DEB（amd64）在设置页按需下载；RPM 版和 Linux ARM64 的官方 RustDeskTiny 产物还没发布，这两个平台暂时需要在外置工具里自行配置远程桌面。

## Linux Headless 四格式统一构建

Linux GUI 与 Headless 共用唯一一套 Debian 10 / glibc 2.28 编译镜像。可预先创建镜像：

```bash
./scripts/make_compile_image.sh --proxy http://<内网代理地址>:<端口>
```

正常编译脚本会先检查镜像；镜像不存在时会自动调用该脚本创建，不需要手工执行。
当前 x64 编译镜像为 `p2premote-linux-compile:debian10-rust1.77-v1-amd64`，
arm64 使用同一标签前缀的 `-arm64` 镜像。镜像创建入口统一为 `make_compile_image.sh`。

必须在目标架构的 Linux 或 WSL shell 中执行，不能从 Windows PowerShell 直接调用 Linux 脚本：

```bash
./scripts/build-linux.sh -v 1.6.4
```

本机只需要 Docker：脚本会自动在 Debian 10 builder 容器内构建。裸机 headless 与 Docker 使用不同的 `P2PREMOTE_RELEASE_TARGET` 独立编译 service/CLI；Docker 不再复用 headless tar。两种构建共享依赖下载缓存，连续构建时复用已经生成的 Web 管理界面。首次运行会自动构建 builder 镜像，工具链下载较慢时可通过 `--proxy http://127.0.0.1:<port>` 指定代理，脚本会自动把 WSL localhost 映射到 Docker 宿主机。也可以使用 `P2PREMOTE_BUILDER_PROXY` 或标准的 `HTTPS_PROXY`、`HTTP_PROXY` 环境变量。

如果官方 Go 或 Node.js 下载站点连接不稳定，也可以分别设置 `P2PREMOTE_GO_DOWNLOAD_BASE` 和 `P2PREMOTE_NODE_DOWNLOAD_BASE` 覆盖下载根地址。下载命令默认强制 HTTP/1.1，并启用重试、断点续传和低速超时，避免 HTTP/2 中断后长时间卡住。

```text
artifacts/linux-headless/p2premote-headless_<version>-<git-sha>_x86_64-linux-gnu.tar.gz
artifacts/linux-headless/p2premote-headless_<version>-<git-sha>_amd64.deb
artifacts/linux-headless/p2premote-headless-<version>-1.<git-sha>.x86_64.rpm
artifacts/linux-docker/p2premote-headless-docker_<version>-<git-sha>_x86_64-linux-gnu.tar
```

镜像默认标签为 `p2premote/client:<version>`，可通过 `--tag` 覆盖。aarch64 构建会把文件名中的架构替换为 `aarch64-linux-gnu`、`arm64` 和 `aarch64`。

可以只构建其中一种发布形式：

```bash
./scripts/build-linux.sh -v 1.6.4 --headless-only
./scripts/build-linux.sh -v 1.6.4 --docker-only
```

`_build-linux-headless.sh` 生成 tar.gz、deb、rpm；`_build-linux-docker.sh` 独立编译并生成镜像 tar；完整发布流程统一使用 `build-linux.sh`。

### aarch64

可以在 aarch64 Linux 环境中执行同一条命令；在 x86_64 WSL Debian 中需先注册 Docker/QEMU 的 arm64 模拟器，然后指定目标架构：

```bash
./scripts/build-linux.sh -v 1.6.4 --arch aarch64
```

不指定 `--arch` 时脚本仍按 `uname -m` 选择宿主架构；指定 `--arch aarch64` 后，脚本会给 builder build/run 和最终 Docker build 同时传入 `linux/arm64`，由 Docker/QEMU 执行完整编译。Docker daemon 需要先注册 QEMU arm64 模拟器。

builder 镜像基于 Debian 10 (buster) / glibc 2.28，内置 Node 22、Rust、Go 1.25 与 musl 工具链，产物（包括浏览器管理 UI）全部在容器内编译。基线选择依据：Node 22 官方二进制要求 GLIBC_2.28+（Ubuntu 18.04 / glibc 2.27 无法运行），Debian 10 是能承载完整工具链的最低 Debian/Ubuntu 版本；buster 已过 LTS，apt 源指向阿里云 debian-archive 冻结仓库。

Linux 构建脚本要求架构和编译器严格匹配；缺少目标架构工具链、产物不存在或产物架构不匹配时会直接失败，不会回退到宿主架构或其他 tar 包。

tar.gz、deb 和 rpm 都把程序、配置、日志及运行数据集中在 `/opt/p2premote`。包升级只替换 `resources` 并保留现有数据；卸载包时直接删除整个 `/opt/p2premote`，不保留用户配置或日志。systemd unit 安装到 `/lib/systemd/system`。

在 WSL 下可以直接从 `/mnt/c`、`/mnt/d` 等 Windows 映射目录启动构建。脚本会把 tar、deb、rpm 的中间打包目录放在 builder 容器的 `/tmp` 原生 Linux 文件系统中，仅将最终产物复制回工作区，避免 DrvFS 将 `DEBIAN` 等目录呈现为 `0777` 而被打包工具拒绝。

脚本自动完成容器编排：宿主机缺少镜像时先自动 `docker build`（可用 `P2PREMOTE_BUILDER_PROXY=http://<proxy>` 加速工具链下载），然后把整个 p2premote-all 挂载到 `/workspace`，并用命名卷缓存 cargo target/registry、npm 与 Go 模块和构建缓存，重复构建只做增量编译。挂载仓库的属主与容器 root 不同时 git 会拒绝操作，脚本已在容器内自动执行 `git config --global --add safe.directory '*'` 放行。

`P2PREMOTE_SKIP_WEB_BUILD=1 ./scripts/_build-linux-headless.sh -v 1.6.4` 可用于复用已构建好的 Web 管理界面（`resources/web`，在容器内同样生效）：它只跳过 Web 管理界面的编译，仍会重新编译 punch、wireguard、Rust service/CLI，并把已有的 Web 资源打入包中；最终发布物仍写入 `artifacts/linux-headless`。

## 常用检查

合并前 PR 审查护栏与本地测试命令见 [docs/pr-review-guardrails.md](docs/pr-review-guardrails.md)。

```bash
file artifacts/linux-headless/*
docker image inspect p2premote/client:1.6.4
```

Linux 脚本只会替换当前版本和目标架构的构建产物，并保留其他版本及架构的包；请不要把这些目录中的生成文件当作源码提交。
