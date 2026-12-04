import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/main.dart';

class InterfaceBackend extends ClientBridge {
  bool signedIn = true;
  @override
  Stream<Map<String, dynamic>> watchChanges() => const Stream.empty();

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': signedIn,
          'device_id': 1,
          'username': 'demo',
          'locale': 'zh-CN',
          'mobile_tunnel': {'state': 'idle'}
        };
      case 'GetDeviceList':
        return [
          {
            'device_id': 1,
            'device_name': 'Pixel 8',
            'device_type': 'android',
            'status': 'online',
            'system_version': 'Android 15',
            'device_uuid': 'preview-phone'
          },
          {
            'device_id': 2,
            'device_name': 'Office-PC',
            'device_alias': '办公室电脑',
            'device_type': 'win10',
            'status': 'online',
            'system_version': 'Windows 10',
            'lan_ip': '192.168.1.20'
          },
          {
            'device_id': 3,
            'device_name': 'Home-Server',
            'device_alias': '家中服务器',
            'device_type': 'linux',
            'status': 'online',
            'system_version': 'Ubuntu 22.04',
            'lan_ip': '192.168.1.30'
          },
          {
            'device_id': 4,
            'device_name': 'MacBook Pro',
            'device_type': 'macos',
            'status': 'offline'
          },
        ];
      case 'GetConnectionPreferences':
        return {'prefer_ipv6': false, 'prefer_tcp': false};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    if (type == 'Logout') signedIn = false;
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Mobile workspaces retain their target and fit the screen',
      (tester) async {
    await tester.pumpWidget(ClientApp(bridge: InterfaceBackend()));
    await tester.pumpAndSettle();
    await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    await binding.takeScreenshot('android-devices');
    await tester.tap(find.widgetWithText(ListTile, '办公室电脑'));
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.link).last);
    await tester.pumpAndSettle();
    expect(find.text('办公室电脑'), findsOneWidget);
    await binding.takeScreenshot('android-connect');
    await tester.tap(find.byIcon(Icons.person_outline).last);
    await tester.pumpAndSettle();
    expect(find.text('连接设置'), findsOneWidget);
    await binding.takeScreenshot('android-profile');
    await tester.ensureVisible(find.text('退出账号'));
    await tester.tap(find.text('退出账号'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
    await binding.takeScreenshot('android-login');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Signing out from device details clears the navigation state',
      (tester) async {
    await tester.pumpWidget(ClientApp(bridge: InterfaceBackend()));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '办公室电脑'));
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出账号'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
