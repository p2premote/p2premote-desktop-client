import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'localization.dart';

class AutoKeepForm extends StatefulWidget {
  const AutoKeepForm({super.key, required this.bridge, required this.deviceId});
  final ClientBridge bridge;
  final int deviceId;
  @override
  State<AutoKeepForm> createState() => _AutoKeepFormState();
}

class _AutoKeepFormState extends State<AutoKeepForm> {
  bool loading = true;
  bool enabled = false;
  bool canEnable = false;
  bool pro = false;
  String state = '';
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final profile = await widget.bridge.value('GetUserProfile') as Map;
      final statuses = await widget.bridge.value('GetAutoKeepStatuses') as List;
      final snapshot = await widget.bridge.value('Status') as Map;
      final current = statuses
          .cast<Map>()
          .where((entry) => entry['target_device_id'] == widget.deviceId)
          .firstOrNull;
      final lifecycle = (snapshot['tunnel_lifecycles'] as List? ?? [])
          .cast<Map>()
          .where((entry) => entry['peer_device_id'] == widget.deviceId)
          .firstOrNull;
      if (!mounted) return;
      setState(() {
        enabled = current?['enabled'] == true;
        state = current?['state']?.toString() ?? 'stopped';
        pro = profile['is_pro'] == true;
        canEnable = lifecycle?['role'] == 'active' &&
            lifecycle?['state'] == 'connected';
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> save(bool value) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SetAutoKeep',
          {'target_device_id': widget.deviceId, 'enabled': value});
      await load();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(context.tr('持续连接')),
        content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (loading) const LinearProgressIndicator(),
              if (error != null)
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              SwitchListTile(
                title: Text(context.tr('断线后自动重连')),
                value: enabled,
                onChanged:
                    loading || (!enabled && (!pro || !canEnable)) ? null : save,
              ),
              if (!pro && !enabled) Text(context.tr('启用持续连接需要 Pro 会员')),
              if (!canEnable && !enabled)
                Text(context.tr('先从本机主动连接此设备，再启用持续连接')),
              Text(context.tr(switch (state) {
                'active' => '持续连接已启用',
                'waiting_network' => '等待网络恢复',
                'waiting_peer_online' => '等待对端上线',
                'paused_remote_stop' => '对端已停止连接，自动重连已暂停',
                _ => '持续连接已关闭',
              })),
            ])),
        actions: [
          TextButton(
              onPressed: loading ? null : load, child: Text(context.tr('刷新'))),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.tr('关闭'))),
        ],
      );
}
