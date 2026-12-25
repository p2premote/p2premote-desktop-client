import 'package:flutter/material.dart';
import 'client_style.dart';
import 'localization.dart';

/// 将服务协议映射为入站防火墙的传输层协议（udp -> udp，其余 -> tcp）。
String publishedServiceTransport(String protocol) {
  return protocol.trim().toLowerCase() == 'udp' ? 'udp' : 'tcp';
}

/// 校验并返回 IPv4 的 32 位大端整数，非法返回 null。
int? parseIpv4ToU32(String raw) {
  final parts = raw.trim().split('.');
  if (parts.length != 4) return null;
  var value = 0;
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    final n = int.tryParse(part);
    if (n == null || n < 0 || n > 255) return null;
    value = (value << 8) | n;
  }
  return value;
}

/// 判断目标 IPv4 是否落入任意 CIDR 网段。
bool ipInCidrs(String ip, List<String> cidrs) {
  final ipVal = parseIpv4ToU32(ip);
  if (ipVal == null) return false;
  for (final raw in cidrs) {
    final trimmed = raw.trim();
    final idx = trimmed.indexOf('/');
    if (idx <= 0) continue;
    final netVal = parseIpv4ToU32(trimmed.substring(0, idx));
    final prefix = int.tryParse(trimmed.substring(idx + 1));
    if (netVal == null || prefix == null || prefix < 0 || prefix > 32) {
      continue;
    }
    final mask = prefix == 0 ? 0 : ((0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF);
    if ((ipVal & mask) == (netVal & mask)) {
      return true;
    }
  }
  return false;
}

bool _ruleMatchesTransportPort(Map<String, dynamic> rule, String transport, int port) {
  final proto = (rule['protocol']?.toString() ?? '').toLowerCase();
  final protoOk = proto == 'any' || proto == transport;
  if (!protoOk) return false;
  if (rule['port_any'] == true) return true;
  final ranges = (rule['ports'] as List? ?? const []);
  for (final item in ranges) {
    if (item is Map) {
      final start = (item['start'] as num?)?.toInt() ?? 0;
      final end = (item['end'] as num?)?.toInt() ?? 0;
      if (port >= start && port <= end) return true;
    }
  }
  return false;
}

/// 判断当前访问控制策略是否已放行本机指定传输层协议和端口（支持统一 rules 与旧格式）。
bool isInboundPortAllowed(
  Map<String, dynamic> policy,
  String protocol,
  int port,
) {
  if (port < 1 || port > 65535) return false;
  final transport = publishedServiceTransport(protocol);
  final rawRules = policy['rules'];
  if (rawRules is List) {
    for (final item in rawRules) {
      if (item is Map) {
        final rule = Map<String, dynamic>.from(item);
        final target = (rule['target']?.toString() ?? '').trim().toLowerCase();
        if (target == 'local' &&
            _ruleMatchesTransportPort(rule, transport, port)) {
          return true;
        }
      }
    }
    return false;
  }
  final mode = (policy['mode']?.toString() ?? 'all').toLowerCase();
  if (mode == 'all') return true;
  if (mode == 'deny') return false;
  final ranges = (policy[transport] as List? ?? const []);
  for (final item in ranges) {
    if (item is Map) {
      final start = (item['start'] as num?)?.toInt() ?? 0;
      final end = (item['end'] as num?)?.toInt() ?? 0;
      if (port >= start && port <= end) {
        return true;
      }
    }
  }
  return false;
}

/// 从访问控制策略规则中提取所有显式声明的转发 CIDR 目标（排除 `local` 与 `any`，并去重）。
List<String> extractForwardingCidrs(Map<String, dynamic> policy) {
  final rawRules = policy['rules'];
  if (rawRules is! List) return const [];
  final out = <String>[];
  for (final item in rawRules) {
    if (item is Map) {
      final target = (item['target']?.toString() ?? '').trim().toLowerCase();
      if (target.isNotEmpty &&
          target != 'local' &&
          target != 'any' &&
          !out.contains(target)) {
        out.add(target);
      }
    }
  }
  return out;
}

/// 判断当前访问控制策略是否已放行转发目标主机的指定传输层协议和端口。
bool isForwardedPortAllowed(
  Map<String, dynamic> policy,
  String lanIp,
  String protocol,
  int port,
) {
  if (port < 1 || port > 65535) return false;
  final cleanIp = lanIp.trim();
  if (parseIpv4ToU32(cleanIp) == null) return false;
  final rawRules = policy['rules'];
  if (rawRules is! List) {
    // 旧格式未做转发端口拦截，仅依赖 LAN 网段覆盖。
    return true;
  }
  final transport = publishedServiceTransport(protocol);
  final concreteCidrs = extractForwardingCidrs(policy);
  if (!ipInCidrs(cleanIp, concreteCidrs)) return false;
  for (final item in rawRules) {
    if (item is Map) {
      final rule = Map<String, dynamic>.from(item);
      final target = (rule['target']?.toString() ?? '').trim().toLowerCase();
      final targetHit = target == 'any' ||
          (target != 'local' && ipInCidrs(cleanIp, [target]));
      if (targetHit && _ruleMatchesTransportPort(rule, transport, port)) {
        return true;
      }
    }
  }
  return false;
}

/// 筛选启用且绑定了指定快捷服务协议的本机外部工具列表。
List<Map<String, dynamic>> matchingExternalToolsForProtocol(
  List<Map<String, dynamic>> tools,
  String protocol,
) {
  final target = protocol.trim().toLowerCase();
  if (target.isEmpty) return const [];
  return tools.where((tool) {
    if (tool['enabled'] == false) return false;
    final list = (tool['protocols'] as List? ?? const [])
        .map((e) => e.toString().trim().toLowerCase())
        .where((e) => e.isNotEmpty);
    return list.contains(target);
  }).toList();
}

/// 判断某外部工具是否专门绑定到了快捷服务协议（未绑定或为托管桌面工具则保留在远程桌面区）。
bool isProtocolBoundExternalTool(Map<String, dynamic> tool) {
  if (tool['id']?.toString() == 'rustdesk-tiny') return false;
  final list = (tool['protocols'] as List? ?? const [])
      .map((e) => e.toString().trim())
      .where((e) => e.isNotEmpty);
  return list.isNotEmpty;
}

/// 生成带协议头的链接（用于 Alt 下拉「复制协议链接」），纯 tcp/udp 返回 null。
String? formatProtocolLink(Map<String, dynamic> service, String host) {
  final protocol = (service['protocol']?.toString() ?? '').trim().toLowerCase();
  final port = (service['port'] as num?)?.toInt() ?? 0;
  if (host.trim().isEmpty || port <= 0) return null;
  final h = host.trim();
  switch (protocol) {
    case 'ssh':
      final user = service['username']?.toString().trim() ?? '';
      final prefix = user.isNotEmpty ? '$user@' : '';
      return 'ssh://$prefix$h:$port';
    case 'http':
    case 'https':
      final defaultPort = protocol == 'https' ? 443 : 80;
      final portPart = port == defaultPort ? '' : ':$port';
      var path = service['path']?.toString().trim() ?? '';
      if (path.isNotEmpty && !path.startsWith('/')) {
        path = '/$path';
      }
      return '$protocol://$h$portPart$path';
    case 'rdp':
      return 'rdp://$h:$port';
    case 'vnc':
      return 'vnc://$h:$port';
    case 'smb':
      return port == 445 ? 'smb://$h' : 'smb://$h:$port';
    case 'rustdesk':
      return 'rustdesk://$h:$port';
    default:
      return null;
  }
}

class PublishedServiceCopyFormat {
  const PublishedServiceCopyFormat({
    required this.primary,
    required this.actionLabel,
    this.secondary,
  });

  final String primary;
  final String actionLabel;
  final String? secondary;
}

/// 按协议格式化一键复制内容与次级 host:port 内容。
PublishedServiceCopyFormat formatPublishedServiceCopy(
  Map<String, dynamic> service,
  String host,
) {
  final protocol = (service['protocol']?.toString() ?? 'tcp').toLowerCase();
  final port = (service['port'] as num?)?.toInt() ?? 0;
  final hostPort = '$host:$port';
  if (protocol == 'ssh') {
    final user = service['username']?.toString().trim() ?? '';
    final userPrefix = user.isNotEmpty ? '$user@' : '';
    final portFlag = port != 22 ? ' -p $port' : '';
    return PublishedServiceCopyFormat(
      primary: 'ssh $userPrefix$host$portFlag',
      secondary: hostPort,
      actionLabel: '复制命令',
    );
  }
  if (protocol == 'http' || protocol == 'https') {
    final defaultPort = protocol == 'https' ? 443 : 80;
    final portPart = port == defaultPort ? '' : ':$port';
    var path = service['path']?.toString().trim() ?? '';
    if (path.isNotEmpty && !path.startsWith('/')) {
      path = '/$path';
    }
    return PublishedServiceCopyFormat(
      primary: '$protocol://$host$portPart$path',
      secondary: hostPort,
      actionLabel: '复制链接',
    );
  }
  if (protocol == 'smb') {
    return PublishedServiceCopyFormat(
      primary: '\\\\$host',
      secondary: hostPort,
      actionLabel: '复制地址',
    );
  }
  return PublishedServiceCopyFormat(
    primary: hostPort,
    actionLabel: '复制地址',
  );
}

enum PublishedServiceSessionStatus { preview, ready, blocked }

class EvaluatedPublishedService {
  const EvaluatedPublishedService({
    required this.status,
    required this.displayText,
    required this.sourceLabel,
    required this.actionLabel,
    this.resolvedHost = '',
    this.resolvedPort = 0,
    this.primaryCopy = '',
    this.secondaryCopy,
    this.protocolLink,
    this.warningReason = '',
  });

  final PublishedServiceSessionStatus status;
  final String displayText;
  final String sourceLabel;
  final String actionLabel;
  final String resolvedHost;
  final int resolvedPort;
  final String primaryCopy;
  final String? secondaryCopy;
  final String? protocolLink;
  final String warningReason;
}

/// 结合同一隧道会话的 peer_virtual_ip 与 exposed_lan_cidrs 评估服务条目展示态。
EvaluatedPublishedService evaluateActivePublishedService(
  Map<String, dynamic> service, {
  required bool connected,
  required String peerVirtualIp,
  required List<String> exposedLanCidrs,
}) {
  final targetType =
      (service['target_type']?.toString() ?? 'virtual_ip').toLowerCase();
  final port = (service['port'] as num?)?.toInt() ?? 0;
  final lanIp = service['lan_ip']?.toString().trim() ?? '';
  final isLan = targetType == 'lan_host';
  final sourceLabel = isLan ? 'LAN' : '虚拟 IP';

  if (!connected) {
    return EvaluatedPublishedService(
      status: PublishedServiceSessionStatus.preview,
      displayText: isLan ? '$lanIp:$port' : ':$port',
      sourceLabel: sourceLabel,
      actionLabel: '复制',
      resolvedPort: port,
    );
  }

  if (!isLan) {
    final host = peerVirtualIp.trim();
    if (host.isEmpty) {
      return EvaluatedPublishedService(
        status: PublishedServiceSessionStatus.preview,
        displayText: ':$port',
        sourceLabel: sourceLabel,
        actionLabel: '复制',
        resolvedPort: port,
      );
    }
    final formatted = formatPublishedServiceCopy(service, host);
    return EvaluatedPublishedService(
      status: PublishedServiceSessionStatus.ready,
      displayText: formatted.primary,
      sourceLabel: sourceLabel,
      actionLabel: formatted.actionLabel,
      resolvedHost: host,
      resolvedPort: port,
      primaryCopy: formatted.primary,
      secondaryCopy: formatted.secondary,
      protocolLink: formatProtocolLink(service, host),
    );
  }

  if (ipInCidrs(lanIp, exposedLanCidrs)) {
    final formatted = formatPublishedServiceCopy(service, lanIp);
    return EvaluatedPublishedService(
      status: PublishedServiceSessionStatus.ready,
      displayText: formatted.primary,
      sourceLabel: sourceLabel,
      actionLabel: formatted.actionLabel,
      resolvedHost: lanIp,
      resolvedPort: port,
      primaryCopy: formatted.primary,
      secondaryCopy: formatted.secondary,
      protocolLink: formatProtocolLink(service, lanIp),
    );
  }

  final reason = exposedLanCidrs.isEmpty ? '本次隧道未开放 LAN' : '本次网段未覆盖 $lanIp';
  return EvaluatedPublishedService(
    status: PublishedServiceSessionStatus.blocked,
    displayText: '$lanIp:$port',
    sourceLabel: sourceLabel,
    actionLabel: '复制',
    resolvedHost: lanIp,
    resolvedPort: port,
    warningReason: reason,
  );
}

/// 从访问控制策略中提取所有 `target == "any"` 的转发规则列表。
List<Map<String, dynamic>> extractForwardingAnyRules(
  Map<String, dynamic> policy,
) {
  final rawRules = policy['rules'];
  if (rawRules is! List) return const [];
  return rawRules
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .where(
          (rule) => (rule['target']?.toString() ?? '').trim().toLowerCase() == 'any')
      .toList();
}

/// 将单条访问控制规则格式化为可读摘要（支持中英文）。
String formatAccessRuleSummary(
  BuildContext context,
  Map<String, dynamic> rule,
) {
  final target = (rule['target']?.toString() ?? '').trim();
  final tLabel = target == 'local'
      ? context.tr('本机')
      : (target == 'any' ? context.tr('转发 Any') : target);
  final proto = (rule['protocol']?.toString() ?? '').toUpperCase();
  final portAny = rule['port_any'] == true;
  final ports = (rule['ports'] as List? ?? const [])
      .whereType<Map>()
      .map((p) => p['start'] == p['end']
          ? '${p['start']}'
          : '${p['start']}-${p['end']}')
      .join(', ');
  final pLabel = proto == 'ICMP' ? 'Ping' : (portAny ? 'Any' : ports);
  return '$tLabel · $proto · $pLabel';
}

enum PublishedServiceRuleChangeKind {
  alreadyAllowedLocal,
  alreadyAllowedForward,
  allowLocalPort,
  allowForwardNewTarget,
  allowForwardExistingRoute,
  invalidLanIp,
}

class RuleChangeDescription {
  const RuleChangeDescription({
    required this.kind,
    required this.needed,
    this.invalid = false,
    this.targetType = 'virtual_ip',
    this.target = 'local',
    this.lanIp = '',
    this.transport = 'tcp',
    this.port = 0,
    this.routeCovered = true,
    this.inheritedAnyRules = const [],
    this.adjustmentPayload = const {'kind': 'none'},
  });

  final PublishedServiceRuleChangeKind kind;
  final bool needed;
  final bool invalid;
  final String targetType;
  final String target;
  final String lanIp;
  final String transport;
  final int port;
  final bool routeCovered;
  final List<Map<String, dynamic>> inheritedAnyRules;
  final Map<String, dynamic> adjustmentPayload;

  String get transportUpper => transport.toUpperCase();

  String localizedOkText(BuildContext context) {
    if (kind == PublishedServiceRuleChangeKind.alreadyAllowedForward) {
      return context
          .tr('规则已放行（转发 {ip} · {transport} {port}）')
          .replaceAll('{ip}', lanIp)
          .replaceAll('{transport}', transportUpper)
          .replaceAll('{port}', '$port');
    }
    return context
        .tr('规则已放行（{transport} {port}）')
        .replaceAll('{transport}', transportUpper)
        .replaceAll('{port}', '$port');
  }

  String localizedSummary(BuildContext context) {
    switch (kind) {
      case PublishedServiceRuleChangeKind.alreadyAllowedLocal:
      case PublishedServiceRuleChangeKind.alreadyAllowedForward:
        return localizedOkText(context);
      case PublishedServiceRuleChangeKind.allowLocalPort:
        return context
            .tr('当前访问控制未放行本机 {transport} {port}。')
            .replaceAll('{transport}', transportUpper)
            .replaceAll('{port}', '$port');
      case PublishedServiceRuleChangeKind.invalidLanIp:
        return context.tr('请输入合法的目标局域网 IPv4 地址（例如 192.168.1.50）。');
      case PublishedServiceRuleChangeKind.allowForwardNewTarget:
        return context
            .tr('当前未开放转发至 {ip}（或未放行 {transport} {port}）。')
            .replaceAll('{ip}', lanIp)
            .replaceAll('{transport}', transportUpper)
            .replaceAll('{port}', '$port');
      case PublishedServiceRuleChangeKind.allowForwardExistingRoute:
        return context
            .tr('已存在转发路由，但当前规则未放行 {ip} 的 {transport} {port}。')
            .replaceAll('{ip}', lanIp)
            .replaceAll('{transport}', transportUpper)
            .replaceAll('{port}', '$port');
    }
  }

  List<String> localizedDiffLines(BuildContext context) {
    switch (kind) {
      case PublishedServiceRuleChangeKind.allowLocalPort:
        return [
          context
              .tr('新增规则：本机 · {transport} {port}')
              .replaceAll('{transport}', transportUpper)
              .replaceAll('{port}', '$port'),
          context.tr('生效范围：保存后立即生效，适用于所有对端（快捷服务目录本身仅同账号可见）'),
        ];
      case PublishedServiceRuleChangeKind.allowForwardNewTarget:
      case PublishedServiceRuleChangeKind.allowForwardExistingRoute:
        final lines = <String>[
          context
              .tr('新增转发规则：{target} · {transport} {port}（仅放行该主机此端口）')
              .replaceAll('{target}', target)
              .replaceAll('{transport}', transportUpper)
              .replaceAll('{port}', '$port'),
        ];
        if (!routeCovered) {
          lines.add(context.tr('路由提示：新开放的转发目标需重连现有隧道后可路由到达'));
        }
        if (inheritedAnyRules.isNotEmpty) {
          lines.add(
            context
                .tr('继承规则提示：新增 {target} 后，还将同步继承以下已有转发 Any 规则：')
                .replaceAll('{target}', target),
          );
          for (final rule in inheritedAnyRules) {
            lines.add(formatAccessRuleSummary(context, rule));
          }
        }
        return lines;
      default:
        return const [];
    }
  }

  String localizedCheckLabel(BuildContext context) {
    if (kind == PublishedServiceRuleChangeKind.allowLocalPort) {
      return context
          .tr('保存并放行本机 {transport} {port}')
          .replaceAll('{transport}', transportUpper)
          .replaceAll('{port}', '$port');
    }
    if (kind == PublishedServiceRuleChangeKind.allowForwardNewTarget ||
        kind == PublishedServiceRuleChangeKind.allowForwardExistingRoute) {
      return context
          .tr('放行 {target} 的 {transport} {port}')
          .replaceAll('{target}', target)
          .replaceAll('{transport}', transportUpper)
          .replaceAll('{port}', '$port');
    }
    return '';
  }

  String localizedSaveButtonLabel(BuildContext context) {
    if (kind == PublishedServiceRuleChangeKind.allowLocalPort) {
      return context
          .tr('保存并放行 {transport} {port}')
          .replaceAll('{transport}', transportUpper)
          .replaceAll('{port}', '$port');
    }
    if (kind == PublishedServiceRuleChangeKind.allowForwardNewTarget ||
        kind == PublishedServiceRuleChangeKind.allowForwardExistingRoute) {
      return context
          .tr('保存并放行 {ip}:{port}')
          .replaceAll('{ip}', lanIp)
          .replaceAll('{port}', '$port');
    }
    return context.tr('保存目录');
  }
}

/// 生成被动端防火墙/LAN 联动的结构化预览与提交载荷（表单与列表确认面板共用）。
RuleChangeDescription describePublishedServiceRuleChange({
  required String targetType,
  required String protocol,
  required int port,
  required String lanIp,
  required Map<String, dynamic> serviceAccessPolicy,
  required bool lanEnabled,
  required List<String> lanCidrs,
  List<Map<String, dynamic>>? forwardingAnyRules,
  Map<String, dynamic>? linkagePreview,
}) {
  final transport = publishedServiceTransport(protocol);

  if (targetType == 'virtual_ip') {
    final allowed = linkagePreview != null
        ? linkagePreview['already_allowed'] == true
        : isInboundPortAllowed(serviceAccessPolicy, protocol, port);
    if (allowed) {
      return RuleChangeDescription(
        kind: PublishedServiceRuleChangeKind.alreadyAllowedLocal,
        needed: false,
        targetType: 'virtual_ip',
        target: 'local',
        transport: transport,
        port: port,
      );
    }
    return RuleChangeDescription(
      kind: PublishedServiceRuleChangeKind.allowLocalPort,
      needed: true,
      targetType: 'virtual_ip',
      target: 'local',
      transport: transport,
      port: port,
      adjustmentPayload: {
        'kind': 'allow_service',
        'target_type': 'virtual_ip',
        'transport': transport,
        'port': port,
        'expected_any_rules': <Map<String, dynamic>>[],
      },
    );
  }

  final cleanIp = lanIp.trim();
  if (parseIpv4ToU32(cleanIp) == null) {
    return RuleChangeDescription(
      kind: PublishedServiceRuleChangeKind.invalidLanIp,
      needed: true,
      invalid: true,
      targetType: 'lan_host',
      lanIp: cleanIp,
      transport: transport,
      port: port,
      routeCovered: false,
    );
  }

  final target = linkagePreview?['target']?.toString().trim().isNotEmpty == true
      ? linkagePreview!['target'].toString().trim()
      : '$cleanIp/32';
  final routeCovered = linkagePreview != null
      ? linkagePreview['route_covered'] == true
      : (lanEnabled && ipInCidrs(cleanIp, lanCidrs));
  final alreadyAllowed = linkagePreview != null
      ? linkagePreview['already_allowed'] == true
      : (routeCovered &&
          isForwardedPortAllowed(serviceAccessPolicy, cleanIp, protocol, port));

  if (alreadyAllowed) {
    return RuleChangeDescription(
      kind: PublishedServiceRuleChangeKind.alreadyAllowedForward,
      needed: false,
      targetType: 'lan_host',
      target: target,
      lanIp: cleanIp,
      transport: transport,
      port: port,
      routeCovered: routeCovered,
    );
  }

  final List<Map<String, dynamic>> inheritedAnyRules;
  if (linkagePreview != null && linkagePreview['inherited_any_rules'] is List) {
    inheritedAnyRules = (linkagePreview['inherited_any_rules'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  } else if (!routeCovered) {
    inheritedAnyRules =
        forwardingAnyRules ?? extractForwardingAnyRules(serviceAccessPolicy);
  } else {
    inheritedAnyRules = const [];
  }

  return RuleChangeDescription(
    kind: routeCovered
        ? PublishedServiceRuleChangeKind.allowForwardExistingRoute
        : PublishedServiceRuleChangeKind.allowForwardNewTarget,
    needed: true,
    targetType: 'lan_host',
    target: target,
    lanIp: cleanIp,
    transport: transport,
    port: port,
    routeCovered: routeCovered,
    inheritedAnyRules: inheritedAnyRules,
    adjustmentPayload: {
      'kind': 'allow_service',
      'target_type': 'lan_host',
      'lan_ip': cleanIp,
      'transport': transport,
      'port': port,
      'expected_any_rules': inheritedAnyRules,
    },
  );
}

/// 从设备对象中提取勾选展示的快捷服务列表。
List<Map<String, dynamic>> extractPublishedServices(
    Map<String, dynamic>? device) {
  if (device == null) return const [];
  final raw = device['published_services'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .where((item) => item['enabled'] != false)
      .toList();
}

/// 统一 Split Action 下拉项模型。
class SplitActionItem {
  const SplitActionItem({
    required this.title,
    this.subtitle,
    required this.onSelected,
  });

  final String title;
  final String? subtitle;
  final VoidCallback onSelected;
}

/// 统一 Split Action 磁贴（左侧主操作 + 右侧 ▾ Alt 下拉菜单），供远程桌面与快捷服务共用。
class SplitActionTile extends StatelessWidget {
  const SplitActionTile({
    super.key,
    required this.label,
    this.subtitle,
    this.tag,
    this.warning,
    this.tooltip,
    this.icon,
    this.leading,
    this.primary = false,
    this.onTap,
    this.altItems = const [],
  });

  final String label;
  final String? subtitle;
  final String? tag;
  final String? warning;
  final String? tooltip;
  final String? icon;
  final Widget? leading;
  final bool primary;
  final VoidCallback? onTap;
  final List<SplitActionItem> altItems;

  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final enabled = onTap != null;
    final bg = primary && enabled
        ? palette.accent
        : (enabled ? palette.actionSurface : palette.subtle);
    final fg = primary && enabled
        ? palette.onAccent
        : (enabled ? palette.text : palette.disabled);
    final subFg = primary && enabled
        ? palette.onAccent.withOpacity(0.85)
        : palette.tertiary;
    final tile = Material(
      color: bg,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: InkWell(
                hoverColor: primary ? fg.withOpacity(.10) : palette.hover,
                highlightColor: primary ? fg.withOpacity(.16) : palette.pressed,
                focusColor: fg.withOpacity(.14),
                onTap: onTap,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                  child: Row(
                    children: [
                      if (leading != null) ...[
                        leading!,
                        const SizedBox(width: 10),
                      ] else if (icon != null) ...[
                        SourceIcon(icon!, size: 18, color: fg),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: fg,
                                    ),
                                  ),
                                ),
                                if (tag != null && tag!.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: primary && enabled
                                          ? palette.onAccent.withOpacity(0.18)
                                          : palette.stroke,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      tag!,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: primary && enabled
                                            ? palette.onAccent
                                            : palette.secondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (subtitle != null && subtitle!.isNotEmpty)
                              Text(
                                subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: desktopMonospace,
                                  fontFamilyFallback: desktopMonospaceFallback,
                                  fontSize: 11.5,
                                  color: subFg,
                                ),
                              ),
                            if (warning != null && warning!.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  '⚠ $warning',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: palette.warning,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (altItems.isNotEmpty)
              PopupMenuButton<int>(
                enabled: enabled,
                tooltip: context.tr('更多连接选项'),
                padding: EdgeInsets.zero,
                onSelected: (index) => altItems[index].onSelected(),
                itemBuilder: (context) => [
                  for (var i = 0; i < altItems.length; i++)
                    PopupMenuItem<int>(
                      value: i,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(altItems[i].title,
                              style: const TextStyle(
                                  fontSize: 12.5, fontWeight: FontWeight.w500)),
                          if (altItems[i].subtitle != null &&
                              altItems[i].subtitle!.isNotEmpty)
                            Text(
                              altItems[i].subtitle!,
                              style: TextStyle(
                                fontFamily: desktopMonospace,
                                fontFamilyFallback: desktopMonospaceFallback,
                                fontSize: 11,
                                color: palette.tertiary,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
                child: SizedBox(
                  width: 32,
                  child: Center(
                    child: Icon(
                      Icons.arrow_drop_down,
                      size: 18,
                      color: enabled ? fg : palette.disabled,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: tile,
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: content);
    }
    return content;
  }
}

/// 主动端设备详情页的「快捷服务」分区（0 条时隐藏整个分区，与外部工具按协议联动）。
class PublishedServicesDeviceSection extends StatefulWidget {
  final List<Map<String, dynamic>> services;
  final bool connected;
  final String peerVirtualIp;
  final List<String> exposedLanCidrs;
  final ValueChanged<String> onCopy;
  final List<Map<String, dynamic>> externalTools;
  final void Function(
    Map<String, dynamic> tool,
    String host,
    int port,
    String username,
  )? onLaunchToolForService;
  final ValueChanged<String>? onOpenUrl;
  final void Function(String host, int port)? onDownloadRustDesk;
  final VoidCallback? onManageTools;
  final bool rustDeskSupported;
  final bool rustDeskInstalled;

  const PublishedServicesDeviceSection({
    super.key,
    required this.services,
    required this.connected,
    required this.peerVirtualIp,
    required this.exposedLanCidrs,
    required this.onCopy,
    this.externalTools = const [],
    this.onLaunchToolForService,
    this.onOpenUrl,
    this.onDownloadRustDesk,
    this.onManageTools,
    this.rustDeskSupported = true,
    this.rustDeskInstalled = false,
  });

  @override
  State<PublishedServicesDeviceSection> createState() =>
      _PublishedServicesDeviceSectionState();
}

class _PublishedServicesDeviceSectionState
    extends State<PublishedServicesDeviceSection> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final total = widget.services.length;
    if (total == 0) return const SizedBox.shrink();

    final palette = FluentPalette.of(context);
    final visible =
        expanded ? widget.services : widget.services.take(4).toList();

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: sectionTitle(context, '快捷服务')),
              if (!widget.connected)
                Text(
                  context.tr('连接后可用'),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: palette.tertiary),
                ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 460 ? 2 : 1;
              const spacing = 10.0;
              final itemWidth = columns == 1
                  ? constraints.maxWidth
                  : (constraints.maxWidth - spacing) / 2;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final service in visible)
                    SizedBox(
                      width: itemWidth,
                      child: _buildServiceTile(context, service),
                    ),
                ],
              );
            },
          ),
          if (total > 4)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => expanded = !expanded),
                child: Text(
                  expanded
                      ? context.tr('收起')
                      : '${context.tr('展开全部')}（${context.tr('共')} $total ${context.tr('项')}）',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildServiceTile(BuildContext context, Map<String, dynamic> service) {
    final evaluated = evaluateActivePublishedService(
      service,
      connected: widget.connected,
      peerVirtualIp: widget.peerVirtualIp,
      exposedLanCidrs: widget.exposedLanCidrs,
    );
    final protocol = (service['protocol']?.toString() ?? 'tcp').toLowerCase();
    final name = service['name']?.toString() ?? '';
    final username = service['username']?.toString().trim() ?? '';
    final ready = evaluated.status == PublishedServiceSessionStatus.ready;
    final matchedTools =
        matchingExternalToolsForProtocol(widget.externalTools, protocol);
    final validTools =
        matchedTools.where((t) => t['executable_exists'] != false).toList();
    final hasBrokenTool = matchedTools.isNotEmpty && validTools.isEmpty;
    final canLaunchTools =
        ready && validTools.isNotEmpty && widget.onLaunchToolForService != null;
    final hostPort = '${evaluated.resolvedHost}:${evaluated.resolvedPort}';

    VoidCallback? mainAction;
    String subtitle = evaluated.displayText;
    String tag = evaluated.sourceLabel;
    final altItems = <SplitActionItem>[];

    if (ready) {
      if (canLaunchTools) {
        final primaryTool = validTools.first;
        final primaryToolName = primaryTool['name']?.toString() ?? '';
        subtitle = '$primaryToolName · ${evaluated.displayText}';
        mainAction = () => widget.onLaunchToolForService!(
              primaryTool,
              evaluated.resolvedHost,
              evaluated.resolvedPort,
              username,
            );
        for (final otherTool in validTools.skip(1)) {
          altItems.add(SplitActionItem(
            title: '用 ${otherTool['name'] ?? ''} 打开',
            subtitle: hostPort,
            onSelected: () => widget.onLaunchToolForService!(
              otherTool,
              evaluated.resolvedHost,
              evaluated.resolvedPort,
              username,
            ),
          ));
        }
        if (protocol == 'ssh') {
          altItems.add(SplitActionItem(
            title: '复制 SSH 命令',
            subtitle: evaluated.primaryCopy,
            onSelected: () => widget.onCopy(evaluated.primaryCopy),
          ));
        }
        if (evaluated.protocolLink != null) {
          altItems.add(SplitActionItem(
            title: '复制协议链接',
            subtitle: evaluated.protocolLink,
            onSelected: () => widget.onCopy(evaluated.protocolLink!),
          ));
        }
        altItems.add(SplitActionItem(
          title: '复制地址和端口',
          subtitle: hostPort,
          onSelected: () => widget.onCopy(hostPort),
        ));
      } else if (protocol == 'rustdesk' &&
          !widget.rustDeskInstalled &&
          widget.rustDeskSupported &&
          widget.onDownloadRustDesk != null) {
        tag = '需下载';
        subtitle = '首次点击按需下载 · $hostPort';
        mainAction = () => widget.onDownloadRustDesk!(
              evaluated.resolvedHost,
              evaluated.resolvedPort,
            );
        if (evaluated.protocolLink != null) {
          altItems.add(SplitActionItem(
            title: '复制协议链接',
            subtitle: evaluated.protocolLink,
            onSelected: () => widget.onCopy(evaluated.protocolLink!),
          ));
        }
        altItems.add(SplitActionItem(
          title: '复制地址和端口',
          subtitle: hostPort,
          onSelected: () => widget.onCopy(hostPort),
        ));
      } else if ((protocol == 'http' || protocol == 'https') &&
          widget.onOpenUrl != null &&
          evaluated.protocolLink != null) {
        mainAction = () => widget.onOpenUrl!(evaluated.protocolLink!);
        altItems.add(SplitActionItem(
          title: '复制链接',
          subtitle: evaluated.protocolLink,
          onSelected: () => widget.onCopy(evaluated.protocolLink!),
        ));
        altItems.add(SplitActionItem(
          title: '复制地址和端口',
          subtitle: hostPort,
          onSelected: () => widget.onCopy(hostPort),
        ));
      } else {
        if (hasBrokenTool) tag = '路径失效';
        mainAction = () => widget.onCopy(evaluated.primaryCopy);
        if (evaluated.protocolLink != null &&
            evaluated.protocolLink != evaluated.primaryCopy) {
          altItems.add(SplitActionItem(
            title: '复制协议链接',
            subtitle: evaluated.protocolLink,
            onSelected: () => widget.onCopy(evaluated.protocolLink!),
          ));
        }
        if (evaluated.secondaryCopy != null &&
            evaluated.secondaryCopy != evaluated.primaryCopy) {
          altItems.add(SplitActionItem(
            title: '复制地址和端口',
            subtitle: evaluated.secondaryCopy,
            onSelected: () => widget.onCopy(evaluated.secondaryCopy!),
          ));
        }
        if (widget.onManageTools != null) {
          altItems.add(SplitActionItem(
            title: hasBrokenTool ? '修复外部客户端路径…' : '绑定外部客户端…',
            onSelected: widget.onManageTools!,
          ));
        }
      }
    }

    return SplitActionTile(
      label: name,
      subtitle: subtitle,
      tag: tag,
      warning: evaluated.warningReason.isEmpty ? null : evaluated.warningReason,
      tooltip: name,
      icon: _iconForProtocol(protocol),
      onTap: mainAction,
      altItems: altItems,
    );
  }

  String _iconForProtocol(String protocol) {
    switch (protocol) {
      case 'rdp':
      case 'vnc':
      case 'rustdesk':
        return 'Monitor';
      case 'http':
      case 'https':
        return 'Connection';
      default:
        return 'CopyDocument';
    }
  }
}

/// 主动端隧道展开区的紧凑快捷服务列表（空段直接隐藏）。
class PublishedServicesTunnelSection extends StatefulWidget {
  const PublishedServicesTunnelSection({
    super.key,
    required this.services,
    required this.connected,
    required this.peerVirtualIp,
    required this.exposedLanCidrs,
    required this.onCopy,
  });

  final List<Map<String, dynamic>> services;
  final bool connected;
  final String peerVirtualIp;
  final List<String> exposedLanCidrs;
  final ValueChanged<String> onCopy;

  @override
  State<PublishedServicesTunnelSection> createState() =>
      _PublishedServicesTunnelSectionState();
}

class _PublishedServicesTunnelSectionState
    extends State<PublishedServicesTunnelSection> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    if (widget.services.isEmpty) return const SizedBox.shrink();
    final palette = FluentPalette.of(context);
    final total = widget.services.length;
    final visible =
        expanded ? widget.services : widget.services.take(3).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        Divider(height: 1, color: palette.divider),
        const SizedBox(height: 8),
        Text(
          context.tr('快捷服务'),
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) Divider(height: 1, color: palette.divider),
          _buildRow(context, palette, visible[i]),
        ],
        if (total > 3)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                minimumSize: const Size(0, 26),
              ),
              onPressed: () => setState(() => expanded = !expanded),
              child: Text(
                expanded
                    ? context.tr('收起')
                    : '${context.tr('展开全部')}（${context.tr('共')} $total ${context.tr('项')}）',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRow(
    BuildContext context,
    FluentPalette palette,
    Map<String, dynamic> service,
  ) {
    final evaluated = evaluateActivePublishedService(
      service,
      connected: widget.connected,
      peerVirtualIp: widget.peerVirtualIp,
      exposedLanCidrs: widget.exposedLanCidrs,
    );
    final protocol = (service['protocol']?.toString() ?? 'tcp').toUpperCase();
    final name = service['name']?.toString() ?? '';
    final ready = evaluated.status == PublishedServiceSessionStatus.ready;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(
            protocol,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: palette.accent,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text('·', style: TextStyle(color: palette.tertiary)),
          ),
          Expanded(
            flex: 2,
            child: Tooltip(
              message: name,
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w500),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: ready
                ? SelectableText(
                    evaluated.displayText,
                    style: TextStyle(
                      fontFamily: desktopMonospace,
                      fontFamilyFallback: desktopMonospaceFallback,
                      fontSize: 12,
                      color: palette.regular,
                    ),
                  )
                : Text(
                    '⚠ ${evaluated.warningReason}',
                    style: TextStyle(fontSize: 12, color: palette.warning),
                  ),
          ),
          if (ready)
            IconButton(
              tooltip: context.tr(evaluated.actionLabel),
              onPressed: () => widget.onCopy(evaluated.primaryCopy),
              icon: const SourceIcon('CopyDocument', size: 14),
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
              padding: EdgeInsets.zero,
            ),
        ],
      ),
    );
  }
}
