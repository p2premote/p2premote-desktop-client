# PR 审查护栏清单

本文列出 4 条合并前必查护栏和对应的本地验证命令，覆盖访问控制、跨端协议、副作用失败边界和原生桥回归。

## 1. 访问控制跨入口一致性

修改访问控制规则、快捷服务联动或旧版 LAN 配置时，用同一份“已有具体网段 + 转发 Any 规则”样例同时覆盖以下 4 个场景：

- 快捷服务目录联动（新增网段外转发主机，校验 `SCOPE_EXPANDED_BY_ANY` 拦截与确认快照）
- 防火墙拦截放行（同一样例下校验最小权限放行，不扩大未确认的 Any 范围）
- 旧 LAN 网段保存（保留既有细粒度规则，有损编辑返回 `LEGACY_LAN_LOSSY_EDIT`）
- 设置页脏草稿跨页切换（未保存修改切换至快捷服务时，先保存或放弃，联动后自动刷新）

所有入口都必须断言实际允许和拒绝的端口，不能只断言返回成功。

本地验证命令：

```bash
cargo test -p p2premote-core pr_guardrail_1
cargo test -p p2premote-core legacy_lan_policy_preserves_unchanged_granular_cidrs_and_rejects_lossy_edits
cargo test -p p2premote-core shared_policy_transaction_rolls_back_on_apply_or_persist_failure
cargo test -p p2premote-core linkage_preview_reports_structured_inherited_any_rules_without_localized_text
cd flutter_client && flutter test test/published_services_test.dart test/parity_forms_settings_test.dart test/firewall_blocks_panel_test.dart
```

## 2. 三端命令与错误契约

新增或调整 IPC 命令、Web Admin 命令或结构化错误码时，以 Rust 侧序列化样例为准，逐项核对以下 4 处：

- Dart 侧请求构造和响应解包（`flutter_client/lib/client_bridge_native.dart`、`flutter_client/lib/web_api.dart`）
- 原生 Web 容器外层信封（`flutter_client/lib/native_web_envelope.dart`）
- 浏览器命令白名单（`core/src/runtime/web_admin.rs` 中的 `flutter_web_command_allowed`）
- 统一异常字段 `ClientException(code, message, retryable, details)`（`flutter_client/lib/client_exception.dart`）

桌面 FFI、原生 Web 容器和浏览器 Web 管理的能力存在差异时，分开编写测试，避免在 mock 桥接里让未知命令默认返回成功。

本地验证命令：

```bash
cargo test -p p2premote-core pr_guardrail_2
cd flutter_client && flutter test test/native_web_envelope_test.dart test/firewall_blocks_panel_test.dart
```

## 3. 副作用异步分界点失败

涉及落盘、安装替换、防火墙提交或会话变更的异步操作，至少覆盖一次真实分界点失败，优先检查以下 4 类路径：

- 按需安装重试：校验或安装失败后可重新发起并重建轮询，仅下载阶段允许取消
- 替换失败保旧：组件目录替换和 `external_tools.json` 写入失败时回滚或保留旧文件，不清空有效配置
- 放行或吊销成功后读失败：后端明确区分写入成功和后置刷新失败，前端保留已提交态，重试只触发只读刷新
- 休眠唤醒后主动登出再登录：主动登出和会话吊销都会清除 `auto_keep_sleep_suppressed`，同进程重新登录不受残留抑制影响

本地验证命令：

```bash
cargo test -p p2premote-core pr_guardrail_3
cargo test -p p2premote-core replace_dir_atomically
cargo test -p p2premote-core active_logout_clears_sleep_suppression
cargo test -p p2premote-flutter persist_config_atomically
cd flutter_client && flutter test test/remote_tools_test.dart test/firewall_blocks_panel_test.dart test/login_sessions_test.dart
```

## 4. 原生桥回归与双语权限确认

修改托盘交互、窗口生命周期或 `p2premote-flutter` 原生桥时，必须运行原生桥单测、通知组件单测和对应 Flutter 行为测试。涉及平台冒烟验证时，分别核对主窗口、后台服务和 notifier 的最终状态，确认无残留进程或挂起窗口。

新增或修改权限确认对话框时，必须同时切换中文和英文界面，核对目标地址、协议端口和继承 Any 规则的范围描述，确认后端只返回结构化数据，不在 Rust 层硬编码单一语言文案。

本地验证命令：

```bash
cargo test -p p2premote-flutter -p p2premote-notifier
cd flutter_client && flutter test test/tray_actions_test.dart test/windows_events_test.dart test/published_services_test.dart
```

## 5. 变更级变异测试（Mutation Testing）

用于检验新增和修改的测试是否真正断言了业务行为，而不是“只跑通流程、删掉关键逻辑也全绿”的注水测试。

- **Rust 侧**：通过 `.cargo/mutants.toml` + `cargo-mutants` 覆盖核心策略与状态模块（`service_access.rs`、`firewall_blocks.rs`、`published_services.rs`、`auto_keep.rs`、`traversal_policy.rs`、`external_tools.rs`）。
- **Dart/Flutter 侧**：通过 `scripts/mutation/dart_mutants.py` 覆盖 `flutter_client/lib/` 核心纯逻辑（错误投影、信封解析、联动计算等）。
- **处理 `MISSED`（逃逸变异体）的原则**：必须二选一——① 补充真实行为断言杀死变异体；② 若确属等价变异（例如不影响外部可观测语义的分支），在 PR 说明中写明理由。禁止为了过门禁盲目扩大排除列表。

本地验证命令（需保持工作区干净后再执行，或显式加 `-AllowDirty`）：

```powershell
# 推荐：仅对本次提交/PR 的改动行跑变异测试（Rust + Dart）
.\scripts\run-mutation-tests.ps1 -Mode diff -BaseRef HEAD~1

# 定向跑单个关键文件（可配合 -Filter 正则缩小范围）
.\scripts\run-mutation-tests.ps1 -Mode rust -File core/src/published_services.rs -Filter 'compute_adjusted'
.\scripts\run-mutation-tests.ps1 -Mode dart -File flutter_client/lib/client_exception.dart

# 仅预览变异体列表，不执行测试
.\scripts\run-mutation-tests.ps1 -Mode critical -ListOnly
```

## 合并前全量回归

提交或合并前，在仓库根目录和 `flutter_client/` 分别运行全量测试（Windows 若未将 `flutter.bat` 加入 `PATH`，可通过 `$env:LOCALAPPDATA\p2premote-flutter-win7\flutter\bin\flutter.bat` 调用）：

```bash
cargo test -p p2premote-core -p p2premote-cli -p p2premote-notifier -p p2premote-flutter
cd flutter_client && flutter test
```
