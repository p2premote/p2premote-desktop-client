import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/desktop_device_panel.dart';
import 'package:p2premote_client/localization.dart';
import 'package:p2premote_client/main.dart';
import 'package:p2premote_client/remote_tools_form.dart';
import 'widget_backend.dart';

class _RemoteToolsBackend extends WidgetBackend {
  _RemoteToolsBackend({this.initialInstalled = false});

  bool initialInstalled;
  bool installTriggered = false;
  bool launchExternalCalled = false;
  Map<String, dynamic>? lastLaunchArgs;
  List<Map<String, dynamic>> savedTools = [];

  Map<String, dynamic> _componentStatus() => {
        'supported': true,
        'installed': initialInstalled,
        'service_running': initialInstalled,
        'executable_path': initialInstalled
            ? '/opt/p2premote/resources/RustDeskTiny/RustDeskTiny.exe'
            : null,
        'target': 'windows-x64',
        'installed_version': initialInstalled ? '1.5.1' : null,
        'target_version': '1.5.1',
        'size_bytes': 23799296,
        'update_available': false,
        'state': initialInstalled ? 'installed' : 'not_installed',
        'downloaded_bytes': initialInstalled ? 23799296 : 0,
        'total_bytes': 23799296,
        'error': null,
      };

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetDesktopComponentStatus':
        return _componentStatus();
      case 'InstallDesktopComponent':
        installTriggered = true;
        initialInstalled = true;
        if (!savedTools.any((t) => t['id'] == 'rustdesk-tiny')) {
          savedTools.insert(0, {
            'id': 'rustdesk-tiny',
            'managed': true,
            'enabled': true,
            'order': 0,
            'name': 'p2pRemote 桌面',
            'executable_path':
                '/opt/p2premote/resources/RustDeskTiny/RustDeskTiny.exe',
            'default_port': 21121,
            'args_template': ['--connect', '{ip}:{port}'],
            'icon': {'type': 'preset', 'value': 'rustdesk-tiny'},
            'copy_address_on_launch': true,
            'target_platforms': <String>[],
            'executable_exists': true,
          });
        }
        return _componentStatus();
      case 'GetExternalTools':
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': savedTools,
        };
      case 'SaveExternalTools':
        savedTools = (content?['tools'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': savedTools,
        };
      case 'LaunchExternalTool':
        launchExternalCalled = true;
        lastLaunchArgs = content;
        return {'state': 'launched'};
      case 'Status':
        return {
          'service_session_id': 'sess-tools-1',
          'logged_in': true,
          'device_id': 1,
          'locale': 'zh-CN',
          'ws_connected': true,
          'desktop_component': _componentStatus(),
          'wgvpn_sessions': [
            {
              'peer_device_id': 2,
              'peer_virtual_ip': '100.99.71.43',
              'is_active': true,
              'approval_pending': false,
              'latency_ms': 12,
            }
          ],
        };
      case 'GetDeviceList':
        return [
          {
            'device_id': 2,
            'device_uuid': 'office-linux-uuid',
            'device_name': 'Office-Linux',
            'device_type': 'linux-gui',
            'os_type': 'linux',
            'status': 'online',
            'capabilities': ['rustdesk_tiny'],
          }
        ];
      case 'GetAutoKeepStatuses':
        return [];
      case 'GetUserProfile':
        return {'username': 'tester', 'is_pro': true};
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      case 'GetConnectionPreferences':
        return {'prefer_ipv6': true, 'prefer_tcp': false, 'bypass_virtual_nic': false};
      case 'CheckUpdate':
        return {'mode': 'none', 'current': '1.14.1'};
      default:
        return {};
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    if (type == 'LaunchExternalTool') {
      launchExternalCalled = true;
      lastLaunchArgs = content;
      return {
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'data': {'state': 'launched'}
        }
      };
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

Widget _zhApp(Widget child) => MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: child),
    );

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return null;
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('previewToolCommand replaces placeholders deterministically', () {
    final preview = previewToolCommand(
      'C:\\RustDesk\\rustdesk.exe',
      ['--connect', '{ip}:{port}', '--title', '{device_name}'],
      21118,
    );
    expect(preview,
        'C:\\RustDesk\\rustdesk.exe --connect 100.99.0.2:21118 --title MyPC');
  });

  test('externalToolMatchesDevice filters by target_platforms', () {
    final winOnly = {
      'enabled': true,
      'target_platforms': ['windows'],
    };
    expect(externalToolMatchesDevice(winOnly, {'os_type': 'windows'}), isTrue);
    expect(externalToolMatchesDevice(winOnly, {'os_type': 'linux'}), isFalse);
    expect(
      externalToolMatchesDevice(
        {'enabled': true, 'target_platforms': <String>[]},
        {'os_type': 'macos'},
      ),
      isTrue,
    );
  });

  testWidgets(
      'RemoteToolsForm installs RustDeskTiny on demand and syncs into external tools list',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _RemoteToolsBackend(initialInstalled: false);
    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(bridge: bridge),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('下载并安装'), findsOneWidget);
    await tester.tap(find.text('下载并安装'));
    await tester.pumpAndSettle();

    expect(bridge.installTriggered, isTrue);
    expect(find.text('卸载'), findsOneWidget);
  });

  testWidgets(
      'DesktopDevicePanel renders custom external tool tiles and triggers onLaunchExternalTool',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    Map<String, dynamic>? launched;
    await tester.pumpWidget(_zhApp(
      SingleChildScrollView(
        child: DesktopDevicePanel(
          device: const {
            'device_id': 2,
            'device_name': 'Dev-Linux',
            'os_type': 'linux',
            'status': 'online',
            'capabilities': ['rustdesk_tiny'],
          },
          local: false,
          busy: false,
          session: const {
            'peer_device_id': 2,
            'peer_virtual_ip': '100.99.71.43',
            'is_active': true,
            'approval_pending': false,
            'latency_ms': 14,
          },
          externalTools: const [
            {
              'id': 'rustdesk-tiny',
              'managed': true,
              'enabled': true,
              'name': 'p2pRemote 桌面',
              'executable_path': '/usr/share/rustdesktiny/rustdesktiny',
              'default_port': 21121,
              'icon': {'type': 'preset', 'value': 'rustdesk-tiny'},
              'target_platforms': <String>[],
              'executable_exists': true,
            },
            {
              'id': 'my-vnc',
              'managed': false,
              'enabled': true,
              'name': 'TigerVNC',
              'executable_path': '/usr/bin/vncviewer',
              'default_port': 5900,
              'icon': {'type': 'preset', 'value': 'vnc'},
              'target_platforms': ['linux'],
              'executable_exists': true,
            },
            {
              'id': 'win-only',
              'managed': false,
              'enabled': true,
              'name': 'WinOnlyTool',
              'executable_path': 'C:\\tool.exe',
              'default_port': 3390,
              'icon': {'type': 'preset', 'value': 'desktop'},
              'target_platforms': ['windows'],
              'executable_exists': true,
            },
          ],
          onConnect: () {},
          onDisconnect: () {},
          onCancel: () {},
          onRename: () {},
          onDelete: () {},
          onRemote: () {},
          onRdp: () {},
          onCopy: (_) {},
          onSpeed: () {},
          onWake: () {},
          onKeep: (_) {},
          onMembership: () {},
          onLaunchExternalTool: (tool) => launched = tool,
          onManageTools: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('连接 p2pRemote 桌面'), findsOneWidget);
    expect(find.text('TigerVNC'), findsOneWidget);
    expect(find.text('WinOnlyTool'), findsNothing);

    await tester.tap(find.text('TigerVNC'));
    await tester.pumpAndSettle();
    expect(launched?['id'], 'my-vnc');
  });

  testWidgets(
      'ClientHome opens on-demand download dialog when RustDeskTiny is not installed and auto-launches after install',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _RemoteToolsBackend(initialInstalled: false);
    await tester.pumpWidget(ClientApp(bridge: bridge));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Office-Linux').first);
    await tester.pumpAndSettle();

    expect(find.text('首次使用需按需下载'), findsOneWidget);
    await tester.tap(find.text('连接 p2pRemote 桌面'));
    await tester.pumpAndSettle();

    expect(find.text('下载远程桌面组件'), findsOneWidget);
    await tester.tap(find.text('下载并启动'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(bridge.installTriggered, isTrue);
    expect(bridge.launchExternalCalled, isTrue);
    expect(bridge.lastLaunchArgs?['tool_id'], 'rustdesk-tiny');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'DesktopDevicePanel hides RustDeskTiny download tile on Headless unsupported edition',
      (tester) async {
    await tester.pumpWidget(_zhApp(
      SingleChildScrollView(
        child: DesktopDevicePanel(
          device: const {
            'device_id': 88,
            'name': 'Remote-Host',
            'status': 'online',
            'device_type': 'linux-gui',
            'capabilities': ['rustdesk_tiny'],
          },
          local: false,
          busy: false,
          pro: true,
          session: const {
            'peer_device_id': 88,
            'peer_virtual_ip': '100.99.71.88',
            'is_active': true,
            'approval_pending': false,
            'latency_ms': 10,
          },
          desktopComponent: const {
            'supported': false,
            'installed': false,
            'state': 'unsupported',
            'unsupported_reason': 'Headless/容器版本不支持下载远程桌面组件',
          },
          externalTools: const [],
          onConnect: () {},
          onDisconnect: () {},
          onCancel: () {},
          onRename: () {},
          onDelete: () {},
          onRemote: () {},
          onRdp: () {},
          onCopy: (_) {},
          onSpeed: () {},
          onWake: () {},
          onKeep: (_) {},
          onMembership: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('连接 p2pRemote 桌面'), findsNothing);
    expect(find.text('首次使用需按需下载'), findsNothing);
  });
}
