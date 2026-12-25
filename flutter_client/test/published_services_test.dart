import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_exception.dart';
import 'package:p2premote_client/published_services.dart';
import 'package:p2premote_client/published_services_form.dart';
import 'widget_backend.dart';

class _PublishedServicesLinkageBackend extends WidgetBackend {
  List<Map<String, dynamic>> services = [
    {
      'id': 'svc-nas',
      'name': 'NAS HTTPS',
      'target_type': 'lan_host',
      'lan_ip': '192.168.2.50',
      'protocol': 'https',
      'port': 443,
      'enabled': true,
    },
  ];
  List<Map<String, dynamic>> rules = [
    {
      'target': 'local',
      'protocol': 'any',
      'port_any': true,
      'ports': <Map<String, int>>[],
    },
    {
      'target': '192.168.1.0/24',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 80, 'end': 80}
      ],
    },
    {
      'target': 'any',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 22, 'end': 22}
      ],
    },
  ];
  bool simulateScopeExpansionOnce = false;
  int getCalls = 0;
  final List<Map<String, dynamic>> submittedAdjustments = [];

  List<Map<String, dynamic>> get _anyRules => rules
      .where((r) => (r['target']?.toString() ?? '') == 'any')
      .map((r) => Map<String, dynamic>.from(r))
      .toList();

  List<String> get _cidrs => rules
      .map((r) => r['target']?.toString() ?? '')
      .where((t) => t.isNotEmpty && t != 'local' && t != 'any')
      .toSet()
      .toList();

  Map<String, dynamic> _snapshot() {
    final policy = {'rules': rules};
    final previews = services.map((svc) {
      final isLan = svc['target_type'] == 'lan_host';
      final lanIp = svc['lan_ip']?.toString() ?? '';
      final transport = publishedServiceTransport(svc['protocol'].toString());
      final port = svc['port'] as int;
      final routeCovered = !isLan || ipInCidrs(lanIp, _cidrs);
      final alreadyAllowed = isLan
          ? isForwardedPortAllowed(policy, lanIp, svc['protocol'].toString(), port)
          : isInboundPortAllowed(policy, svc['protocol'].toString(), port);
      return {
        'service_id': svc['id'],
        'target_type': svc['target_type'],
        'target': isLan ? '$lanIp/32' : 'local',
        'protocol': transport,
        'port': port,
        'already_allowed': alreadyAllowed,
        'route_covered': routeCovered,
        'inherited_any_rules': isLan && !routeCovered ? _anyRules : const [],
      };
    }).toList();
    return {
      'services': services,
      'service_access': policy,
      'lan_access': {
        'enabled': _cidrs.isNotEmpty,
        'cidrs': _cidrs,
      },
      'forwarding_any_rules': _anyRules,
      'linkage_previews': previews,
    };
  }

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'GetPublishedServices') {
      getCalls++;
      return _snapshot();
    }
    if (type == 'SavePublishedServices') {
      final adjustment = Map<String, dynamic>.from(content!['adjustment'] as Map);
      submittedAdjustments.add(adjustment);
      if (simulateScopeExpansionOnce) {
        simulateScopeExpansionOnce = false;
        rules.add({
          'target': 'any',
          'protocol': 'udp',
          'port_any': false,
          'ports': [
            {'start': 53, 'end': 53}
          ],
        });
        throw ClientException(
          'forwarding policy expanded',
          code: 'SCOPE_EXPANDED_BY_ANY',
          retryable: false,
        );
      }
      services = (content['services'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (adjustment['kind'] == 'allow_service') {
        final target = adjustment['target_type'] == 'lan_host'
            ? '${adjustment['lan_ip']}/32'
            : 'local';
        rules.add({
          'target': target,
          'protocol': adjustment['transport'],
          'port_any': false,
          'ports': [
            {'start': adjustment['port'], 'end': adjustment['port']}
          ],
        });
      }
      return _snapshot();
    }
    throw StateError(type);
  }
}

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

  test('describePublishedServiceRuleChange separates TCP/UDP, unified forwarding rules, and inherited Any rules', () {
    final anyRule = {
      'target': 'any',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 22, 'end': 22}
      ],
    };
    final policy = {
      'rules': [
        {
          'target': 'local',
          'protocol': 'tcp',
          'port_any': false,
          'ports': [
            {'start': 514, 'end': 514}
          ],
        },
        {
          'target': '192.168.1.0/24',
          'protocol': 'tcp',
          'port_any': false,
          'ports': [
            {'start': 80, 'end': 80}
          ],
        },
        anyRule,
      ],
    };
    // TCP 514 不能当作 UDP 514 已放行
    final udpDesc = describePublishedServiceRuleChange(
      targetType: 'virtual_ip',
      protocol: 'udp',
      port: 514,
      lanIp: '',
      serviceAccessPolicy: policy,
      lanEnabled: true,
      lanCidrs: const ['192.168.1.0/24'],
    );
    expect(udpDesc.needed, isTrue);
    expect(udpDesc.adjustmentPayload['kind'], 'allow_service');
    expect(udpDesc.adjustmentPayload['target_type'], 'virtual_ip');
    expect(udpDesc.adjustmentPayload['transport'], 'udp');
    expect(udpDesc.adjustmentPayload['port'], 514);
    expect(udpDesc.adjustmentPayload['expected_any_rules'], isEmpty);

    // 转发目标已被 192.168.1.0/24 覆盖，不产生新的 Any 继承规则
    final lanPortBlocked = describePublishedServiceRuleChange(
      targetType: 'lan_host',
      protocol: 'http',
      port: 5000,
      lanIp: '192.168.1.10',
      serviceAccessPolicy: policy,
      lanEnabled: true,
      lanCidrs: const ['192.168.1.0/24'],
    );
    expect(lanPortBlocked.needed, isTrue);
    expect(lanPortBlocked.inheritedAnyRules, isEmpty);
    expect(lanPortBlocked.adjustmentPayload['expected_any_rules'], isEmpty);

    // 新增网段外转发主机 192.168.2.50/32：预览列出继承的 Any 规则并写入确认快照
    final newForwardHost = describePublishedServiceRuleChange(
      targetType: 'lan_host',
      protocol: 'https',
      port: 443,
      lanIp: '192.168.2.50',
      serviceAccessPolicy: policy,
      lanEnabled: true,
      lanCidrs: const ['192.168.1.0/24'],
    );
    expect(newForwardHost.needed, isTrue);
    expect(newForwardHost.inheritedAnyRules, [anyRule]);
    expect(newForwardHost.adjustmentPayload['expected_any_rules'], [anyRule]);

    // 转发目标 IP 与端口均已覆盖时无需修改规则
    final lanAllowed = describePublishedServiceRuleChange(
      targetType: 'lan_host',
      protocol: 'http',
      port: 80,
      lanIp: '192.168.1.10',
      serviceAccessPolicy: policy,
      lanEnabled: true,
      lanCidrs: const ['192.168.1.0/24'],
    );
    expect(lanAllowed.needed, isFalse);
  });

  test('extractForwardingCidrs excludes local/any and deduplicates targets', () {
    final policy = {
      'rules': [
        {'target': 'local', 'protocol': 'any', 'port_any': true},
        {'target': 'ANY', 'protocol': 'tcp', 'port_any': false},
        {'target': ' 192.168.1.0/24 ', 'protocol': 'tcp', 'port_any': false},
        {'target': '192.168.1.0/24', 'protocol': 'udp', 'port_any': false},
        {'target': '10.0.0.5/32', 'protocol': 'tcp', 'port_any': false},
        {'target': '   ', 'protocol': 'tcp', 'port_any': false},
      ],
    };
    expect(
      extractForwardingCidrs(policy),
      ['192.168.1.0/24', '10.0.0.5/32'],
    );
    expect(extractForwardingAnyRules(policy).length, 1);
    expect(extractForwardingCidrs(const {}), isEmpty);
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

  testWidgets(
      'PR guardrail #1: directory linkage displays inherited Any rules and re-confirms on SCOPE_EXPANDED_BY_ANY',
      (tester) async {
    final backend = _PublishedServicesLinkageBackend()
      ..simulateScopeExpansionOnce = true;

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      home: Scaffold(body: PublishedServicesForm(bridge: backend)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Adjust LAN rule…'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
          'Inherited rules: Adding 192.168.2.50/32 will also inherit these existing forwarding Any rules:'),
      findsOneWidget,
    );
    expect(find.textContaining('Forwarding Any · TCP · 22'), findsOneWidget);

    // 首次提交携带 1 条 Any 快照，后端返回 SCOPE_EXPANDED_BY_ANY 并自动刷新预览。
    await tester.tap(find.text('Confirm and apply rule'));
    await tester.pumpAndSettle();

    expect(backend.submittedAdjustments.length, 1);
    expect(
      (backend.submittedAdjustments.first['expected_any_rules'] as List).length,
      1,
    );
    expect(backend.getCalls, 2);
    expect(
      find.textContaining('The preview has been refreshed; please review and confirm again.'),
      findsOneWidget,
    );
    expect(find.textContaining('Forwarding Any · UDP · 53'), findsOneWidget);

    // 核对更新后的继承规则后重新确认提交，此时携带全部 2 条 Any 快照并成功生效。
    await tester.tap(find.text('Confirm and apply rule'));
    await tester.pumpAndSettle();

    expect(backend.submittedAdjustments.length, 2);
    expect(
      (backend.submittedAdjustments.last['expected_any_rules'] as List).length,
      2,
    );
    expect(find.text('Allowed by rules'), findsOneWidget);
  });

  testWidgets(
      'PR guardrail #4: permission confirmation and inherited rules localize cleanly in both zh and en',
      (tester) async {
    final hanRegex = RegExp(r'[\u4e00-\u9fff]');

    // English locale: zero untranslated Chinese across list, adjust panel, and add form.
    final enBackend = _PublishedServicesLinkageBackend();
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      home: Scaffold(body: PublishedServicesForm(bridge: enBackend)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Adjust LAN rule…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Forwarding Any · TCP · 22'), findsOneWidget);
    expect(find.text('Confirm and apply rule'), findsOneWidget);

    for (final textWidget in tester.widgetList<Text>(find.byType(Text))) {
      final data = textWidget.data ?? textWidget.textSpan?.toPlainText() ?? '';
      expect(
        hanRegex.hasMatch(data),
        isFalse,
        reason: 'Unexpected untranslated Chinese in English UI: "$data"',
      );
    }

    // Open add-service form in English and verify zero untranslated Chinese as well.
    await tester.tap(find.text('+ Add service'));
    await tester.pumpAndSettle();
    for (final textWidget in tester.widgetList<Text>(find.byType(Text))) {
      final data = textWidget.data ?? textWidget.textSpan?.toPlainText() ?? '';
      expect(
        hanRegex.hasMatch(data),
        isFalse,
        reason: 'Unexpected untranslated Chinese in English add form: "$data"',
      );
    }

    // Chinese locale: displays localized Chinese confirmation and inherited Any rule copy.
    final zhBackend = _PublishedServicesLinkageBackend();
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      home: Scaffold(body: PublishedServicesForm(bridge: zhBackend)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('调整 LAN 规则…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('继承规则提示：新增 192.168.2.50/32 后'), findsOneWidget);
    expect(find.textContaining('转发 Any · TCP · 22'), findsOneWidget);
    expect(find.text('确认应用规则'), findsOneWidget);
  });
}
