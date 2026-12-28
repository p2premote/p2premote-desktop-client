import 'dart:convert';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';

class ServiceAccessRuleDraft {
  ServiceAccessRuleDraft({
    this.target = '',
    this.targetAny = false,
    this.protocol = 'tcp',
    this.ports = '',
    this.portAny = false,
  })  : targetCtrl = TextEditingController(text: target),
        portsCtrl = TextEditingController(text: ports);

  String target;
  bool targetAny;
  String protocol;
  String ports;
  bool portAny;
  final TextEditingController targetCtrl;
  final TextEditingController portsCtrl;

  void dispose() {
    targetCtrl.dispose();
    portsCtrl.dispose();
  }

  Map<String, dynamic> snapshot() => {
        'target': targetCtrl.text,
        'target_any': targetAny,
        'protocol': protocol,
        'ports': portsCtrl.text,
        'port_any': portAny,
      };
}

/// 合并后的「访问控制」表单（同时管理本机入站与其他设备转发规则，并集放行）。
class ServiceAccessForm extends StatefulWidget {
  const ServiceAccessForm(
      {super.key, required this.bridge, this.embedded = false});
  final ClientBridge bridge;
  final bool embedded;
  @override
  State<ServiceAccessForm> createState() => ServiceAccessFormState();
}

class ServiceAccessFormState extends State<ServiceAccessForm> {
  // 本机快速模式：'all'（允许全部）| 'custom'（自定义规则，空列表即仅放行保留端口）
  String localMode = 'all';
  final List<ServiceAccessRuleDraft> localRules = [];
  final List<ServiceAccessRuleDraft> forwardRules = [];

  bool busy = true, loaded = false, applied = false;
  String? error;
  String? saveNotice;
  String saved = '';
  Set<String> savedCidrs = {};

