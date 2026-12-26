import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'client_platform.dart';
import 'client_style.dart';
import 'localization.dart';
import 'tool_icon_widget.dart';

/// 格式化字节数为易读的 MB 字符串。
String formatComponentBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 10) return '${mb.toStringAsFixed(1)} MB';
  return '${mb.toStringAsFixed(2)} MB';
}

/// 预览外置工具参数替换结果（与 Rust 端 resolve_launch_args 规则一致）。
String previewToolCommand(
  String executablePath,
  List<String> argsTemplate,
  int? defaultPort,
) {
  final exe = executablePath.trim().isEmpty ? '<program>' : executablePath.trim();
  const sampleIp = '100.99.0.2';
  final portStr = (defaultPort != null && defaultPort > 0) ? '$defaultPort' : '';
  final address = portStr.isNotEmpty ? '$sampleIp:$portStr' : sampleIp;
  final resolved = argsTemplate.map((a) => a
      .replaceAll('{address}', address)
      .replaceAll('{user_host}', 'root@$sampleIp')
      .replaceAll('{username}', 'root')
      .replaceAll('{ip}', sampleIp)
      .replaceAll('{port}', portStr)
      .replaceAll('{rdp_port}', '3389')
      .replaceAll('{device_name}', 'MyPC'));
  return [exe, ...resolved].join(' ');
}

