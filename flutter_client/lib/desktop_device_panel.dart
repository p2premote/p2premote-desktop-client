import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'client_style.dart';
import 'connection_display.dart';
import 'device_display.dart';
import 'localization.dart';
import 'published_services.dart';
import 'remote_tools_form.dart';
import 'tool_icon_widget.dart';

class DesktopDevicePanel extends StatefulWidget {
  const DesktopDevicePanel(
      {super.key,
      required this.device,
      required this.local,
      required this.busy,
      this.session,
      this.job,
      this.lifecycle,
      required this.onConnect,
      required this.onDisconnect,
      required this.onCancel,
      required this.onRename,
      required this.onDelete,
      required this.onRemote,
      required this.onRdp,
      required this.onCopy,
      this.onCopyRdp,
      required this.onSpeed,
      required this.onWake,
      required this.onKeep,
      this.autoKeep,
      this.pro = false,
      this.waking = false,
      required this.onMembership,
      this.onRebuild,
      this.onCancelRecovering,
      this.onDisableTcpRetry,
      this.onNetworkHelp,
      this.externalTools = const [],
      this.externalToolsError,
      this.onReloadExternalTools,
      this.desktopComponent,
      this.onLaunchExternalTool,
      this.onLaunchToolForService,
      this.onDownloadRustDeskForService,
      this.onOpenUrl,
      this.onManageTools});
  final Map<String, dynamic> device;
  final Map? session, job, lifecycle;
  final bool local, busy, waking;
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
  final VoidCallback? onCopyRdp, onRebuild, onCancelRecovering, onManageTools;
  final ValueChanged<bool> onKeep;
  final Map? autoKeep;
  final Map<String, dynamic>? desktopComponent;
  final List<Map<String, dynamic>> externalTools;
  final String? externalToolsError;
  final VoidCallback? onReloadExternalTools;
  final ValueChanged<Map<String, dynamic>>? onLaunchExternalTool;
  final void Function(
    Map<String, dynamic> tool,
    String host,
    int port,
    String username,
  )? onLaunchToolForService;
  final void Function(String host, int port)? onDownloadRustDeskForService;
  final ValueChanged<String>? onOpenUrl;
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

