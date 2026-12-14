import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'localization.dart';
import 'client_style.dart';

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

  Future<void> copyInvite() => copyText([
        context.tr('✦ P2P Remote｜远程协助邀请'),
        '',
        '${context.tr('设备代码')}: $code',
        '${context.tr('临时密码')}: $password',
        '',
        '${context.tr('操作指引')}:',
        context.tr('1. 打开 P2P Remote，进入「远程协助」'),
        context.tr('2. 粘贴本邀请信息，点击「建立远程连接」'),
        '',
        context.tr('⚠ 临时密码仅可使用一次，请勿转发给无关人员。'),
      ].join('\n'));

  Future<void> copyText(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr('已复制'))));
    }
  }

  Widget inviteField(String key, String value, String tooltip) => TextFormField(
      key: ValueKey('$key-$value'),
      initialValue: value,
      readOnly: true,
      style: const TextStyle(
          fontFamily: desktopMonospace,
          fontFamilyFallback: desktopMonospaceFallback,
          fontSize: 17,
          letterSpacing: 1),
      decoration: InputDecoration(
          suffixIconConstraints:
              const BoxConstraints.tightFor(width: 36, height: 34),
          suffixIcon: IconButton(
              tooltip: context.tr(tooltip),
              padding: EdgeInsets.zero,
              icon: const SourceIcon('CopyDocument', size: 16),
              onPressed: busy || value.isEmpty || error != null
                  ? null
                  : () => copyText(value))));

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
          Text(context.tr('设备代码'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          inviteField('code', code, '复制设备代码'),
          const SizedBox(height: 12),
          Text(context.tr('临时密码'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          inviteField('password', password, '复制临时密码'),
          const SizedBox(height: 8),
          Text(context.tr('临时密码只能使用一次'),
              style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: FluentPalette.of(context).tertiary)),
          const SizedBox(height: 10),
          Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                  height: 38,
                  child: FilledButton(
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(148, 38)),
                      onPressed: busy ||
                              code.isEmpty ||
                              password.isEmpty ||
                              error != null
                          ? null
                          : copyInvite,
                      child: Text(context.tr('复制邀请信息'))))),
        ],
      );
}
