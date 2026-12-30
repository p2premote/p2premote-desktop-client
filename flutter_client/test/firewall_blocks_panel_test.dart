import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/client_exception.dart';
import 'package:p2premote_client/firewall_blocks_panel.dart';

class FirewallBlocksBackend extends WidgetBackend {
  String mode = 'detail';
  int localDropped = 14;
  int forwardDropped = 9;
  List<Map<String, dynamic>> rules = [
    {
      'target': 'local',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 22, 'end': 22}
      ],
    },
  ];
  List<Map<String, dynamic>> items = [
    {
      'src_ip': '100.99.0.8',
      'peer_device_id': 2,
      'dst_ip': '100.99.0.1',
      'scope': 'local',
      'protocol': 'tcp',
      'dst_port': 445,
      'count': 14,
      'last_seen_ms': DateTime.now().millisecondsSinceEpoch - 4000,
      'diagnostic': false,
    },
    {
      'src_ip': '100.99.0.15',
      'peer_device_id': 3,
      'dst_ip': '192.168.1.50',
      'scope': 'forward',
      'protocol': 'tcp',
      'dst_port': 5001,
      'count': 9,
      'last_seen_ms': DateTime.now().millisecondsSinceEpoch - 12000,
      'diagnostic': false,
    },
  ];
  int clears = 0;
  int getCalls = 0;
  int allowCalls = 0;
  bool failSnapshotAfterAllow = false;
  bool throwScopeExpandedOnNextAllow = false;
  Map<String, dynamic>? lastAllow;

  Map<String, dynamic> _snapshot() => {
        'mode': mode,
        'started_at_ms': DateTime.now().millisecondsSinceEpoch - 60000,
        'local_dropped': localDropped,
        'forward_dropped': forwardDropped,
        'policy_applied': true,
        'policy': {'rules': rules},
        'active_tunnel_routes': <String>[],
        'items': mode == 'count_only' ? <Map<String, dynamic>>[] : items,
      };

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'GetFirewallBlocks') {
      getCalls++;
      return _snapshot();
    }
    if (type == 'ClearFirewallBlocks') {
      clears++;
      items = [];
      localDropped = 0;
      forwardDropped = 0;
      return {'ok': true};
    }
    if (type == 'AllowFirewallBlock') {
      allowCalls++;
      lastAllow = Map<String, dynamic>.from(content!);
      if (throwScopeExpandedOnNextAllow) {
        throwScopeExpandedOnNextAllow = false;
        rules.add({
          'target': 'any',
          'protocol': 'tcp',
          'port_any': false,
          'ports': [
            {'start': 22, 'end': 22}
          ],
        });
        throw ClientException(
          'forwarding policy changed on backend',
          code: 'SCOPE_EXPANDED_BY_ANY',
          retryable: false,
        );
      }
      final target = content['scope'] == 'local'
          ? 'local'
          : '${content['dst_ip']}/32';
      rules.add({
        'target': target,
        'protocol': content['protocol'],
        'port_any': content['protocol'] == 'icmp',
        'ports': content['protocol'] == 'icmp'
            ? <Map<String, int>>[]
            : [
                {'start': content['port'], 'end': content['port']}
              ],
      });
      if (failSnapshotAfterAllow) {
        return {
          'allowed': true,
          'policy_applied': true,
          'policy': {'rules': rules},
          'snapshot_refreshed': false,
          'snapshot': null,
          'snapshot_error': 'FFI block counter read failed',
        };
      }
      final snap = _snapshot();
      return {
        ...snap,
        'allowed': true,
        'snapshot_refreshed': true,
        'snapshot_error': null,
        'snapshot': snap,
      };
    }
    throw StateError(type);
  }
}

