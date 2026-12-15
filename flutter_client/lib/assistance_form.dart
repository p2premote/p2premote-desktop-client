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

  Future<void> connect({bool fromRetry = false}) async {
    if (!widget.available || (!fromRetry && busy)) return;
    setState(() {
      busy = true;
      error = null;
      // 发起新验证（包含解析阶段）前先清掉上一台设备的详情与旧错误，
      // 避免格式错误或新验证失败时右侧仍残留上一台设备的信息。
      verifiedDevice = null;
    });
    try {
      if (widget.embedded) {
        final parsed = await widget.bridge
            .value('ParseInviteInfo', {'input': invitation.text});
        if (!mounted) return;
        if (parsed == null) {
          if (mounted) setState(() => error = context.tr('邀请信息格式不正确'));
          return;
        }
        code.text = parsed['deviceCode'] as String;
        password.text = parsed['temporaryPassword'] as String;
      }
      if (code.text.trim().isEmpty || password.text.isEmpty) {
        if (mounted) setState(() => error = context.tr('请填写连接码和一次性密码'));
        return;
      }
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
      final job = verifiedDevice == null
          ? null
          : (widget.status['active_tunnel_jobs'] as List? ?? [])
              .cast<Map>()
              .where((j) => j['peer_device_id'] == verifiedDevice!['device_id'])
              .firstOrNull;
      final locked = busy ||
          const {'running', 'waiting', 'succeeded'}.contains(job?['state']);
      final tasks =
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ClientPanel(
            title: context.tr('邀请对方远程协助'),
            titleStyle: desktopHeadingStyle(context, 20),
            padding: 18,
            child: InvitePanel(
                bridge: widget.bridge,
                status: widget.status.isEmpty ? null : widget.status)),
        const SizedBox(height: 4),
        ClientPanel(
            title: context.tr('连接对方电脑'),
            titleStyle: desktopHeadingStyle(context, 20),
            padding: 18,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(context.tr('邀请信息')),
                  const SizedBox(height: 8),
                  TextField(
                      controller: invitation,
                      enabled: !locked,
                      onChanged: (_) {
                        if (verifiedDevice != null || error != null) {
                          setState(() {
                            verifiedDevice = null;
                            error = null;
                          });
                        }
                      },
                      minLines: 3,
                      maxLines: 3,
                      maxLength: 200,
                      decoration: InputDecoration(
                          hintStyle: TextStyle(
                              fontWeight: FontWeight.w400,
                              color: FluentPalette.of(context).tertiary),
                          hintText:
                              "${context.tr('请粘贴对方发来的邀请信息')}\n${context.tr('设备代码')}: 709621823\n${context.tr('临时密码')}: 123456")),
                  if (error != null)
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 10),
                  Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                          height: 38,
                          child: FilledButton(
                              style: FilledButton.styleFrom(
                                  minimumSize: const Size(148, 38)),
                              onPressed:
                                  locked || !widget.available ? null : connect,
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (busy) ...[
                                      const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2)),
                                      const SizedBox(width: 8)
                                    ],
                                    Flexible(child: Text(context.tr('建立远程连接'))),
                                  ])))),
                ])),
      ]);
      return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: LayoutBuilder(builder: (context, constraints) {
            if (MediaQuery.sizeOf(context).width <= 960) {
              return ListView(children: [tasks, contextPanel(job)]);
            }
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                      width: constraints.maxWidth >= 850 ? 360 : 320,
                      child: SingleChildScrollView(child: tasks)),
                  const SizedBox(width: 16),
                  Expanded(child: contextPanel(job)),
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

  Widget contextPanel(Map? job) {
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
    final state = job?['state']?.toString();
    final succeeded = state == 'succeeded';
    final running = state == 'running' || state == 'waiting';
    final result = job?['result'] as Map?;
    final address =
        (result?['remote_address'] ?? result?['rdp_address'] ?? '').toString();
    final palette = FluentPalette.of(context);
    final statusColor = verifiedDevice == null || succeeded
        ? palette.success
        : state == 'waiting'
            ? palette.warning
            : state == 'failed' || state == 'cancelled'
                ? palette.danger
                : palette.accent;
    final title = verifiedDevice == null
        ? '已准备好接受远程协助'
        : switch (state) {
            'running' => '正在自动建立隧道',
            'waiting' => '本次尝试失败，等待重试',
            'succeeded' => '隧道已建立',
            'failed' => '自动建立失败',
            'cancelled' => '自动建立已取消',
            _ => '对方设备已验证',
          };
    final attempt = job?['attempt'];
    final prefix = running && attempt is num && attempt > 0
        ? context
            .tr('第 {attempt}/{max} 次，')
            .replaceAll('{attempt}', '$attempt')
            .replaceAll('{max}', '${job?['max_attempts'] ?? 0}')
        : '';
    final description = verifiedDevice == null
        ? context.tr('将左侧邀请信息发送给可信任的人，对方验证后即可建立连接。')
        : job == null
            ? context.tr('正在等待后台服务返回连接状态。')
            : '$prefix${job['message']?.toString().isNotEmpty == true ? job['message'] : context.tr('等待后台服务更新状态')}';
    Widget section(List<Widget> children) => Container(
        padding: const EdgeInsets.symmetric(vertical: 22),
        decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.divider))),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children));
    Widget action(String label, String icon, VoidCallback? onPressed) =>
        Expanded(
            child: Opacity(
                opacity: onPressed == null ? .45 : 1,
                child: FluentPressFeedback(
                    enabled: onPressed != null,
                    child: OutlinedButton(
                        onPressed: onPressed,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          side: BorderSide(color: palette.stroke),
                          textStyle: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ).copyWith(
                            foregroundColor:
                                MaterialStatePropertyAll(palette.text)),
                        child: Row(children: [
                          SourceIcon(icon, size: 20),
                          const SizedBox(width: 10),
                          Flexible(child: Text(context.tr(label))),
                        ])))));
    return FluentCard(
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                      padding: const EdgeInsets.only(top: 22, bottom: 20),
                      child: Row(children: [
                        Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                color: device['status'] == 'online'
                                    ? palette.onlineBackground
                                    : palette.hover),
                            child: Center(
                                child: SourceIcon('Monitor',
                                    size: 24,
                                    color: device['status'] == 'online'
                                        ? palette.online
                                        : palette.tertiary))),
                        const SizedBox(width: 16),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(
                                  context.tr(verifiedDevice == null
                                      ? '本机设备 · 等待协助'
                                      : '远程设备'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: .36,
                                      color: palette.secondary)),
                              const SizedBox(height: 4),
                              Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(deviceDisplayName(device),
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge
                                            ?.copyWith(letterSpacing: -.33)),
                                    if (verifiedDevice == null)
                                      StatusBadge(context.tr('本机'),
                                          accent: true),
                                    StatusBadge(
                                        context.tr(device['status'] == 'online'
                                            ? '在线'
                                            : '离线'),
                                        online: device['status'] == 'online'),
                                  ]),
                              const SizedBox(height: 5),
                              Text(
                                  '${device['device_name'] ?? ''} · ${device['device_type'] ?? ''}',
                                  style: TextStyle(color: palette.secondary)),
                            ])),
                        if (running)
                          OutlinedButton(
                              onPressed: busy
                                  ? null
                                  : () =>
                                      stopAssistance(device['device_id'] as int,
                                          connected: false),
                              child: Text(context.tr('取消建立'))),
                      ])),
                  Divider(height: 1, color: palette.divider),
                  section([
                    sectionTitle(context, '连接管理'),
                    const SizedBox(height: 14),
                    ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                                color: state == 'failed' || state == 'cancelled'
                                    ? palette.hover
                                    : palette.statusBackground(statusColor),
                                border: Border(
                                    left: BorderSide(
                                        color: statusColor, width: 4),
                                    top: BorderSide(color: palette.stroke),
                                    right: BorderSide(color: palette.stroke),
                                    bottom: BorderSide(color: palette.stroke))),
                            child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                      width: 9,
                                      height: 9,
                                      margin: const EdgeInsets.only(top: 5),
                                      decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: statusColor)),
                                  const SizedBox(width: 10),
                                  Expanded(
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                        Text(context.tr(title),
                                            style: const TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700)),
                                        const SizedBox(height: 3),
                                        Text(description,
                                            style: TextStyle(
                                                fontSize: 13,
                                                color: palette.secondary)),
                                      ])),
                                ]))),
                    if (verifiedDevice != null) ...[
                      const SizedBox(height: 14),
                      Text(context.tr('远程控制'),
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              letterSpacing: .36,
                              color: palette.secondary)),
                      const SizedBox(height: 8),
                      Row(children: [
                        action(
                            '复制连接地址',
                            'CopyDocument',
                            succeeded && address.isNotEmpty
                                ? () async {
                                    await Clipboard.setData(
                                        ClipboardData(text: address));
                                    if (mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(SnackBar(
                                              content:
                                                  Text(context.tr('连接地址已复制'))));
                                    }
                                  }
                                : null),
                        const SizedBox(width: 10),
                        action(
                            '断开隧道',
                            'Close',
                            succeeded && !busy
                                ? () =>
                                    stopAssistance(device['device_id'] as int,
                                        connected: true)
                                : null),
                      ]),
                    ],
                  ]),
                  if (state == 'failed' &&
                      job?['tcp_retry_recommended'] == true)
                    section([
                      Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                              onPressed: busy ? null : disableTcpAndRetry,
                              child: Text(context.tr('关闭 TCP 优先并重试'))))
                    ]),
                  if (showNetworkHelp(job))
                    section([
                      Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                              onPressed: widget.onNetworkHelp,
                              child: Text(context.tr('连接优化帮助'))))
                    ]),
                  if (succeeded)
                    section([
                      sectionTitle(context, '连接地址'),
                      const SizedBox(height: 14),
                      if (address.isNotEmpty)
                        Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                    color: palette.hover,
                                    borderRadius: BorderRadius.circular(4)),
                                child: SelectableText(address,
                                    style: const TextStyle(
                                        fontFamily: desktopMonospace,
                                        fontFamilyFallback:
                                            desktopMonospaceFallback))))
                      else
                        Text(context.tr('隧道已建立，但暂未返回连接地址。'),
                            style: TextStyle(
                                fontSize: 12, color: palette.secondary)),
                      const SizedBox(height: 10),
                      Text(
                          context.tr(result?['remote_protocol'] == 'vnc'
                              ? '该 VNC 地址可用于 macOS“屏幕共享”或其他 VNC 客户端。'
                              : '默认地址按 RDP 端口生成，可直接用于 Windows 远程桌面。'),
                          style: TextStyle(
                              fontSize: 12,
                              height: 1.6,
                              color: palette.secondary)),
                      if (result?['remote_protocol'] == 'rdp') ...[
                        const SizedBox(height: 10),
                        Text(
                            '${context.tr('如果你使用 VNC、RustDesk 等其他远程工具，可复制地址后把端口 ')}${address.split(':').last}${context.tr(' 改成对应服务端口，例如 RustDesk 直连端口为 ')}21121。',
                            style: TextStyle(
                                fontSize: 12,
                                height: 1.6,
                                color: palette.secondary)),
                      ],
                    ]),
                  const SizedBox(height: 22),
                  sectionTitle(context, '设备详情'),
                  const SizedBox(height: 14),
                  DeviceInformation({
                    context.tr('设备名称'): '${device['device_name'] ?? ''}',
                    context.tr('设备类型'): '${device['device_type'] ?? ''}',
                    context.tr('系统版本'): '${device['system_version'] ?? '-'}',
                    context.tr('客户端版本'): '${device['client_version'] ?? '-'}'
                  }),
                ])));
  }

  Future<void> stopAssistance(int peer, {required bool connected}) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.bridge.command(
          connected ? 'StopActiveTunnel' : 'StopActiveTunnelJob',
          {'peer_device_id': peer});
      if (connected && mounted) setState(() => verifiedDevice = null);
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
        'prefer_tcp': false,
        // 与主线一致：重试时透传绕过虚拟网卡偏好，避免保存时丢失该项。
        'bypass_virtual_nic': preferences['bypass_virtual_nic'] == true,
      });
      await widget.bridge.command(
          'StopActiveTunnel', {'peer_device_id': verifiedDevice!['device_id']});
      await connect(fromRetry: true);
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
