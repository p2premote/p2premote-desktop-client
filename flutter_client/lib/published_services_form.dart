import 'dart:convert';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'fluent_palette.dart';
import 'localization.dart';
import 'published_services.dart';

/// 被动端设置页「快捷服务目录」配置组件（桌面端与 Web UI 共用）。
class PublishedServicesForm extends StatefulWidget {
  const PublishedServicesForm({
    super.key,
    required this.bridge,
    this.onBeforePolicyLinkage,
    this.onPolicyChanged,
  });

  final ClientBridge bridge;
  final Future<bool> Function()? onBeforePolicyLinkage;
  final ValueChanged<String>? onPolicyChanged;

  @override
  State<PublishedServicesForm> createState() => PublishedServicesFormState();
}

class PublishedServicesFormState extends State<PublishedServicesForm> {
  List<Map<String, dynamic>> services = [];
  Map<String, dynamic> serviceAccess = const {'mode': 'all', 'tcp': [], 'udp': []};
  bool lanEnabled = false;
  List<String> lanCidrs = [];
  List<Map<String, dynamic>> forwardingAnyRules = [];
  Map<String, Map<String, dynamic>> linkagePreviews = {};

  bool loading = true;
  bool loadFailed = false;
  bool saving = false;
  String? error;

  bool showAddForm = false;
  final nameCtrl = TextEditingController();
  final nameFocus = FocusNode();
  final lanIpCtrl = TextEditingController();
  final portCtrl = TextEditingController(text: '22');
  final userCtrl = TextEditingController();
  final pathCtrl = TextEditingController();

  String targetType = 'virtual_ip';
  String protocol = 'ssh';
  bool enabled = true;
  bool applyLinkageChecked = false;
  String lastLinkageKey = '';

