import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'localization.dart';
import 'invite_panel.dart';
import 'client_style.dart';
import 'desktop_device_panel.dart';
import 'connection_display.dart';
import 'device_display.dart';

class AssistanceForm extends StatefulWidget {
  const AssistanceForm(
      {super.key,
      required this.bridge,
      this.embedded = false,
      this.available = true,
      this.status = const {},
      this.devices = const [],
      this.onNetworkHelp});
  final ClientBridge bridge;
  final bool embedded;
  final bool available;
  final Map status;
  final List<Map<String, dynamic>> devices;
  final VoidCallback? onNetworkHelp;
  @override
  State<AssistanceForm> createState() => _AssistanceFormState();
}

class _AssistanceFormState extends State<AssistanceForm> {
  final code = TextEditingController();
  final password = TextEditingController();
  final invitation = TextEditingController();
  Map<String, dynamic>? verifiedDevice;
  String? error;
  bool busy = false;

  Future<void> pasteInvite() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
      final parsed = await widget.bridge.value('ParseInviteInfo', {
        'input': clipboard?.text ?? '',
      });
      if (!mounted) return;
      if (parsed == null) {
        setState(() => error = context.tr('邀请信息格式不正确'));
      } else {
        code.text = parsed['deviceCode'] as String;
        password.text = parsed['temporaryPassword'] as String;
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    code.dispose();
    password.dispose();
    invitation.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    if (!widget.available) return;
    if (widget.embedded) {
      try {
        final parsed = await widget.bridge
            .value('ParseInviteInfo', {'input': invitation.text});
        if (parsed == null) {
          if (mounted) setState(() => error = context.tr('邀请信息格式不正确'));
          return;
        }
        code.text = parsed['deviceCode'] as String;
        password.text = parsed['temporaryPassword'] as String;
      } catch (failure) {
        if (mounted) setState(() => error = failure.toString());
        return;
      }
    }
    if (code.text.trim().isEmpty || password.text.isEmpty) {
      setState(() => error = context.tr('请填写连接码和一次性密码'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result =
          await widget.bridge.command('StartAnonymousActiveTunnelJob', {
        'connect_code': code.text.trim(),
        'temporary_password': password.text,
      });
      if (mounted) {
        if (widget.embedded) {
          final data = (result['c'] as Map?)?['data'] as Map?;
          if (data?['device'] is Map) {
            setState(() => verifiedDevice =
                Map<String, dynamic>.from(data!['device'] as Map));
          }
        } else {
          Navigator.pop(context);
        }
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      final tasks =
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ClientPanel(
            title: context.tr('邀请对方远程协助'),
            titleStyle: desktopHeadingStyle(context, 20),
            padding: 24,
            child: InvitePanel(
                bridge: widget.bridge,
                status: widget.status.isEmpty ? null : widget.status)),
        ClientPanel(
            title: context.tr('连接对方电脑'),
            titleStyle: desktopHeadingStyle(context, 20),
            padding: 24,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(context.tr('邀请信息')),
                  const SizedBox(height: 8),
                  TextField(
                      controller: invitation,
                      minLines: 5,
                      maxLines: 5,
                      maxLength: 200,
                      decoration: InputDecoration(
                          hintText: context.tr('请粘贴对方发来的邀请信息'))),
                  if (error != null)
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  if (busy) const LinearProgressIndicator(),
                  const SizedBox(height: 16),
                  FilledButton(
                      onPressed: busy || !widget.available ? null : connect,
                      child: Text(context.tr('建立远程连接'))),
                ])),
      ]);
      return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: LayoutBuilder(builder: (context, constraints) {
            if (MediaQuery.sizeOf(context).width <= 960) {
              return ListView(children: [tasks, contextPanel()]);
            }
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                      width: constraints.maxWidth >= 850 ? 360 : 320,
                      child: SingleChildScrollView(child: tasks)),
                  const SizedBox(width: 16),
                  Expanded(child: contextPanel()),
                ]);
          }));
    }
    return DefaultTabController(
        length: 2,
        child: AlertDialog(
          title: Text(context.tr('远程协助')),
          content: SizedBox(
              width: 420,
              height: 390,
              child: Column(children: [
                TabBar(tabs: [
                  Tab(text: context.tr('发起协助')),
                  Tab(text: context.tr('接收协助')),
                ]),
                const SizedBox(height: 16),
                Expanded(
                    child: TabBarView(children: [
                  SingleChildScrollView(child: connectForm()),
                  SingleChildScrollView(
                      child: InvitePanel(bridge: widget.bridge)),
                ])),
              ])),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(context),
                child: Text(context.tr('关闭'))),
          ],
        ));
  }

  Widget contextPanel() {
    final device = verifiedDevice ??
        widget.devices
            .where((d) => d['device_id'] == widget.status['device_id'])
            .firstOrNull;
    if (device == null) {
      return ClientPanel(
          child: Padding(
              padding: const EdgeInsets.all(40),
              child: Text(context.tr('暂未找到本设备，请先确认后台服务已启动并完成设备注册'))));
    }
    final job = (widget.status['active_tunnel_jobs'] as List? ?? [])
        .cast<Map>()
        .where((j) => j['peer_device_id'] == device['device_id'])
        .firstOrNull;
    final session = (widget.status['wgvpn_sessions'] as List? ?? [])
        .cast<Map>()
        .where((s) => s['peer_device_id'] == device['device_id'])
        .firstOrNull;
    final address = session?['peer_virtual_ip']?.toString() ?? '';
    final ready = session != null && desktopSessionReady(session);
    final running = job?['state'] == 'running' || job?['state'] == 'waiting';
    final content =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Row(children: [
            DeviceAvatar(device, size: 48),
            const SizedBox(width: 16),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(
                      context
                          .tr(verifiedDevice == null ? '本机设备 · 等待协助' : '远程设备'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600, letterSpacing: .36)),
                  Text(deviceDisplayName(device),
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(letterSpacing: -.33)),
                  const SizedBox(height: 5),
                  Text(
                      '${device['device_name'] ?? ''} · ${device['device_type'] ?? ''}',
                      style:
                          TextStyle(color: FluentPalette.of(context).secondary))
                ])),
            if (running)
              TextButton(
                  onPressed: busy
                      ? null
                      : () => cancelContext(device['device_id'] as int),
                  child: Text(context.tr('取消建立'))),
          ])),
      const Divider(),
      const SizedBox(height: 22),
      sectionTitle(context, '连接管理'),
      const SizedBox(height: 14),
      Container(
          padding: const EdgeInsets.all(14),
          color: FluentPalette.of(context)
              .statusBackground(FluentPalette.of(context).accent),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                context.tr(ready
                    ? '已连接'
                    : job == null
                        ? verifiedDevice == null
                            ? '已准备好接受远程协助'
                            : '对方设备已验证'
                        : desktopJobStateLabel(job)),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
                job?['message']?.toString() ??
                    context.tr(verifiedDevice == null
                        ? '将左侧邀请信息发送给可信任的人，对方验证后即可建立连接。'
                        : '正在等待后台服务返回连接状态。'),
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(fontSize: 13)),
          ])),
      if (verifiedDevice != null && address.isNotEmpty) ...[
        const SizedBox(height: 20),
        sectionTitle(context, '连接地址'),
        const SizedBox(height: 10),
        SelectableText(
            '$address:${(device['remote_access'] as Map?)?['port'] ?? device['service_port'] ?? 3389}'),
        TextButton.icon(
            onPressed: () => Clipboard.setData(ClipboardData(
                text:
                    '$address:${(device['remote_access'] as Map?)?['port'] ?? device['service_port'] ?? 3389}')),
            icon: const SourceIcon('CopyDocument'),
            label: Text(context.tr('复制连接地址'))),
        TextButton(
            onPressed:
                busy ? null : () => cancelContext(device['device_id'] as int),
            child: Text(context.tr('断开隧道'))),
      ],
      if (job?['tcp_retry_recommended'] == true)
        TextButton(
            onPressed: busy ? null : disableTcpAndRetry,
            child: Text(context.tr('关闭 TCP 优先并重试'))),
      if (showNetworkHelp(job))
        TextButton(
            onPressed: widget.onNetworkHelp, child: Text(context.tr('连接优化帮助'))),
      const SizedBox(height: 22),
      const Divider(),
      const SizedBox(height: 22),
      sectionTitle(context, '设备详情'),
      const SizedBox(height: 14),
      DeviceInformation({
        context.tr('设备名称'): '${device['device_name'] ?? ''}',
        context.tr('设备类型'): '${device['device_type'] ?? ''}',
        context.tr('系统版本'): '${device['system_version'] ?? '-'}',
        context.tr('客户端版本'): '${device['client_version'] ?? '-'}'
      }),
    ]);
    return Container(
        decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Theme.of(context).dividerColor)),
        child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: content));
  }

  Future<void> cancelContext(int peer) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.bridge
          .command('StopActiveTunnelJob', {'peer_device_id': peer});
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> disableTcpAndRetry() async {
    if (verifiedDevice == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final preferences =
          await widget.bridge.value('GetConnectionPreferences') as Map;
      await widget.bridge.command('SaveConnectionPreferences', {
        'prefer_ipv6': preferences['prefer_ipv6'] == true,
        'prefer_tcp': false
      });
      await widget.bridge.command(
          'StopActiveTunnel', {'peer_device_id': verifiedDevice!['device_id']});
      await connect();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget connectForm() =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextButton.icon(
            onPressed: busy ? null : pasteInvite,
            icon: const Icon(Icons.content_paste),
            label: Text(context.tr('粘贴邀请信息'))),
        TextField(
            controller: code,
            decoration: InputDecoration(labelText: context.tr('对方的连接码'))),
        const SizedBox(height: 18),
        TextField(
            controller: password,
            obscureText: true,
            decoration: InputDecoration(labelText: context.tr('一次性密码'))),
        if (error != null)
          Text(error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (busy) const LinearProgressIndicator(),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: busy ? null : connect, child: Text(context.tr('连接'))),
      ]);
}
