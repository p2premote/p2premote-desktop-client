import 'client_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'client_style.dart';
import 'connection_display.dart';
import 'device_display.dart';
import 'localization.dart';

class DesktopDevicePanel extends StatefulWidget {
  const DesktopDevicePanel(
      {super.key,
      required this.device,
      required this.local,
      required this.busy,
      this.session,
      this.job,
      required this.onConnect,
      required this.onDisconnect,
      required this.onCancel,
      required this.onRename,
      required this.onDelete,
      required this.onRemote,
      required this.onRdp,
      required this.onCopy,
      required this.onSpeed,
      required this.onWake,
      required this.onKeep,
      this.autoKeep,
      this.pro = false,
      required this.onMembership,
      this.onDisableTcpRetry,
      this.onNetworkHelp});
  final Map<String, dynamic> device;
  final Map? session, job;
  final bool local, busy;
  final VoidCallback onConnect,
      onDisconnect,
      onCancel,
      onRename,
      onDelete,
      onRemote,
      onRdp,
      onSpeed,
      onWake,
      onMembership;
  final ValueChanged<bool> onKeep;
  final Map? autoKeep;
  final bool pro;
  final VoidCallback? onDisableTcpRetry, onNetworkHelp;
  final ValueChanged<String> onCopy;
  @override
  State<DesktopDevicePanel> createState() => _DesktopDevicePanelState();
}