/// 判断外置工具是否匹配目标设备平台。
bool externalToolMatchesDevice(
  Map<String, dynamic> tool,
  Map<String, dynamic> device,
) {
  if (tool['enabled'] == false) return false;
  final platforms = (tool['target_platforms'] as List? ?? [])
      .map((e) => e.toString().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();
  if (platforms.isEmpty) return true;
  final os = '${device['os_type'] ?? device['os'] ?? device['platform'] ?? ''}'
      .toLowerCase();
  if (os.isEmpty) return true;
  if (os.contains('win')) return platforms.contains('windows');
  if (os.contains('mac') || os.contains('darwin')) {
    return platforms.contains('macos');
  }
  if (os.contains('linux') || os.contains('ubuntu') || os.contains('kylin')) {
    return platforms.contains('linux');
  }
  return true;
}

/// 判断异常是否属于当前平台或宿主未实现该命令的场景（区别于真实配置解析/IO 错误）。
bool isUnsupportedBridgeCommandError(Object failure) =>
    failure is UnimplementedError ||
    failure is UnsupportedError ||
    failure is MissingPluginException;

/// 判断远程桌面组件是否处于下载、校验或安装进行中阶段。
bool isComponentInstallBusyState(String? state) =>
    state == 'downloading' || state == 'verifying' || state == 'installing';

/// 判断远程桌面组件是否已进入不可安全取消的校验/安装阶段。
bool isComponentInstallNonCancellableState(String? state) =>
    state == 'verifying' || state == 'installing';

class ExternalToolsSnapshot {
  const ExternalToolsSnapshot({
    required this.tools,
    this.configPath,
  });

  final List<Map<String, dynamic>> tools;
  final String? configPath;
}

/// 从外置工具命令返回体解析工具列表与配置路径快照。
ExternalToolsSnapshot parseExternalToolsSnapshot(Map raw) {
  final tools = (raw['tools'] as List? ?? [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
  return ExternalToolsSnapshot(
    tools: tools,
    configPath: raw['config_path']?.toString(),
  );
}

/// 读取或显式同步外置工具配置：
/// - `syncManaged == false` 时仅调用只读 `GetExternalTools`，不触发写盘；
/// - `syncManaged == true` 时调用 `SyncExternalTools` 同步托管项，若宿主未实现该命令则回退到只读 `GetExternalTools`。
Future<ExternalToolsSnapshot?> fetchExternalTools(
  ClientBridge bridge, {
  bool syncManaged = false,
  String? rustdeskPath,
}) async {
  if (syncManaged) {
    try {
      final raw = await bridge.value('SyncExternalTools', {
        if (rustdeskPath != null && rustdeskPath.isNotEmpty)
          'rustdesk_tiny_path': rustdeskPath,
      });
      if (raw is Map && raw.containsKey('tools')) {
        return parseExternalToolsSnapshot(raw);
      }
    } catch (failure) {
      if (!isUnsupportedBridgeCommandError(failure)) {
        rethrow;
      }
    }
  }
  final raw = await bridge.value('GetExternalTools');
  if (raw is Map && raw.containsKey('tools')) {
    return parseExternalToolsSnapshot(raw);
  }
  return null;
}

/// 设置页「远程控制工具」分区：
/// 1) 托管内置 RustDeskTiny 组件的按需下载、安装、升级与卸载；
/// 2) 管理 `external_tools.json` 中的全部外置工具（RustDeskTiny 安装后自动落入此表）。
class RemoteToolsForm extends StatefulWidget {
  const RemoteToolsForm({
    super.key,
    required this.bridge,
    this.onChanged,
    this.onToolsSynced,
  });

  final ClientBridge bridge;
  final VoidCallback? onChanged;
  final void Function(
    ExternalToolsSnapshot snapshot, {
    Map<String, dynamic>? component,
  })? onToolsSynced;

  @override
  State<RemoteToolsForm> createState() => _RemoteToolsFormState();
}

class _RemoteToolsFormState extends State<RemoteToolsForm> {
  Map<String, dynamic>? component;
  List<Map<String, dynamic>> tools = [];
  String configPath = '';
  bool loading = true;
  String? error;
  String? componentError;
  Timer? pollTimer;
  bool _pollingComponent = false;

  bool get _isDesktopNative =>
      !ClientPlatform.isBrowserWeb &&
      (ClientPlatform.isWindows ||
          ClientPlatform.isMacOS ||
          ClientPlatform.isLinux);

  bool get _componentBusy {
    final s = component?['state']?.toString();
    return isComponentInstallBusyState(s) || s == 'uninstalling';
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }

  void _stopPolling() {
    pollTimer?.cancel();
    pollTimer = null;
  }

  Future<void> _refreshTools({
    String? rustdeskPath,
    Map<String, dynamic>? settledComponent,
  }) async {
    if (!_isDesktopNative) return;
    try {
      final snapshot = await fetchExternalTools(
        widget.bridge,
        syncManaged: true,
        rustdeskPath: rustdeskPath,
      );
      if (!mounted) return;
      if (snapshot != null) {
        setState(() {
          tools = snapshot.tools;
          configPath = snapshot.configPath ?? configPath;
          error = null;
        });
        widget.onToolsSynced?.call(snapshot, component: settledComponent);
      }
    } catch (failure) {
      if (!mounted) return;
      setState(() => error = failure.toString());
    }
  }

  Future<void> _handleComponentSettled(
    Map<String, dynamic> next, {
    required String prevState,
  }) async {
    final state = next['state']?.toString() ?? '';
    final installedNow = next['installed'] == true || state == 'installed';
    final uninstalledNow = prevState == 'uninstalling' && !installedNow;
    if (!installedNow && !uninstalledNow) return;
    await _refreshTools(
      rustdeskPath: installedNow ? next['executable_path']?.toString() : null,
      settledComponent: next,
    );
    widget.onChanged?.call();
  }

  Future<void> load() async {
    if (mounted) {
      setState(() {
        loading = true;
        error = null;
        componentError = null;
      });
    }
    Map<String, dynamic>? comp;
    String? nextCompError;
    try {
      final raw = await widget.bridge.value('GetDesktopComponentStatus');
      if (raw is Map) {
        comp = Map<String, dynamic>.from(raw);
      }
    } catch (failure) {
      nextCompError = failure.toString();
    }

    ExternalToolsSnapshot? snapshot;
    String? nextToolsError;
    if (_isDesktopNative) {
      try {
        snapshot = await fetchExternalTools(widget.bridge);
      } catch (failure) {
        nextToolsError = failure.toString();
      }
    }

    if (!mounted) return;
    setState(() {
      if (comp != null) {
        component = comp;
      }
      componentError = nextCompError;
      if (snapshot != null) {
        tools = snapshot.tools;
        configPath = snapshot.configPath ?? configPath;
      }
      error = nextToolsError;
      loading = false;
    });
    _syncPolling();
  }

  Future<void> _pollComponentStatus() async {
    if (_pollingComponent || !mounted) return;
    _pollingComponent = true;
    try {
      final raw = await widget.bridge.value('GetDesktopComponentStatus');
      if (!mounted) return;
      if (raw is Map) {
        final next = Map<String, dynamic>.from(raw);
        final prevState = component?['state']?.toString() ?? '';
        final wasBusy = _componentBusy;
        setState(() {
          component = next;
          componentError = null;
        });
        _syncPolling();
        if (wasBusy && !_componentBusy) {
          await _handleComponentSettled(next, prevState: prevState);
        }
      }
    } catch (failure) {
      // 轮询期间读取组件异常时保留最后一次成功状态与轮询，仅展示错误提示。
      if (mounted) {
        setState(() => componentError = failure.toString());
      }
    } finally {
      _pollingComponent = false;
    }
  }

  void _syncPolling() {
    if (_componentBusy) {
      if (!mounted) return;
      pollTimer ??= Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => _pollComponentStatus(),
      );
    } else {
      _stopPolling();
    }
  }

  Future<void> _installComponent() async {
    setState(() => componentError = null);
    try {
      final raw = await widget.bridge.value('InstallDesktopComponent');
      if (!mounted) return;
      if (raw is Map && raw.containsKey('state')) {
        final next = Map<String, dynamic>.from(raw);
        setState(() => component = next);
        _syncPolling();
        if (!_componentBusy &&
            (next['installed'] == true || next['state'] == 'installed')) {
          await _handleComponentSettled(next, prevState: 'installing');
        }
      } else {
        await _pollComponentStatus();
      }
    } catch (failure) {
      if (mounted) setState(() => componentError = failure.toString());
    }
  }

  Future<void> _cancelComponent() async {
    try {
      await widget.bridge.value('CancelDesktopComponentInstall');
      await _pollComponentStatus();
    } catch (failure) {
      if (mounted) setState(() => componentError = failure.toString());
    }
  }

  Future<void> _uninstallComponent() async {
    final confirmed = await showClientDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('卸载远程桌面组件')),
        content: Text(context.tr(
            '卸载 RustDeskTiny 后将停止其被控服务并从外置工具列表中移除托管项，不影响隧道与你手动添加的其他工具。确认卸载？')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('卸载'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => componentError = null);
    try {
      final raw = await widget.bridge.value('UninstallDesktopComponent');
      if (!mounted) return;
      if (raw is Map && raw.containsKey('state')) {
        final next = Map<String, dynamic>.from(raw);
        setState(() => component = next);
        _syncPolling();
        if (!_componentBusy) {
          await _handleComponentSettled(next, prevState: 'uninstalling');
        }
      } else {
        await _pollComponentStatus();
        if (mounted && !_componentBusy) {
          await _refreshTools(settledComponent: component);
          widget.onChanged?.call();
        }
      }
    } catch (failure) {
      if (mounted) setState(() => componentError = failure.toString());
    }
  }

  Future<void> _saveTools(List<Map<String, dynamic>> next) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final raw = await widget.bridge.value('SaveExternalTools', {'tools': next});
      if (!mounted) return;
      if (raw is Map) {
        final snapshot = parseExternalToolsSnapshot(raw);
        setState(() {
          tools = snapshot.tools;
          configPath = snapshot.configPath ?? configPath;
        });
        widget.onToolsSynced?.call(snapshot);
      }
      widget.onChanged?.call();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _openAddFromPreset() async {
    try {
      final raw = await widget.bridge.value('DetectPresetTools');
      final presets = (raw as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted) return;
      final picked = await showClientDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('从预设添加工具')),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final preset in presets)
                  ListTile(
                    leading: buildToolIcon(context, preset['icon'] as Map?, size: 24),
                    title: Text('${preset['name'] ?? ''}'),
                    subtitle: Text(
                      preset['executable_exists'] == true
                          ? '${preset['executable_path']}'
                          : context.tr('未自动检测到安装路径，添加后可手动选择'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: preset['executable_exists'] == true
                        ? Icon(Icons.check_circle,
                            size: 18, color: FluentPalette.of(context).success)
                        : const Icon(Icons.chevron_right, size: 18),
                    onTap: () => Navigator.pop(context, preset),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.tr('取消'))),
          ],
        ),
      );
      if (picked != null && mounted) {
        await _editTool(picked, existingToolId: null);
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    }
  }

  int _findToolIndexById(String? toolId) {
    if (toolId == null || toolId.isEmpty) return -1;
    return tools.indexWhere((t) => t['id']?.toString() == toolId);
  }

  Future<void> _editTool(
    Map<String, dynamic>? initial, {
    required String? existingToolId,
  }) async {
    final result = await showClientDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ExternalToolEditorDialog(
        bridge: widget.bridge,
        initial: initial,
      ),
    );
    if (result == null || !mounted) return;
    final next = [for (final t in tools) Map<String, dynamic>.from(t)];
    if (existingToolId != null) {
      final currentIndex = _findToolIndexById(existingToolId);
      if (currentIndex < 0) {
        setState(() => error = context.tr('该工具已不存在或已被移除，已取消保存'));
        return;
      }
      next[currentIndex] = result;
    } else {
      next.add(result);
    }
    await _saveTools(next);
  }

  Future<void> _deleteTool(String toolId) async {
    final initialIndex = _findToolIndexById(toolId);
    if (initialIndex < 0) {
      setState(() => error = context.tr('该工具已不存在，已取消删除'));
      return;
    }
    final tool = tools[initialIndex];
    if (tool['managed'] == true) {
      setState(() => error = context.tr('托管工具不可删除，请通过上方组件卡片卸载'));
      return;
    }
    final confirmed = await showClientDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('删除外置工具')),
        content: Text(context
            .tr('确认从配置中移除「{name}」？此操作不会卸载程序本身。')
            .replaceAll('{name}', '${tool['name'] ?? ''}')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('删除'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final currentIndex = _findToolIndexById(toolId);
    if (currentIndex < 0) {
      setState(() => error = context.tr('该工具已不存在，已取消删除'));
      return;
    }
    if (tools[currentIndex]['managed'] == true) {
      setState(() => error = context.tr('托管工具不可删除，请通过上方组件卡片卸载'));
      return;
    }
    final next = [for (final t in tools) Map<String, dynamic>.from(t)]
      ..removeAt(currentIndex);
    await _saveTools(next);
  }

  Future<void> _moveTool(int index, int delta) async {
    final target = index + delta;
    if (target < 0 || target >= tools.length) return;
    final next = [for (final t in tools) Map<String, dynamic>.from(t)];
    final item = next.removeAt(index);
    next.insert(target, item);
    await _saveTools(next);
  }

  Widget _buildComponentCard(BuildContext context) {
    final palette = FluentPalette.of(context);
    final comp = component;
    final state = comp?['state']?.toString() ?? 'not_installed';
    final installed = comp?['installed'] == true;
    final supported = comp?['supported'] != false;
    final running = comp?['service_running'] == true;
    final sizeBytes = (comp?['size_bytes'] as num?)?.toInt() ?? 0;
    final downloaded = (comp?['downloaded_bytes'] as num?)?.toInt() ?? 0;
    final total = (comp?['total_bytes'] as num?)?.toInt() ?? sizeBytes;
    final progress = (total > 0 && downloaded > 0)
        ? (downloaded / total).clamp(0.0, 1.0)
        : null;
    final compError = comp?['error']?.toString();

    String statusText;
    if (!supported) {
      statusText = comp?['unsupported_reason']?.toString() ??
          context.tr('当前平台暂不支持自动下载 RustDeskTiny');
    } else if (state == 'downloading') {
      statusText = context
          .tr('正在下载：{downloaded} / {total}')
          .replaceAll('{downloaded}', formatComponentBytes(downloaded))
          .replaceAll('{total}', formatComponentBytes(total));
    } else if (state == 'verifying') {
      statusText = context.tr('正在校验 SHA-256 完整性…');
    } else if (state == 'installing') {
      statusText = context.tr('正在静默安装并注册服务…');
    } else if (state == 'uninstalling') {
      statusText = context.tr('正在卸载组件…');
    } else if (installed) {
      final ver = comp?['installed_version']?.toString() ?? '';
      statusText = running
          ? context
              .tr('已安装 {version} · 被控服务运行中（已同步至外置工具列表）')
              .replaceAll('{version}', ver.isEmpty ? '' : 'v$ver')
          : context
              .tr('已安装 {version}（已同步至外置工具列表）')
              .replaceAll('{version}', ver.isEmpty ? '' : 'v$ver');
    } else {
      statusText = context
          .tr('未安装（按需下载约 {size}，安装后自动落入下方工具列表）')
          .replaceAll('{size}', formatComponentBytes(sizeBytes));
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.stroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset('assets/icons/rustdesk-tiny.png',
                  width: 24, height: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.tr('内置远程桌面组件（RustDeskTiny）'),
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(statusText,
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (state == 'downloading')
                OutlinedButton(
                    onPressed: _cancelComponent,
                    child: Text(context.tr('取消')))
              else if (_componentBusy)
                const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
              else if (!installed && supported)
                FilledButton(
                    onPressed: _installComponent,
                    child: Text(context.tr('下载并安装')))
              else if (installed) ...[
                if (comp?['update_available'] == true)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton(
                        onPressed: _installComponent,
                        child: Text(context.tr('更新'))),
                  ),
                OutlinedButton(
                    onPressed: _uninstallComponent,
                    child: Text(context.tr('卸载'))),
              ],
            ],
          ),
          if (isComponentInstallBusyState(state)) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: state == 'downloading' ? progress : null),
          ],
          if (componentError != null && componentError!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(componentError!,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.error, fontSize: 12)),
          ] else if (compError != null && compError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(compError,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.error, fontSize: 12)),
          ],
          if (installed && ClientPlatform.isMacOS) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => widget.bridge.value('OpenSystemSettings', {
                'url':
                    'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'
              }),
              icon: const Icon(Icons.privacy_tip_outlined, size: 16),
              label: Text(context.tr('打开 macOS 屏幕录制与辅助功能授权')),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('外部客户端'),
                    style: desktopHeadingStyle(context, 16)),
                const SizedBox(height: 4),
                Text(
                  context.tr('按需安装 RustDeskTiny，或添加其他外部工具。'),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
          if (loading) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
                  TextButton(
                    onPressed: loading ? null : () => load(),
                    child: Text(context.tr('重试')),
                  ),
                ],
              ),
            ),
          _buildComponentCard(context),
          if (_isDesktopNative) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(context.tr('外置工具列表'),
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                TextButton.icon(
                  onPressed: loading
                      ? null
                      : () => widget.bridge.value('OpenExternalToolsFolder'),
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: Text(context.tr('配置目录')),
                ),
                OutlinedButton(
                  onPressed: loading ? null : _openAddFromPreset,
                  child: Text(context.tr('从预设添加')),
                ),
                FilledButton.icon(
                  onPressed: loading
                      ? null
                      : () => _editTool(null, existingToolId: null),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(context.tr('添加工具')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (tools.isEmpty && !loading && error == null)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: palette.stroke),
                ),
                child: Text(
                  context.tr(
                      '尚未配置外置工具。安装 RustDeskTiny 后会自动加入此列表，或点击上方「添加工具」接入 RustDesk / VNC / Moonlight / SSH 等已有软件。'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            for (var i = 0; i < tools.length; i++)
              _buildToolRow(context, i, tools[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildToolRow(
      BuildContext context, int index, Map<String, dynamic> tool) {
    final palette = FluentPalette.of(context);
    final managed = tool['managed'] == true;
    final enabled = tool['enabled'] != false;
    final exists = tool['executable_exists'] != false;
    final port = tool['default_port'];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.stroke),
      ),
      child: Row(
        children: [
          buildToolIcon(context, tool['icon'] as Map?, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text('${tool['name'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                    ),
                    if (managed) ...[
                      const SizedBox(width: 6),
                      StatusBadge(context.tr('托管'),
                          color: palette.accent,
                          backgroundColor:
                              palette.statusBackground(palette.accent)),
                    ],
                    if (port != null) ...[
                      const SizedBox(width: 6),
                      Text(':$port',
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                    if (!exists) ...[
                      const SizedBox(width: 6),
                      StatusBadge(context.tr('路径不存在'),
                          color: palette.warning,
                          backgroundColor:
                              palette.statusBackground(palette.warning)),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${tool['executable_path'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: context.tr('上移'),
            onPressed: index == 0 || loading ? null : () => _moveTool(index, -1),
            icon: const Icon(Icons.arrow_upward, size: 16),
          ),
          IconButton(
            tooltip: context.tr('下移'),
            onPressed: index == tools.length - 1 || loading
                ? null
                : () => _moveTool(index, 1),
            icon: const Icon(Icons.arrow_downward, size: 16),
          ),
          FluentSwitch(
            value: enabled,
            onChanged: loading
                ? null
                : (v) {
                    final next = [
                      for (final t in tools) Map<String, dynamic>.from(t)
                    ];
                    next[index]['enabled'] = v;
                    _saveTools(next);
                  },
          ),
          IconButton(
            tooltip: context.tr('编辑'),
            onPressed: loading
                ? null
                : () => _editTool(
                      tool,
                      existingToolId: tool['id']?.toString() ?? '',
                    ),
            icon: const Icon(Icons.edit_outlined, size: 16),
          ),
          if (!managed)
            IconButton(
              tooltip: context.tr('删除'),
              onPressed: loading
                  ? null
                  : () => _deleteTool(tool['id']?.toString() ?? ''),
              icon: const Icon(Icons.delete_outline, size: 16),
            ),
        ],
      ),
    );
  }
}

/// 外置工具添加 / 编辑弹窗。
class _ExternalToolEditorDialog extends StatefulWidget {
  const _ExternalToolEditorDialog({required this.bridge, this.initial});

  final ClientBridge bridge;
  final Map<String, dynamic>? initial;

  @override
  State<_ExternalToolEditorDialog> createState() =>
      _ExternalToolEditorDialogState();
}

class _ExternalToolEditorDialogState extends State<_ExternalToolEditorDialog> {
  late final String toolId;
  late final bool managed;
  late final bool enabled;
  late final TextEditingController nameCtrl;
  late final TextEditingController pathCtrl;
  late final TextEditingController portCtrl;
  late final TextEditingController argsCtrl;
  late Map<String, dynamic> icon;
  late bool copyOnLaunch;
  late Set<String> targetPlatforms;
  late Set<String> protocols;
  String? validationError;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    toolId = (init?['id']?.toString().isNotEmpty ?? false)
        ? init!['id'].toString()
        : 'tool-${DateTime.now().millisecondsSinceEpoch}';
    managed = init?['managed'] == true;
    enabled = init?['enabled'] != false;
    nameCtrl = TextEditingController(text: init?['name']?.toString() ?? '');
    pathCtrl =
        TextEditingController(text: init?['executable_path']?.toString() ?? '');
    portCtrl = TextEditingController(
        text: init?['default_port'] != null ? '${init!['default_port']}' : '');
    final initialArgs =
        (init?['args_template'] as List? ?? []).map((e) => e.toString()).toList();
    argsCtrl = TextEditingController(text: initialArgs.join('\n'));
    icon = init?['icon'] is Map
        ? Map<String, dynamic>.from(init!['icon'] as Map)
        : {'type': 'preset', 'value': 'desktop'};
    copyOnLaunch = init?['copy_address_on_launch'] != false;
    targetPlatforms = (init?['target_platforms'] as List? ?? [])
        .map((e) => e.toString().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    protocols = (init?['protocols'] as List? ?? [])
        .map((e) => e.toString().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
  }

  @override
  void dispose() {
    nameCtrl.dispose();
    pathCtrl.dispose();
    portCtrl.dispose();
    argsCtrl.dispose();
    super.dispose();
  }

  List<String> _parseArgs() => argsCtrl.text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  Future<void> _pickExecutable() async {
    try {
      final res = await widget.bridge
          .value('PickToolFile', {'mode': 'executable'}) as Map?;
      final path = res?['path']?.toString();
      if (path == null || path.isEmpty || !mounted) return;
      setState(() => pathCtrl.text = path);
      if (icon['type'] != 'file') {
        await _extractIcon(path);
      }
    } catch (failure) {
      if (mounted) setState(() => validationError = failure.toString());
    }
  }

  Future<void> _extractIcon(String executablePath) async {
    try {
      final res = await widget.bridge.value('ExtractToolIcon', {
        'tool_id': toolId,
        'executable_path': executablePath,
      }) as Map?;
      final extracted = res?['path']?.toString();
      if (extracted != null && extracted.isNotEmpty && mounted) {
        setState(() => icon = {'type': 'auto', 'value': extracted});
      }
    } catch (_) {}
  }

  Future<void> _pickIconFile() async {
    try {
      final res =
          await widget.bridge.value('PickToolFile', {'mode': 'icon'}) as Map?;
      final source = res?['path']?.toString();
      if (source == null || source.isEmpty || !mounted) return;
      final imported = await widget.bridge.value('ImportToolIcon', {
        'tool_id': toolId,
        'source_path': source,
      }) as Map?;
      final cached = imported?['path']?.toString();
      if (cached != null && cached.isNotEmpty && mounted) {
        setState(() => icon = {'type': 'file', 'value': cached});
      }
    } catch (failure) {
      if (mounted) setState(() => validationError = failure.toString());
    }
  }

  void _submit() {
    final name = nameCtrl.text.trim();
    final exe = pathCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => validationError = context.tr('工具名称不能为空'));
      return;
    }
    if (exe.isEmpty) {
      setState(() => validationError = context.tr('程序路径不能为空'));
      return;
    }
    int? port;
    final rawPort = portCtrl.text.trim();
    if (rawPort.isNotEmpty) {
      port = int.tryParse(rawPort);
      if (port == null || port < 1 || port > 65535) {
        setState(() => validationError = context.tr('端口必须为 1–65535 的整数'));
        return;
      }
    }
    Navigator.pop<Map<String, dynamic>>(context, {
      'id': toolId,
      'managed': managed,
      'enabled': enabled,
      'name': name,
      'executable_path': exe,
      'default_port': port,
      'args_template': _parseArgs(),
      'icon': icon,
      'copy_address_on_launch': copyOnLaunch,
      'target_platforms': targetPlatforms.toList(),
      'protocols': protocols.toList(),
    });
  }

  @override
  Widget build(BuildContext context) {
    final parsedPort = int.tryParse(portCtrl.text.trim());
    final preview = previewToolCommand(pathCtrl.text, _parseArgs(), parsedPort);
    return AlertDialog(
      title: Text(context.tr(widget.initial == null ? '添加外置工具' : '编辑外置工具')),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (validationError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(validationError!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              TextField(
                controller: nameCtrl,
                maxLength: 40,
                decoration: InputDecoration(
                  labelText: context.tr('工具名称'),
                  hintText: context.tr('例如：RustDesk / TigerVNC / SSH'),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: pathCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: context.tr('程序路径'),
                        hintText: context.tr('可执行文件或 .app 路径'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _pickExecutable,
                    child: Text(context.tr('浏览…')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  buildToolIcon(context, icon, size: 28),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: pathCtrl.text.trim().isEmpty
                        ? null
                        : () => _extractIcon(pathCtrl.text.trim()),
                    child: Text(context.tr('自动提取图标')),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _pickIconFile,
                    child: Text(context.tr('选择图片…')),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: icon['type'] == 'preset' &&
                              toolPresetIcons.containsKey(icon['value'])
                          ? icon['value'] as String
                          : null,
                      hint: Text(
                        context.tr('预设图标'),
                        overflow: TextOverflow.ellipsis,
                      ),
                      items: [
                        for (final e in toolPresetIcons.entries)
                          DropdownMenuItem(
                            value: e.key,
                            child: Text(
                              context.tr(e.value),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => icon = {'type': 'preset', 'value': v});
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: portCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: context.tr('默认端口（可选）'),
                  hintText: '21118 / 5900 / 22',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: argsCtrl,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: context.tr('启动参数模板（每行一个参数，可留空）'),
                  hintText: '--connect\n{ip}:{port}',
                  helperText: context.tr(
                      '可用占位符：{ip} {port} {address} {username} {user_host} {rdp_port} {device_name}'),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .surfaceVariant
                      .withOpacity(0.5),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${context.tr('命令预览')}：$preview',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontFamily: desktopMonospace,
                        fontFamilyFallback: desktopMonospaceFallback,
                      ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: Text(context.tr('启动时自动复制连接地址'))),
                  FluentSwitch(
                    value: copyOnLaunch,
                    onChanged: (v) => setState(() => copyOnLaunch = v),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(context.tr('适用目标系统（全不选表示所有系统均显示）'),
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const {
                    'windows': 'Windows',
                    'macos': 'macOS',
                    'linux': 'Linux',
                  }.entries)
                    FilterChip(
                      label: Text(entry.value),
                      selected: targetPlatforms.contains(entry.key),
                      onSelected: (selected) => setState(() {
                        if (selected) {
                          targetPlatforms.add(entry.key);
                        } else {
                          targetPlatforms.remove(entry.key);
                        }
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(context.tr('绑定快捷服务协议（选中后在快捷服务一键拉起；全不选保留在远程控制区）'),
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final entry in const {
                    'ssh': 'SSH',
                    'http': 'HTTP',
                    'https': 'HTTPS',
                    'rdp': 'RDP',
                    'vnc': 'VNC',
                    'smb': 'SMB',
                    'rustdesk': 'RustDesk',
                    'tcp': 'TCP',
                    'udp': 'UDP',
                  }.entries)
                    FilterChip(
                      label: Text(entry.value),
                      selected: protocols.contains(entry.key),
                      onSelected: (selected) => setState(() {
                        if (selected) {
                          protocols.add(entry.key);
                        } else {
                          protocols.remove(entry.key);
                        }
                      }),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('取消'))),
        FilledButton(onPressed: _submit, child: Text(context.tr('保存'))),
      ],
    );
  }
}

/// 按需下载并安装 RustDeskTiny 的进度对话框（点击「连接 p2pRemote 桌面」且本机未装时触发）。
class OnDemandComponentInstallDialog extends StatefulWidget {
  const OnDemandComponentInstallDialog({
    super.key,
    required this.bridge,
    this.initialStatus,
    this.onInstalled,
  });

  final ClientBridge bridge;
  final Map<String, dynamic>? initialStatus;
  final Future<void> Function(Map<String, dynamic> component)? onInstalled;

  @override
  State<OnDemandComponentInstallDialog> createState() =>
      _OnDemandComponentInstallDialogState();
}

class _OnDemandComponentInstallDialogState
    extends State<OnDemandComponentInstallDialog> {
  Map<String, dynamic>? status;
  bool started = false;
  bool _starting = false;
  bool _refreshing = false;
  bool _completing = false;
  bool _cancelling = false;
  String? error;
  Timer? pollTimer;

  bool get _isBusyState =>
      isComponentInstallBusyState(status?['state']?.toString());

  bool get _isNonCancellableStage =>
      isComponentInstallNonCancellableState(status?['state']?.toString());

  @override
  void initState() {
    super.initState();
    status = widget.initialStatus != null
        ? Map<String, dynamic>.from(widget.initialStatus!)
        : null;
    final initialState = status?['state']?.toString() ?? '';
    if (initialState == 'failed') {
      error = status?['error']?.toString();
    } else if (_isBusyState) {
      started = true;
      _startPolling();
    }
    _refresh();
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }

  void _stopPolling() {
    pollTimer?.cancel();
    pollTimer = null;
  }

  void _startPolling() {
    if (!mounted || _completing) return;
    pollTimer ??= Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _refresh(),
    );
  }

  Future<void> _completeAndPop(Map<String, dynamic> next) async {
    if (_completing) return;
    _completing = true;
    _stopPolling();
    if (widget.onInstalled != null) {
      await widget.onInstalled!(next);
    } else {
      // 独立使用时安装完成后显式同步落入 external_tools.json。
      try {
        await fetchExternalTools(
          widget.bridge,
          syncManaged: true,
          rustdeskPath: next['executable_path']?.toString(),
        );
      } catch (_) {}
    }
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _refresh() async {
    if (_refreshing || _completing || !mounted) return;
    _refreshing = true;
    try {
      final raw = await widget.bridge.value('GetDesktopComponentStatus');
      if (raw is Map && mounted && !_completing) {
        final next = Map<String, dynamic>.from(raw);
        final state = next['state']?.toString() ?? '';
        final prevBusy = _isBusyState;
        if (started && next['installed'] == true && state == 'installed') {
          setState(() {
            status = next;
            error = null;
          });
          await _completeAndPop(next);
          return;
        }
        if (state == 'failed') {
          _stopPolling();
          final msg = next['error']?.toString().trim();
          setState(() {
            status = next;
            error = (msg != null && msg.isNotEmpty)
                ? msg
                : context.tr('操作失败，请稍后重试');
          });
          return;
        }
        final nextBusy = isComponentInstallBusyState(state);
        setState(() {
          status = next;
          error = null;
          if (nextBusy) {
            started = true;
          }
        });
        if (nextBusy) {
          _startPolling();
        } else if (prevBusy) {
          _stopPolling();
        }
      }
    } catch (failure) {
      // 轮询期间读取状态异常时保留上次忙态和轮询，仅展示错误提示。
      if (mounted) setState(() => error = failure.toString());
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _startDownload() async {
    if (_starting || _completing) return;
    _stopPolling();
    setState(() {
      _starting = true;
      started = true;
      error = null;
    });
    try {
      final raw = await widget.bridge.value('InstallDesktopComponent');
      if (!mounted) return;
      if (raw is Map) {
        final next = Map<String, dynamic>.from(raw);
        final state = next['state']?.toString() ?? '';
        setState(() => status = next);
        if (next['installed'] == true && state == 'installed') {
          await _completeAndPop(next);
          return;
        }
        if (state == 'failed') {
          _stopPolling();
          final msg = next['error']?.toString().trim();
          setState(() => error = (msg != null && msg.isNotEmpty)
              ? msg
              : context.tr('操作失败，请稍后重试'));
          return;
        }
      }
      if (!mounted) return;
      _startPolling();
    } catch (failure) {
      _stopPolling();
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _cancel() async {
    if (_cancelling || _completing || _isNonCancellableStage) return;
    final state = status?['state']?.toString() ?? '';
    if (state == 'downloading') {
      setState(() => _cancelling = true);
      try {
        await widget.bridge.value('CancelDesktopComponentInstall');
      } catch (failure) {
        if (!isUnsupportedBridgeCommandError(failure)) {
          if (mounted) {
            setState(() {
              _cancelling = false;
              error = failure.toString();
            });
          }
          await _refresh();
          return;
        }
      }
      if (mounted) setState(() => _cancelling = false);
    }
    _stopPolling();
    if (mounted) Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) {
    final state = status?['state']?.toString() ?? 'not_installed';
    final supported = status?['supported'] != false;
    final sizeBytes = (status?['size_bytes'] as num?)?.toInt() ?? 0;
    final downloaded = (status?['downloaded_bytes'] as num?)?.toInt() ?? 0;
    final total = (status?['total_bytes'] as num?)?.toInt() ?? sizeBytes;
    final progress = (total > 0 && downloaded > 0)
        ? (downloaded / total).clamp(0.0, 1.0)
        : null;
    final busy = isComponentInstallBusyState(state);
    final nonCancellable = isComponentInstallNonCancellableState(state);

    return PopScope(
      canPop: !nonCancellable,
      child: AlertDialog(
        title: Text(context.tr('下载远程桌面组件')),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                !supported
                    ? (status?['unsupported_reason']?.toString() ??
                        context.tr('当前平台暂不支持自动下载 RustDeskTiny'))
                    : context
                        .tr('本机尚未安装 p2pRemote 远程桌面组件（RustDeskTiny，约 {size}）。下载校验并安装后会自动加入外置工具列表并继续连接。')
                        .replaceAll('{size}', formatComponentBytes(sizeBytes)),
              ),
              if (busy) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(
                    value: state == 'downloading' ? progress : null),
                const SizedBox(height: 8),
                Text(
                  state == 'downloading'
                      ? context
                          .tr('正在下载：{downloaded} / {total}')
                          .replaceAll('{downloaded}',
                              formatComponentBytes(downloaded))
                          .replaceAll('{total}', formatComponentBytes(total))
                      : state == 'verifying'
                          ? context.tr('正在校验 SHA-256 完整性…')
                          : context.tr('正在静默安装并注册服务…'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (error != null && error!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
        actions: [
          if (!nonCancellable)
            TextButton(
              onPressed: _cancelling ? null : _cancel,
              child: Text(context.tr(state == 'downloading' ? '取消下载' : '取消')),
            ),
          if (supported && !busy)
            FilledButton(
              onPressed: _starting ? null : _startDownload,
              child: Text(context.tr(error != null ? '重试下载' : '下载并启动')),
            ),
        ],
      ),
    );
  }
}
