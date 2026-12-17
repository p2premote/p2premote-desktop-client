import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/localization.dart';
import 'package:p2premote_client/main.dart';
import 'widget_backend.dart';

class TrayActionBackend extends WidgetBackend {
  bool loggedIn = true;
  String locale = 'zh-CN';
  String? shutdownError;
  final List<String> commands = [];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': loggedIn,
          'device_id': loggedIn ? 1 : null,
          'locale': locale,
          'pending_inbound_approvals': [],
          'active_tunnel_jobs': [],
        };
      case 'GetDeviceList':
        return [];
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      case 'GetConnectionPreferences':
        return {
          'prefer_ipv6': false,
          'prefer_tcp': false,
          'bypass_virtual_nic': false,
        };
      case 'GetWgvpnLanAccessConfig':
        return {'enabled': false, 'cidrs': []};
      case 'GetBackgroundService':
        return {'installed': true, 'running': true, 'enabled': true};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    commands.add(type);
    if (type == 'Logout') {
      loggedIn = false;
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    if (type == 'ShutdownAll') {
      if (shutdownError != null) {
        throw Exception(shutdownError);
      }
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    if (type == 'RegisterDevice') {
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    throw StateError(type);
  }
}

void main() {
  const channel = MethodChannel('top.p2premote/window');
  final windowCalls = <MethodCall>[];

  Future<void> dispatchTray(
      WidgetTester tester, String action, {bool wasHidden = false}) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('TrayAction', {'action': action, 'was_hidden': wasHidden}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    windowCalls.clear();
    clientLocale.value = const Locale('zh', 'CN');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      windowCalls.add(call);
      if (call.method == 'GetUiPreferences') {
        return {'theme': 'system', 'collapsed': false};
      }
      if (call.method == 'GetVersion') return '1.15.0';
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    clientLocale.value = const Locale('zh', 'CN');
  });

  testWidgets('Tray logout requires confirmation and restores hidden window on cancel',
      (tester) async {
    final backend = TrayActionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await dispatchTray(tester, 'logout', wasHidden: true);
    expect(find.text('确定要退出登录吗？退出后将断开当前所有远程连接，需要重新登录才能继续使用。'),
        findsOneWidget);
    expect(backend.commands, isNot(contains('Logout')));

    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pumpAndSettle();
    expect(backend.commands, isNot(contains('Logout')));
    expect(windowCalls.map((call) => call.method), contains('HideWindow'));

    await dispatchTray(tester, 'logout', wasHidden: false);
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(backend.commands, contains('Logout'));
    expect(find.text('确定要退出登录吗？退出后将断开当前所有远程连接，需要重新登录才能继续使用。'),
        findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tray logout when signed out informs user without calling Logout',
      (tester) async {
    final backend = TrayActionBackend()..loggedIn = false;
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await dispatchTray(tester, 'logout', wasHidden: true);
    expect(find.text('当前尚未登录账号。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '知道了'));
    await tester.pumpAndSettle();
    expect(backend.commands, isNot(contains('Logout')));
    expect(windowCalls.map((call) => call.method), contains('HideWindow'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tray close UI requires confirmation and only quits the UI',
      (tester) async {
    final backend = TrayActionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await dispatchTray(tester, 'close_ui', wasHidden: true);
    expect(find.text('确定要关闭客户端界面吗？关闭后后台服务仍会继续运行，远程连接不受影响。'),
        findsOneWidget);
    expect(windowCalls.map((call) => call.method),
        isNot(contains('QuitInterface')));

    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pumpAndSettle();
    expect(windowCalls.map((call) => call.method),
        isNot(contains('QuitInterface')));
    expect(windowCalls.map((call) => call.method), contains('HideWindow'));

    await dispatchTray(tester, 'close_ui', wasHidden: false);
    await tester.tap(find.widgetWithText(FilledButton, '关闭 UI'));
    await tester.pumpAndSettle();
    expect(backend.commands, isNot(contains('ShutdownAll')));
    expect(windowCalls.map((call) => call.method), contains('QuitInterface'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tray quit completely requires confirmation, stops service, then quits UI',
      (tester) async {
    final backend = TrayActionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await dispatchTray(tester, 'quit_all', wasHidden: false);
    expect(
        find.text(
            '确定要完全关闭 p2pRemote 吗？这将关闭客户端界面并停止后台服务，所有远程连接都会断开，本机在重新启动前将无法被远程访问。'),
        findsOneWidget);
    expect(backend.commands, isNot(contains('ShutdownAll')));

    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pumpAndSettle();
    expect(backend.commands, isNot(contains('ShutdownAll')));
    expect(windowCalls.map((call) => call.method),
        isNot(contains('QuitInterface')));

    await dispatchTray(tester, 'quit_all', wasHidden: false);
    await tester.tap(find.widgetWithText(FilledButton, '完全关闭'));
    await tester.pump();
    expect(backend.commands, contains('ShutdownAll'));
    expect(windowCalls.map((call) => call.method), contains('QuitInterface'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tray quit completely reports failure and does not exit UI when stop fails',
      (tester) async {
    final backend = TrayActionBackend()
      ..shutdownError = 'UAC was cancelled';
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await dispatchTray(tester, 'quit_all', wasHidden: false);
    await tester.tap(find.widgetWithText(FilledButton, '完全关闭'));
    await tester.pumpAndSettle();

    expect(backend.commands, contains('ShutdownAll'));
    expect(windowCalls.map((call) => call.method),
        isNot(contains('QuitInterface')));
    expect(find.textContaining('UAC was cancelled'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tray confirmation renders above open dialogs and translates in English',
      (tester) async {
    final backend = TrayActionBackend()..locale = 'en';
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    await dispatchTray(tester, 'quit_all', wasHidden: false);
    expect(find.widgetWithText(FilledButton, 'Quit completely').hitTestable(),
        findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Cancel').hitTestable(),
        findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
