import 'package:flutter/material.dart';
import 'client_style.dart';
import 'connection_display.dart';
import 'device_display.dart';
import 'localization.dart';

class DesktopTunnelPanel extends StatefulWidget {
  const DesktopTunnelPanel(
      {super.key,
      required this.status,
      required this.devices,
      required this.busy,
      required this.onRefresh,
      required this.onDisconnect,
      required this.onRetry,
      required this.onCopy});
  final Map status;
  final List<Map<String, dynamic>> devices;
  final bool busy;
  final VoidCallback onRefresh;
  final ValueChanged<Map> onDisconnect, onRetry;
  final ValueChanged<String> onCopy;
  @override
  State<DesktopTunnelPanel> createState() => _DesktopTunnelPanelState();
}

class _DesktopTunnelPanelState extends State<DesktopTunnelPanel> {
  final expanded = <String>{};
  List<Map> get sessions {
    final lifecycles = (widget.status['tunnel_lifecycles'] as List? ?? [])
        .cast<Map>()
        .map((item) => {
              ...item,
              'lifecycle_state': item['state'],
              'lifecycle_message': item['message']
            })
        .toList();
    final result = <Map>[];
    for (final session
        in (widget.status['wgvpn_sessions'] as List? ?? []).cast<Map>()) {
      final role = session['is_active'] == true ? 'active' : 'passive';
      final lifecycle = lifecycles
          .where((item) =>
              item['peer_device_id'] == session['peer_device_id'] &&
              item['role'] == role)
          .firstOrNull;
      result.add({...?lifecycle, ...session, 'role': role});
    }
    for (final lifecycle in lifecycles) {
      if (!['connected', 'recovering'].contains(lifecycle['lifecycle_state'])) {
        continue;
      }
      if (!result.any((s) =>
          s['peer_device_id'] == lifecycle['peer_device_id'] &&
          s['role'] == lifecycle['role'])) {
        result.add({...lifecycle, 'is_active': lifecycle['role'] == 'active'});
      }
    }
    return result;
  }

  String bytes(dynamic number) {
    var value = (number as num? ?? 0).toDouble();
    for (final unit in ['B', 'KB', 'MB', 'GB']) {
      if (value < 1024 || unit == 'GB') {
        return '${value.toStringAsFixed(unit == 'B' ? 0 : 1)} $unit';
      }
      value /= 1024;
    }
    return '0 B';
  }

  String duration(BuildContext context, dynamic timestamp) {
    if (timestamp is! num) return context.tr('当前活动会话');
    final elapsed = DateTime.now().difference(
        DateTime.fromMillisecondsSinceEpoch(timestamp.toInt() * 1000));
    if (elapsed.inDays > 0) {
      return context
          .tr('已连接 {days} 天 {hours} 小时')
          .replaceAll('{days}', '${elapsed.inDays}')
          .replaceAll('{hours}', '${elapsed.inHours % 24}');
    }
    if (elapsed.inHours > 0) {
      return context
          .tr('已连接 {hours} 小时 {minutes} 分')
          .replaceAll('{hours}', '${elapsed.inHours}')
          .replaceAll('{minutes}', '${elapsed.inMinutes % 60}');
    }
    return context
        .tr('已连接 {minutes} 分钟')
        .replaceAll('{minutes}', '${elapsed.inMinutes}');
  }

