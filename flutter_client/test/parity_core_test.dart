import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/device_display.dart';
import 'package:p2premote_client/localization.dart';
import 'package:p2premote_client/main.dart';
import 'widget_backend.dart';

class ParityBackend extends WidgetBackend {
  bool loggedIn = true;
  bool wsConnected = true;
  Map<String, dynamic>? updateResponse;
  List<Map<String, dynamic>> devices = [];
  List<Map<String, dynamic>> sessions = [];
  List<Map<String, dynamic>> lifecycles = [];
  List<Map<String, dynamic>> jobs = [];
  List<Map<String, dynamic>> autoKeepStatuses = [];
  List<Map<String, dynamic>> pendingApprovals = [];
  Map<String, dynamic> connectionPrefs = {
    'prefer_ipv6': true,
    'prefer_tcp': true,
    'bypass_virtual_nic': true,
  };
  bool failDesktopLaunch = false;
  bool failRefreshNetworkInfo = false;
  String wakeResult = 'sent';
  String? lastError;
  bool identityRebuilt = false;
  final List<Map<String, dynamic>> commands = [];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': loggedIn,
          'ws_connected': wsConnected,
          'device_id': loggedIn ? 1 : null,
          'locale': 'zh-CN',
          'last_error': lastError,
          'device_identity_rebuilt': identityRebuilt,
          'wgvpn_sessions': sessions,
          'tunnel_lifecycles': lifecycles,
          'active_tunnel_jobs': jobs,
          'auto_keep_statuses': autoKeepStatuses,
          'pending_inbound_approvals': pendingApprovals,
        };
      case 'GetDeviceList':
        return devices;
      case 'GetUserProfile':
        return {'username': 'alice', 'is_pro': true, 'member_level': 'pro'};
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      case 'GetConnectionPreferences':
        return connectionPrefs;
      case 'CheckUpdate':
        return updateResponse ?? {'mode': 'none', 'current': '1.14.1'};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    commands.add({'t': type, 'c': content});
    if (type == 'StartDesktopSession' && failDesktopLaunch) {
      throw ClientException('RustDeskTiny missing');
    }
    if (type == 'WakeDevice') {
      return {
        't': 'CommandResponse',
        'c': {'ok': true, 'data': wakeResult}
      };
    }
    if (type == 'RefreshNetworkInfo') {
      if (failRefreshNetworkInfo) {
        throw ClientException('unsupported browser command');
      }
      wsConnected = true;
    }
    if (type == 'Logout') {
      loggedIn = false;
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  String? clipboardText;

  setUp(() {
    clientLocale.value = const Locale('zh', 'CN');
    clipboardText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
        return null;
      }
      if (call.method == 'Clipboard.getData') {
        return {'text': clipboardText};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('device_display helpers validate protocol, port, and platform checks',
      () {
    expect(
        remoteAccessProtocol({
          'remote_access': {'protocol': '  RDP '}
        }),
        'rdp');
    expect(
        remoteDesktopAddress({
          'remote_access': {'port': 3389}
        }, '100.64.0.2'),
        '100.64.0.2:3389');
    expect(
        remoteDesktopAddress({
          'remote_access': {'port': 70000}
        }, '100.64.0.2'),
        '');
    expect(isWindowsHomeEdition({'system_version': 'Windows 11 Home 23H2'}),
        isTrue);
    expect(isHeadlessDevice({'device_type': 'linux-headless'}), isTrue);
    expect(rustdeskTinyAddress('100.64.0.2'), '100.64.0.2:21118');
  });

  testWidgets(
      'Force update blocks login submission without sending Login IPC and shows full-screen overlay',
      (tester) async {
    final backend = ParityBackend()
      ..loggedIn = false
      ..updateResponse = {'mode': 'none', 'current': '1.14.1'};
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    backend.updateResponse = {
      'mode': 'force',
      'current': '1.10.0',
      'min_supported': '1.14.0',
      'latest': '1.14.1',
      'release_notes': 'Security upgrade required',
    };
    await tester.enterText(
        find.widgetWithText(TextField, '邮箱或用户名'), 'alice@example.com');
    await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.obscureText),
        'secret123');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(backend.commands.where((c) => c['t'] == 'Login'), isEmpty);
    expect(find.text('客户端需要更新'), findsOneWidget);
    expect(find.textContaining('v1.10.0'), findsOneWidget);
    expect(find.textContaining('v1.14.0'), findsOneWidget);
    expect(find.text('前往官网下载'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Initial frame device_identity_rebuilt notifies and sends ACK',
      (tester) async {
    final backend = ParityBackend()
      ..identityRebuilt = true
      ..devices = [
        {
          'device_id': 1,
          'device_uuid': 'local-uuid',
          'device_name': 'LocalPC',
          'device_type': 'win11',
          'status': 'online',
        }
      ];
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.textContaining('设备身份已更新'), findsOneWidget);
    expect(
        backend.commands
            .where((c) => c['t'] == 'AcknowledgeDeviceIdentityNotification'),
        isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Pre-connect blocks Android passive and Windows Home RDP disabled devices',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = ParityBackend()
      ..devices = [
        {
          'device_id': 2,
          'device_uuid': 'android-uuid',
          'device_name': 'Pixel',
          'device_type': 'android',
          'status': 'online',
        },
        {
          'device_id': 3,
          'device_uuid': 'win-home-uuid',
          'device_name': 'HomePC',
          'device_type': 'windows',
          'system_version': 'Windows 11 Home',
          'status': 'online',
          'remote_access': {'enabled': false, 'protocol': 'rdp', 'port': 3389},
        },
      ];
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pixel').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, '建立隧道'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Android 设备当前仅支持主动建立隧道'), findsOneWidget);
    expect(
        backend.commands.where((c) => c['t'] == 'StartActiveTunnelJob'), isEmpty);

    await tester.tap(find.text('HomePC').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, '建立隧道'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Windows家庭版'), findsOneWidget);
    expect(
        backend.commands.where((c) => c['t'] == 'StartActiveTunnelJob'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Headless confirmation, RustDesk copy-first fallback, and LAN CIDR display',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = ParityBackend()
      ..failDesktopLaunch = true
      ..devices = [
        {
          'device_id': 2,
          'device_uuid': 'headless-uuid',
          'device_name': 'ServerBox',
          'device_type': 'linux-headless',
          'status': 'online',
          'capabilities': ['rustdesk_tiny', 'structured_tunnel_stop_reason'],
        }
      ]
      ..sessions = [
        {
          'peer_device_id': 2,
          'is_active': true,
          'latency_ms': 15,
          'health_state': 'connected',
          'peer_virtual_ip': '100.64.9.2',
          'exposed_lan_cidrs': ['192.168.10.0/24'],
        }
      ];
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.textContaining('192.168.10.0/24'), findsOneWidget);

    await tester.tap(find.text('RustDesk'));
    await tester.pumpAndSettle();
    expect(find.text('连接前请准备远程桌面服务'), findsOneWidget);
    await tester.tap(find.text('本次运行不再提示'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '继续连接'));
    await tester.pumpAndSettle();
    expect(clipboardText, '100.64.9.2:21118');
    expect(find.textContaining('地址已复制：100.64.9.2:21118'), findsOneWidget);

    // Second tap skips headless prompt because "本次运行不再提示" was checked
    await tester.tap(find.text('RustDesk'));
    await tester.pumpAndSettle();
    expect(find.text('连接前请准备远程桌面服务'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Auto-keep immediate rebuild, paused resume before connect, and TCP retry preserves bypass_virtual_nic',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = ParityBackend()
      ..devices = [
        {
          'device_id': 2,
          'device_uuid': 'office-uuid',
          'device_name': 'Office',
          'device_type': 'win11',
          'status': 'online',
          'capabilities': ['structured_tunnel_stop_reason'],
        }
      ]
      ..autoKeepStatuses = [
        {
          'target_device_id': 2,
          'enabled': true,
          'state': 'paused_remote_stop',
        }
      ]
      ..jobs = [
        {
          'peer_device_id': 2,
          'state': 'failed',
          'tcp_retry_recommended': true,
          'message': 'TCP punch failed',
        }
      ];
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.text('对端已断开，等待你重新连接。'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '建立隧道'));
    await tester.pumpAndSettle();
    final cmdNames = backend.commands.map((c) => c['t']).toList();
    expect(cmdNames, containsAllInOrder(['SetAutoKeep', 'StartActiveTunnelJob']));

    backend.commands.clear();
    await tester.tap(find.text('关闭 TCP 优先并重试'));
    await tester.pumpAndSettle();
    final saveCmd =
        backend.commands.firstWhere((c) => c['t'] == 'SaveConnectionPreferences');
    expect(saveCmd['c'], {
      'prefer_ipv6': true,
      'prefer_tcp': false,
      'bypass_virtual_nic': true,
    });

    // 活跃连接 + 已开启自动保持时，显示“立即重新建立”并触发 DisconnectActiveTunnel(auto_keep_enabled: true)
    backend.commands.clear();
    backend.jobs = [];
    backend.autoKeepStatuses = [
      {'target_device_id': 2, 'enabled': true, 'state': 'active'}
    ];
    backend.sessions = [
      {
        'peer_device_id': 2,
        'is_active': true,
        'latency_ms': 12,
        'health_state': 'connected',
        'peer_virtual_ip': '100.64.0.2',
      }
    ];
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, '立即重新建立'));
    await tester.pumpAndSettle();
    final rebuildCmd = backend.commands
        .firstWhere((c) => c['t'] == 'DisconnectActiveTunnel');
    expect(rebuildCmd['c'], {'peer_device_id': 2, 'auto_keep_enabled': true});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Tunnel status shows connecting attempt, health grace countdown, passive email fallback, and guards empty UUID reconnect',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final backend = ParityBackend()
      ..devices = [
        {
          'device_id': 2,
          'device_name': 'MissingUuidPC',
          'device_type': 'win11',
          'status': 'online',
        }
      ]
      ..lifecycles = [
        {
          'peer_device_id': 9,
          'peer_device_name': 'ConnectingPC',
          'role': 'active',
          'state': 'connecting',
          'attempt': 3,
          'max_attempts': 30,
          'message': 'Punching',
        },
        {
          'peer_device_id': 2,
          'peer_device_name': 'MissingUuidPC',
          'role': 'active',
          'state': 'recovering',
          'health_failures': 4,
          'health_grace_deadline': now + 90,
        },
        {
          'peer_device_id': 7,
          'peer_device_name': 'GuestPC',
          'role': 'passive',
          'state': 'connected',
          'source_email': 'guest@example.com',
        }
      ];
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('隧道状态'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('建立中 3/30'), findsOneWidget);
    expect(find.text('连续心跳失败：4 次'), findsOneWidget);
    expect(find.textContaining('正在重连，剩余尝试时间：'), findsOneWidget);
    expect(find.text('来自 guest@example.com'), findsOneWidget);

    await tester.tap(find.text('尝试重连'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(backend.commands.where((c) => c['t'] == 'StopActiveTunnel'), isEmpty);
    expect(
        backend.commands.where((c) => c['t'] == 'StartActiveTunnelJob'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Network recovery retry surfaces RefreshNetworkInfo errors instead of swallowing them',
      (tester) async {
    final backend = ParityBackend()
      ..wsConnected = false
      ..failRefreshNetworkInfo = true;
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.text('立即重试'), findsOneWidget);

    await tester.tap(find.text('立即重试'));
    await tester.pumpAndSettle();
    expect(
        backend.commands.where((c) => c['t'] == 'RefreshNetworkInfo'),
        isNotEmpty);
    expect(find.textContaining('unsupported browser command'), findsOneWidget);

    backend.failRefreshNetworkInfo = false;
    await tester.tap(find.text('立即重试'));
    await tester.pumpAndSettle();
    expect(find.text('网络连接已恢复'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
