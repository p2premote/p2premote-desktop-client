import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/service_access_form.dart';

/// Track B 服务访问对齐测试：每协议 256 项上限校验与"端口参考"折叠说明。
class ServiceLimitBackend extends WidgetBackend {
  Map<String, dynamic> policy = {
    'mode': 'allowlist',
    'tcp': <Map>[],
    'udp': <Map>[],
    'allow_ping': false
  };
  int saves = 0;
  Map<String, dynamic>? lastPolicy;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'SaveServiceAccessPolicy') {
      saves++;
      policy = Map<String, dynamic>.from(content!['policy'] as Map);
      lastPolicy = policy;
    } else if (type != 'GetServiceAccessPolicy') {
      throw StateError(type);
    }
    return {'policy': policy, 'applied': true};
  }
}

void main() {
  testWidgets('Port lists cap at 256 entries per protocol', (tester) async {
    final backend = ServiceLimitBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServiceAccessForm(bridge: backend, embedded: true))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add local rule'));
    await tester.pumpAndSettle();
    final portField = find.byType(TextField).first;
    // 257 个条目：拒绝保存并提示上限。
    await tester.enterText(
        portField, List.generate(257, (index) => '${index + 1}').join(', '));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(backend.saves, 0);
    expect(
        find.textContaining('Each protocol supports up to 256 port entries.'),
        findsOneWidget);
    expect(tester.widget<TextField>(portField).controller!.text, isNotEmpty);
    // 256 个条目：允许保存并完整提交。
    await tester.enterText(
        portField, List.generate(256, (index) => '${index + 1}').join(', '));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(backend.saves, 1);
    final rules = backend.lastPolicy!['rules'] as List;
    expect((rules.first['ports'] as List).length, 256);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Port reference details explain examples and scope',
      (tester) async {
    final backend = ServiceLimitBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServiceAccessForm(bridge: backend, embedded: true))));
    await tester.pumpAndSettle();
    expect(find.text('Port reference'), findsOneWidget);
    await tester.tap(find.text('Port reference'));
    await tester.pumpAndSettle();
    // 常见端口示例与保留端口豁免说明展开后可见。
    expect(find.textContaining('Common TCP ports: RDP 3389'), findsOneWidget);
    expect(find.textContaining('41119'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Forwarding targets reject loopback and 100.99.71.0/24 overlap before save',
      (tester) async {
    final backend = ServiceLimitBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServiceAccessForm(bridge: backend, embedded: true))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add forwarding rule'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    final targetField = fields.at(0);
    final portField = fields.at(1);
    await tester.enterText(portField, '443');

    for (final invalid in [
      ('127.0.0.1', '127.0.0.0/8'),
      ('126.0.0.0/7', '127.0.0.0/8'),
      ('100.99.71.10', '100.99.71.0/24'),
      ('100.99.70.0/23', '100.99.71.0/24'),
    ]) {
      await tester.enterText(targetField, invalid.$1);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(backend.saves, 0);
      expect(find.textContaining(invalid.$2), findsOneWidget);
    }

    await tester.enterText(targetField, '192.168.10.0/24');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(backend.saves, 1);
    await tester.pumpWidget(const SizedBox());
  });
}