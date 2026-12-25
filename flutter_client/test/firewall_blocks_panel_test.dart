import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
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
      lastAllow = Map<String, dynamic>.from(content!);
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
      return _snapshot();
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

  testWidgets('Firewall panel renders count_only fallback cleanly',
      (tester) async {
    final backend = FirewallBlocksBackend()..mode = 'count_only';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: FirewallBlocksPanel(bridge: backend)),
    ));
    await tester.pumpAndSettle();

    expect(
      find.text('This system environment only supports total block counts'),
      findsOneWidget,
    );
    expect(find.text('23'), findsOneWidget);
  });
}
