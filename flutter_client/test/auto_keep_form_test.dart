import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/auto_keep_form.dart';
import 'widget_backend.dart';

class AutoKeepBackend extends WidgetBackend {
  bool pro = true;
  bool enabled = false;
  String role = 'active';
  int writes = 0;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetUserProfile':
        return {'is_pro': pro};
      case 'GetAutoKeepStatuses':
        return [
          {
            'target_device_id': 3,
            'enabled': enabled,
            'state': enabled ? 'active' : 'stopped'
          }
        ];
      case 'Status':
        return {
          'tunnel_lifecycles': [
            {'peer_device_id': 3, 'role': role, 'state': 'connected'}
          ]
        };
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    expect(type, 'SetAutoKeep');
    expect(content!['target_device_id'], 3);
    enabled = content['enabled'] as bool;
    writes++;
    return {};
  }
}

void main() {
  Future<void> open(WidgetTester tester, AutoKeepBackend backend) async {
    await tester.pumpWidget(
        MaterialApp(home: AutoKeepForm(bridge: backend, deviceId: 3)));
    await tester.pumpAndSettle();
  }

  testWidgets('A connected active Pro peer can enable automatic reconnection',
      (tester) async {
    final backend = AutoKeepBackend();
    await open(tester, backend);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(backend.enabled, isTrue);
    expect(backend.writes, 1);
  });
  testWidgets('A passive connection cannot enable automatic reconnection',
      (tester) async {
    await open(tester, AutoKeepBackend()..role = 'passive');
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
  });
  testWidgets('An expired membership can disable an existing setting',
      (tester) async {
    final backend = AutoKeepBackend()
      ..pro = false
      ..enabled = true;
    await open(tester, backend);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(backend.enabled, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
  });
}
