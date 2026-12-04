# Flutter Web 的 Win7 浏览器验证

## 结论

Flutter 3.19.6 的 HTML 和 CanvasKit 渲染版均能在 Win7 SP1 x64、Firefox 115.46.0 ESR 中运行。中文、图标、输入和常用控件正常，HTTP、WebSocket 及复制粘贴通过。Flutter Web 管理端使用这个组合作为 Win7 验收基线。

## 测试环境

| 项目 | 配置 |
| --- | --- |
| 日期 | 2026-12-04 |
| 虚拟机 | win7，10.10.100.170 |
| 系统 | Windows 7 SP1 x64，6.1.7601 |
| 浏览器 | 官方 Firefox 115.46.0 ESR，64 位、简体中文 |
| 构建工具 | Flutter 3.19.6、Dart 3.3.4 |
| 构建方式 | release，分别指定 html 和 canvaskit |
| 访问方式 | 局域网 HTTP，测试服务器端口 48085 |

所有浏览器运行和界面操作均在 Win7 虚拟机完成。本机只构建、托管测试资源、收集结果和连接远程控制台。

Firefox 安装包来自 Mozilla 官方归档：

[Firefox 115.46.0 ESR](https://archive.mozilla.org/pub/firefox/releases/115.46.0esr/win64/zh-CN/)

## 验证结果

| 项目 | HTML | CanvasKit |
| --- | --- | --- |
| 页面启动与首次绘制 | 通过 | 通过 |
| 中文、英文和 Material 图标 | 通过 | 通过 |
| 项目现有 Monitor SVG | 通过 | 通过 |
| 按钮点击和计数更新 | 通过 | 通过 |
| 键盘输入 | 通过 | 通过 |
| 浅色与深色主题切换 | 通过 | 通过 |
| 弹窗打开、关闭 | 通过 | 通过 |
| 下拉菜单选择 VNC | 通过 | 通过 |
| 设备列表滚动 | 通过 | 通过 |
| HTTP JSON 请求 | 通过 | 通过 |
| WebSocket 消息往返 | 通过 | 通过 |
| Flutter 复制接口及粘贴回输入框 | 通过 | 通过 |

WebGL 上下文创建成功。两种渲染方式均保留 Flutter 的正常按钮反馈、主题切换和弹窗显示。

局域网 HTTP 下，Firefox 没有提供 `navigator.clipboard`。Flutter 3.19.6 的 `Clipboard.setData` 使用可用的复制策略，实际复制文本 `p2pRemote Win7` 后，能通过键盘粘贴回页面。Web 端应沿用 Flutter 复制接口。

## 复现

测试入口为 `flutter_client/integration_test/web_compat_probe.dart`。测试页使用项目现有的字体配置和 SVG 资源，网络接口由 `web_compat_server.py` 提供。

在独立的临时 Flutter Web 工程中，复制项目的 `pubspec.yaml`、`pubspec.lock`、`assets`、测试入口和 `lib/fluent_palette.dart`。测试入口放在 `integration_test` 下。安装依赖后分别构建：

```powershell
flutter build web --release --web-renderer html --target integration_test/web_compat_probe.dart --output C:\test\web-compat-site\html --base-href /html/ --no-web-resources-cdn
flutter build web --release --web-renderer canvaskit --target integration_test/web_compat_probe.dart --output C:\test\web-compat-site\canvaskit --base-href /canvaskit/ --no-web-resources-cdn
```

在测试资源所在机器启动 HTTP 和 WebSocket 测试服务器：

```text
python flutter_client/integration_test/web_compat_server.py C:/test/web-compat-site --port 48085 --report C:/test/win7-web-reports.jsonl
```

在 Win7 Firefox 中分别访问 `http://测试服务器地址:48085/html/` 和 `http://测试服务器地址:48085/canvaskit/`。操作控件后，JSONL 文件记录浏览器标识、网络结果、输入文本和交互状态。

## 验证限制

- 本页记录独立测试页和浏览器运行能力。完整管理界面的实现与验收见 [Flutter Web 管理界面](flutter-web-migration.md)；真实建连、健康检查和断开测试按要求跳过。
- 未验证其他浏览器。Win7 原有 IE9 不在 Flutter Web 官方支持范围内；Chrome 109 的官方系统兼容说明不能替代实测。
- 未测中文输入法组合输入、长时间运行、复杂页面性能和断外网加载。
- 结果针对 Flutter 3.19.6。升级 Flutter、浏览器或渲染方式后，需要重新验收。

浏览器支持范围见 [Flutter Web FAQ](https://docs.flutter.dev/platform-integration/web/faq)。Firefox 的 Win7 支持说明见 [Mozilla 官方文档](https://support.mozilla.org/en-US/kb/firefox-users-windows-7-8-and-81-moving-extended-support)。
