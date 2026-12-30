import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';
import 'published_services.dart';

/// 主界面侧边栏独立「防火墙」拦截记录看板（数据驻留后台 service 内存，最多保留 7 天）。
class FirewallBlocksPanel extends StatefulWidget {
  const FirewallBlocksPanel({
    super.key,
    required this.bridge,
    this.devices = const [],
    this.onOpenAccessControl,
  });

  final ClientBridge bridge;
  final List<Map<String, dynamic>> devices;
  final Future<void> Function()? onOpenAccessControl;

  @override
  State<FirewallBlocksPanel> createState() => _FirewallBlocksPanelState();
}

class _FirewallBlocksPanelState extends State<FirewallBlocksPanel> {
  bool loading = true;
  bool loadFailed = false;
  bool snapshotRefreshFailed = false;
  bool busy = false;
  String? error;
  String? notice;

  String mode = 'detail'; // 'detail' | 'count_only'
  int localDropped = 0;
  int forwardDropped = 0;
  bool policyApplied = true;
  Map<String, dynamic> policy = const {};
  List<String> activeTunnelRoutes = const [];
  List<Map<String, dynamic>> items = const [];

  String scopeFilter = 'all'; // 'all' | 'local' | 'forward'
  String protoFilter = 'all';
  final TextEditingController searchCtrl = TextEditingController();
  String? pendingConfirmKey;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    searchCtrl.dispose();
    super.dispose();
  }

  String _itemKey(Map<String, dynamic> item) =>
      '${item['src_ip']}|${item['scope']}|${item['dst_ip']}|${item['protocol']}|${item['dst_port']}';

  String _friendlyError(Object e) {
    if (ClientException.matchesCode(e, 'SCOPE_EXPANDED_BY_ANY')) {
      return context.tr('规则已变更，转发 Any 规则也将适用于此主机。请重新确认。');
    }
    return context.tr('操作失败，请稍后重试');
  }

  Future<void> load() async {
    final gen = ++_loadGeneration;
    setState(() {
      loading = true;
      loadFailed = false;
      error = null;
    });
    try {
      final raw = await widget.bridge.value('GetFirewallBlocks');
      if (!mounted || gen != _loadGeneration) return;
      _applySnapshot(raw);
      setState(() {
        loading = false;
        loadFailed = false;
        if (snapshotRefreshFailed) {
          snapshotRefreshFailed = false;
          notice = null;
        }
      });
    } catch (e) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        loading = false;
        loadFailed = true;
        error = _friendlyError(e);
      });
    }
  }

  void _applySnapshot(dynamic raw) {
    if (raw is! Map) return;
    mode = (raw['mode']?.toString() ?? 'detail');
    localDropped = (raw['local_dropped'] as num?)?.toInt() ?? 0;
    forwardDropped = (raw['forward_dropped'] as num?)?.toInt() ?? 0;
    policyApplied = raw['policy_applied'] != false;
    policy = raw['policy'] is Map
        ? Map<String, dynamic>.from(raw['policy'] as Map)
        : <String, dynamic>{};
    activeTunnelRoutes = (raw['active_tunnel_routes'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
    items = (raw['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  String _resolvePeerName(Map<String, dynamic> item) {
    final peerId = (item['peer_device_id'] as num?)?.toInt();
    if (peerId != null) {
      for (final d in widget.devices) {
        if ((d['device_id'] as num?)?.toInt() == peerId) {
          final alias = d['device_alias']?.toString().trim() ?? '';
          final name = d['device_name']?.toString().trim() ?? '';
          if (alias.isNotEmpty) return alias;
          if (name.isNotEmpty) return name;
        }
      }
    }
    final fallback = item['peer_name']?.toString().trim() ?? '';
    if (fallback.isNotEmpty) return fallback;
    return context.tr('未知来源');
  }

  List<String> _peerRoutesForItem(Map<String, dynamic> item) {
    final raw = item['peer_routes'];
    if (raw is List) {
      return raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    }
    return activeTunnelRoutes;
  }

  bool _isCoveredByPolicy(Map<String, dynamic> item) {
    if (item['diagnostic'] == true) return false;
    final scope = (item['scope']?.toString() ?? 'local').toLowerCase();
    final proto = (item['protocol']?.toString() ?? '').toLowerCase();
    final port = (item['dst_port'] as num?)?.toInt() ?? 0;
    final dstIp = item['dst_ip']?.toString() ?? '';

    if (proto == 'icmp') {
      final rules = policy['rules'];
      if (rules is! List) {
        return policy['allow_ping'] == true && scope == 'local';
      }
      final cidrs = extractForwardingCidrs(policy);
      for (final r in rules) {
        if (r is! Map) continue;
        final target = (r['target']?.toString() ?? '').trim().toLowerCase();
        final rProto = (r['protocol']?.toString() ?? '').toLowerCase();
        final rPortAny = r['port_any'] == true;
        final protoHit = rProto == 'icmp' || (rProto == 'any' && rPortAny);
        if (!protoHit) continue;
        if (scope == 'local' && target == 'local') return true;
        if (scope == 'forward' && ipInCidrs(dstIp, cidrs)) {
          if (target == 'any' ||
              (target != 'local' && ipInCidrs(dstIp, [target]))) {
            return true;
          }
        }
      }
      return false;
    }

    if (scope == 'local') {
      return isInboundPortAllowed(policy, proto, port);
    }
    return isForwardedPortAllowed(policy, dstIp, proto, port);
  }

  List<Map<String, dynamic>> _filteredItems() {
    final q = searchCtrl.text.trim().toLowerCase();
    final list = items.where((item) {
      final scope = (item['scope']?.toString() ?? 'local').toLowerCase();
      final proto = (item['protocol']?.toString() ?? '').toLowerCase();
      if (scopeFilter != 'all' && scope != scopeFilter) return false;
      if (protoFilter != 'all' && proto != protoFilter) return false;
      if (q.isNotEmpty) {
        final peer = _resolvePeerName(item).toLowerCase();
        final hay =
            '$peer ${item['src_ip']} ${item['dst_ip']} $proto ${item['dst_port']}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
    if (pendingConfirmKey == null) {
      list.sort((a, b) {
        final ta = (a['last_seen_ms'] as num?)?.toInt() ?? 0;
        final tb = (b['last_seen_ms'] as num?)?.toInt() ?? 0;
        return tb.compareTo(ta);
      });
    }
    return list;
  }

  void _onFilterChanged() {
    if (pendingConfirmKey != null) {
      final visible = _filteredItems();
      if (!visible.any((e) => _itemKey(e) == pendingConfirmKey)) {
        pendingConfirmKey = null;
      }
    }
    setState(() {});
  }

  Future<void> _clearAll() async {
    _loadGeneration++;
    setState(() {
      busy = true;
      error = null;
      notice = null;
    });
    try {
      await widget.bridge.value('ClearFirewallBlocks');
      if (!mounted) return;
      pendingConfirmKey = null;
      notice = context.tr('记录已清空，规则不变');
      await load();
    } catch (e) {
      if (!mounted) return;
      setState(() => error = _friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _confirmAllow(Map<String, dynamic> item) async {
    _loadGeneration++;
    setState(() {
      busy = true;
      error = null;
      notice = null;
      snapshotRefreshFailed = false;
    });
    try {
      final key = _itemKey(item);
      final scope = (item['scope']?.toString() ?? 'local').toLowerCase();
      final dstIp = item['dst_ip']?.toString() ?? '';
      final proto = (item['protocol']?.toString() ?? 'tcp').toLowerCase();
      final port = (item['dst_port'] as num?)?.toInt() ?? 0;
      final expectedAnyRules = scope == 'forward'
          ? extractForwardingAnyRules(policy)
          : <Map<String, dynamic>>[];
      final raw = await widget.bridge.value('AllowFirewallBlock', {
        'scope': scope,
        'dst_ip': dstIp,
        'protocol': proto,
        'port': port,
        'expected_any_rules': expectedAnyRules,
      });
      if (!mounted) return;
      final responseMap = raw is Map ? raw : const <String, dynamic>{};
      final hasRefreshFlag = responseMap.containsKey('snapshot_refreshed');
      final snapshotRefreshed = !hasRefreshFlag
          ? true
          : (responseMap['snapshot_refreshed'] == true &&
              (responseMap['snapshot'] is Map || responseMap['items'] is List));
      pendingConfirmKey = null;

      if (snapshotRefreshed) {
        final snap = responseMap['snapshot'] is Map
            ? responseMap['snapshot']
            : responseMap;
        _applySnapshot(snap);
        if (responseMap['policy'] is Map && policy.isEmpty) {
          policy = Map<String, dynamic>.from(responseMap['policy'] as Map);
        }
        if (responseMap.containsKey('policy_applied')) {
          policyApplied = responseMap['policy_applied'] != false;
        }
        snapshotRefreshFailed = false;
        final updatedItem = items.cast<Map<String, dynamic>?>().firstWhere(
              (e) => e != null && _itemKey(e) == key,
              orElse: () => null,
            );
        final hasRoute = scope == 'local' ||
            (updatedItem != null &&
                ipInCidrs(dstIp, _peerRoutesForItem(updatedItem)));
        notice = !policyApplied
            ? context.tr('规则已保存，尚未生效，请重试')
            : hasRoute
                ? context.tr('放行规则已生效')
                : context.tr('规则已保存，重连隧道后生效');
      } else {
        // 放行写入已提交但拦截快照刷新失败：保留现有列表，先同步新策略并提示只读重试刷新。
        policyApplied = responseMap['policy_applied'] != false;
        if (responseMap['policy'] is Map) {
          policy = Map<String, dynamic>.from(responseMap['policy'] as Map);
        }
        snapshotRefreshFailed = true;
        notice = context.tr('已保存，记录刷新失败');
      }
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      final friendly = _friendlyError(e);
      if (ClientException.matchesCode(e, 'SCOPE_EXPANDED_BY_ANY')) {
        pendingConfirmKey = null;
        await load();
        if (!mounted) return;
      }
      setState(() => error = friendly);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String _formatAgo(int lastSeenMs) {
    if (lastSeenMs <= 0) return '—';
    final diffSec =
        ((DateTime.now().millisecondsSinceEpoch - lastSeenMs) / 1000).floor();
    if (diffSec < 60) return '${diffSec < 1 ? 1 : diffSec} ${context.tr('秒前')}';
    if (diffSec < 3600) return '${diffSec ~/ 60} ${context.tr('分钟前')}';
    if (diffSec < 86400) return '${diffSec ~/ 3600} ${context.tr('小时前')}';
    return '${diffSec ~/ 86400} ${context.tr('天前')}';
  }

  String _formatRuleSummary(Map rule) =>
      formatAccessRuleSummary(context, Map<String, dynamic>.from(rule));

  void _showRulesDialog() {
    final rawRules =
        (policy['rules'] as List? ?? const []).whereType<Map>().toList();
    showClientDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('放行规则')),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (rawRules.isEmpty)
                  Text(context.tr('暂无自定义规则'),
                      style: Theme.of(ctx).textTheme.bodySmall)
                else
                  for (final r in rawRules)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: FluentPalette.of(ctx).surface,
                          borderRadius: BorderRadius.circular(6),
                          border:
                              Border.all(color: FluentPalette.of(ctx).stroke),
                        ),
                        child: Text(_formatRuleSummary(r),
                            style: const TextStyle(fontSize: 12.5)),
                      ),
                    ),
              ],
            ),
          ),
        ),
        actions: [
          if (widget.onOpenAccessControl != null)
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                setState(() => pendingConfirmKey = null);
                await widget.onOpenAccessControl?.call();
                if (mounted) await load();
              },
              child: Text(context.tr('编辑规则')),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.tr('关闭')),
          ),
        ],
      ),
    );
  }

  Widget _recordRow({
    required Widget source,
    required Widget destination,
    required Widget protocol,
    required Widget count,
    required Widget lastSeen,
    required Widget action,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(children: [
        Expanded(flex: 3, child: source),
        Expanded(flex: 3, child: destination),
        Expanded(flex: 2, child: protocol),
        SizedBox(width: 72, child: count),
        SizedBox(width: 76, child: lastSeen),
        SizedBox(
          width: 108,
          child: Align(alignment: Alignment.centerRight, child: action),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final filterStyle = Theme.of(context).textTheme.bodyMedium;
    final isCountOnly = mode == 'count_only';
    final totalDrops = localDropped + forwardDropped;
    final uniquePeers = items
        .map((e) => e['src_ip']?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet()
        .length;
    final ruleCount = (policy['rules'] as List? ?? const []).length;
    final hasFilter = scopeFilter != 'all' ||
        protoFilter != 'all' ||
        searchCtrl.text.trim().isNotEmpty;
    final filtered = _filteredItems();

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('防火墙拦截记录'),
                  style: desktopHeadingStyle(context, 18),
                ),
              ),
              OutlinedButton(
                onPressed: loading ? null : _showRulesDialog,
                child: Text('${context.tr('放行规则')} ($ruleCount)'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: loading || busy ? null : load,
                child: Text(context.tr('刷新')),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: loading || busy ? null : _clearAll,
                child: Text(context.tr('清空记录')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: palette.elevated,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: palette.stroke),
            ),
            child: Wrap(
              spacing: 18,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(context.tr('拦截总计'),
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(width: 6),
                  Text('$totalDrops',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: palette.danger)),
                  const SizedBox(width: 6),
                  Text(
                      '(${context.tr('本机')} $localDropped · ${context.tr('转发')} $forwardDropped)',
                      style: Theme.of(context).textTheme.bodySmall),
                ]),
                if (!isCountOnly) ...[
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(context.tr('记录数'),
                        style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(width: 6),
                    Text('${items.length}',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ]),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(context.tr('来源设备'),
                        style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(width: 6),
                    Text('$uniquePeers',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ]),
                ],
                Text(
                  context.tr('重启或清空后重新计数 · 明细保留 7 天'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (loading || busy) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
          ],
          if (error != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
                if (loadFailed)
                  TextButton(
                    onPressed: loading || busy ? null : load,
                    child: Text(context.tr('重试刷新')),
                  ),
              ],
            ),
          ],
          if (notice != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    notice!,
                    style: TextStyle(
                      color: snapshotRefreshFailed
                          ? palette.warning
                          : palette.success,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                if (snapshotRefreshFailed)
                  TextButton(
                    onPressed: loading || busy ? null : load,
                    child: Text(context.tr('重试刷新')),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          if (isCountOnly)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: palette.elevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: palette.stroke),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.tr('仅支持统计拦截次数'),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(
                    context.tr('无法查看来源设备和端口。'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<String>(
                  style: SegmentedButton.styleFrom(textStyle: filterStyle),
                  segments: [
                    ButtonSegment(value: 'all', label: Text(context.tr('全部'))),
                    ButtonSegment(
                        value: 'local', label: Text(context.tr('本机'))),
                    ButtonSegment(
                        value: 'forward', label: Text(context.tr('其他设备（转发）'))),
                  ],
                  selected: {scopeFilter},
                  onSelectionChanged: (s) {
                    scopeFilter = s.first;
                    _onFilterChanged();
                  },
                ),
                SizedBox(
                  width: 120,
                  child: DropdownButtonFormField<String>(
                    style: filterStyle,
                    value: protoFilter,
                    isDense: true,
                    isExpanded: true,
                    dropdownColor: Theme.of(context).cardColor,
                    decoration: const InputDecoration(
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    items: [
                      DropdownMenuItem(
                          value: 'all', child: Text(context.tr('全部协议'))),
                      const DropdownMenuItem(value: 'tcp', child: Text('TCP')),
                      const DropdownMenuItem(value: 'udp', child: Text('UDP')),
                      const DropdownMenuItem(
                          value: 'icmp', child: Text('ICMP Ping')),
                      DropdownMenuItem(
                          value: 'other', child: Text(context.tr('其他流量'))),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      protoFilter = v;
                      _onFilterChanged();
                    },
                  ),
                ),
                SizedBox(
                  width: 210,
                  child: TextField(
                    style: filterStyle,
                    controller: searchCtrl,
                    onChanged: (_) => _onFilterChanged(),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      hintText: context.tr('搜索设备、IP 或端口'),
                      hintStyle:
                          filterStyle?.copyWith(color: palette.secondary),
                    ),
                  ),
                ),
                if (hasFilter)
                  TextButton(
                    onPressed: () {
                      scopeFilter = 'all';
                      protoFilter = 'all';
                      searchCtrl.clear();
                      _onFilterChanged();
                    },
                    child: Text(context.tr('重置筛选')),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: palette.elevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: palette.stroke),
                ),
                child: Column(children: [
                  DefaultTextStyle(
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(
                        color: palette.secondary, fontWeight: FontWeight.w600),
                    child: _recordRow(
                      source: Text(context.tr('来源设备 / IP')),
                      destination: Text(context.tr('目标 IP')),
                      protocol: Text(context.tr('协议 / 目标端口')),
                      count: Text(context.tr('拦截次数')),
                      lastSeen: Text(context.tr('最近拦截')),
                      action: Text(context.tr('状态 / 操作')),
                    ),
                  ),
                  Divider(height: 1, color: palette.divider),
                  Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(context.tr('暂无拦截记录'),
                                  style: Theme.of(context).textTheme.bodySmall),
                            )
                          : ListView.separated(
                              itemCount: filtered.length,
                              separatorBuilder: (_, __) =>
                                  Divider(height: 1, color: palette.divider),
                              itemBuilder: (ctx, i) {
                                final item = filtered[i];
                                final key = _itemKey(item);
                                final scope =
                                    (item['scope']?.toString() ?? 'local')
                                        .toLowerCase();
                                final proto =
                                    (item['protocol']?.toString() ?? '')
                                        .toLowerCase();
                                final port =
                                    (item['dst_port'] as num?)?.toInt() ?? 0;
                                final count =
                                    (item['count'] as num?)?.toInt() ?? 0;
                                final dstIp = item['dst_ip']?.toString() ?? '';
                                final srcIp = item['src_ip']?.toString() ?? '';
                                final lastMs =
                                    (item['last_seen_ms'] as num?)?.toInt() ??
                                        0;
                                final diagnostic = item['diagnostic'] == true;
                                final covered = _isCoveredByPolicy(item);
                                final confirming = pendingConfirmKey == key &&
                                    !covered &&
                                    !diagnostic;
                                final hasRoute = scope == 'local' ||
                                    ipInCidrs(dstIp, _peerRoutesForItem(item));
                                final isNewCidr = scope == 'forward' &&
                                    !ipInCidrs(
                                        dstIp, extractForwardingCidrs(policy));

                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _recordRow(
                                      source: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(_resolvePeerName(item),
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w600)),
                                          Text(srcIp,
                                              style: Theme.of(ctx)
                                                  .textTheme
                                                  .bodySmall),
                                        ],
                                      ),
                                      destination: Wrap(
                                        spacing: 6,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: (scope == 'local'
                                                      ? palette.accent
                                                      : palette.warning)
                                                  .withOpacity(0.14),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              context.tr(scope == 'local'
                                                  ? '本机'
                                                  : '转发'),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: scope == 'local'
                                                    ? palette.accent
                                                    : palette.warning,
                                              ),
                                            ),
                                          ),
                                          Text(dstIp),
                                        ],
                                      ),
                                      protocol: proto == 'other'
                                          ? Tooltip(
                                              message: context.tr(
                                                  '其他协议或未识别的报文'),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Wrap(
                                                    spacing: 4,
                                                    crossAxisAlignment:
                                                        WrapCrossAlignment
                                                            .center,
                                                    children: [
                                                      Text(context.tr('其他流量')),
                                                      Icon(Icons.info_outline,
                                                          size: 14,
                                                          color: palette
                                                              .secondary),
                                                    ],
                                                  ),
                                                  Text(context.tr('无端口信息'),
                                                      style: Theme.of(ctx)
                                                          .textTheme
                                                          .bodySmall),
                                                ],
                                              ),
                                            )
                                          : Text(proto == 'icmp'
                                              ? 'ICMP Ping'
                                              : '${proto.toUpperCase()} ${port > 0 ? port : '—'}'),
                                      count: Text('$count ${context.tr('次')}',
                                          style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: palette.danger)),
                                      lastSeen: Text(_formatAgo(lastMs),
                                          style: Theme.of(ctx)
                                              .textTheme
                                              .bodySmall),
                                      action: diagnostic
                                          ? Text(context.tr('仅诊断'),
                                              style: Theme.of(ctx)
                                                  .textTheme
                                                  .bodySmall)
                                          : covered
                                              ? Text(context.tr('已有放行规则'),
                                                  style: TextStyle(
                                                      fontSize: 12,
                                                      color: palette.success))
                                              : FilledButton(
                                                  onPressed: busy || loading
                                                      ? null
                                                      : () => setState(() =>
                                                          pendingConfirmKey =
                                                              key),
                                                  child:
                                                      Text(context.tr('放行此项')),
                                                ),
                                    ),
                                    if (confirming)
                                      Container(
                                        color: palette.accentLight,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 14, vertical: 10),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    '${context.tr('将新增规则')}：${scope == 'local' ? context.tr('本机') : '$dstIp/32'} · ${proto == 'icmp' ? 'ICMP Ping' : '${proto.toUpperCase()} $port'}（${context.tr('对所有连接对端生效')}）',
                                                    style: const TextStyle(
                                                        fontSize: 12.5,
                                                        fontWeight:
                                                            FontWeight.w500),
                                                  ),
                                                  if (scope == 'forward' &&
                                                      !hasRoute)
                                                    Text(
                                                      context.tr(
                                                          '保存后需重连隧道才能生效。'),
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          color:
                                                              palette.warning),
                                                    ),
                                                  if (isNewCidr &&
                                                      extractForwardingAnyRules(
                                                              policy)
                                                          .isNotEmpty)
                                                    Text(
                                                      context.tr(
                                                          '转发 Any 规则也将适用于此主机。'),
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          color:
                                                              palette.warning),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: busy
                                                  ? null
                                                  : () => setState(() =>
                                                      pendingConfirmKey = null),
                                              child: Text(context.tr('取消')),
                                            ),
                                            const SizedBox(width: 6),
                                            FilledButton(
                                              onPressed: busy || loading
                                                  ? null
                                                  : () => _confirmAllow(item),
                                              child: Text(context.tr('确认放行')),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                );
                              },
                            )),
                ]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
