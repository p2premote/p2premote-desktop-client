import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/published_services.dart';

void main() {
  test('formatPublishedServiceCopy formats ssh, http/https, smb, and tcp', () {
    final sshDefault = formatPublishedServiceCopy(
      {'protocol': 'ssh', 'port': 22, 'username': 'root'},
      '100.99.71.2',
    );
    expect(sshDefault.primary, 'ssh root@100.99.71.2');
    expect(sshDefault.secondary, '100.99.71.2:22');
    expect(sshDefault.actionLabel, '复制命令');

    final sshCustom = formatPublishedServiceCopy(
      {'protocol': 'ssh', 'port': 2222},
      '100.99.71.2',
    );
    expect(sshCustom.primary, 'ssh 100.99.71.2 -p 2222');

    final httpsDefault = formatPublishedServiceCopy(
      {'protocol': 'https', 'port': 443, 'path': 'admin'},
      '100.99.71.2',
    );
    expect(httpsDefault.primary, 'https://100.99.71.2/admin');
    expect(httpsDefault.secondary, '100.99.71.2:443');
    expect(httpsDefault.actionLabel, '复制链接');

    final tcp = formatPublishedServiceCopy(
      {'protocol': 'tcp', 'port': 5432},
      '192.168.1.20',
    );
    expect(tcp.primary, '192.168.1.20:5432');
    expect(tcp.secondary, isNull);
    expect(tcp.actionLabel, '复制地址');
  });

  test('evaluateActivePublishedService distinguishes preview, ready, and lan blocked', () {
    final lanSvc = {
      'id': '1',
      'name': '路由器',
      'target_type': 'lan_host',
      'lan_ip': '10.0.0.1',
      'protocol': 'http',
      'port': 80,
      'enabled': true,
    };

    final preview = evaluateActivePublishedService(
      lanSvc,
      connected: false,
      peerVirtualIp: '',
      exposedLanCidrs: const [],
    );
    expect(preview.status, PublishedServiceSessionStatus.preview);

    final noLan = evaluateActivePublishedService(
      lanSvc,
      connected: true,
      peerVirtualIp: '100.99.71.2',
      exposedLanCidrs: const [],
    );
    expect(noLan.status, PublishedServiceSessionStatus.blocked);
    expect(noLan.warningReason, '本次隧道未开放 LAN');

    final notCovered = evaluateActivePublishedService(
      lanSvc,
      connected: true,
      peerVirtualIp: '100.99.71.2',
      exposedLanCidrs: const ['192.168.1.0/24'],
    );
    expect(notCovered.status, PublishedServiceSessionStatus.blocked);
    expect(notCovered.warningReason, '本次网段未覆盖 10.0.0.1');

    final covered = evaluateActivePublishedService(
      lanSvc,
      connected: true,
      peerVirtualIp: '100.99.71.2',
      exposedLanCidrs: const ['10.0.0.0/24'],
    );
    expect(covered.status, PublishedServiceSessionStatus.ready);
    expect(covered.primaryCopy, 'http://10.0.0.1');
  });

  test('describePublishedServiceRuleChange separates TCP/UDP and handles deny/LAN', () {
    final policy = {
      'mode': 'allowlist',
      'tcp': [
        {'start': 514, 'end': 514}
      ],
      'udp': [],
    };
    // TCP 514 不能当作 UDP 514 已放行
    final udpDesc = describePublishedServiceRuleChange(
      targetType: 'virtual_ip',
      protocol: 'udp',
      port: 514,
      lanIp: '',
      serviceAccessPolicy: policy,
      lanEnabled: false,
      lanCidrs: const [],
    );
    expect(udpDesc.needed, isTrue);
    expect(udpDesc.adjustmentPayload['transport'], 'udp');
    expect(udpDesc.adjustmentPayload['from_deny'], isFalse);

    // deny 模式切换时明确说明清空旧白名单并设 from_deny=true
    final denyDesc = describePublishedServiceRuleChange(
      targetType: 'virtual_ip',
      protocol: 'ssh',
      port: 22,
      lanIp: '',
      serviceAccessPolicy: {'mode': 'deny', 'tcp': [], 'udp': []},
      lanEnabled: false,
      lanCidrs: const [],
    );
    expect(denyDesc.needed, isTrue);
    expect(denyDesc.adjustmentPayload['from_deny'], isTrue);
    expect(denyDesc.diffLines.join(' '), contains('阻止对端访问本机 → 仅允许指定服务'));

    // LAN 关闭且已有网段覆盖时，只提示开启 LAN 访问
    final lanCovered = describePublishedServiceRuleChange(
      targetType: 'lan_host',
      protocol: 'http',
      port: 5000,
      lanIp: '192.168.1.10',
      serviceAccessPolicy: {'mode': 'all', 'tcp': [], 'udp': []},
      lanEnabled: false,
      lanCidrs: const ['192.168.1.0/24'],
    );
    expect(lanCovered.needed, isTrue);
    expect(lanCovered.checkLabel, '开启 LAN 访问');
  });

  test('matchingExternalToolsForProtocol and formatProtocolLink', () {
    final tools = [
      {
        'id': 'rustdesk-tiny',
        'name': 'p2pRemote 桌面',
        'enabled': true,
        'protocols': <String>[],
      },
      {
        'id': 'wt-ssh',
        'name': 'Windows Terminal',
        'enabled': true,
        'protocols': ['ssh'],
      },
      {
        'id': 'disabled-ssh',
        'name': 'Disabled SSH',
        'enabled': false,
        'protocols': ['ssh'],
      },
    ];
    final sshTools = matchingExternalToolsForProtocol(tools, 'SSH');
    expect(sshTools.length, 1);
    expect(sshTools.first['id'], 'wt-ssh');
    expect(isProtocolBoundExternalTool(tools[0]), isFalse);
    expect(isProtocolBoundExternalTool(tools[1]), isTrue);

    expect(
      formatProtocolLink(
          {'protocol': 'ssh', 'port': 22, 'username': 'root'}, '100.99.71.51'),
      'ssh://root@100.99.71.51:22',
    );
    expect(
      formatProtocolLink({'protocol': 'rdp', 'port': 3389}, '100.99.71.51'),
      'rdp://100.99.71.51:3389',
    );
    expect(
      formatProtocolLink({'protocol': 'tcp', 'port': 5432}, '10.10.100.10'),
      isNull,
    );
  });
}
