import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'localization.dart';

class LoginSessions extends StatefulWidget {
  const LoginSessions({super.key, required this.bridge});
  final ClientBridge bridge;
  @override
  State<LoginSessions> createState() => _LoginSessionsState();
}

class _LoginSessionsState extends State<LoginSessions> {
  List<Map> rows = [];
  bool busy = true;
  bool failed = false;
  bool refreshFailedAfterRevoke = false;
  String? notice;
  String? error;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  /// 只读刷新登录设备列表，不触发任何写操作。
  Future<void> refresh() async {
    setState(() {
      busy = true;
      failed = false;
      error = null;
    });
    try {
      final result = await widget.bridge.value('GetLoginSessions') as List;
      if (!mounted) return;
      setState(() {
        rows = result.cast<Map>();
        failed = false;
        refreshFailedAfterRevoke = false;
        notice = null;
        error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (rows.isEmpty) {
          failed = true;
        } else if (!refreshFailedAfterRevoke) {
          error = context.tr('刷新登录设备列表失败，请重试');
        }
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// 吊销指定会话并随后只读刷新列表；若吊销已提交但刷新失败，保留已提交状态并提供只读重试刷新。
  Future<void> revoke(String id) async {
    setState(() {
      busy = true;
      error = null;
      notice = null;
      refreshFailedAfterRevoke = false;
    });
    try {
      await widget.bridge.value('RevokeLoginSession', {'id': id});
    } catch (_) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = context.tr('退出登录失败，请重试');
      });
      return;
    }
    if (!mounted) return;
    rows = rows
        .where((row) =>
            id == 'others' ? row['current'] == true : row['id'] != id)
        .toList();
    try {
      final result = await widget.bridge.value('GetLoginSessions') as List;
      if (!mounted) return;
      setState(() {
        rows = result.cast<Map>();
        failed = false;
        refreshFailedAfterRevoke = false;
        notice = null;
        busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        busy = false;
        failed = false;
        refreshFailedAfterRevoke = true;
        notice = context.tr('已退出登录，但设备列表刷新失败');
      });
    }
  }

  String name(Map row) {
    final label = (row['name'] ?? '').toString().trim();
    return label.isEmpty ? context.tr('未命名设备') : label;
  }

  String time(Map row) {
    final date = DateTime.tryParse(row['created_at'].toString())?.toLocal();
    return date == null ? '—' : date.toString().substring(0, 19);
  }

  String subtitle(BuildContext context, Map row) {
    final parts = <String>[];
    final sys = (row['system_version'] ?? '').toString().trim();
    final ip = (row['lan_ip'] ?? '').toString().trim();
    if (sys.isNotEmpty) parts.add(sys);
    if (ip.isNotEmpty) parts.add(ip);
    parts.add('${context.tr('登录时间')} · ${time(row)}');
    return parts.join(' · ');
  }

  Future<void> confirm([Map? row]) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(row == null ? context.tr('退出其他所有设备') : name(row)),
        content: Text(row == null
            ? context.tr('仅保留当前登录，退出其他所有设备并断开相关远程连接？')
            : '${time(row)}\n${context.tr('退出该登录并断开相关远程连接？')}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('取消'))),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error),
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('退出登录'))),
        ],
      ),
    );
    if (mounted && accepted == true) {
      await revoke(row == null ? 'others' : row['id'] as String);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final refreshButton = IconButton(
        tooltip: context.tr('刷新'),
        onPressed: busy ? null : refresh,
        icon: const Icon(Icons.refresh));
    final content = Column(children: [
      if (busy) const LinearProgressIndicator(),
      if (notice != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  notice!,
                  style: TextStyle(color: colors.primary, fontSize: 13),
                ),
              ),
              if (refreshFailedAfterRevoke)
                TextButton(
                  onPressed: busy ? null : refresh,
                  child: Text(context.tr('重试刷新')),
                ),
            ],
          ),
        ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  error!,
                  style: TextStyle(color: colors.error, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: busy ? null : refresh,
                child: Text(context.tr('重试刷新')),
              ),
            ],
          ),
        ),
      Expanded(
          child: failed
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(context.tr('无法更新登录设备，请重试')),
                  TextButton(
                      onPressed: refresh, child: Text(context.tr('重试')))
                ]))
              : ListView.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, index) =>
                      const Divider(height: 1, indent: 16, endIndent: 16),
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final current = row['current'] == true;
                    return ListTile(
                      leading:
                          Icon(Icons.devices_outlined, color: colors.primary),
                      title: Text(name(row),
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(subtitle(context, row),
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      isThreeLine: false,
                      trailing: current
                          ? Text(context.tr('当前登录'),
                              style: TextStyle(
                                  color: colors.primary,
                                  fontWeight: FontWeight.w600))
                          : TextButton(
                              onPressed: busy ? null : () => confirm(row),
                              child: Text(context.tr('退出登录'))),
                    );
                  })),
      const Divider(height: 1),
      Padding(
          padding: const EdgeInsets.all(16),
          child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: colors.error),
              onPressed: busy || !rows.any((r) => r['current'] == false)
                  ? null
                  : () => confirm(),
              icon: const Icon(Icons.logout, size: 18),
              label: Text(context.tr('退出其他所有设备')))),
    ]);
    return Dialog(
        child: SizedBox(
            width: 540,
            height: 440,
            child: Column(children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                  child: Row(children: [
                    Expanded(
                        child: Text(context.tr('登录设备管理'),
                            style: Theme.of(context).textTheme.titleLarge)),
                    refreshButton,
                    IconButton(
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close)),
                  ])),
              const Divider(height: 1),
              Expanded(child: content),
            ])));
  }
}
