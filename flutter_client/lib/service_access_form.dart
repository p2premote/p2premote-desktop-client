import 'dart:convert';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';

class ServiceAccessForm extends StatefulWidget {
  const ServiceAccessForm(
      {super.key, required this.bridge, this.embedded = false});
  final ClientBridge bridge;
  final bool embedded;
  @override
  State<ServiceAccessForm> createState() => ServiceAccessFormState();
}

class ServiceAccessFormState extends State<ServiceAccessForm> {
  final tcp = TextEditingController(), udp = TextEditingController();
  String mode = 'all';
  bool ping = false, busy = true, loaded = false, applied = false;
  String? error;
  String saved = '';
  String get draft => jsonEncode([mode, tcp.text, udp.text, ping]);
  bool get dirty => loaded && draft != saved;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    tcp.dispose();
    udp.dispose();
    super.dispose();
  }

  String formatRanges(List ranges) => ranges
      .map((range) => range['start'] == range['end']
          ? '${range['start']}'
          : '${range['start']}-${range['end']}')
      .join(', ');
  List<Map<String, int>> parseRanges(String text) {
    final parts = text
        .replaceAll(RegExp(r'\s*-\s*'), '-')
        .split(RegExp(r'[\s,，]+'))
        .where((part) => part.isNotEmpty)
        .toList();
    // 与主线 ServiceAccessSettings.vue 对齐：每个协议最多 256 个端口条目。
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
    mode = policy['mode'] as String;
    ping = policy['allow_ping'] == true;
    tcp.text = formatRanges(policy['tcp'] as List);
    udp.text = formatRanges(policy['udp'] as List);
    applied = value['applied'] == true;
    loaded = true;
    saved = draft;
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = null;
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

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final value = await widget.bridge.value('SaveServiceAccessPolicy', {
        'policy': {
          'mode': mode,
          'allow_ping': ping,
          'tcp': parseRanges(tcp.text),
          'udp': parseRanges(udp.text),
        }
      }) as Map;
      if (!mounted) return;
      setState(() => accept(value));
      if (!widget.embedded) Navigator.pop(context);
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> confirmClose() async {
    if (busy) return false;
    if (!dirty) return true;
    return await showClientDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                    title: Text(context.tr('放弃未保存的修改？')),
                    content: Text(context.tr('放弃尚未保存的服务访问规则？')),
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

  Widget hint(String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(context.tr(value),
          style: Theme.of(context).textTheme.bodySmall));
  @override
  Widget build(BuildContext context) {
    final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.tr('允许访问的服务'),
              style: Theme.of(context).textTheme.titleMedium),
          hint('设置所有对端可访问的本机服务。'),
          if (busy) const LinearProgressIndicator(),
          if (error != null) ...[
            Text(error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (!loaded)
              TextButton(
                  onPressed: busy ? null : load, child: Text(context.tr('重试')))
          ],
          if (loaded) ...[
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
                style: Theme.of(context).textTheme.bodyLarge,
                dropdownColor: Theme.of(context).cardColor,
                value: mode,
                isExpanded: true,
                decoration: InputDecoration(labelText: context.tr('访问模式')),
                items: [
                  for (final entry in {
                    'all': '允许全部服务',
                    'allowlist': '仅允许指定服务',
                    'deny': '阻止对端访问本机'
                  }.entries)
                    DropdownMenuItem(
                        value: entry.key, child: Text(context.tr(entry.value)))
                ],
                onChanged:
                    busy ? null : (value) => setState(() => mode = value!)),
            if (mode == 'allowlist') ...[
              hint('支持端口或范围，逗号或空格分隔（1–65535）。'),
              TextField(
                  controller: tcp,
                  enabled: !busy,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                      labelText: context.tr('TCP 端口'),
                      hintText: '22, 443, 1000-2000')),
              const SizedBox(height: 16),
              TextField(
                  controller: udp,
                  enabled: !busy,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                      labelText: context.tr('UDP 端口'), hintText: '1000-2000')),
              DesktopToggleRow(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('允许 Ping')),
                  value: ping,
                  onChanged:
                      busy ? null : (value) => setState(() => ping = value)),
              if (tcp.text.trim().isEmpty && udp.text.trim().isEmpty)
                hint('未填端口，TCP/UDP 均不放行；Ping 单独控制。'),
              // 与主线 ServiceAccessSettings.vue 的"端口参考"折叠说明对齐：
              // 常见端口示例 + 规则作用域说明。
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(context.tr('端口参考'),
                    style: Theme.of(context).textTheme.bodySmall),
                children: [
                  Text(
                      context.tr(
                          '常见 TCP 端口：远程桌面 3389、VNC 5900、p2pRemote 桌面 21121、隧道测速 48084。端口改过时填实际值。'),
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 6),
                  Text(context.tr('局域网设备的访问权限在“局域网访问”中设置。'),
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ],
            if (mode == 'deny') hint('本机仍可访问对端，对端无法访问本机服务。'),
            hint('保存后立即生效，可能中断现有服务连接。'),
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                  child: Text(
                      context.tr(dirty
                          ? '有未保存的修改'
                          : applied
                              ? '已保存并生效'
                              : '配置尚未生效，请重新保存'),
                      style: Theme.of(context).textTheme.bodySmall)),
              FilledButton(
                  onPressed: busy || (!dirty && applied) ? null : save,
                  child: Text(context.tr('保存')))
            ]),
          ],
        ]);
    if (widget.embedded) return SingleChildScrollView(child: content);
    return AlertDialog(
        title: Text(context.tr('本机服务访问')),
        content:
            SizedBox(width: 480, child: SingleChildScrollView(child: content)),
        actions: [
          TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (await confirmClose() && context.mounted) {
                        Navigator.pop(context);
                      }
                    },
              child: Text(context.tr('关闭')))
        ]);
  }
}
