# p2pRemote Flutter 客户端设计

## 平台与交付范围

桌面端和手机端共用一个 Flutter 应用。Flutter 负责账号、设备、连接和设置界面。桌面后台服务继续持有设备身份、账号令牌和隧道。Android 继续用系统 VPN 服务管理隧道。这样可以分别替换两个旧界面，也可以让新旧客户端在迁移期间互连。

| 平台 | 用户可以做什么 | 交付安排 |
| --- | --- | --- |
| Windows 10/11、macOS、Linux 桌面 | 发起和接受连接、审批远程协助、开放局域网、使用现有远程桌面入口 | 先在 Windows 验证完整流程，再接入 macOS 和 Linux 的服务管理、托盘和安装包 |
| Android | 登录、选择桌面设备、发起 VPN 连接、访问远端服务、测速和断开 | Windows 桌面验收后扩展适配。沿用 Android 10 起的现有基线，覆盖 arm64-v8a 和 x86_64 |
| iOS | 以主动端身份连接桌面设备 | 单独交付。先在签名真机上验证 Packet Tunnel 扩展、打洞和 WireGuard，再排期功能移植 |
| Windows 7 SP1 x64 | 使用 Flutter 桌面界面发起和接受连接、审批请求、访问局域网和启动远程桌面 | 首批交付独立的 Win7 安装包，沿用现有发行架构 |
| 无头 Linux | 通过服务、CLI 和 Web 管理设备 | 沿用现有发行路径 |

## Windows 7 SP1 构建基线