  @override
  Widget build(BuildContext context) {
    final all = sessions;
    return Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: FluentCard(
            margin: EdgeInsets.zero,
            child: ListView(padding: const EdgeInsets.all(24), children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(context.tr('隧道状态'),
                                style: desktopHeadingStyle(context, 22)),
                            StatusBadge('${all.length}', accent: true)
                          ]),
                      const SizedBox(height: 6),
                      Text(context.tr('当前建立和连接到本机的活动隧道'),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(fontSize: 13)),
                    ])),
                OutlinedButton.icon(
                    onPressed: widget.busy ? null : widget.onRefresh,
                    icon: const SourceIcon('Refresh', size: 14),
                    label: Text(context.tr('刷新')))
              ]),
              if (all.isEmpty)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 70),
                    child: Column(children: [
                      Icon(Icons.inbox_outlined,
                          size: 60, color: Theme.of(context).disabledColor),
                      const SizedBox(height: 16),
                      Text(context.tr('暂无已建立隧道'),
                          style: Theme.of(context).textTheme.bodySmall),
                    ])),
              for (final role in ['active', 'passive'])
                if (all.any((s) => s['role'] == role)) ...[
                  const SizedBox(height: 24),
                  Row(children: [
                    Text(context.tr(role == 'active' ? '主动隧道' : '被动隧道'),
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                    const SizedBox(width: 8),
                    Text('${all.where((s) => s['role'] == role).length}',
                        style: Theme.of(context).textTheme.bodySmall)
                  ]),
                  const SizedBox(height: 12),
                  for (final session in all.where((s) => s['role'] == role))
                    tunnel(context, session),
                ],
            ])));
  }

  Widget tunnel(BuildContext context, Map session) {
    final palette = FluentPalette.of(context);
    final peer = widget.devices
        .where((d) => d['device_id'] == session['peer_device_id'])
        .firstOrNull;
    final key = '${session['role']}-${session['peer_device_id']}';
    final recovering = session['lifecycle_state'] == 'recovering' ||
        session['health_state'] == 'degraded';
    final ready = !recovering && desktopSessionReady(session);
    return Container(
        padding: const EdgeInsets.fromLTRB(2, 16, 2, 12),
        decoration: BoxDecoration(
            border: Border(
                bottom: BorderSide(color: Theme.of(context).dividerColor))),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                    color: palette.accentLight,
                    borderRadius: BorderRadius.circular(6)),
                child: Center(
                    child: SourceIcon('Monitor',
                        size: 20, color: palette.accent))),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                            peer != null
                                ? deviceDisplayName(peer)
                                : '${session['peer_device_name'] ?? session['peer_device_id']}',
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w600)),
                        StatusBadge(
                            context.tr(recovering
                                ? '网络异常重连中'
                                : ready
                                    ? '已连接'
                                    : '等待允许'),
                            color: ready ? palette.success : palette.warning,
                            backgroundColor: palette.statusBackground(
                                ready ? palette.success : palette.warning)),
                      ]),
                  const SizedBox(height: 8),
                  DefaultTextStyle.merge(
                      style: TextStyle(
                          fontSize: 13,
                          color: FluentPalette.of(context).secondary),
                      child: Wrap(spacing: 16, runSpacing: 6, children: [
                        if (session['role'] == 'passive' &&
                            session['source_username'] != null)
                          Text(context.tr('来自 {user}').replaceAll(
                              '{user}', '${session['source_username']}')),
                        Text(duration(context, session['connected_at'])),
                        Text(
                            '${context.tr('延迟')} ${session['latency_ms'] == null ? '—' : '${session['latency_ms']} ms'}'),
                        Text(
                            '↓ ${bytes(session['received_bytes'])} · ↑ ${bytes(session['transmitted_bytes'])}'),
                      ])),
                  if (recovering || session['lifecycle_message'] != null)
                    Text(
                        '${session['lifecycle_message'] ?? context.tr('连续健康检查失败，正在等待网络恢复')}',
                        style: TextStyle(
                            fontSize: 13,
                            color: FluentPalette.of(context).warning)),
                ])),
            if (recovering && session['is_active'] == true)
              TextButton(
                  onPressed: widget.busy ? null : () => widget.onRetry(session),
                  child: Text(context.tr('尝试重连'))),
            TextButton(
                onPressed:
                    widget.busy ? null : () => widget.onDisconnect(session),
                style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error),
                child: Text(context.tr('断开'))),
          ]),
          const SizedBox(height: 12),
          Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                  style: TextButton.styleFrom(
                      foregroundColor: FluentPalette.of(context).secondary,
                      textStyle: Theme.of(context).textTheme.bodySmall),
                  onPressed: () => setState(() {
                        if (!expanded.add(key)) expanded.remove(key);
                      }),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                        context.tr(expanded.contains(key) ? '收起网络详情' : '网络详情')),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                        turns: expanded.contains(key) ? .5 : 0,
                        duration: clientMotionDuration(context, 160),
                        curve: fluentEaseOut,
                        child: const Icon(Icons.keyboard_arrow_down, size: 16)),
                  ]))),
          if (expanded.contains(key)) networkDetails(context, session, peer),
        ]));
  }

  Widget networkDetails(
      BuildContext context, Map session, Map<String, dynamic>? peer) {
    final connectedAt = session['connected_at'];
    final connected = connectedAt is num
        ? DateTime.fromMillisecondsSinceEpoch(connectedAt.toInt() * 1000)
        : null;
    final date = connected == null
        ? context.tr('当前活动会话')
        : '${MaterialLocalizations.of(context).formatCompactDate(connected)} ${connected.hour.toString().padLeft(2, '0')}:${connected.minute.toString().padLeft(2, '0')}:${connected.second.toString().padLeft(2, '0')}';
    final values = {
      context.tr('对端设备'): peer != null
          ? deviceDisplayName(peer)
          : '${session['peer_device_name'] ?? session['peer_device_id']}',
      context.tr('对端虚拟 IP'): '${session['peer_virtual_ip'] ?? '—'}',
      context.tr('本机虚拟 IP'): '${session['virtual_ip'] ?? '—'}',
      context.tr('公网 IP'):
          '${peer?['public_ip'] ?? session['peer_public_ip'] ?? '—'}',
      context.tr('连接时间'): date,
    };
    return Container(
        margin: const EdgeInsets.only(left: 56, top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: FluentPalette.of(context).subtle,
          borderRadius: BorderRadius.circular(6),
        ),
        child: LayoutBuilder(
            builder: (context, constraints) =>
                Wrap(spacing: 24, runSpacing: 8, children: [
                  for (final entry in values.entries)
                    SizedBox(
                        width: constraints.maxWidth >= 424
                            ? (constraints.maxWidth - 24) / 2
                            : constraints.maxWidth,
                        child: Row(children: [
                          SizedBox(
                              width: 90,
                              child: Text(entry.key,
                                  style:
                                      Theme.of(context).textTheme.bodySmall)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: SelectableText(entry.value,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500))),
                          if (entry.value != '—' &&
                              [context.tr('对端虚拟 IP'), context.tr('本机虚拟 IP')]
                                  .contains(entry.key))
                            IconButton(
                                tooltip: context.tr('复制地址'),
                                onPressed: () => widget.onCopy(entry.value),
                                icon:
                                    const SourceIcon('CopyDocument', size: 14),
                                constraints: const BoxConstraints.tightFor(
                                    width: 24, height: 24),
                                padding: EdgeInsets.zero),
                        ])),
                ])));
  }
}
