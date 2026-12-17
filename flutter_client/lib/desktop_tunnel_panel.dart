import 'dart:async';
import 'package:flutter/material.dart';
import 'client_style.dart';
import 'connection_display.dart';
import 'device_display.dart';
import 'localization.dart';
import 'published_services.dart';

class DesktopTunnelPanel extends StatefulWidget {
  const DesktopTunnelPanel(
      {super.key,
      required this.status,
      required this.devices,
      required this.busy,
      required this.onRefresh,
      required this.onDisconnect,
      required this.onRetry,
      required this.onCopy,
      this.onCancel});
  final Map status;
  final List<Map<String, dynamic>> devices;
  final bool busy;
  final VoidCallback onRefresh;
  final ValueChanged<Map> onDisconnect, onRetry;
  final ValueChanged<Map>? onCancel;
  final ValueChanged<String> onCopy;
  @override
  State<DesktopTunnelPanel> createState() => _DesktopTunnelPanelState();
}

class _DesktopTunnelPanelState extends State<DesktopTunnelPanel> {
  final expanded = <String>{};
  Timer? countdownTimer;
  int currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void initState() {
    super.initState();
    _syncCountdownTimer();
  }

  @override
  void didUpdateWidget(covariant DesktopTunnelPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncCountdownTimer();
  }

  @override
  void dispose() {
    countdownTimer?.cancel();
    super.dispose();
  }

