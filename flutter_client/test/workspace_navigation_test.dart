import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class WorkspaceBackend extends WidgetBackend {
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {'logged_in': true, 'device_id': 1, 'locale': 'en'};
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      case 'GetDeviceList':
        return [
          {
            'device_id': 1,
            'device_name': 'My computer',
            'device_type': 'win10',
            'status': 'online',
            'lan_ip': '192.168.1.2'
          },
          {
            'device_id': 2,
            'device_name': 'Office computer',
            'device_type': 'linux',
            'status': 'online',
            'lan_ip': '192.168.1.3'
          },
        ];
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
          [Map<String, dynamic>? content]) async =>
      {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
}

void main() {
  testWidgets(
      'Desktop navigation keeps device selection and separates tunnel status',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ClientApp(bridge: WorkspaceBackend()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Office computer').first);
    await tester.pumpAndSettle();
    expect(find.text('Device details'), findsOneWidget);
    expect(find.text('192.168.1.3'), findsWidgets);
    await tester.tap(find.text('Tunnel status'));
    await tester.pumpAndSettle();
    expect(find.text('No established tunnels'), findsOneWidget);
    await tester.tap(find.text('My devices'));
    await tester.pumpAndSettle();
    expect(find.text('Office computer'), findsWidgets);
    expect(find.text('Device details'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
