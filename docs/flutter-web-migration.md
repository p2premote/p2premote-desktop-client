# Flutter Web 管理界面

## 界面与运行方式

Web 管理与 Flutter 桌面客户端共用业务页面、样式、动效和状态模型。Rust 服务继续监听 `http://127.0.0.1:48083`，提供静态文件、管理接口和实时事件。关闭桌面界面或浏览器后，服务继续运行。

Web 构建只保留 Flutter 加载壳。设备列表、设备详情、远程协助、隧道状态、账户表单和设置均来自 `flutter_client/lib`。浏览器另有安全码解锁、首次使用和 Web 访问设置。

隧道和本机服务均在 Rust 服务所在主机运行。浏览器负责管理这台主机。

## 平台分工

| 部分 | 桌面和手机 | 浏览器 |
| --- | --- | --- |
| 业务页面 | 共享 Dart 组件 | 共享 Dart 组件 |
| 后端通信 | 桌面 FFI / IPC，手机 MethodChannel | 同源 HTTP 和 WebSocket |
| 运行状态 | 原生事件通道 | `/api/events` |
| 外观偏好 | 原生偏好存储 | localStorage |
| 日志导出 | 文件选择和原生导出 | 下载服务生成的 ZIP |
| 标题栏与托盘 | 原生窗口操作 | 浏览器窗口提供 |
| 远程桌面程序 | 原生启动入口 | 保留地址复制，隐藏原生启动入口 |

`client_bridge.dart` 通过条件导出选择实现。原生文件保留 `dart:ffi`、`dart:io` 和 isolate；Web 文件使用浏览器网络接口。页面无需分别维护两套后端命令映射。

## Rust 接口

Flutter Web 使用 `POST /api/invoke/flutter_command` 发送原生 `Data` 命令：

```json
{"t":"GetDeviceList"}
```

带参数的命令使用 `c`：

```json
{"t":"SaveConnectionPreferences","c":{"prefer_ipv6":true,"prefer_tcp":false}}
```

响应沿用 Web 接口外层的 `ok`、`value` 和 `error`。成功时，`value` 为原生 `{t,c}` 响应。Flutter 桥接层还原为与桌面一致的 `command()` 和 `value()`。

服务只接受界面所需的命令。握手、退出服务和内部控制命令不能通过此入口执行。邀请解析与开机启动沿用现有专用接口，以保留对应的服务处理。

WebSocket 沿用 `service-status-changed` 事件，桥接层转换为共享页面使用的状态事件。连接中断后自动重连。浏览器会话失效时，页面退出业务区域并显示解锁界面。

## 认证与访问设置

Web 安全码与账号登录分开。浏览器先完成 Web 解锁，再使用后台服务持有的账号会话。

首次本地访问时，界面要求设置安全码。首次信任模式先认领来源，再确认安全码和允许访问的 IPv4 / CIDR。修改安全码、锁定界面和调整访问范围继续调用现有 Rust 认证接口。

Cookie、会话有效期、来源 IP 限制和 Origin 检查由 Rust 服务执行。浏览器不保存账号密码或 Web 安全码。主题、侧栏和界面语言保存在浏览器本地。

## 构建与部署

Web 使用已验收的 Flutter 3.19.6 和 HTML 渲染器。资源随安装包提供，不依赖 Flutter 渲染器 CDN；构建关闭 service worker。

在仓库根目录执行：

```powershell
$env:FLUTTER = 'C:\sdk\flutter\bin\flutter.bat'
npm run build:web-admin
```

Linux 和 macOS：

```sh
FLUTTER=/path/to/flutter/bin/flutter node scripts/build-flutter-web.mjs
```

构建产物位于 `flutter_client/build/web`，脚本将资源整理到 `src-tauri/resources/web`。Flutter Windows、Linux、macOS，以及原有无界面 Linux / Docker 打包流程均从此目录复制 Web 资源。`P2PREMOTE_SKIP_WEB_BUILD=1` 复用已经构建的 Flutter Web 产物。

升级时同时部署 Rust 服务和 Web 资源，新界面需要服务支持 `flutter_command`。静态资源目录解析和 `P2PREMOTE_WEB_UI_DIR` 保持原有约定。

## 验证

Windows 运行测试均在虚拟机中执行。本机只承担编辑、构建、打包和测试转发。

| 环境 | 验证内容 |
| --- | --- |
| win10-2，Windows 10 LTSC build 17763 | 完整 Web 页面、账号设备读取、认证和设置操作 |
| win7，Windows 7 SP1 x64，Firefox 115.46 ESR | 完整主界面、远程协助、设置和日志下载 |
| win10-2 的 Flutter 测试 | 静态分析无问题，55 项页面与资源测试通过，含图标解码和 1024 × 768、125% 缩放布局 |
| win10-2 的 Rust 测试 | 17 项 Web 管理模块测试 |

`integration_test/web_admin_smoke.cjs` 在虚拟机浏览器中检查错误安全码、解锁、设备列表、页面切换、偏好保存、主题恢复、日志 ZIP、修改安全码、锁定，以及实时事件。它同时检查未认证命令、跨来源请求和进程控制命令的拒绝行为。

`integration_test/web_admin_first_use.cjs` 检查首次使用的安全码设置、确认不一致、无效安全码和设置后解锁。测试前需准备隔离配置；测试脚本中的安全码由 `WEB_ADMIN_TEST_CODE` 提供。

首次本地使用在真实 Rust 服务上验证。`--first-trust` 模式通过模拟首次信任认证端点，验证来源范围、保存确认和请求参数；`--deny-source` 验证当前来源被排除后的提示。首次信任的服务端规则由 Rust 模块测试覆盖。

`integration_test/web_admin_login_contract.cjs` 使用模拟业务接口检查账号登录参数、记住密码与自动登录偏好保存，以及设备注册调用，不执行真实账号登录或建连。

Windows 原生客户端与 NSIS 安装包构建通过。win10-2 已验证升级后保留账号和设备身份；关闭图形界面后，服务和 Flutter Web 继续运行。验证结束后已恢复原测试配置。

Win7 浏览器通过临时同源转发访问 win10-2 的真实 Rust 服务。该项检查浏览器与完整界面的兼容性；来源限制另由 Rust 模块测试覆盖。独立渲染探针结果见 [Win7 浏览器兼容性验证](flutter-web-win7-validation.md)。

## 已知限制

- Win7 其他浏览器尚未验收。Web 验证不代表 Win7 原生安装包已完成整包运行验收。
- 不同账号之间的实际审批、拒绝测试按要求跳过。
- Web 真实建连、健康检查和断开测试按要求跳过。
- Linux、Docker 和 macOS 的资源打包入口已切换，本轮未重新验收全部系统的安装包。