class _DesktopDevicePanelState extends State<DesktopDevicePanel> {
  bool expanded = false;
  @override
  void didUpdateWidget(covariant DesktopDevicePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device['device_id'] != widget.device['device_id']) {
      expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final session = widget.session;
    final job = widget.job;
    final running =
        job != null && (job['state'] == 'running' || job['state'] == 'waiting');
    final ready = session != null && desktopSessionReady(session);
    final address = session?['peer_virtual_ip']?.toString() ?? '';
    final remote = device['remote_access'] as Map?;
    final capabilities = device['capabilities'] as List? ?? [];
    final windows = devicePlatform(device).startsWith('windows');
    final state = session != null
        ? ready
            ? '已连接'
            : session['approval_pending'] == true
                ? '等待对方同意'
                : session['health_state'] == 'degraded'
                    ? '网络异常重连中'
                    : '正在确认连接'
        : job != null && job['state'] != 'succeeded'
            ? desktopJobStateLabel(job)
            : '未建立';
    final idle = state == '未建立';
    final palette = FluentPalette.of(context);
    final stripColor = ready
        ? palette.success
        : session?['health_state'] == 'degraded'
            ? palette.warning
            : job?['state'] == 'failed'
                ? palette.danger
                : idle
                    ? palette.tertiary
                    : Theme.of(context).colorScheme.primary;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 20),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            DeviceAvatar(device,
                size: 48, connecting: running, connected: ready),
            const SizedBox(width: 16),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Tooltip(
                            message: deviceDisplayName(device),
                            child: Text(deviceDisplayName(device),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: desktopHeadingStyle(context, 22))),
                        if (widget.local)
                          StatusBadge(context.tr('本机'), accent: true),
                        StatusBadge(
                            context
                                .tr(device['status'] == 'online' ? '在线' : '离线'),
                            online: device['status'] == 'online'),
                        if (ready)
                          StatusBadge(context.tr('已连接'),
                              color: Color.lerp(
                                  palette.text, palette.success, .88),
                              backgroundColor: palette.success.withOpacity(.12),
                              borderColor: palette.success.withOpacity(.38),
                              fontWeight: FontWeight.w600),
                      ]),
                  const SizedBox(height: 5),
                  Text(
                      '${device['device_name'] ?? ''} · ${device['device_type'] ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                ])),
            PopupMenuButton<String>(
                popUpAnimationStyle: clientMenuMotion(context),
                tooltip: context.tr('更多操作'),
                enabled: !widget.busy,
                icon: const SourceIcon('MoreFilled'),
                onSelected: (value) =>
                    value == 'alias' ? widget.onRename() : widget.onDelete(),
                itemBuilder: (_) => [
                      PopupMenuItem(
                          value: 'alias', child: Text(context.tr('设置别名'))),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                          value: 'delete', child: Text(context.tr('删除设备')))
                    ]),
          ])),
      const Divider(),
      if (!widget.local) ...[
        const SizedBox(height: 22),
        sectionTitle(context, '连接管理'),
        const SizedBox(height: 14),
        Container(
            padding: EdgeInsets.fromLTRB(18, idle ? 9 : 12, 14, idle ? 9 : 12),
            foregroundDecoration: BoxDecoration(
                border: Border(left: BorderSide(color: stripColor, width: 4))),
            decoration: BoxDecoration(
                color: idle
                    ? Colors.transparent
                    : palette.statusBackground(stripColor),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: palette.stroke)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Icon(Icons.circle, size: 9, color: stripColor)),
              const SizedBox(width: 10),
              Expanded(
                  child: idle
                      ? Row(children: [
                          Text(context.tr(state),
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(context.tr('尚未与该设备建立隧道'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(fontSize: 13)))
                        ])
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              Text(context.tr(state),
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700)),
                              const SizedBox(height: 4),
                              Text(
                                  session != null
                                      ? address.isEmpty
                                          ? context.tr('正在确认连接')
                                          : '${context.tr('虚拟 IP')}：$address'
                                      : job?['message']?.toString() ??
                                          context.tr('尚未与该设备建立隧道'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(fontSize: 13)),
                              if (session?['latency_ms'] != null)
                                Text(
                                    '${context.tr('延迟')}：${session!['latency_ms']} ms',
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                              if (session?['network'] != null)
                                Text(
                                    '${context.tr('隧道传输协议')}：${session!['network'].toString().toUpperCase()}',
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                            ])),
            ])),
        if (job?['state'] == 'running' && job?['port_collision'] == true)
          Text(context.tr('当前网络较难建立直连，打洞可能需要较长时间，请耐心等待。'),
              style: Theme.of(context).textTheme.bodySmall),
        if (job?['tcp_retry_recommended'] == true)
          TextButton(
              onPressed: widget.busy ? null : widget.onDisableTcpRetry,
              child: Text(context.tr('关闭 TCP 优先并重试'))),
        if (showNetworkHelp(job))
          TextButton(
              onPressed: widget.onNetworkHelp,
              child: Text(context.tr('连接优化帮助'))),
        const SizedBox(height: 18),
        groupLabel(context, '隧道'),
        const SizedBox(height: 8),
        Wrap(spacing: 10, runSpacing: 10, children: [
          if (device['status'] != 'online' && device['wake_available'] == true)
            ActionTile(
                label: context.tr('网络唤醒'),
                icon: 'SwitchButton',
                primary: true,
                onTap: widget.busy ? null : widget.onWake),
          ActionTile(
              label: context.tr(session != null
                  ? '断开隧道'
                  : running
                      ? '取消'
                      : '建立隧道'),
              icon: 'Link',
              primary: true,
              onTap: widget.busy
                  ? null
                  : session != null
                      ? widget.onDisconnect
                      : running
                          ? widget.onCancel
                          : canConnectDevice(device, null)
                              ? widget.onConnect
                              : null),
        ]),
        if (capabilities.contains('structured_tunnel_stop_reason') ||
            widget.autoKeep?['enabled'] == true)
          Container(
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.only(top: 14),
              decoration: BoxDecoration(
                  border: Border(
                      top: BorderSide(color: Theme.of(context).dividerColor))),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Row(children: [
                        Text(context.tr('自动保持隧道'),
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                        if (!widget.pro &&
                            widget.autoKeep?['enabled'] != true) ...[
                          const SizedBox(width: 8),
                          StatusBadge('Pro',
                              color: palette.warning,
                              backgroundColor:
                                  palette.statusBackground(palette.warning))
                        ]
                      ]),
                      const SizedBox(height: 5),
                      Text(context.tr('断线后自动重连'),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(fontSize: 13)),
                      if (!widget.pro && widget.autoKeep?['enabled'] != true)
                        TextButton(
                            onPressed: widget.onMembership,
                            child: Text(context.tr('升级会员'))),
                    ])),
                FluentSwitch(
                    value: widget.autoKeep?['enabled'] == true,
                    onChanged: widget.busy ||
                            (widget.autoKeep?['enabled'] != true &&
                                (!widget.pro ||
                                    !ready ||
                                    session['is_active'] != true))
                        ? null
                        : widget.onKeep)
              ])),
        const SizedBox(height: 18),
        groupLabel(context, '远程控制'),
        const SizedBox(height: 8),
        Wrap(spacing: 10, runSpacing: 10, children: [
          if (windows)
            ActionTile(
                label: context.tr('复制 RDP 地址'),
                icon: 'CopyDocument',
                onTap: ready && !widget.busy
                    ? () => widget.onCopy(
                        '$address:${remote?['port'] ?? device['service_port'] ?? 3389}')
                    : null),
          if (ClientPlatform.isWindows && remote?['protocol'] == 'rdp')
            ActionTile(
                label: context.tr('连接远程桌面'),
                image: 'mstsc.png',
                onTap: ready && !widget.busy ? widget.onRdp : null),
          if (!kIsWeb)
            ActionTile(
                label: context.tr('连接 p2pRemote 桌面'),
                image: 'rustdesk-tiny.png',
                onTap: ready &&
                        capabilities.contains('rustdesk_tiny') &&
                        session['is_active'] == true &&
                        !widget.busy
                    ? widget.onRemote
                    : null),
        ]),
        if (address.isNotEmpty) ...[
          const SizedBox(height: 18),
          groupLabel(context, '隧道工具'),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            ActionTile(
                label: context.tr('复制虚拟 IP'),
                subtitle: address,
                icon: 'CopyDocument',
                onTap: () => widget.onCopy(address)),
            ActionTile(
                label: context.tr('隧道测速'),
                icon: 'Odometer',
                onTap: ready && !widget.busy ? widget.onSpeed : null),
          ]),
        ],
        const SizedBox(height: 22),
        const Divider(),
      ],
      Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 14),
          child: Row(children: [
            Expanded(child: sectionTitle(context, '设备详情')),
            Flexible(
                flex: 2,
                child: TextButton(
                    onPressed: () => setState(() => expanded = !expanded),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(
                          child: Text(
                              context.tr(expanded ? '收起设备信息' : '更多设备信息'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w500))),
                      const SizedBox(width: 6),
                      AnimatedRotation(
                          turns: expanded ? .5 : 0,
                          duration: clientMotionDuration(context, 120),
                          curve: fluentColorCurve,
                          child:
                              const Icon(Icons.keyboard_arrow_down, size: 16))
                    ]))),
          ])),
      DeviceInformation({
        context.tr('设备名称'): '${device['device_name'] ?? ''}',
        context.tr('设备别名'): '${device['device_alias'] ?? context.tr('未设置')}',
        context.tr('设备类型'): '${device['device_type'] ?? ''}',
        context.tr('公网 IP'):
            '${device['public_ip'] ?? '-'}${device['public_ip_location'] == null ? '' : '  ${device['public_ip_location']}'}',
        if (expanded) ...{
          context.tr('系统版本'): '${device['system_version'] ?? '-'}',
          context.tr('客户端版本'): '${device['client_version'] ?? '-'}',
          context.tr('局域网 IP'): '${device['lan_ip'] ?? '-'}',
          context.tr(remote?['protocol'] == 'vnc' ? 'VNC 端口' : 'RDP 端口'):
              '${remote?['port'] ?? device['service_port'] ?? '-'}',
          context.tr('设备 UUID'):
              '${device['device_uuid'] ?? device['uuid'] ?? '-'}',
          if (capabilities.contains('rustdesk_tiny'))
            context.tr('支持的功能'): context.tr('p2pRemote 远程桌面'),
        },
      }),
    ]);
  }
}