Win7 包固定使用 Flutter 3.19.6 和随附的 Dart 3.3.4。Flutter 团队将 3.19 定为最后支持 Windows 7 的稳定系列。构建在现代 Windows x64 主机上执行，部署目标为 Windows 7 SP1 x64。Win7 单独固定 SDK、Windows runner 和插件版本；共享页面使用 Dart 3.3 可编译的语法和 Flutter 3.19 已提供的接口。其他平台可按各自的发布工具链升级。[Flutter 平台支持决议](https://github.com/flutter/flutter/issues/140830) · [官方 SDK 版本清单](https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json)

Rust 桥接 DLL 和服务使用 Rust 1.77.2。Windows 7 SP1、10 和 11 共用一个安装包，其中包含 Flutter 引擎、应用资源、桥接 DLL、后台服务及其网络组件。远程桌面组件按系统选择：Win7 使用 RustDeskTinyLegacy，其他版本使用 RustDeskTiny，都按需下载。Flutter 主窗口由引擎直接绘制。构建时分别收集 Flutter 和后台的运行依赖。[Windows 打包脚本](../flutter_client/build-windows.ps1)

Windows runner 使用 Visual Studio 2022 的 v143 工具链，当前构建收集的 C++ 运行库版本为 14.42。Win7 构建保留 Visual Studio 2022 工具链。微软从 Visual Studio 2026 起移除了 Win7 目标。[Microsoft C++ 目标平台说明](https://learn.microsoft.com/en-us/cpp/overview/supported-platforms-visual-cpp?view=msvc-170)

首个原型在干净的 Windows 7 SP1 x64 环境运行 release 安装包。先确认主窗口能渲染，通过桥接读取后台状态，再完成登录、一次实际隧道连接和断开。发布验收还需覆盖被动审批、远程桌面和旧版覆盖升级。按实测结果在安装说明中列出所需系统更新和运行库。

## 工程布局与职责

在桌面客户端仓库新增 `flutter_client/`，与 `core/`、`service/` 平级。Android 仓库作为移植基线。首个可安装的 Flutter APK 应包含所需 Java 源码、JNI 构建入口和 AAR 依赖配置。正式包应能从文档指定的源码和原生产物构建。

| 位置 | 职责 |
| --- | --- |
| `flutter_client/lib/main.dart`、`desktop_*.dart`、各表单组件 | 组织账号、设备、会话、协助和设置页面。窗口宽度决定布局，平台能力决定操作入口 |
| `flutter_client/lib/client_bridge.dart`、`connection_display.dart`、`device_display.dart` | 管理命令和事件订阅，将原生状态转换为设备与连接的显示状态 |
| `flutter_client/native/desktop/` | Rust 桥接库，供 Dart FFI 调用。复用现有 IPC 客户端、命令类型和响应处理。后台任务异步执行，阻塞调用移出界面线程 |
| `flutter_client/android/` | Flutter 插件连接 Activity、账号存储、在线服务和 VPN 服务。Gradle 打包打洞 JNI、WireGuard AAR 和测速库 |
| 各桌面 runner | 接管窗口、托盘、系统通知和外部程序启动。安装程序负责安装后台服务及平台所需的网络组件 |

桌面适配以 [控制协议](../core/src/control.rs) 为依据。账号和设备命令通过 Windows 命名管道或 Unix 域套接字交给服务。邀请信息解析等本地操作复用 Rust 核心。RustDeskTiny 继续作为独立程序，通过已建立的隧道连接对端。Windows 的 RDP 入口继续调用系统客户端。

Android 适配以原仓库的 `MainActivity.java`、`WgvpnService.java`、`PresenceService.java` 和 `SessionStore.java` 为依据。将 Activity 中的授权回调和操作调度移入插件，保留后台服务对打洞、套接字 protect、WireGuard 和路由的所有权。Flutter 用 MethodChannel 下达命令，用 EventChannel 接收状态。锁屏、切换应用和重建 Activity 都按服务实际状态恢复界面。

### Flutter 与 Rust 的调用边界

桌面端通过 `dart:ffi` 加载 Rust 的 `cdylib`。以读取设备列表为例，Dart 在工作 isolate 中调用 C ABI，桥接库把请求转为 `Data::GetDeviceList`，经 IPC 发给服务，再将设备列表或错误返回 Dart。请求缓冲区由调用方管理，响应缓冲区由 Rust 分配，Dart 复制后调用同一库的释放函数。后台服务继续持有令牌和隧道，关闭 Flutter 窗口后连接仍可用。

Windows 另建一条持久 IPC 连接接收 `StatusChanged`。Rust 暴露启动、阻塞读取、停止三个事件接口，Dart 用独立 isolate 读取，取消时先停止原生订阅再结束 isolate。启动检查安装资源和服务，必要时启动已安装服务，完成事件连接和本地设置读取后显示主界面。设备资料的网络请求在主界面显示后执行。服务连接断开时保留页面并自动重连；恢复后用服务快照更新状态。自动重连不启动被用户停止的服务。

手机端共用 Dart 侧命令和状态模型。Android 的 VPN 授权和后台生命周期由系统服务管理，打洞仍经现有 JNI 调用 Rust。

## 页面与操作

桌面沿用原客户端的功能侧栏，切换设备、远程协助和隧道状态，设置从标题栏打开。宽窗口同时显示设备列表与所选设备详情。详情列出在线状态、连接方向、对端虚拟 IP、开放的服务和可用操作。收到连接请求时，通知可打开对应的审批项。关闭窗口后，托盘仍可打开设备页并查看当前连接。

手机沿用原客户端的“连接 / 设备 / 我的”底部导航，从设备列表进入详情并选择连接目标。首次连接在连接页请求系统 VPN 授权。返回列表后，活动会话保留入口，通知提供断开操作。移动端只显示主动端能力。两种布局共用登录、注册、找回密码、错误提示和会话状态组件，沿用简体中文、英文及明暗主题。

桌面设置覆盖设备身份、连接策略、LAN 网段、服务访问规则、自启动和日志导出。远程协助页区分发起方输入的邀请码或一次性密码，以及接收方的同意和拒绝操作。测速和网络唤醒沿用现有平台的启用条件。Web 管理继续使用现有入口和访问设置。

## 命令与会话状态

以下名称是 Flutter 侧拟定的接口。适配层负责映射到已有命令。后台继续决定操作是否成功。

| 调用 | 结果与界面行为 |
| --- | --- |
| `getSnapshot()`、`watchChanges()` | Windows 在持久 IPC 上取得初始快照和状态事件，立即更新任务、会话、审批与临时密码。设备资料每分钟、回前台和手动刷新时读取。Android 使用 EventChannel；其他桌面平台暂沿用现有轮询 |
| `login()`、`logout()`、`listDevices()` | 账号操作交给各端已有的认证实现。区分服务不可用、未登录、加载失败和设备列表为空 |
| `connect(target, options)` | 返回后台受理结果。按后台任务或会话标识跟踪进度。Android 等待系统授权后才启动 VPN |
| `answerRequest(id, decision)`、`disconnect(id)` | 按请求或会话标识执行，完成后刷新快照。远端撤销请求时关闭相应的审批入口 |
| `runSpeedTest(id)`、`launchRemoteDesktop(id)` | 按平台能力和连接状态启用。工具启动失败时保留已有隧道，并在当前操作显示原因 |

一次主动连接依次显示准备、交换参数、打洞和 WireGuard 握手。需要对端审批时进入“等待允许”。后台报告业务流量已放行后才显示“已连接”，并启用远端服务入口。网络中断时显示恢复状态，由原生后台执行重连策略。用户拒绝系统授权时回到可连接状态。连接失败时保留失败阶段和后台原因，直到用户重试或离开。

桌面按会话标识显示多个连接，Android 按现有 VPN 服务的连接数量限制呈现。退出页面只取消界面订阅。显式断开才向后台提交断开命令。退出账号时由后台清理会话，界面随后清除账号和设备视图。

## 升级、构建与发布

桌面安装包把 Flutter 程序设为图形入口，沿用原服务名、配置目录和设备身份。新版图形程序从服务读取登录状态。升级验证要覆盖已登录用户、已有 LAN 规则和开机自启。Android 沿用现有 applicationId、正式签名和存储键，递增 versionCode；覆盖安装后应显示原账号和设备。恢复旧桌面界面时使用同一后台数据。Android 回退采用同签名、更高版本号的修复包。

开发工作树与现有原生依赖分开存放。构建 Rust 桥接库前，按 Cargo 清单的相对路径准备 `p2premote-punch-rs` 和 `p2premote-wg-ffi`。Android 构建需先生成 WireGuard AAR，再由 Gradle 编译 JNI。Windows、macOS 和 Linux 分别在对应主机产出安装包。发布前用全新安装验证服务注册、运行库、远程桌面组件和升级入口。

## 实施顺序与验收

测试环境以 `测试环境.md` 为准。Windows 的运行验证、自测试、安装和覆盖升级使用 `win10-2` 虚拟机，本机只负责构建、打包和调度。Android 可继续使用本机模拟器。Windows 7 SP1 的兼容性由对应目标系统单独验收，Windows 10 的结果不能代替 Win7 验收。

先完善 Windows 桌面端，再扩展其他平台。Windows 界面以原客户端为参照，验收覆盖功能侧栏、设备列表与详情、远程协助、隧道状态、分组设置和托盘恢复。完成安装包的实际操作验证后，再推进 Android、macOS、Linux 和 iOS 的后续适配。跨账号审批、拒绝实测按本次测试约定跳过。

Windows 页面、控件与窗口行为的对应关系见 [Windows 界面对照](flutter-windows-ui-parity.md)。

| 阶段 | 交付物 | 通过条件 |
| --- | --- | --- |
| 1. Windows 桌面完善 | 与原客户端布局一致的 Windows 界面、Rust 桥接和安装包 | 登录、设备与会话、协助、远程桌面、LAN 访问、测速和设置可用。关窗后可从托盘重开，界面与后台会话一致；新旧桌面客户端可双向连接 |
| 2. Windows 发行验收 | Windows 安装包与独立 Win7 安装包 | 在对应目标系统验证全新安装和覆盖升级。原设备身份保留，已开放的服务可访问，CLI 与 Web 管理能看到同一会话 |
| 3. 扩展 Android 和其他桌面平台 | 正式签名 APK、macOS Universal PKG 和 Linux DEB | 在各目标系统验证界面、平台服务和覆盖升级。Android 拒绝 VPN 授权后可重试，切网或重开界面后会话一致，并可与已发布桌面端互通 |
| 4. iOS 主动端 | Flutter 宿主和 Packet Tunnel 扩展 | 先以真机验证扩展内建立隧道、访问对端虚拟 IP、切网恢复和断开释放路由。通过后接入共享页面，验证与已发布桌面端互通 |

## 待验证事项

桌面参考版本为 `5b3be4a`，Android 为 `32c5ac6`。Win7 完整安装包的兼容性有待首批原型实测。iOS 需要独立的扩展签名、原生打洞库和 WireGuard 接入验证，其交付时间取决于真机验证结果。