  Map<String, dynamic>? adjustingService;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    nameCtrl.dispose();
    nameFocus.dispose();
    lanIpCtrl.dispose();
    portCtrl.dispose();
    userCtrl.dispose();
    pathCtrl.dispose();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      loadFailed = false;
      error = null;
    });
    try {
      final raw = await widget.bridge.value('GetPublishedServices');
      if (!mounted) return;
      _applySnapshot(raw);
      setState(() {
        loading = false;
        loadFailed = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        loadFailed = true;
        error = '$e';
      });
    }
  }

  void _applySnapshot(dynamic raw) {
    if (raw is! Map) return;
    final list = (raw['services'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final sa = raw['service_access'] is Map
        ? Map<String, dynamic>.from(raw['service_access'] as Map)
        : <String, dynamic>{'mode': 'all', 'tcp': [], 'udp': []};
    final lan = raw['lan_access'] is Map
        ? Map<String, dynamic>.from(raw['lan_access'] as Map)
        : <String, dynamic>{};
    final rawAnyRules = raw['forwarding_any_rules'];
    final anyRules = rawAnyRules is List
        ? rawAnyRules
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : extractForwardingAnyRules(sa);
    final previews = <String, Map<String, dynamic>>{};
    for (final item in (raw['linkage_previews'] as List? ?? const [])) {
      if (item is Map) {
        final sid = item['service_id']?.toString() ?? '';
        if (sid.isNotEmpty) {
          previews[sid] = Map<String, dynamic>.from(item);
        }
      }
    }
    services = list;
    serviceAccess = sa;
    lanEnabled = lan['enabled'] == true;
    lanCidrs = (lan['cidrs'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
    forwardingAnyRules = anyRules;
    linkagePreviews = previews;
    if (adjustingService != null) {
      final currentId = adjustingService!['id']?.toString();
      adjustingService = currentId == null
          ? null
          : services.cast<Map<String, dynamic>?>().firstWhere(
                (item) => item != null && item['id']?.toString() == currentId,
                orElse: () => null,
              );
    }
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  void _openAddForm({String? preset}) {
    setState(() {
      showAddForm = true;
      adjustingService = null;
      enabled = true;
      applyLinkageChecked = false;
      lastLinkageKey = '';
      if (preset != null) {
        _fillPreset(preset);
      } else {
        nameCtrl.text = '';
        targetType = 'virtual_ip';
        protocol = 'ssh';
        portCtrl.text = '22';
        lanIpCtrl.text = '';
        userCtrl.text = '';
        pathCtrl.text = '';
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) nameFocus.requestFocus();
    });
  }

  void _fillPreset(String preset) {
    switch (preset) {
      case 'ssh':
        nameCtrl.text = context.tr('本机 SSH');
        protocol = 'ssh';
        portCtrl.text = '22';
        userCtrl.text = 'root';
        pathCtrl.text = '';
        break;
      case 'http':
        nameCtrl.text = context.tr('Web 服务');
        protocol = 'http';
        portCtrl.text = '80';
        userCtrl.text = '';
        pathCtrl.text = '';
        break;
      case 'https':
        nameCtrl.text = context.tr('HTTPS 管理台');
        protocol = 'https';
        portCtrl.text = '443';
        userCtrl.text = '';
        pathCtrl.text = '';
        break;
      case 'smb':
        nameCtrl.text = context.tr('文件共享 SMB');
        protocol = 'smb';
        portCtrl.text = '445';
        userCtrl.text = '';
        pathCtrl.text = '';
        break;
      case 'rustdesk':
        nameCtrl.text = context.tr('p2pRemote 桌面');
        protocol = 'rustdesk';
        portCtrl.text = '21118';
        userCtrl.text = '';
        pathCtrl.text = '';
        break;
      case 'udp':
        nameCtrl.text = context.tr('UDP 服务');
        protocol = 'udp';
        portCtrl.text = '514';
        userCtrl.text = '';
        pathCtrl.text = '';
        break;
    }
    applyLinkageChecked = false;
    lastLinkageKey = '';
  }

  RuleChangeDescription _currentFormRuleDesc() {
    final port = int.tryParse(portCtrl.text.trim()) ?? 0;
    final key =
        '$targetType|$protocol|$port|${lanIpCtrl.text.trim()}|${serviceAccess['mode']}|$lanEnabled|${lanCidrs.join(',')}|${jsonEncode(forwardingAnyRules)}';
    if (key != lastLinkageKey) {
      lastLinkageKey = key;
      applyLinkageChecked = false;
    }
    return describePublishedServiceRuleChange(
      targetType: targetType,
      protocol: protocol,
      port: port,
      lanIp: lanIpCtrl.text.trim(),
      serviceAccessPolicy: serviceAccess,
      lanEnabled: lanEnabled,
      lanCidrs: lanCidrs,
      forwardingAnyRules: forwardingAnyRules,
    );
  }

  Future<void> _persist(
    List<Map<String, dynamic>> nextServices,
    Map<String, dynamic> adjustment, {
    String? successMessage,
  }) async {
    final kind = adjustment['kind']?.toString() ?? 'none';
    if (kind != 'none' && widget.onBeforePolicyLinkage != null) {
      final allowed = await widget.onBeforePolicyLinkage!();
      if (!mounted || !allowed) return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final raw = await widget.bridge.value('SavePublishedServices', {
        'services': nextServices,
        'adjustment': adjustment,
      });
      if (!mounted) return;
      _applySnapshot(raw);
      setState(() {
        saving = false;
        showAddForm = false;
        adjustingService = null;
        applyLinkageChecked = false;
      });
      if (kind != 'none') {
        widget.onPolicyChanged?.call(kind);
      }
      if (successMessage != null) _showMessage(successMessage);
    } catch (e) {
      if (!mounted) return;
      if (ClientException.matchesCode(e, 'SCOPE_EXPANDED_BY_ANY')) {
        try {
          final fresh = await widget.bridge.value('GetPublishedServices');
          if (!mounted) return;
          _applySnapshot(fresh);
        } catch (_) {
          // 刷新预览失败时仍保留明确的范围变更提示，用户可手动重试。
        }
        if (!mounted) return;
        setState(() {
          saving = false;
          applyLinkageChecked = false;
          lastLinkageKey = '';
          error = context.tr(
              '访问控制策略已变更，新增主机将同时受转发 Any 规则覆盖，已刷新最新规则预览，请核对后重新确认。');
        });
        return;
      }
      setState(() {
        saving = false;
        error = '$e';
      });
    }
  }

  Future<void> _submitAddForm() async {
    final name = nameCtrl.text.trim();
    final port = int.tryParse(portCtrl.text.trim()) ?? 0;
    final lanIp = lanIpCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => error = context.tr('请输入服务名称'));
      return;
    }
    if (port < 1 || port > 65535) {
      setState(() => error = context.tr('端口必须在 1–65535 之间'));
      return;
    }
    if (targetType == 'lan_host' && parseIpv4ToU32(lanIp) == null) {
      setState(() => error = context.tr('请输入合法的目标局域网 IPv4 地址'));
      return;
    }

    final desc = _currentFormRuleDesc();
    final adjustment = (desc.needed && !desc.invalid && applyLinkageChecked)
        ? desc.adjustmentPayload
        : const {'kind': 'none'};

    final nextItem = <String, dynamic>{
      'id': 'svc-${DateTime.now().microsecondsSinceEpoch}',
      'name': name,
      'target_type': targetType,
      if (targetType == 'lan_host') 'lan_ip': lanIp,
      'protocol': protocol,
      'port': port,
      if (protocol == 'ssh' && userCtrl.text.trim().isNotEmpty)
        'username': userCtrl.text.trim(),
      if ((protocol == 'http' || protocol == 'https') &&
          pathCtrl.text.trim().isNotEmpty)
        'path': pathCtrl.text.trim(),
      'enabled': enabled,
    };

    await _persist(
      [...services, nextItem],
      adjustment,
      successMessage: context.tr(
        adjustment['kind'] == 'none' ? '已保存目录' : '已保存目录并更新访问规则',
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
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('快捷服务目录'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      context.tr('在主控端可快捷使用勾选了“展示”的服务目录'),
                      style: TextStyle(fontSize: 13, color: palette.secondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                onPressed: loading || loadFailed || saving ? null : () => _openAddForm(),
                child: Text(context.tr('+ 添加服务')),
              ),
            ],
          ),
          if (loading) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (error != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    error!,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
                if (loadFailed)
                  TextButton(
                    onPressed: loading ? null : load,
                    child: Text(context.tr('重试')),
                  ),
              ],
            ),
          ],
          if (!loadFailed && showAddForm) ...[
            const SizedBox(height: 12),
            _buildAddForm(context, palette),
          ],
          if (!loadFailed && adjustingService != null) ...[
            const SizedBox(height: 12),
            _buildRuleAdjustPanel(context, palette, adjustingService!),
          ],
          const SizedBox(height: 12),
          if (!loading && !loadFailed && services.isEmpty)
            _buildEmptyState(context, palette)
          else if (!loadFailed)
            Column(
              children: [
                for (final svc in services) ...[
                  _buildServiceItem(context, palette, svc),
                  const SizedBox(height: 8),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, FluentPalette palette) {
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
          Text(
            context.tr('暂未配置快捷服务，可从常用预设快速添加：'),
            style: TextStyle(fontSize: 13, color: palette.regular),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: saving ? null : () => _openAddForm(preset: 'ssh'),
                child: Text(context.tr('+ 本机 SSH (22)')),
              ),
              OutlinedButton(
                onPressed: saving ? null : () => _openAddForm(preset: 'http'),
                child: const Text('+ Web HTTP (80)'),
              ),
              OutlinedButton(
                onPressed: saving ? null : () => _openAddForm(preset: 'https'),
                child: const Text('+ Web HTTPS (443)'),
              ),
              OutlinedButton(
                onPressed: saving ? null : () => _openAddForm(preset: 'smb'),
                child: Text(context.tr('+ 文件共享 SMB (445)')),
              ),
              OutlinedButton(
                onPressed: saving ? null : () => _openAddForm(preset: 'rustdesk'),
                child: const Text('+ RustDesk (21118)'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAddForm(BuildContext context, FluentPalette palette) {
    final desc = _currentFormRuleDesc();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.accent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('新增快捷服务'),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: saving ? null : () => setState(() => showAddForm = false),
                child: Text(context.tr('取消')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final entry in const [
                ('ssh', 'SSH (22)'),
                ('http', 'HTTP (80)'),
                ('https', 'HTTPS (443)'),
                ('smb', 'SMB (445)'),
                ('rustdesk', 'RustDesk (21118)'),
                ('udp', 'UDP (514)'),
              ])
                ActionChip(
                  label: Text(entry.$2, style: const TextStyle(fontSize: 12)),
                  onPressed: saving
                      ? null
                      : () => setState(() => _fillPreset(entry.$1)),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: nameCtrl,
            focusNode: nameFocus,
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              labelText: context.tr('服务名称'),
              hintText: context.tr('例如：本机 SSH / 群晖 NAS'),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: targetType,
                  style: TextStyle(fontSize: 14, color: palette.text),
                  decoration: InputDecoration(
                    labelText: context.tr('寻址方式'),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem(
                        value: 'virtual_ip', child: Text(context.tr('本机（虚拟 IP）'))),
                    DropdownMenuItem(
                        value: 'lan_host', child: Text(context.tr('其他设备（转发）'))),
                  ],
                  onChanged: saving
                      ? null
                      : (v) {
                          if (v != null) setState(() => targetType = v);
                        },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: protocol,
                  style: TextStyle(fontSize: 14, color: palette.text),
                  decoration: InputDecoration(
                    labelText: context.tr('协议'),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: 'ssh', child: Text('SSH (TCP)')),
                    const DropdownMenuItem(value: 'http', child: Text('HTTP (TCP)')),
                    const DropdownMenuItem(value: 'https', child: Text('HTTPS (TCP)')),
                    const DropdownMenuItem(value: 'rdp', child: Text('RDP (TCP)')),
                    const DropdownMenuItem(value: 'vnc', child: Text('VNC (TCP)')),
                    const DropdownMenuItem(value: 'smb', child: Text('SMB (TCP)')),
                    const DropdownMenuItem(
                        value: 'rustdesk', child: Text('RustDesk (TCP)')),
                    DropdownMenuItem(
                        value: 'tcp', child: Text(context.tr('自定义 TCP'))),
                    DropdownMenuItem(
                        value: 'udp', child: Text(context.tr('自定义 UDP'))),
                  ],
                  onChanged: saving
                      ? null
                      : (v) {
                          if (v != null) setState(() => protocol = v);
                        },
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 96,
                child: TextField(
                  controller: portCtrl,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    labelText: context.tr('端口'),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          if (targetType == 'lan_host') ...[
            const SizedBox(height: 10),
            TextField(
              controller: lanIpCtrl,
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                labelText: context.tr('目标局域网 IPv4'),
                hintText: context.tr('例如 192.168.1.50'),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
          if (protocol == 'ssh') ...[
            const SizedBox(height: 10),
            TextField(
              controller: userCtrl,
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                labelText: context.tr('用户名（可选，不存密码）'),
                hintText: context.tr('例如 root'),
                isDense: true,
              ),
            ),
          ],
          if (protocol == 'http' || protocol == 'https') ...[
            const SizedBox(height: 10),
            TextField(
              controller: pathCtrl,
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                labelText: context.tr('路径（可选）'),
                hintText: context.tr('例如 /admin'),
                isDense: true,
              ),
            ),
          ],
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            value: enabled,
            onChanged: saving
                ? null
                : (v) => setState(() => enabled = v ?? true),
            title: Text(
              context.tr('在主控端展示（目录仅同账号设备可见）'),
              style: const TextStyle(fontSize: 13),
            ),
          ),
          if (!desc.needed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                desc.localizedOkText(context),
                style: TextStyle(fontSize: 13, color: palette.secondary),
              ),
            )
          else
            _buildPermissionWarningBox(
              context,
              palette,
              desc,
              showCheckbox: !desc.invalid,
            ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: saving ? null : () => setState(() => showAddForm = false),
                child: Text(context.tr('取消')),
              ),
              FilledButton(
                onPressed: saving ? null : _submitAddForm,
                child: Text(
                  applyLinkageChecked && desc.needed && !desc.invalid
                      ? desc.localizedSaveButtonLabel(context)
                      : context.tr('保存目录'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionWarningBox(
    BuildContext context,
    FluentPalette palette,
    RuleChangeDescription desc, {
    required bool showCheckbox,
  }) {
    final diffLines = desc.localizedDiffLines(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: palette.statusBackground(palette.warning),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(desc.localizedSummary(context),
              style: const TextStyle(fontSize: 13)),
          if (diffLines.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: palette.elevated,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: palette.stroke),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in diffLines)
                    Text('• $line', style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ],
          if (showCheckbox) ...[
            const SizedBox(height: 4),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              value: applyLinkageChecked,
              onChanged: saving
                  ? null
                  : (v) => setState(() => applyLinkageChecked = v ?? false),
              title: Text(
                desc.localizedCheckLabel(context),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRuleAdjustPanel(
    BuildContext context,
    FluentPalette palette,
    Map<String, dynamic> svc,
  ) {
    final serviceId = svc['id']?.toString() ?? '';
    final desc = describePublishedServiceRuleChange(
      targetType: svc['target_type']?.toString() ?? 'virtual_ip',
      protocol: svc['protocol']?.toString() ?? 'tcp',
      port: (svc['port'] as num?)?.toInt() ?? 0,
      lanIp: svc['lan_ip']?.toString() ?? '',
      serviceAccessPolicy: serviceAccess,
      lanEnabled: lanEnabled,
      lanCidrs: lanCidrs,
      forwardingAnyRules: forwardingAnyRules,
      linkagePreview: linkagePreviews[serviceId],
    );
    if (!desc.needed || desc.invalid) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context
                .tr('调整访问规则 — {name}')
                .replaceAll('{name}', svc['name']?.toString() ?? ''),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          _buildPermissionWarningBox(context, palette, desc, showCheckbox: false),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: saving ? null : () => setState(() => adjustingService = null),
                child: Text(context.tr('取消')),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () => _persist(
                          services,
                          desc.adjustmentPayload,
                          successMessage: context.tr('已更新访问规则'),
                        ),
                child: Text(context.tr('确认应用规则')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildServiceItem(
    BuildContext context,
    FluentPalette palette,
    Map<String, dynamic> svc,
  ) {
    final serviceId = svc['id']?.toString() ?? '';
    final target = svc['target_type']?.toString() ?? 'virtual_ip';
    final proto = (svc['protocol']?.toString() ?? 'tcp').toUpperCase();
    final port = (svc['port'] as num?)?.toInt() ?? 0;
    final lanIp = svc['lan_ip']?.toString() ?? '';
    final isShown = svc['enabled'] != false;
    final targetStr = target == 'virtual_ip'
        ? context.tr('本机虚拟地址 :{port}').replaceAll('{port}', '$port')
        : 'LAN $lanIp:$port';

    final desc = describePublishedServiceRuleChange(
      targetType: target,
      protocol: svc['protocol']?.toString() ?? 'tcp',
      port: port,
      lanIp: lanIp,
      serviceAccessPolicy: serviceAccess,
      lanEnabled: lanEnabled,
      lanCidrs: lanCidrs,
      forwardingAnyRules: forwardingAnyRules,
      linkagePreview: linkagePreviews[serviceId],
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.elevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.stroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      proto,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                    Text('·', style: TextStyle(color: palette.tertiary)),
                    Text(
                      svc['name']?.toString() ?? '',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      targetStr,
                      style: TextStyle(
                        fontFamily: desktopMonospace,
                        fontFamilyFallback: desktopMonospaceFallback,
                        fontSize: 12,
                        color: palette.tertiary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: isShown,
                    onChanged: saving
                        ? null
                        : (v) {
                            final nextEnabled = v ?? false;
                            final nextList = services
                                .map((item) => item['id'] == svc['id']
                                    ? {...item, 'enabled': nextEnabled}
                                    : item)
                                .toList();
                            _persist(
                              nextList,
                              const {'kind': 'none'},
                              successMessage: context.tr(nextEnabled
                                  ? '已设为展示'
                                  : '已隐藏该目录项（已有访问规则仍保留）'),
                            );
                          },
                  ),
                  Text(context.tr('展示'), style: const TextStyle(fontSize: 12.5)),
                ],
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: context.tr('删除（已有访问规则仍保留）'),
                onPressed: saving
                    ? null
                    : () {
                        final nextList = services
                            .where((item) => item['id'] != svc['id'])
                            .toList();
                        _persist(
                          nextList,
                          const {'kind': 'none'},
                          successMessage: context.tr('已删除目录项（已有访问规则仍保留）'),
                        );
                      },
                icon: const Icon(Icons.delete_outline, size: 18),
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                padding: EdgeInsets.zero,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  desc.needed
                      ? '⚠ ${desc.localizedSummary(context)}'
                      : context.tr('规则已放行'),
                  style: TextStyle(
                    fontSize: 12,
                    color: desc.needed ? palette.warning : palette.tertiary,
                  ),
                ),
              ),
              if (desc.needed && !desc.invalid) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  onPressed: saving
                      ? null
                      : () => setState(() {
                            showAddForm = false;
                            adjustingService = svc;
                          }),
                  child: Text(context.tr(
                      target == 'virtual_ip' ? '调整入站规则…' : '调整 LAN 规则…')),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