  Widget autoKeepRow(BuildContext context, bool canEnable, bool enabled) {
    final palette = FluentPalette.of(context);
    final needsPro = !widget.pro && !enabled;
    final message = switch (widget.autoKeep?['state']) {
      'waiting_network' => '等待本机网络恢复。',
      'waiting_peer_online' => '等待目标设备上线。',
      'paused_remote_stop' => '对端已断开，等待你重新连接。',
      _ => null,
    };
    final help = context.tr(!enabled && !canEnable
        ? '请先由本机建立隧道，再开启自动保持；被动端不能开启。'
        : '开机、网络恢复或隧道意外中断后，自动重新建立隧道。');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 20),
      Row(children: [
        Expanded(
            child: Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(context.tr('自动保持隧道'), style: desktopHeadingStyle(context, 14)),
            Tooltip(
                message: help,
                child: Icon(Icons.info_outline,
                    size: 16, color: palette.secondary)),
            if (needsPro) ...[
              StatusBadge('Pro',
                  color: palette.warning,
                  backgroundColor: palette.statusBackground(palette.warning)),
              TextButton(
                  onPressed: widget.onMembership,
                  child: Text(context.tr('升级会员'))),
            ],
          ],
        )),
        FluentSwitch(
            value: enabled,
            onChanged: widget.busy || needsPro || (!enabled && !canEnable)
                ? null
                : widget.onKeep),
      ]),
      if (message != null)
        Text(context.tr(message), style: Theme.of(context).textTheme.bodySmall),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final session = widget.session;
    final job = widget.job;
    final lifecycle = widget.lifecycle;
    final running =
        job != null && (job['state'] == 'running' || job['state'] == 'waiting');
    final graceExpired = lifecycle?['last_result'] == 'health_grace_expired' &&
        lifecycle?['state'] == 'not_established';
    final effectiveRole = lifecycle?['role']?.toString() ??
        (session != null
            ? (session['is_active'] == true ? 'active' : 'passive')
            : 'active');
    final effectiveState = lifecycle?['state']?.toString() ??
        (session != null
            ? (session['approval_pending'] == true
                ? 'awaiting_approval'
                : session['health_state'] == 'degraded'
                    ? 'recovering'
                    : 'connected')
            : running
                ? 'connecting'
                : 'not_established');
    final recovering = !graceExpired &&
        (effectiveState == 'recovering' ||
            session?['health_state'] == 'degraded');
    final awaitingApproval = effectiveState == 'awaiting_approval' ||
        session?['approval_pending'] == true;
    final connecting = effectiveState == 'connecting' || running;
    final ready = !graceExpired &&
        !recovering &&
        !awaitingApproval &&
        !connecting &&
        session != null &&
        desktopSessionReady(session);
    final address = session?['peer_virtual_ip']?.toString() ??
        lifecycle?['peer_virtual_ip']?.toString() ??
        '';
    final remote = device['remote_access'] as Map?;
    final protocol = remoteAccessProtocol(device);
    final capabilities = device['capabilities'] as List? ?? [];
    final windows = isWindowsDevice(device);
    final androidTarget = isAndroidDevice(device);
    final lanCidrs = ready
        ? ((session['exposed_lan_cidrs'] as List? ?? [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList())
        : <String>[];

    final stateTitle = ready
        ? (effectiveRole == 'passive' ? '被动隧道已连接' : '主动隧道已连接')
        : awaitingApproval
            ? '等待对方同意'
            : recovering
                ? '网络异常重连中'
                : connecting
                    ? '建立隧道中'
                    : session != null && !graceExpired
                        ? '正在确认连接'
                        : job != null && job['state'] != 'succeeded'
                            ? desktopJobStateLabel(job)
                            : '未建立';
    final idle =
        stateTitle == '未建立' && !(graceExpired && lifecycle?['message'] != null);
    final palette = FluentPalette.of(context);
    final stripColor = ready
        ? palette.success
        : recovering || awaitingApproval
            ? palette.warning
            : job?['state'] == 'failed' || graceExpired
                ? palette.danger
                : idle
                    ? palette.tertiary
                    : Theme.of(context).colorScheme.primary;

    final String statusDescription;
    if (connecting) {
      final attempt = lifecycle?['attempt'] ?? job?['attempt'];
      final maxAttempts = lifecycle?['max_attempts'] ?? job?['max_attempts'];
      final rawMsg =
          (lifecycle?['message'] ?? job?['message'])?.toString().trim() ?? '';
      if (attempt is num && attempt > 0 && maxAttempts != null) {
        final suffix = rawMsg.isNotEmpty ? ' · $rawMsg' : '';
        statusDescription = context
            .tr('第 {attempt}/{max} 次尝试{suffix}')
            .replaceAll('{attempt}', '$attempt')
            .replaceAll('{max}', '$maxAttempts')
            .replaceAll('{suffix}', suffix);
      } else {
        statusDescription = rawMsg.isNotEmpty ? rawMsg : context.tr('正在连接');
      }
    } else if (awaitingApproval) {
      statusDescription =
          lifecycle?['message']?.toString() ?? context.tr('连接请求已发送，请等待对方同意');
    } else if (recovering) {
      statusDescription =
          lifecycle?['message']?.toString() ?? context.tr('连续健康检查失败，正在等待网络恢复');
    } else if (graceExpired) {
      statusDescription =
          lifecycle?['message']?.toString() ?? context.tr('连续健康检查失败，正在等待网络恢复');
    } else if (session != null) {
      statusDescription = address.isEmpty
          ? context.tr('正在确认连接')
          : '${context.tr('虚拟 IP')}：$address';
    } else {
      statusDescription =
          (lifecycle?['message'] ?? job?['message'])?.toString() ??
              context.tr('尚未与该设备建立隧道');
    }

    final network = session?['network']?.toString().toLowerCase();
    final loss = session?['rx_packet_loss_percent'] as num?;
    final retransmit = session?['tx_retransmit_percent'] as num?;
    final autoKeepEnabled = widget.autoKeep?['enabled'] == true;
    final canEnableAutoKeep = ready && effectiveRole == 'active';
    final showImmediateRebuild = autoKeepEnabled &&
        effectiveRole == 'active' &&
        (ready || recovering) &&
        widget.onRebuild != null;

    final String tunnelButtonLabel;
    final VoidCallback? tunnelButtonAction;
    if (recovering) {
      tunnelButtonLabel = context.tr('取消');
      tunnelButtonAction = widget.busy
          ? null
          : (widget.onCancelRecovering ?? widget.onDisconnect);
    } else if (graceExpired) {
      tunnelButtonLabel = context.tr('建立隧道');
      tunnelButtonAction = widget.busy ? null : widget.onConnect;
    } else if (session != null) {
      tunnelButtonLabel =
          context.tr(effectiveRole == 'passive' ? '断开被动隧道' : '断开隧道');
      tunnelButtonAction = widget.busy ? null : widget.onDisconnect;
    } else if (connecting || awaitingApproval) {
      tunnelButtonLabel = context.tr('取消');
      tunnelButtonAction = widget.busy ? null : widget.onCancel;
    } else {
      tunnelButtonLabel = context.tr('建立隧道');
      tunnelButtonAction =
          widget.busy || device['status'] != 'online' ? null : widget.onConnect;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 20),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            DeviceAvatar(device,
                size: 48,
                connecting: connecting || recovering,
                connected: ready),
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
                        if (!ready)
                          StatusBadge(
                              context.tr(
                                  device['status'] == 'online' ? '在线' : '离线'),
                              online: device['status'] == 'online'),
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
      if (!widget.local) ...[
        const SizedBox(height: 16),
        Container(
            padding: EdgeInsets.fromLTRB(18, idle ? 9 : 12, 14, idle ? 9 : 12),
            decoration: BoxDecoration(
                color: idle
                    ? palette.actionSurface
                    : palette.statusBackground(stripColor),
                borderRadius: BorderRadius.circular(6)),
            child: Column(children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Icon(Icons.circle, size: 9, color: stripColor)),
                const SizedBox(width: 10),
                Expanded(
                    child: idle
                        ? Row(children: [
                            Text(context.tr(stateTitle),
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
                                Row(children: [
                                  Expanded(
                                      child: Text(context.tr(stateTitle),
                                          style: desktopHeadingStyle(
                                              context, 15))),
                                  if (ready)
                                    TextButton(
                                        onPressed: tunnelButtonAction,
                                        style: TextButton.styleFrom(
                                            foregroundColor: palette.danger,
                                            minimumSize: const Size(0, 28),
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8),
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap),
                                        child: Text(tunnelButtonLabel)),
                                ]),
                                const SizedBox(height: 4),
                                Wrap(spacing: 16, runSpacing: 4, children: [
                                  Text(statusDescription,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(fontSize: 13)),
                                  if (session?['latency_ms'] != null &&
                                      !graceExpired)
                                    Text(
                                        '${context.tr('延迟')}：${session!['latency_ms']} ms',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall),
                                  if (ready &&
                                      (network == 'udp4' || network == 'udp6'))
                                    Tooltip(
                                        message: context
                                            .tr('根据最近最多 128 个入站数据包的序号估算'),
                                        child: Text(
                                            '${context.tr('丢包率')}：${loss == null ? '—' : '${loss.toStringAsFixed(1)}%'}',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall)),
                                  if (ready &&
                                      (network == 'tcp4' ||
                                          network == 'tcp6') &&
                                      retransmit != null)
                                    Tooltip(
                                        message: context
                                            .tr('最近约 15 秒内，TCP 重传字节数与发送字节数之比'),
                                        child: Text(
                                            '${context.tr('上行重传率')}：${retransmit.toStringAsFixed(2)}%',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall)),
                                  if (session?['network'] != null &&
                                      !graceExpired)
                                    Text(
                                        '${context.tr('隧道传输协议')}：${session!['network'].toString().toUpperCase()}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall),
                                ]),
                                if (lanCidrs.isNotEmpty)
                                  Text(
                                      context.tr('LAN 网段：{cidrs}').replaceAll(
                                          '{cidrs}', lanCidrs.join(', ')),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall),
                              ])),
              ]),
              if (!androidTarget &&
                  (capabilities.contains('structured_tunnel_stop_reason') ||
                      autoKeepEnabled))
                autoKeepRow(context, canEnableAutoKeep, autoKeepEnabled),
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
        if (!ready || showImmediateRebuild) ...[
          const SizedBox(height: 12),
          _ActionGrid(children: [
            if (device['status'] != 'online' &&
                device['wake_available'] == true)
              ActionTile(
                  label: context.tr(widget.waking ? '正在发送…' : '网络唤醒'),
                  icon: 'SwitchButton',
                  primary: true,
                  onTap: widget.busy || widget.waking ? null : widget.onWake),
            if (!ready)
              ActionTile(
                  label: tunnelButtonLabel,
                  icon: 'Link',
                  primary: tunnelButtonAction != null &&
                      session == null &&
                      !connecting &&
                      !awaitingApproval &&
                      !recovering,
                  onTap: tunnelButtonAction),
            if (showImmediateRebuild)
              ActionTile(
                  label: context.tr('立即重新建立'),
                  icon: 'Refresh',
                  onTap: widget.busy ? null : widget.onRebuild),
          ]),
        ],
        const SizedBox(height: 12),
        _SectionHeader('远程控制',
            action: widget.onManageTools != null && !ClientPlatform.isBrowserWeb
                ? TextButton.icon(
                    onPressed: widget.onManageTools,
                    icon: const Icon(Icons.tune, size: 16),
                    label: Text(context.tr('管理工具')))
                : null),
        const SizedBox(height: 8),
        if (!ClientPlatform.isBrowserWeb &&
            widget.externalToolsError != null &&
            widget.externalToolsError!.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: palette.statusBackground(palette.danger),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.error_outline, size: 16, color: palette.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    widget.externalToolsError!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: palette.danger),
                  ),
                ),
                if (widget.onReloadExternalTools != null)
                  TextButton(
                    onPressed: widget.busy ? null : widget.onReloadExternalTools,
                    child: Text(context.tr('重试')),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Builder(builder: (context) {
          final visibleTools = widget.externalTools
              .where((tool) =>
                  externalToolMatchesDevice(tool, device) &&
                  !isProtocolBoundExternalTool(tool))
              .toList();
          final hasManagedTiny = widget.externalTools
              .any((tool) => tool['id']?.toString() == 'rustdesk-tiny');
          final componentInstalled = widget.desktopComponent == null
              ? true
              : widget.desktopComponent!['installed'] == true;
          final componentSupported = widget.desktopComponent == null
              ? true
              : widget.desktopComponent!['supported'] == true;
          final componentUnsupportedEdition =
              widget.desktopComponent?['state']?.toString() == 'unsupported';
          final activeReady =
              ready && session['is_active'] == true && !widget.busy;
          final showRdp = ClientPlatform.isWindows && protocol == 'rdp';
          final rdpAddr = remoteDesktopAddress(device, address);
          return _ActionGrid(children: [
            if (showRdp)
              SplitActionTile(
                label: context.tr('RDP 远程桌面'),
                subtitle: rdpAddr.isNotEmpty ? rdpAddr : ':3389',
                tag: context.tr('系统内置'),
                tooltip: context.tr('通过隧道连接 Windows 远程桌面。'),
                primary: ready,
                icon: 'Monitor',
                onTap: ready && !widget.busy ? widget.onRdp : null,
                altItems: ready && rdpAddr.isNotEmpty
                    ? [
                        SplitActionItem(
                          title: context.tr('复制协议链接'),
                          subtitle: 'rdp://$rdpAddr',
                          onSelected: () => widget.onCopy('rdp://$rdpAddr'),
                        ),
                        SplitActionItem(
                          title: context.tr('复制地址和端口'),
                          subtitle: rdpAddr,
                          onSelected:
                              widget.onCopyRdp ?? () => widget.onCopy(rdpAddr),
                        ),
                      ]
                    : const [],
              ),
            if (!showRdp && windows)
              SplitActionTile(
                label: context.tr('RDP 远程桌面'),
                subtitle: rdpAddr.isNotEmpty ? rdpAddr : ':3389',
                tooltip: context.tr('复制通过隧道访问的远程桌面地址（RDP）'),
                icon: 'Monitor',
                onTap: ready && !widget.busy && rdpAddr.isNotEmpty
                    ? (widget.onCopyRdp ?? () => widget.onCopy(rdpAddr))
                    : null,
                altItems: ready && rdpAddr.isNotEmpty
                    ? [
                        SplitActionItem(
                          title: context.tr('复制协议链接'),
                          subtitle: 'rdp://$rdpAddr',
                          onSelected: () => widget.onCopy('rdp://$rdpAddr'),
                        ),
                      ]
                    : const [],
              ),
            if (!ClientPlatform.isBrowserWeb &&
                !hasManagedTiny &&
                !componentUnsupportedEdition)
              SplitActionTile(
                label: 'RustDesk',
                subtitle: !componentInstalled
                    ? context.tr(componentSupported ? '首次点击按需下载' : '请在外置工具中配置')
                    : (address.isNotEmpty ? '$address:21118' : ':21118'),
                tag: !componentInstalled
                    ? context.tr(componentSupported ? '需下载' : '需配置')
                    : null,
                tooltip: context.tr('通过隧道连接 RustDesk。'),
                icon: 'Connection',
                primary: !showRdp && activeReady,
                onTap: activeReady ? widget.onRemote : null,
                altItems: activeReady && address.isNotEmpty
                    ? [
                        SplitActionItem(
                          title: context.tr('复制协议链接'),
                          subtitle: 'rustdesk://$address:21118',
                          onSelected: () =>
                              widget.onCopy('rustdesk://$address:21118'),
                        ),
                        SplitActionItem(
                          title: context.tr('复制地址和端口'),
                          subtitle: '$address:21118',
                          onSelected: () => widget.onCopy('$address:21118'),
                        ),
                      ]
                    : const [],
              ),
            if (!ClientPlatform.isBrowserWeb)
              for (final tool in visibleTools) ...[
                Builder(builder: (context) {
                  final isRustDesk = tool['id']?.toString() == 'rustdesk-tiny';
                  final port = (tool['default_port'] as num?)?.toInt();
                  final toolAddr = address.isEmpty
                      ? ''
                      : (port != null && port > 0 ? '$address:$port' : address);
                  final altItems = <SplitActionItem>[];
                  if (activeReady && toolAddr.isNotEmpty) {
                    if (isRustDesk) {
                      altItems.add(SplitActionItem(
                        title: context.tr('复制协议链接'),
                        subtitle: 'rustdesk://$toolAddr',
                        onSelected: () => widget.onCopy('rustdesk://$toolAddr'),
                      ));
                    }
                    altItems.add(SplitActionItem(
                      title: context.tr('复制地址和端口'),
                      subtitle: toolAddr,
                      onSelected: () => widget.onCopy(toolAddr),
                    ));
                  }
                  final broken = tool['executable_exists'] == false;
                  return SplitActionTile(
                    label: '${tool['name'] ?? ''}',
                    subtitle: broken
                        ? context.tr('点击前往重新选择程序路径')
                        : (toolAddr.isNotEmpty
                            ? toolAddr
                            : (port != null ? ':$port' : null)),
                    tag: broken ? context.tr('路径失效') : null,
                    tooltip: tool['executable_path']?.toString(),
                    leading: buildToolIcon(context, tool['icon'] as Map?,
                        size: 22, color: Theme.of(context).colorScheme.primary),
                    onTap: broken
                        ? widget.onManageTools
                        : (activeReady && widget.onLaunchExternalTool != null
                            ? () => widget.onLaunchExternalTool!(tool)
                            : null),
                    altItems: altItems,
                  );
                }),
              ],
          ]);
        }),
        if (address.isNotEmpty && !graceExpired) ...[
          const SizedBox(height: 18),
          sectionTitle(context, '隧道工具'),
          const SizedBox(height: 8),
          _ActionGrid(minColumnWidth: 200, children: [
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
      ],
      if (!widget.local && extractPublishedServices(device).isNotEmpty) ...[
        Builder(builder: (context) {
          // 仅主动会话就绪时才按对端虚拟 IP 和对端开放给本机的 LAN 网段渲染，
          // 避免把被动会话中本机开放给对方的 CIDR 误用于评估对端服务。
          final activeSessionReady = ready && session['is_active'] == true;
          final compInstalled = widget.desktopComponent == null
              ? false
              : widget.desktopComponent!['installed'] == true;
          final compSupported = widget.desktopComponent == null
              ? true
              : widget.desktopComponent!['supported'] == true;
          final compUnsupported =
              widget.desktopComponent?['state']?.toString() == 'unsupported';
          return PublishedServicesDeviceSection(
            services: extractPublishedServices(device),
            connected: activeSessionReady,
            peerVirtualIp: activeSessionReady ? address : '',
            exposedLanCidrs: activeSessionReady ? lanCidrs : const [],
            onCopy: widget.onCopy,
            externalTools: widget.externalTools,
            onLaunchToolForService: widget.onLaunchToolForService,
            onOpenUrl: widget.onOpenUrl,
            rustDeskInstalled: compInstalled,
            rustDeskSupported: !ClientPlatform.isBrowserWeb &&
                compSupported &&
                !compUnsupported,
            onDownloadRustDesk: !ClientPlatform.isBrowserWeb && !compUnsupported
                ? (widget.onDownloadRustDeskForService ??
                    (_, __) => widget.onRemote())
                : null,
            onManageTools: widget.onManageTools,
          );
        }),
        const SizedBox(height: 22),
      ],
      Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 14),
          child: _SectionHeader('设备详情',
              action: TextButton(
                  onPressed: () => setState(() => expanded = !expanded),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                        child: Text(context.tr(expanded ? '收起设备信息' : '更多设备信息'),
                            maxLines: 1, overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                        turns: expanded ? .5 : 0,
                        duration: clientMotionDuration(context, 120),
                        curve: fluentColorCurve,
                        child: const Icon(Icons.keyboard_arrow_down, size: 16))
                  ])))),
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
          context.tr(protocol == 'vnc' ? 'VNC 端口' : 'RDP 端口'):
              '${remote?['port'] ?? device['service_port'] ?? '-'}',
          context.tr('设备 UUID'):
              '${device['device_uuid'] ?? device['uuid'] ?? '-'}',
        },
      }),
    ]);
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.action});
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: sectionTitle(context, title)),
        if (action != null)
          Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButtonTheme(
                  data: TextButtonThemeData(
                      style: Theme.of(context).textButtonTheme.style?.copyWith(
                            textStyle: MaterialStatePropertyAll(
                                Theme.of(context)
                                    .textTheme
                                    .labelLarge
                                    ?.copyWith(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500)),
                            padding: const MaterialStatePropertyAll(
                                EdgeInsets.symmetric(horizontal: 8)),
                          )),
                  child: action!,
                ),
              )),
      ]);
}