Widget sectionTitle(BuildContext context, String title) =>
    Text(context.tr(title), style: desktopHeadingStyle(context, 16));
Widget groupLabel(BuildContext context, String title) => Text(context.tr(title),
    style: TextStyle(
        fontSize: 12,
        letterSpacing: .36,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant));

class ActionTile extends StatelessWidget {
  const ActionTile(
      {super.key,
      required this.label,
      this.icon,
      this.image,
      this.subtitle,
      this.onTap,
      this.primary = false});
  final String label;
  final String? icon, image, subtitle;
  final VoidCallback? onTap;
  final bool primary;
  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final color = primary ? palette.onAccent : palette.text;
    return Opacity(
        opacity: onTap == null ? .45 : 1,
        child: FluentPressFeedback(
            enabled: onTap != null,
            child: SizedBox(
                width: primary ? 320 : 280,
                child: OutlinedButton(
                    onPressed: onTap,
                    style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 14),
                            alignment: Alignment.centerLeft,
                            foregroundColor: color,
                            minimumSize: const Size(0, 56))
                        .copyWith(
                            foregroundColor: MaterialStatePropertyAll(color),
                            backgroundColor: MaterialStateProperty.resolveWith(
                                (states) => primary
                                    ? states.contains(MaterialState.pressed)
                                        ? palette.accentPressed
                                        : states.contains(MaterialState.hovered)
                                            ? palette.accentHover
                                            : palette.accent
                                    : states.contains(MaterialState.pressed)
                                        ? palette.pressed
                                        : states.contains(MaterialState.hovered)
                                            ? palette.hover
                                            : palette.surface),
                            side: MaterialStateProperty.resolveWith((states) =>
                                BorderSide(
                                    color: primary
                                        ? states.contains(MaterialState.pressed)
                                            ? palette.accentPressed
                                            : states.contains(
                                                    MaterialState.hovered)
                                                ? palette.accentHover
                                                : palette.accent
                                        : states.contains(MaterialState.hovered)
                                            ? palette.strokeStrong
                                            : palette.stroke))),
                    child: Row(children: [
                      if (icon != null)
                        SourceIcon(icon!, size: 22, color: color),
                      if (image != null)
                        Image.asset('assets/icons/$image',
                            width: 24, height: 24),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(label,
                                style: TextStyle(
                                    color: color,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    height: 1.3)),
                            if (subtitle != null)
                              Text(subtitle!,
                                  style: TextStyle(
                                      color: primary
                                          ? palette.onAccent
                                          : palette.secondary,
                                      fontFamily: desktopMonospace,
                                      fontFamilyFallback:
                                          desktopMonospaceFallback,
                                      fontWeight: FontWeight.w400,
                                      fontSize: 12)),
                          ])),
                    ])))));
  }
}

class DeviceInformation extends StatelessWidget {
  const DeviceInformation(this.values, {super.key});
  final Map<String, String> values;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) => Wrap(spacing: 32, children: [
            for (final item in values.entries)
              SizedBox(
                  width: (constraints.maxWidth - 32) / 2,
                  child: Container(
                      constraints: const BoxConstraints(minHeight: 74),
                      padding: const EdgeInsets.fromLTRB(2, 12, 2, 10),
                      decoration: BoxDecoration(
                          border: Border(
                              top: BorderSide(
                                  color: Theme.of(context).dividerColor))),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.key,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(letterSpacing: .48)),
                            const SizedBox(height: 5),
                            SelectableText(
                                item.value.isEmpty
                                    ? context.tr('未设置')
                                    : item.value,
                                style: item.key == context.tr('设备 UUID')
                                    ? const TextStyle(
                                        fontSize: 13,
                                        fontFamily: desktopMonospace,
                                        fontFamilyFallback:
                                            desktopMonospaceFallback)
                                    : const TextStyle(fontSize: 15)),
                          ]))),
          ]));
}