  String get draft => jsonEncode({
        'local_mode': localMode,
        'local': localRules.map((r) => r.snapshot()).toList(),
        'forward': forwardRules.map((r) => r.snapshot()).toList(),
      });
  bool get dirty => loaded && draft != saved;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    for (final r in localRules) {
      r.dispose();
    }
    for (final r in forwardRules) {
      r.dispose();
    }
    super.dispose();
  }

  void _clearDrafts() {
    for (final r in localRules) {
      r.dispose();
    }
    for (final r in forwardRules) {
      r.dispose();
    }
    localRules.clear();
    forwardRules.clear();
  }

  String _formatRanges(List ranges) => ranges
      .map((range) => range['start'] == range['end']
          ? '${range['start']}'
          : '${range['start']}-${range['end']}')
      .join(', ');

  List<Map<String, int>> _parseRanges(String text) {
    final parts = text
        .replaceAll(RegExp(r'\s*-\s*'), '-')
        .split(RegExp(r'[\s,，]+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      throw FormatException(context.tr('请填写端口（如 443 或 8000-8080）或勾选 Any'));
    }
    if (parts.length > 256) {
      throw FormatException(context.tr('每个协议最多允许 256 个端口条目。'));
    }
    return parts.map((part) {
      final match = RegExp(r'^(\d{1,5})(?:-(\d{1,5}))?$').firstMatch(part);
      if (match == null) {
        throw FormatException(context.tr('端口格式应为 443 或 8000-8080'));
      }
      final start = int.parse(match[1]!),
          end = int.parse(match[2] ?? match[1]!);
      if (start < 1 || end > 65535 || start > end) {
        throw FormatException(context.tr('端口范围必须在 1 至 65535 之间'));
      }
      return {'start': start, 'end': end};
    }).toList();
  }

  void accept(Map value) {
    final policy = value['policy'] as Map;
    _clearDrafts();

    final rawRules = policy['rules'];
    if (rawRules is List) {
      final localList = <Map<String, dynamic>>[];
      final fwdList = <Map<String, dynamic>>[];
      for (final item in rawRules) {
        if (item is! Map) continue;
        final rule = Map<String, dynamic>.from(item);
        final target = (rule['target']?.toString() ?? '').trim().toLowerCase();
        if (target == 'local') {
          localList.add(rule);
        } else {
          fwdList.add(rule);
        }
      }
      final isLocalAll = localList.any((r) =>
          (r['protocol']?.toString().toLowerCase() ?? '') == 'any' &&
          r['port_any'] == true);
      if (isLocalAll) {
        localMode = 'all';
      } else {
        localMode = 'custom';
        for (final r in localList) {
          final proto = (r['protocol']?.toString() ?? 'tcp').toLowerCase();
          final pAny = proto == 'icmp' || r['port_any'] == true;
          localRules.add(ServiceAccessRuleDraft(
            target: 'local',
            protocol: proto,
            portAny: pAny,
            ports: pAny ? '' : _formatRanges((r['ports'] as List? ?? const [])),
          ));
        }
      }
      final cidrs = <String>{};
      for (final r in fwdList) {
        final target = (r['target']?.toString() ?? '').trim();
        final isAny = target.toLowerCase() == 'any';
        if (!isAny && target.isNotEmpty) cidrs.add(target);
        final proto = (r['protocol']?.toString() ?? 'tcp').toLowerCase();
        final pAny = proto == 'icmp' || r['port_any'] == true;
        forwardRules.add(ServiceAccessRuleDraft(
          target: isAny ? '' : target,
          targetAny: isAny,
          protocol: proto,
          portAny: pAny,
          ports: pAny ? '' : _formatRanges((r['ports'] as List? ?? const [])),
        ));
      }
      savedCidrs = cidrs;
    } else {
      // 兼容旧格式返回（如未升级的测试桩）。
      final mode = (policy['mode']?.toString() ?? 'all').toLowerCase();
      if (mode == 'all') {
        localMode = 'all';
      } else {
        localMode = 'custom';
        if (mode == 'allowlist') {
          final tcpList = (policy['tcp'] as List? ?? const []);
          final udpList = (policy['udp'] as List? ?? const []);
          if (tcpList.isNotEmpty) {
            localRules.add(ServiceAccessRuleDraft(
                target: 'local',
                protocol: 'tcp',
                ports: _formatRanges(tcpList)));
          }
          if (udpList.isNotEmpty) {
            localRules.add(ServiceAccessRuleDraft(
                target: 'local',
                protocol: 'udp',
                ports: _formatRanges(udpList)));
          }
          if (policy['allow_ping'] == true) {
            localRules.add(ServiceAccessRuleDraft(
                target: 'local', protocol: 'icmp', portAny: true));
          }
        }
      }
      savedCidrs = {};
    }

    applied = value['applied'] == true;
    loaded = true;
    saved = draft;
  }

  void _validateForwardTarget(String target) {
    final parts = target.split('/');
    if (parts.length > 2) {
      throw FormatException(
          context.tr('转发目标格式无效，请填写 IPv4 地址或网段：{target}').replaceAll('{target}', target));
    }
    final octets = parts[0].trim().split('.');
    if (octets.length != 4) {
      throw FormatException(
          context.tr('转发目标格式无效，请填写 IPv4 地址或网段：{target}').replaceAll('{target}', target));
    }
    int ip = 0;
    for (final octet in octets) {
      final value = int.tryParse(octet);
      if (value == null || value < 0 || value > 255) {
        throw FormatException(
            context.tr('转发目标格式无效，请填写 IPv4 地址或网段：{target}').replaceAll('{target}', target));
      }
      ip = (ip << 8) | value;
    }
    int prefix = 32;
    if (parts.length == 2) {
      final parsedPrefix = int.tryParse(parts[1].trim());
      if (parsedPrefix == null || parsedPrefix < 1 || parsedPrefix > 32) {
        throw FormatException(
            context.tr('CIDR 前缀长度必须在 1 至 32 之间：{target}').replaceAll('{target}', target));
      }
      prefix = parsedPrefix;
    }
    final mask = prefix == 32 ? 0xffffffff : ((0xffffffff << (32 - prefix)) & 0xffffffff);
    final start = ip & mask;
    final end = start | ((~mask) & 0xffffffff);
    // 127.0.0.0/8 回环网段
    if (start <= 0x7fffffff && end >= 0x7f000000) {
      throw FormatException(context
          .tr('转发目标不能与回环网段 127.0.0.0/8 重叠：{target}')
          .replaceAll('{target}', target));
    }
    // 100.99.71.0/24 WireGuard 虚拟网段
    if (start <= 0x646347ff && end >= 0x64634700) {
      throw FormatException(context
          .tr('转发目标不能与隧道虚拟网段 100.99.71.0/24 重叠：{target}')
          .replaceAll('{target}', target));
    }
  }

  List<Map<String, dynamic>> _buildRulesPayload() {
    final rules = <Map<String, dynamic>>[];
    if (localMode == 'all') {
      rules.add({
        'target': 'local',
        'protocol': 'any',
        'port_any': true,
        'ports': <Map<String, int>>[],
      });
    } else {
      for (final r in localRules) {
        final isIcmp = r.protocol == 'icmp';
        final pAny = isIcmp || r.portAny;
        rules.add({
          'target': 'local',
          'protocol': r.protocol,
          'port_any': pAny,
          'ports': pAny ? <Map<String, int>>[] : _parseRanges(r.portsCtrl.text),
        });
      }
    }
    bool hasAnyTarget = false;
    bool hasCidrTarget = false;
    for (final r in forwardRules) {
      final target = r.targetAny ? 'any' : r.targetCtrl.text.trim();
      if (target.isEmpty) {
        throw FormatException(context.tr('请填写转发目标 IP 或网段（如 192.168.1.50 或 192.168.1.0/24）'));
      }
      if (r.targetAny) {
        hasAnyTarget = true;
      } else {
        _validateForwardTarget(target);
        hasCidrTarget = true;
      }
      final isIcmp = r.protocol == 'icmp';
      final pAny = isIcmp || r.portAny;
      rules.add({
        'target': target,
        'protocol': r.protocol,
        'port_any': pAny,
        'ports': pAny ? <Map<String, int>>[] : _parseRanges(r.portsCtrl.text),
      });
    }
    if (hasAnyTarget && !hasCidrTarget) {
      throw FormatException(
          context.tr('转发规则中使用了目标 Any，但尚未声明任何具体网段或 IP'));
    }
    return rules;
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = null;
      saveNotice = null;
    });
    try {
      final value = await widget.bridge.value('GetServiceAccessPolicy') as Map;
      if (mounted) setState(() => accept(value));
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> save() async {
    setState(() {
      busy = true;
      error = null;
      saveNotice = null;
    });
    try {
      final previousCidrs = Set<String>.from(savedCidrs);
      final rules = _buildRulesPayload();
      final value = await widget.bridge.value('SaveServiceAccessPolicy', {
        'policy': {'rules': rules}
      }) as Map;
      if (!mounted) return true;
      setState(() {
        accept(value);
        final added = savedCidrs.difference(previousCidrs);
        saveNotice = added.isNotEmpty
            ? context.tr('已保存并生效。新增转发网段需重连现有隧道后生效。')
            : context.tr('已保存并立即生效');
      });
      if (!widget.embedded) Navigator.pop(context);
      return true;
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// 切入或执行会联动修改访问控制策略的操作前，要求用户先保存或放弃未保存的脏草稿。
  Future<bool> resolveDirtyBeforePolicyLinkage() async {
    if (busy) return false;
    if (!dirty) return true;
    final choice = await showClientDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('访问控制有未保存的修改')),
        content: Text(context.tr(
            '当前访问控制页存在未保存的草稿。继续前往会联动修改访问控制规则的页面前，请先保存或放弃当前修改，以免后续保存覆盖已生效放行。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'cancel'),
            child: Text(context.tr('取消')),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: Text(context.tr('放弃修改')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: Text(context.tr('先保存')),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    if (choice == 'save') {
      final ok = await save();
      return ok && !dirty;
    }
    if (choice == 'discard') {
      await load();
      return !dirty;
    }
    return false;
  }

  Future<bool> confirmClose() async {
    if (busy) return false;
    if (!dirty) return true;
    return await showClientDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                    title: Text(context.tr('放弃未保存的修改？')),
                    content: Text(context.tr('放弃尚未保存的访问控制规则？')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: Text(context.tr('继续编辑'))),
                      FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: Text(context.tr('放弃修改')))
                    ])) ==
        true;
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Text(context.tr(text),
            style: TextStyle(fontSize: 11, color: color)),
      );

  Widget _protocolDropdown(ServiceAccessRuleDraft rule) => SizedBox(
        width: 112,
        child: DropdownButtonFormField<String>(
          value: rule.protocol,
          isDense: true,
          isExpanded: true,
          dropdownColor: Theme.of(context).cardColor,
          style: Theme.of(context).textTheme.bodyMedium,
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          ),
          items: const [
            DropdownMenuItem(value: 'any', child: Text('Any')),
            DropdownMenuItem(value: 'tcp', child: Text('TCP')),
            DropdownMenuItem(value: 'udp', child: Text('UDP')),
            DropdownMenuItem(value: 'icmp', child: Text('ICMP')),
          ],
          onChanged: busy
              ? null
              : (v) {
                  if (v == null) return;
                  setState(() {
                    rule.protocol = v;
                    if (v == 'icmp') rule.portAny = true;
                    saveNotice = null;
                  });
                },
        ),
      );

  Widget _portControls(ServiceAccessRuleDraft rule) {
    final isIcmp = rule.protocol == 'icmp';
    return Expanded(
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: isIcmp || rule.portAny ? null : rule.portsCtrl,
              enabled: !busy && !isIcmp && !rule.portAny,
              onChanged: (_) => setState(() => saveNotice = null),
              decoration: InputDecoration(
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                hintText: isIcmp
                    ? context.tr('不适用 (Ping)')
                    : (rule.portAny ? 'Any' : '22, 3389, 8000-8080'),
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: busy || isIcmp
                ? null
                : () => setState(() {
                      rule.portAny = !rule.portAny;
                      saveNotice = null;
                    }),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Checkbox(
                    value: isIcmp ? true : rule.portAny,
                    onChanged: busy || isIcmp
                        ? null
                        : (v) => setState(() {
                              rule.portAny = v == true;
                              saveNotice = null;
                            }),
                  ),
                ),
                const SizedBox(width: 4),
                Text('Any', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalSection(FluentPalette palette) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.elevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.stroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('本机（无需填写 IP）'),
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              _badge('保存后立即生效', palette.success),
            ],
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: [
              ButtonSegment(value: 'all', label: Text(context.tr('允许全部'))),
              ButtonSegment(value: 'custom', label: Text(context.tr('自定义规则'))),
            ],
            selected: {localMode},
            onSelectionChanged: busy
                ? null
                : (s) => setState(() {
                      localMode = s.first;
                      saveNotice = null;
                    }),
          ),
          const SizedBox(height: 10),
          if (localMode == 'all')
            Text(
              context.tr('允许远程设备访问本机的全部协议与端口。'),
              style: Theme.of(context).textTheme.bodySmall,
            )
          else ...[
            if (localRules.isEmpty)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: palette.statusBackground(palette.warning),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  context.tr(
                      '暂无本机放行规则：远程设备无法访问本机服务。健康检查（TCP 41119）与隧道测速（TCP 48084）保留端口不受影响；本机仍可主动访问对端。'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            else
              for (int i = 0; i < localRules.length; i++) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      _protocolDropdown(localRules[i]),
                      const SizedBox(width: 8),
                      _portControls(localRules[i]),
                      IconButton(
                        tooltip: context.tr('删除规则'),
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                  localRules.removeAt(i).dispose();
                                  saveNotice = null;
                                }),
                      ),
                    ],
                  ),
                ),
              ],
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => setState(() {
                          localRules.add(ServiceAccessRuleDraft(target: 'local'));
                          saveNotice = null;
                        }),
                icon: const Icon(Icons.add, size: 16),
                label: Text(context.tr('添加本机规则')),
              ),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(context.tr('端口参考'),
                  style: Theme.of(context).textTheme.bodySmall),
              children: [
                Text(
                  context.tr(
                      '常见 TCP 端口：远程桌面 3389、SSH 22、VNC 5900、p2pRemote 桌面 21118。保留端口（健康检查 41119、隧道测速 48084）仅对本机始终豁免。'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildForwardSection(FluentPalette palette) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.elevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.stroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('其他设备（转发）'),
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              _badge('新网段需重连隧道', palette.warning),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            context.tr(
                '通过本机转发访问局域网内的其他主机，规则同样按协议与端口拦截（不豁免本机保留端口）。留空则不开放转发。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          if (forwardRules.isEmpty)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: palette.stroke),
              ),
              child: Text(
                context.tr('未配置转发规则：当前不向远程设备开放其他设备转发。'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            )
          else
            for (int i = 0; i < forwardRules.length; i++) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: palette.stroke),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: forwardRules[i].targetAny
                                ? null
                                : forwardRules[i].targetCtrl,
                            enabled: !busy && !forwardRules[i].targetAny,
                            onChanged: (_) => setState(() => saveNotice = null),
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 8),
                              hintText: forwardRules[i].targetAny
                                  ? context.tr('Any（所有已开放网段）')
                                  : '192.168.1.50 或 192.168.1.0/24',
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: busy
                              ? null
                              : () => setState(() {
                                    forwardRules[i].targetAny =
                                        !forwardRules[i].targetAny;
                                    saveNotice = null;
                                  }),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 20,
                                height: 20,
                                child: Checkbox(
                                  value: forwardRules[i].targetAny,
                                  onChanged: busy
                                      ? null
                                      : (v) => setState(() {
                                            forwardRules[i].targetAny =
                                                v == true;
                                            saveNotice = null;
                                          }),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text('Any',
                                  style: Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: context.tr('删除规则'),
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                    forwardRules.removeAt(i).dispose();
                                    saveNotice = null;
                                  }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _protocolDropdown(forwardRules[i]),
                        const SizedBox(width: 8),
                        _portControls(forwardRules[i]),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => setState(() {
                        forwardRules.add(ServiceAccessRuleDraft());
                        saveNotice = null;
                      }),
              icon: const Icon(Icons.add, size: 16),
              label: Text(context.tr('添加转发规则')),
            ),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(context.tr('查看填写说明和安全提示'),
                style: Theme.of(context).textTheme.bodySmall),
            children: [
              Text(
                context.tr(
                    '填写示例：\n192.168.1.50（单台设备，自动补 /32）\n192.168.1.0/24（整个网段）\n\n目标选 Any 表示匹配所有已声明的转发网段（需至少有一条具体网段/IP 规则）。两端网段重合可能导致路由冲突，请只开放确有需要的最小范围。'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(context.tr('访问控制'), style: desktopHeadingStyle(context, 16)),
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 12),
                  child: Text(
                    context.tr(
                        '控制远程设备通过隧道连入时，可访问的目标、协议与端口。所有规则取并集放行，未命中默认阻止。'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontSize: 13),
                  ),
                ),
                if (busy) const LinearProgressIndicator(),
                if (error != null) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
                  if (!loaded)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                          onPressed: busy ? null : load,
                          child: Text(context.tr('重试'))),
                    ),
                ],
                if (saveNotice != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(saveNotice!,
                        style: TextStyle(color: palette.success, fontSize: 12)),
                  ),
                if (loaded) ...[
                  _buildLocalSection(palette),
                  const SizedBox(height: 12),
                  _buildForwardSection(palette),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ),
        if (loaded) ...[
          const Divider(height: 1),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr(dirty
                      ? '有未保存的修改'
                      : applied
                          ? '已保存并生效'
                          : '配置尚未生效，请重新保存'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              FilledButton(
                onPressed: busy || (!dirty && applied) ? null : save,
                child: Text(context.tr('保存')),
              ),
            ],
          ),
        ],
      ],
    );

    if (widget.embedded) return body;
    return AlertDialog(
      title: Text(context.tr('访问控制')),
      content: SizedBox(width: 520, height: 460, child: body),
      actions: [
        TextButton(
          onPressed: busy
              ? null
              : () async {
                  if (await confirmClose() && context.mounted) {
                    Navigator.pop(context);
                  }
                },
          child: Text(context.tr('关闭')),
        ),
      ],
    );
  }
}
