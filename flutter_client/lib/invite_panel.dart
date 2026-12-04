import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'localization.dart';

class InvitePanel extends StatefulWidget {
  const InvitePanel({super.key, required this.bridge, this.status});
  final ClientBridge bridge;
  final Map? status;

  @override
  State<InvitePanel> createState() => _InvitePanelState();
}

class _InvitePanelState extends State<InvitePanel> {
  int? deviceId;
  String code = '';
  String password = '';
  String? error;
  bool busy = true;
  bool refreshing = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    load();
    if (widget.status == null) {
      timer =
          Timer.periodic(const Duration(seconds: 3), (_) => refreshPassword());
    }
  }

  @override
  void didUpdateWidget(covariant InvitePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status != null) {
      password = widget.status!['invite_temporary_password']?.toString() ?? '';
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final status =
          widget.status ?? await widget.bridge.value('Status') as Map;
      if (!mounted) return;
      final id = status['device_id'] as int?;
      if (status['logged_in'] != true || id == null || id == 0) {
        throw ClientException(context.tr('请先登录并注册本机'));
      }
      deviceId = id;
      dynamic devices = await widget.bridge.value('GetDeviceList');
      if (devices is Map) devices = devices['data'];
      final local = (devices as List)
          .cast<Map>()
          .where((d) => d['device_id'] == id)
          .firstOrNull;
      var nextCode = local?['connect_code']?.toString() ?? '';
      if (nextCode.isEmpty) {
        final result = await widget.bridge
            .value('GenerateConnectCode', {'device_id': id}) as Map;
        nextCode = result['connect_code'] as String;
      }
      code = nextCode;
      password = status['invite_temporary_password']?.toString() ?? '';
      if (password.isEmpty) await saveNewPassword();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> saveNewPassword() async {
    final random = Random.secure();
    final next = List.generate(6, (_) => random.nextInt(10)).join();
    await widget.bridge.command(
        'SetDevicePassword', {'device_id': deviceId, 'password': next});
    password = next;
  }

  Future<void> rotatePassword() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await saveNewPassword();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refreshPassword() async {
    if (busy || refreshing || deviceId == null) return;
    refreshing = true;
    try {
      final status = await widget.bridge.value('Status') as Map;
      if (!mounted || busy) return;
      if (status['logged_in'] != true || status['device_id'] != deviceId) {
        setState(() {
          deviceId = null;
          code = '';
          password = '';
          error = context.tr('请先登录并注册本机');
        });
        return;
      }
      setState(() {
        password = status['invite_temporary_password']?.toString() ?? '';
        error = null;
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      refreshing = false;
    }
  }

  Future<void> copyInvite() async {
    await Clipboard.setData(ClipboardData(
        text:
            '${context.tr('设备代码')}: $code\n${context.tr('临时密码')}: $password'));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr('已复制'))));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null) ...[
            Text(error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
            TextButton(
                onPressed: busy ? null : load, child: Text(context.tr('重试'))),
          ],
          Text(context.tr('设备代码')),
          const SizedBox(height: 8),
          TextFormField(
              key: ValueKey('code-$code'), initialValue: code, readOnly: true),
          const SizedBox(height: 16),
          Text(context.tr('临时密码')),
          const SizedBox(height: 8),
          TextFormField(
              key: ValueKey('password-$password'),
              initialValue: password,
              readOnly: true),
          const SizedBox(height: 8),
          Text(context.tr('临时密码只能使用一次'),
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          FilledButton(
              onPressed:
                  busy || code.isEmpty || password.isEmpty || error != null
                      ? null
                      : copyInvite,
              child: Text(context.tr('复制邀请信息'))),
        ],
      );
}