Widget groupLabel(BuildContext context, String title) => Text(context.tr(title),
    style: TextStyle(
        fontSize: 12,
        letterSpacing: .36,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant));

class _ActionGrid extends StatelessWidget {
  const _ActionGrid({required this.children, this.minColumnWidth = 254});
  final double minColumnWidth;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final columns = ((constraints.maxWidth + 10) / (minColumnWidth + 10))
            .floor()
            .clamp(1, 3);
        final width = (constraints.maxWidth - 10 * (columns - 1)) / columns;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final child in children) SizedBox(width: width, child: child)
        ]);
      });
}

class ActionTile extends StatelessWidget {
  const ActionTile(
      {super.key,
      required this.label,
      this.tooltip,
      this.icon,
      this.leading,
      this.subtitle,
      this.onTap,
      this.primary = false});
  final String label;
  final String? tooltip, icon, subtitle;
  final Widget? leading;
  final VoidCallback? onTap;
  final bool primary;
  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final color = primary ? palette.onAccent : palette.text;
    final button = Opacity(
        opacity: onTap == null ? .45 : 1,
        child: FluentPressFeedback(
            enabled: onTap != null,
            child: OutlinedButton(
                onPressed: onTap,
                style: OutlinedButton.styleFrom(
                        side: BorderSide.none,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        alignment: Alignment.centerLeft,
                        foregroundColor: color,
                        minimumSize: const Size(0, 54))
                    .copyWith(
                        foregroundColor: MaterialStatePropertyAll(color),
                        backgroundColor: MaterialStateProperty.resolveWith(
                            (states) => primary
                                ? states.contains(MaterialState.pressed)
                                    ? palette.accentPressed
                                    : states.contains(MaterialState.hovered)
                                        ? palette.accentHover
                                        : palette.accent
                                : palette.actionSurface),
                        overlayColor:
                            MaterialStateProperty.resolveWith((states) {
                          if (states.contains(MaterialState.focused)) {
                            return color.withOpacity(.14);
                          }
                          if (primary) return Colors.transparent;
                          if (states.contains(MaterialState.pressed)) {
                            return palette.pressed;
                          }
                          if (states.contains(MaterialState.hovered)) {
                            return palette.hover;
                          }
                          return null;
                        })),
                child: Row(children: [
                  if (leading != null)
                    leading!
                  else if (icon != null)
                    SourceIcon(icon!, size: 22, color: color),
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
                                  fontFamilyFallback: desktopMonospaceFallback,
                                  fontWeight: FontWeight.w400,
                                  fontSize: 12)),
                      ])),
                ]))));
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: button);
    }
    return button;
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