  void _syncCountdownTimer() {
    final needTicker = sessions.isNotEmpty;
    if (needTicker && countdownTimer == null) {
      currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(
              () => currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000);
        }
      });
    } else if (!needTicker && countdownTimer != null) {
      countdownTimer?.cancel();
      countdownTimer = null;
    }
  }

  List<Map> get sessions {
    final lifecycles = (widget.status['tunnel_lifecycles'] as List? ?? [])
        .cast<Map>()
        .map((item) => {
              ...item,
              'lifecycle_state': item['state'],
              'lifecycle_message': item['message'],
              if (item['health_failures'] != null)
                'consecutive_failures': item['health_failures'],
            })
        .toList();
    final merged = <String, Map>{};
    for (final session
        in (widget.status['wgvpn_sessions'] as List? ?? []).cast<Map>()) {
      final role = session['is_active'] == true ? 'active' : 'passive';
      final key = '$role-${session['peer_device_id']}';
      final defaultState = session['approval_pending'] == true
          ? 'awaiting_approval'
          : session['health_state'] == 'degraded'
              ? 'recovering'
              : 'connected';
      merged[key] = {
        ...session,
        'role': role,
        'has_session': true,
        'lifecycle_state': defaultState,
      };
    }
    for (final lifecycle in lifecycles) {
      final state = lifecycle['lifecycle_state']?.toString() ?? '';
      if (state.isEmpty || state == 'not_established') {
        continue;
      }
      final role = lifecycle['role']?.toString() ?? 'active';
      final key = '$role-${lifecycle['peer_device_id']}';
      final existing = merged[key];
      merged[key] = {
        ...?existing,
        ...lifecycle,
        'role': role,
        'is_active': role == 'active',
        'has_session': existing?['has_session'] == true,
        'virtual_ip': existing?['virtual_ip'] ?? lifecycle['virtual_ip'],
        'peer_virtual_ip':
            existing?['peer_virtual_ip'] ?? lifecycle['peer_virtual_ip'],
        'health_state': state == 'recovering'
            ? 'degraded'
            : (existing?['health_state'] ?? 'connected'),
        'consecutive_failures': lifecycle['health_failures'] ??
            existing?['consecutive_failures'],
        'health_grace_deadline': lifecycle['health_grace_deadline'] ??
            existing?['health_grace_deadline'],
        'connected_at': existing?['connected_at'] ??
            lifecycle['connected_at'] ??
            lifecycle['updated_at'],
        'lifecycle_state': state,
        'lifecycle_message':
            lifecycle['lifecycle_message'] ?? existing?['lifecycle_message'],
      };
    }
    final list = merged.values.toList();
    list.sort((a, b) {
      final ta = (a['connected_at'] as num?)?.toInt() ?? 0;
      final tb = (b['connected_at'] as num?)?.toInt() ?? 0;
      return tb.compareTo(ta);
    });
    return list;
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
    final seconds = (currentTime - timestamp.toInt()).clamp(0, 1 << 30);
    final days = seconds ~/ 86400;
    final hours = (seconds % 86400) ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (days > 0) {
      return context
          .tr('已连接 {days} 天 {hours} 小时')
          .replaceAll('{days}', '$days')
          .replaceAll('{hours}', '$hours');
    }
    if (hours > 0) {
      return context
          .tr('已连接 {hours} 小时 {minutes} 分')
          .replaceAll('{hours}', '$hours')
          .replaceAll('{minutes}', '$minutes');
    }
    return context
        .tr('已连接 {minutes} 分钟')
        .replaceAll('{minutes}', '$minutes');
  }

  String formatGraceRemaining(int deadline) {
    final remaining = (deadline - currentTime).clamp(0, 1 << 30);
    final minutes = remaining ~/ 60;
    final seconds = remaining % 60;
    if (minutes > 0) {
      return '${minutes}m ${seconds.toString().padLeft(2, '0')}s';
    }
    return '${seconds}s';
  }

  String sourceUserLabel(BuildContext context, Map session) {
    final username = session['source_username']?.toString().trim() ?? '';
    if (username.isNotEmpty) return username;
    final email = session['source_email']?.toString().trim() ?? '';
    if (email.isNotEmpty) return email;
    if (session['source_user_id'] != null) {
      return context
          .tr('用户 #{id}')
          .replaceAll('{id}', '${session['source_user_id']}');
    }
    return context.tr('未知用户');
  }

  String badgeLabel(BuildContext context, Map session, bool ready) {
    final state = session['lifecycle_state']?.toString();
    if (state == 'connecting') {
      final attempt = session['attempt'];
      final max = session['max_attempts'] ?? 30;
      if (attempt is num && attempt > 0) {
        return context
            .tr('建立中 {attempt}/{max}')
            .replaceAll('{attempt}', '$attempt')
            .replaceAll('{max}', '$max');
      }
      return context.tr('正在连接');
    }
    if (state == 'awaiting_approval' || session['approval_pending'] == true) {
      return context.tr('等待对方同意');
    }
    if (state == 'recovering' || session['health_state'] == 'degraded') {
      return context.tr('网络异常重连中');
    }
    if (ready || state == 'connected') {
      return context.tr('已连接');
    }
    return context.tr('正在确认连接');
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
    final state = session['lifecycle_state']?.toString();
    final recovering =
        state == 'recovering' || session['health_state'] == 'degraded';
    final connecting = state == 'connecting';
    final awaitingApproval =
        state == 'awaiting_approval' || session['approval_pending'] == true;
    final ready = !recovering &&
        !connecting &&
        !awaitingApproval &&
        (session['has_session'] == true
            ? desktopSessionReady(session)
            : state == 'connected');
    final badgeColor = ready
        ? palette.success
        : connecting
            ? palette.accent
            : palette.warning;
    final failures = (session['consecutive_failures'] as num?)?.toInt() ?? 0;
    final graceDeadline = (session['health_grace_deadline'] as num?)?.toInt();
    final canDisconnect =
        session['has_session'] == true || state == 'connected' || recovering;
    final canCancel = !canDisconnect &&
        (connecting || awaitingApproval) &&
        session['is_active'] == true &&
        widget.onCancel != null;
    final peerTitle = peer != null
        ? deviceDisplayName(peer)
        : (session['peer_device_alias']?.toString().trim().isNotEmpty == true
            ? session['peer_device_alias'].toString().trim()
            : session['peer_device_name']?.toString().trim().isNotEmpty == true
                ? session['peer_device_name'].toString().trim()
                : context
                    .tr('未知设备 · ID {id}')
                    .replaceAll('{id}', '${session['peer_device_id']}'));
    final latencyText = session['health_state'] == 'degraded'
        ? context.tr('延迟超时')
        : session['latency_ms'] == null
            ? '${context.tr('延迟')} —'
            : '${context.tr('延迟')} ${session['latency_ms']} ms';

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
                        Text(peerTitle,
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w600)),
                        StatusBadge(badgeLabel(context, session, ready),
                            color: badgeColor,
                            backgroundColor:
                                palette.statusBackground(badgeColor)),
                      ]),
                  const SizedBox(height: 8),
                  DefaultTextStyle.merge(
                      style: TextStyle(
                          fontSize: 13,
                          color: FluentPalette.of(context).secondary),
                      child: Wrap(spacing: 16, runSpacing: 6, children: [
                        if (session['role'] == 'passive')
                          Text(context
                              .tr('来自 {user}')
                              .replaceAll('{user}', sourceUserLabel(context, session))),
                        Text(duration(context, session['connected_at'])),
                        Text(latencyText),
                        Text(
                            '↓ ${bytes(session['received_bytes'])} · ↑ ${bytes(session['transmitted_bytes'])}'),
                      ])),
                  if (recovering && (failures > 0 || graceDeadline != null))
                    Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(spacing: 16, runSpacing: 4, children: [
                          if (failures > 0)
                            Text(
                                context
                                    .tr('连续心跳失败：{count} 次')
                                    .replaceAll('{count}', '$failures'),
                                style: TextStyle(
                                    fontSize: 13, color: palette.warning)),
                          if (graceDeadline != null)
                            Text(
                                context
                                    .tr('正在重连，剩余尝试时间：{remaining}')
                                    .replaceAll('{remaining}',
                                        formatGraceRemaining(graceDeadline)),
                                style: TextStyle(
                                    fontSize: 13, color: palette.warning)),
                        ])),
                  if (!ready &&
                      (recovering ||
                          (session['lifecycle_message']?.toString().isNotEmpty ==
                              true)))
                    Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                            '${session['lifecycle_message'] ?? context.tr('连续健康检查失败，正在等待网络恢复')}',
                            style: TextStyle(
                                fontSize: 13,
                                color: connecting
                                    ? palette.secondary
                                    : palette.warning))),
                ])),
            if (recovering && session['is_active'] == true)
              TextButton(
                  onPressed: widget.busy ? null : () => widget.onRetry(session),
                  child: Text(context.tr('尝试重连'))),
            if (canCancel)
              TextButton(
                  onPressed: widget.busy ? null : () => widget.onCancel!(session),
                  child: Text(context.tr('取消'))),
            if (canDisconnect)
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
          : '${session['peer_device_alias'] ?? session['peer_device_name'] ?? session['peer_device_id']}',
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
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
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
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall)),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: SelectableText(entry.value,
                                        style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500))),
                                if (entry.value != '—' &&
                                    [
                                      context.tr('对端虚拟 IP'),
                                      context.tr('本机虚拟 IP')
                                    ].contains(entry.key))
                                  IconButton(
                                      tooltip: context.tr('复制地址'),
                                      onPressed: () =>
                                          widget.onCopy(entry.value),
                                      icon: const SourceIcon('CopyDocument',
                                          size: 14),
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 24, height: 24),
                                      padding: EdgeInsets.zero),
                              ])),
                      ])),
              if (peer != null && session['is_active'] == true)
                PublishedServicesTunnelSection(
                  services: extractPublishedServices(peer),
                  connected: session['has_session'] == true &&
                      session['approval_pending'] != true &&
                      session['lifecycle_state'] == 'connected',
                  peerVirtualIp: '${session['peer_virtual_ip'] ?? ''}',
                  exposedLanCidrs:
                      (session['exposed_lan_cidrs'] as List? ?? const [])
                          .map((e) => e.toString())
                          .where((e) => e.isNotEmpty)
                          .toList(),
                  onCopy: widget.onCopy,
                ),
            ]));
  }
}
