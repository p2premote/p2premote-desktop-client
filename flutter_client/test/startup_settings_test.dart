import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/settings_form.dart';

class StartupBackend extends WidgetBackend {
  bool enabled = false;
  bool fail = false;
  // 无人值守前置条件：主线要求"记住密码 + 自动登录"同时开启，
  // 缺任一项时开启自启前先弹确认框。
  bool rememberMe = true, autoLogin = true;
  bool failLoginQuery = false;
  int autoStartCalls = 0;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetConnectionPreferences':
        return {
          'prefer_ipv6': false,
          'prefer_tcp': false,
          'bypass_virtual_nic': false
        };
      case 'GetWgvpnLanAccessConfig':
        return {'enabled': false, 'cidrs': []};
      case 'GetBackgroundService':
        return {'running': true};
      case 'GetLoginPreferences':
        if (failLoginQuery) throw StateError('login settings unavailable');
        return {
          'auto_start': enabled,
          'remember_me': rememberMe,
          'auto_login': autoLogin
        };
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    expect(type, 'SetAutoStart');
    autoStartCalls++;
    if (fail) throw ClientException('startup denied');
    enabled = content!['enabled'] as bool;
    return {};
  }
}

void main() {
  for (final failure in [false, true]) {
    testWidgets(
        failure
            ? 'Failed startup change retains the previous state and shows its error'
            : 'Startup setting follows the successful native result',
        (tester) async {
      final backend = StartupBackend()..fail = failure;
      await tester.pumpWidget(MaterialApp(home: SettingsForm(bridge: backend)));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      final startup = find.widgetWithText(
          DesktopToggleRow, 'Launch p2pRemote when you sign in');
      await tester.ensureVisible(startup);
      await tester.tap(startup);
      await tester.pumpAndSettle();
      if (!failure && Platform.isMacOS) {
        expect(find.textContaining('Login Items'), findsOneWidget);
        await tester.tap(find.text('Got it'));
        await tester.pumpAndSettle();
      }
      expect(tester.widget<DesktopToggleRow>(startup).value, !failure);
      expect(backend.enabled, !failure);
      expect(backend.autoStartCalls, 1);
      if (failure) expect(find.text('startup denied'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'Enabling startup without unattended prerequisites asks for confirmation',
      (tester) async {
    final backend = StartupBackend()..rememberMe = false;
    await tester.pumpWidget(MaterialApp(home: SettingsForm(bridge: backend)));
    await tester.pumpAndSettle();
    final startup = find.widgetWithText(
        DesktopToggleRow, 'Launch p2pRemote when you sign in');
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    await tester.pumpAndSettle();
    // 先弹无人值守确认框，确认前不调用 SetAutoStart。
    expect(
        find.textContaining('Remember password and automatic sign-in'),
        findsOneWidget);
    expect(backend.autoStartCalls, 0);
    await tester.tap(find.text('Enable anyway'));
    await tester.pumpAndSettle();
    if (Platform.isMacOS) {
      expect(find.textContaining('Login Items'), findsOneWidget);
      await tester.tap(find.text('Got it'));
      await tester.pumpAndSettle();
    }
    expect(backend.autoStartCalls, 1);
    expect(backend.enabled, isTrue);
    expect(tester.widget<DesktopToggleRow>(startup).value, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cancelling the confirmation keeps startup disabled',
      (tester) async {
    final backend = StartupBackend()..autoLogin = false;
    await tester.pumpWidget(MaterialApp(home: SettingsForm(bridge: backend)));
    await tester.pumpAndSettle();
    final startup = find.widgetWithText(
        DesktopToggleRow, 'Launch p2pRemote when you sign in');
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Remember password and automatic sign-in'),
        findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(backend.autoStartCalls, 0);
    expect(backend.enabled, isFalse);
    expect(tester.widget<DesktopToggleRow>(startup).value, isFalse);
    expect(find.textContaining('Remember password'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Startup change is refused when login settings cannot be read',
      (tester) async {
    final backend = StartupBackend()..failLoginQuery = true;
    await tester.pumpWidget(MaterialApp(home: SettingsForm(bridge: backend)));
    await tester.pumpAndSettle();
    final startup = find.widgetWithText(
        DesktopToggleRow, 'Launch p2pRemote when you sign in');
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    await tester.pumpAndSettle();
    expect(backend.autoStartCalls, 0);
    expect(find.textContaining('Failed to read sign-in settings'),
        findsOneWidget);
    expect(tester.widget<DesktopToggleRow>(startup).value, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}