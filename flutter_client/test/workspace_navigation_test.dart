import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class WorkspaceBackend extends WidgetBackend {
  bool connecting = false;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': true,
          'device_id': 1,
          'locale': 'en',
          if (connecting)
            'tunnel_lifecycles': [
              {'peer_device_id': 2, 'role': 'active', 'state': 'connecting'}
            ],
        };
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
      [Map<String, dynamic>? content]) async {
    if (type == 'StopActiveTunnelJob') throw StateError('Cancel failed');
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  testWidgets('Device divider respects pane limits and resets on double click',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ClientApp(bridge: WorkspaceBackend()));
    await tester.pumpAndSettle();
    final list = find.byType(ListView).first;
    final details = find.byType(ListView).last;
    double width() => tester.getSize(list).width;
    Offset divider() => Offset(
        (tester.getRect(list).right + tester.getRect(details).left) / 2,
        tester.getCenter(list).dy);
    final initial = width();
    await tester.dragFrom(divider(), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(width(), closeTo(initial + 100, 1));
    await tester.binding.setSurfaceSize(const Size(960, 760));
    await tester.pumpAndSettle();
    expect(tester.getSize(details).width, greaterThanOrEqualTo(398));
    await tester.binding.setSurfaceSize(const Size(1280, 760));
    await tester.pumpAndSettle();
    expect(width(), closeTo(initial + 100, 1));
    await tester.dragFrom(divider(), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(width(), closeTo(246, 1));
    await tester.tapAt(divider());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(divider());
    await tester.pumpAndSettle();
    expect(width(), initial);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tunnel cancellation errors stay on the tunnel page',
      (tester) async {
    await tester.pumpWidget(ClientApp(bridge: WorkspaceBackend()..connecting = true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tunnel status'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cancel failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('My devices'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cancel failed'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Selecting another device scrolls details to the top',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ClientApp(bridge: WorkspaceBackend()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Office computer').first);
    await tester.pumpAndSettle();
    final details = find.byType(ListView).last;
    final controller = tester.widget<ListView>(details).controller!;
    await tester.drag(details, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    await tester.tap(find.text('My computer').first);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    await tester.pumpWidget(const SizedBox());
  });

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
