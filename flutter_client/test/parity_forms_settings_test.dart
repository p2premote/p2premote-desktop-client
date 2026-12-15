import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/settings_form.dart';
import 'widget_backend.dart';

/// Track B 设置表单对齐测试：绕过虚拟网卡读写、读取失败重试、
/// 邀请奖励说明与复制反馈、关于页版本号回退。
class SettingsBackend extends WidgetBackend {
  Map<String, dynamic> preferences = {
    'prefer_ipv6': false,
    'prefer_tcp': false,
    'bypass_virtual_nic': false,
  };
  Map<String, dynamic>? savedPreferences;
  Map<String, dynamic> loginPreferences = {
    'auto_start': false,
    'remember_me': true,
    'auto_login': true,
  };
  Map<String, dynamic> invite = {
    'invite_code': 'FRIEND1',
    'invite_link': 'https://p2premote.top/i/FRIEND1'
  };
  bool failPreferences = false;
  bool failLan = false;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetConnectionPreferences':
        if (failPreferences) throw StateError('preferences unavailable');
        return preferences;
      case 'GetWgvpnLanAccessConfig':
        if (failLan) throw StateError('LAN unavailable');
        return {'enabled': false, 'cidrs': []};
      case 'GetBackgroundService':
        return {'running': true};
      case 'GetLoginPreferences':
        return loginPreferences;
      case 'GetServiceAccessPolicy':
        return {
          'policy': {
            'mode': 'all',
            'tcp': <Map>[],
            'udp': <Map>[],
            'allow_ping': false
          },
          'applied': true
        };
      case 'GetInviteInfo':
        return invite;
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    if (type == 'SaveConnectionPreferences') {
      savedPreferences = Map<String, dynamic>.from(content!);
      return {'t': 'CommandResponse', 'c': {'ok': true}};
    }
    throw StateError(type);
  }
}

void main() {
  testWidgets('LAN access stays disabled until settings load successfully',
      (tester) async {
    final backend = SettingsBackend()..failLan = true;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend, initialSection: 2))));
    await tester.pumpAndSettle();
    final toggle = find.byType(DesktopToggleRow);
    expect(tester.widget<DesktopToggleRow>(toggle).onChanged, isNull);
    backend.failLan = false;
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();
    expect(tester.widget<DesktopToggleRow>(toggle).onChanged, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Tunnel section saves bypass_virtual_nic together with the other preferences',
      (tester) async {
    final backend = SettingsBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend, loggedIn: true))));
    await tester.pumpAndSettle();
    // 切换到"隧道选项"分组。
    await tester
        .tap(find.widgetWithText(TextButton, 'Tunnel Options').first);
    await tester.pumpAndSettle();
    final bypass = find.widgetWithText(
        DesktopToggleRow, 'Bypass virtual network adapters');
    expect(bypass, findsOneWidget);
    await tester.ensureVisible(bypass);
    await tester.tap(bypass);
    await tester.pumpAndSettle();
    // 保存时完整提交三项偏好。
    expect(backend.savedPreferences, {
      'prefer_ipv6': false,
      'prefer_tcp': false,
      'bypass_virtual_nic': true
    });
    expect(tester.widget<DesktopToggleRow>(bypass).value, isTrue);
    expect(find.text('Saved'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bypass_virtual_nic is read back from native preferences',
      (tester) async {
    final backend = SettingsBackend()
      ..preferences['bypass_virtual_nic'] = true;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend))));
    await tester.pumpAndSettle();
    await tester
        .tap(find.widgetWithText(TextButton, 'Tunnel Options').first);
    await tester.pumpAndSettle();
    final bypass = find.widgetWithText(
        DesktopToggleRow, 'Bypass virtual network adapters');
    expect(tester.widget<DesktopToggleRow>(bypass).value, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Preference load failure offers an explicit retry',
      (tester) async {
    final backend = SettingsBackend()..failPreferences = true;
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsForm(bridge: backend))));
    await tester.pumpAndSettle();
    expect(find.textContaining('preferences unavailable'), findsOneWidget);
    // 偏好未加载成功前，隧道选项开关全部禁用，避免误触把持久化偏好写回 false。
    await tester.tap(find.widgetWithText(TextButton, 'Tunnel Options').first);
    await tester.pumpAndSettle();
    final switches =
        tester.widgetList<FluentSwitch>(find.byType(FluentSwitch)).toList();
    expect(switches.length, 3);
    for (final s in switches) {
      expect(s.onChanged, isNull);
    }
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(retry, findsOneWidget);
    backend.failPreferences = false;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('preferences unavailable'), findsNothing);
    final loadedSwitches =
        tester.widgetList<FluentSwitch>(find.byType(FluentSwitch)).toList();
    for (final s in loadedSwitches) {
      expect(s.onChanged, isNotNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Invite dialog explains rewards and confirms copy feedback',
      (tester) async {
    final backend = SettingsBackend();
    String? clipboard;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend, loggedIn: true))));
    await tester.pumpAndSettle();
    await tester.tap(
        find.widgetWithText(TextButton, 'Account & product').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invite a friend'));
    await tester.pumpAndSettle();
    // 奖励说明与主线邀请弹窗一致：双方各得 1 个月 Pro、最多 20 次。
    expect(find.textContaining('1 month of Pro'), findsOneWidget);
    expect(find.textContaining('20 invite rewards'), findsOneWidget);
    await tester.tap(find.text('Copy invite code'));
    await tester.pumpAndSettle();
    expect(clipboard, 'FRIEND1');
    expect(find.text('Invite code copied'), findsOneWidget);
    await tester.tap(find.text('Copy invite link'));
    await tester.pumpAndSettle();
    expect(clipboard, 'https://p2premote.top/i/FRIEND1');
    expect(find.text('Invite link copied'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('About section shows a real version instead of an em dash',
      (tester) async {
    final backend = SettingsBackend();
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsForm(bridge: backend))));
    await tester.pumpAndSettle();
    await tester
        .tap(find.widgetWithText(TextButton, 'About & support').first);
    await tester.pumpAndSettle();
    // 原生平台无 hostVersion 时回退到编译常量默认值，不再显示 "—"。
    expect(find.text('v1.14.1'), findsOneWidget);
    expect(find.text('—'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
