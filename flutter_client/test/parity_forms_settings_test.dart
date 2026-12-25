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
  bool failSavePreferences = false;
  bool failLan = false;
  final List<Map<String, dynamic>> commands = [];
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
      case 'GetExternalTools':
      case 'SyncExternalTools':
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': <Map<String, dynamic>>[],
        };
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    commands.add({'t': type, 'c': content});
    if (type == 'SaveConnectionPreferences') {
      if (failSavePreferences) throw StateError('save failed');
      savedPreferences = Map<String, dynamic>.from(content!);
      return {'t': 'CommandResponse', 'c': {'ok': true}};
    }
    if (type == 'StopActiveTunnel') {
      return {'t': 'CommandResponse', 'c': {'ok': true}};
    }
    if (type == 'SaveExternalTools') {
      return {
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'data': {
            'version': 1,
            'config_path': '/tmp/external_tools.json',
            'tools': content?['tools'] ?? <Map<String, dynamic>>[],
          },
        },
      };
    }
    throw StateError(type);
  }
}

void main() {
  testWidgets('Merged access control section opens for legacy section index 2',
      (tester) async {
    final backend = SettingsBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend, initialSection: 2))));
    await tester.pumpAndSettle();
    expect(find.text('Access control'), findsWidgets);
    expect(find.text('Other devices (forwarding)'), findsOneWidget);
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

  testWidgets('Tunnel section rolls back switch value when saving fails',
      (tester) async {
    final backend = SettingsBackend()..failSavePreferences = true;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SettingsForm(bridge: backend, loggedIn: true))));
    await tester.pumpAndSettle();
    await tester
        .tap(find.widgetWithText(TextButton, 'Tunnel Options').first);
    await tester.pumpAndSettle();
    final bypass = find.widgetWithText(
        DesktopToggleRow, 'Bypass virtual network adapters');
    await tester.ensureVisible(bypass);
    await tester.tap(bypass);
    await tester.pumpAndSettle();
    expect(tester.widget<DesktopToggleRow>(bypass).value, isFalse);
    expect(find.textContaining('save failed'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test(
      'Connection preference helpers preserve optional bypass_virtual_nic semantics',
      () async {
    expect(
      buildConnectionPreferencesPayload(preferIpv6: true, preferTcp: false),
      {'prefer_ipv6': true, 'prefer_tcp': false},
    );
    expect(
      buildConnectionPreferencesPayload(
        preferIpv6: true,
        preferTcp: false,
        bypassVirtualNic: true,
      ),
      {
        'prefer_ipv6': true,
        'prefer_tcp': false,
        'bypass_virtual_nic': true,
      },
    );

    final legacyBackend = SettingsBackend()
      ..preferences = {'prefer_ipv6': true, 'prefer_tcp': true};
    await disableTcpAndStopActiveTunnel(legacyBackend, 7);
    expect(legacyBackend.savedPreferences, {
      'prefer_ipv6': true,
      'prefer_tcp': false,
    });
    expect(
      legacyBackend.commands.map((c) => c['t']).toList(),
      ['SaveConnectionPreferences', 'StopActiveTunnel'],
    );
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
    await tester.tap(find.widgetWithText(TextButton, 'Account').first);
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
    expect(find.text('v1.15.0'), findsOneWidget);
    expect(find.text('—'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'PR guardrail #1: dirty access control draft must be saved before directory linkage and refreshes afterwards',
      (tester) async {
    final backend = _SettingsLinkageBackend();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsForm(bridge: backend, initialSection: 3),
      ),
    ));
    await tester.pumpAndSettle();

    // 在访问控制页修改本机规则但暂不保存（形成脏草稿）。
    await tester.tap(find.text('Add local rule'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '8080');
    await tester.pump();
    expect(find.text('You have unsaved changes'), findsOneWidget);

    // 切入快捷服务：拦截并弹出脏草稿保护对话框；选取消留在访问控制页。
    await tester.tap(find.widgetWithText(TextButton, 'Quick services').first);
    await tester.pumpAndSettle();
    expect(find.text('Unsaved access control changes'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('You have unsaved changes'), findsOneWidget);

    // 再次切入快捷服务，选择“先保存”：先持久化 8080，再进入快捷服务页。
    await tester.tap(find.widgetWithText(TextButton, 'Quick services').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save first'));
    await tester.pumpAndSettle();
    expect(backend.serviceAccessSaves, 1);

    // 在快捷服务页执行目录联动放行本机 TCP 22。
    await tester.tap(find.text('Adjust inbound rule…'));
    await tester.pumpAndSettle();
    final confirmBtn = find.text('Confirm and apply rule');
    await tester.ensureVisible(confirmBtn);
    await tester.pumpAndSettle();
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    // 切回访问控制页：状态已同步刷新包含 8080 与 22，且处于干净态，无法用旧草稿覆盖已生效放行。
    await tester.tap(find.widgetWithText(TextButton, 'Access control').first);
    await tester.pumpAndSettle();
    expect(find.text('Saved and applied'), findsOneWidget);
    expect(find.text('8080'), findsOneWidget);
    expect(find.text('22'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'PR guardrail #1: discarding dirty access control draft drops stale edit before directory linkage',
      (tester) async {
    final backend = _SettingsLinkageBackend();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsForm(bridge: backend, initialSection: 3),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add local rule'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '9999');
    await tester.pump();
    expect(find.text('You have unsaved changes'), findsOneWidget);

    // 切入快捷服务选择“放弃修改”，旧脏草稿被回滚，随后联动放行 22。
    await tester.tap(find.widgetWithText(TextButton, 'Quick services').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Discard changes'));
    await tester.pumpAndSettle();
    expect(backend.serviceAccessSaves, 0);

    await tester.tap(find.text('Adjust inbound rule…'));
    await tester.pumpAndSettle();
    final confirmBtn = find.text('Confirm and apply rule');
    await tester.ensureVisible(confirmBtn);
    await tester.pumpAndSettle();
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'Access control').first);
    await tester.pumpAndSettle();
    expect(find.text('9999'), findsNothing);
    expect(find.text('22'), findsOneWidget);
    expect(find.text('Saved and applied'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

class _SettingsLinkageBackend extends SettingsBackend {
  List<Map<String, dynamic>> rules = [
    {
      'target': 'local',
      'protocol': 'tcp',
      'port_any': false,
      'ports': [
        {'start': 443, 'end': 443}
      ],
    },
  ];
  List<Map<String, dynamic>> services = [
    {
      'id': 'svc-ssh',
      'name': 'Local SSH',
      'target_type': 'virtual_ip',
      'protocol': 'ssh',
      'port': 22,
      'enabled': true,
    },
  ];
  int serviceAccessSaves = 0;

  Map<String, dynamic> _publishedSnapshot() => {
        'services': services,
        'service_access': {'rules': rules},
        'lan_access': {'enabled': false, 'cidrs': <String>[]},
        'forwarding_any_rules': <Map<String, dynamic>>[],
        'linkage_previews': [
          {
            'service_id': 'svc-ssh',
            'target_type': 'virtual_ip',
            'target': 'local',
            'protocol': 'tcp',
            'port': 22,
            'already_allowed': rules.any((r) =>
                r['target'] == 'local' &&
                r['protocol'] == 'tcp' &&
                (r['ports'] as List).any((p) => p['start'] == 22)),
            'route_covered': true,
            'inherited_any_rules': <Map<String, dynamic>>[],
          },
        ],
      };

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetServiceAccessPolicy':
        return {
          'policy': {'rules': rules},
          'applied': true,
        };
      case 'SaveServiceAccessPolicy':
        serviceAccessSaves++;
        final policy = Map<String, dynamic>.from(content!['policy'] as Map);
        rules = (policy['rules'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        return {
          'policy': {'rules': rules},
          'applied': true,
        };
      case 'GetPublishedServices':
        return _publishedSnapshot();
      case 'SavePublishedServices':
        final adjustment =
            Map<String, dynamic>.from(content!['adjustment'] as Map);
        if (adjustment['kind'] == 'allow_service') {
          rules.add({
            'target': adjustment['target_type'] == 'lan_host'
                ? '${adjustment['lan_ip']}/32'
                : 'local',
            'protocol': adjustment['transport'],
            'port_any': false,
            'ports': [
              {'start': adjustment['port'], 'end': adjustment['port']}
            ],
          });
        }
        return _publishedSnapshot();
      default:
        return super.value(type, content);
    }
  }
}