void main() {
  testWidgets('Firewall panel renders records, confirms inline allow, and clears',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final backend = FirewallBlocksBackend();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FirewallBlocksPanel(
          bridge: backend,
          devices: const [
            {'device_id': 2, 'device_name': 'Office PC'},
            {'device_id': 3, 'device_name': 'MacBook'},
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Firewall block records'), findsOneWidget);
    expect(find.text('Office PC'), findsOneWidget);
    expect(find.text('MacBook'), findsOneWidget);

    // Inline allow confirmation
    await tester.tap(find.text('Allow').first);
    await tester.pumpAndSettle();
    expect(find.text('Confirm allow'), findsOneWidget);

    await tester.tap(find.text('Confirm allow'));
    await tester.pumpAndSettle();
    expect(backend.lastAllow, {
      'scope': 'local',
      'dst_ip': '100.99.0.1',
      'protocol': 'tcp',
      'port': 445,
      'expected_any_rules': <Map<String, dynamic>>[],
    });
    expect(find.text('Allowed'), findsOneWidget);

    // Clear records
    await tester.tap(find.text('Clear records'));
    await tester.pumpAndSettle();
    expect(backend.clears, 1);
    expect(find.text('No blocked records'), findsOneWidget);
  });

  testWidgets('Other traffic has labeled columns and a diagnostic explanation',
      (tester) async {
    final backend = FirewallBlocksBackend();
    backend.items.first.addAll({
      'protocol': 'other',
      'dst_port': 0,
      'diagnostic': true,
    });
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Scaffold(body: FirewallBlocksPanel(bridge: backend)),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Protocol / dest. port'), findsOneWidget);
    expect(find.text('No port data'), findsOneWidget);
    expect(find.text('Diagnostic'), findsOneWidget);
    expect(find.text('TCP 5001'), findsOneWidget);
    final dropdown = tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>));
    final search = tester.widget<TextField>(find.byType(TextField));
    expect(dropdown.style!.fontSize, 14);
    expect(search.style, dropdown.style);
    expect(search.decoration!.hintStyle!.fontWeight, dropdown.style!.fontWeight);

    await tester.tap(find.text('All protocols'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other traffic').last);
    await tester.pumpAndSettle();
    expect(find.text('TCP 5001'), findsNothing);
    expect(find.text('Allow'), findsNothing);
    await tester.longPress(find.byIcon(Icons.info_outline));
    await tester.pump();
    expect(find.text('Other protocols or unidentified packets'), findsOneWidget);
  });

  testWidgets('Firewall panel renders count_only fallback cleanly',
      (tester) async {
    final backend = FirewallBlocksBackend()..mode = 'count_only';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FirewallBlocksPanel(bridge: backend)),
    ));
    await tester.pumpAndSettle();

    expect(
      find.text('Block counts only'),
      findsOneWidget,
    );
    expect(find.text('23'), findsOneWidget);
  });

  testWidgets(
      'PR guardrail #3: allow succeeds when snapshot refresh fails and retry only refreshes',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final backend = FirewallBlocksBackend()..failSnapshotAfterAllow = true;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FirewallBlocksPanel(
          bridge: backend,
          devices: const [
            {'device_id': 2, 'device_name': 'Office PC'},
            {'device_id': 3, 'device_name': 'MacBook'},
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(backend.getCalls, 1);

    await tester.tap(find.text('Allow').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm allow'));
    await tester.pumpAndSettle();

    expect(backend.allowCalls, 1);
    // 放行已提交但刷新失败：明示已保存且刷新失败，不清空原记录列表，并立即标记该项已放行。
    expect(find.text('Saved. Refresh failed.'), findsOneWidget);
    expect(find.text('Retry refresh'), findsOneWidget);
    expect(find.text('Office PC'), findsOneWidget);
    expect(find.text('MacBook'), findsOneWidget);
    expect(find.text('Allowed'), findsOneWidget);

    // 点击重试仅执行只读 GetFirewallBlocks，不重复提交 AllowFirewallBlock。
    await tester.tap(find.text('Retry refresh'));
    await tester.pumpAndSettle();
    expect(backend.allowCalls, 1);
    expect(backend.getCalls, 2);
    expect(find.text('Saved. Refresh failed.'), findsNothing);
    expect(find.text('Retry refresh'), findsNothing);
  });

  testWidgets(
      'Structured SCOPE_EXPANDED_BY_ANY ClientException code refreshes without matching message text',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final backend = FirewallBlocksBackend()
      ..throwScopeExpandedOnNextAllow = true;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FirewallBlocksPanel(
          bridge: backend,
          devices: const [
            {'device_id': 2, 'device_name': 'Office PC'},
            {'device_id': 3, 'device_name': 'MacBook'},
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(backend.getCalls, 1);

    await tester.tap(find.text('Allow').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm allow'));
    await tester.pumpAndSettle();

    expect(backend.allowCalls, 1);
    expect(backend.getCalls, 2);
    expect(
      find.text(
          'Rules changed. Forwarding rules for “Any” will also apply to this host. Confirm again.'),
      findsOneWidget,
    );
  });

  testWidgets(
      'Forward allow reuses shared any-rule and CIDR helpers including ICMP coverage',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final anyRule = {
      'target': 'any',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 22, 'end': 22}
      ],
    };
    final backend = FirewallBlocksBackend();
    backend.rules.addAll([
      anyRule,
      {
        'target': '10.20.0.0/24',
        'protocol': 'icmp',
        'port_any': true,
        'ports': <Map<String, int>>[],
      },
    ]);
    backend.items.add({
      'src_ip': '100.99.0.15',
      'peer_device_id': 3,
      'dst_ip': '10.20.0.8',
      'scope': 'forward',
      'protocol': 'icmp',
      'dst_port': 0,
      'count': 2,
      'last_seen_ms': DateTime.now().millisecondsSinceEpoch - 2000,
      'diagnostic': false,
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FirewallBlocksPanel(
          bridge: backend,
          devices: const [
            {'device_id': 2, 'device_name': 'Office PC'},
            {'device_id': 3, 'device_name': 'MacBook'},
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Forward ICMP item within declared CIDR is already covered by policy.
    expect(find.text('ICMP Ping'), findsOneWidget);
    expect(find.text('Allowed'), findsOneWidget);

    // Expanding forward TCP item outside declared CIDRs shows Any-rule hint and sends expected_any_rules.
    await tester.tap(find.text('Allow').last);
    await tester.pumpAndSettle();
    expect(
      find.text(
          'Forwarding rules for “Any” will also apply to this host.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Confirm allow'));
    await tester.pumpAndSettle();
    expect(backend.lastAllow?['scope'], 'forward');
    expect(backend.lastAllow?['expected_any_rules'], [anyRule]);
  });
}
