import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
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
            'name': 'RustDesk',
            'executable_path':
                '/opt/p2premote/resources/RustDeskTiny/RustDeskTiny.exe',
            'default_port': 21118,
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

  test('component state predicates and unsupported command check stay accurate',
      () {
    expect(isComponentInstallBusyState('downloading'), isTrue);
    expect(isComponentInstallBusyState('verifying'), isTrue);
    expect(isComponentInstallBusyState('installing'), isTrue);
    expect(isComponentInstallBusyState('uninstalling'), isFalse);
    expect(isComponentInstallBusyState('installed'), isFalse);

    expect(isComponentInstallNonCancellableState('downloading'), isFalse);
    expect(isComponentInstallNonCancellableState('verifying'), isTrue);
    expect(isComponentInstallNonCancellableState('installing'), isTrue);

    expect(isUnsupportedBridgeCommandError(UnimplementedError()), isTrue);
    expect(isUnsupportedBridgeCommandError(UnsupportedError('n/a')), isTrue);
    expect(isUnsupportedBridgeCommandError(MissingPluginException()), isTrue);
    expect(
        isUnsupportedBridgeCommandError(StateError('GetExternalTools')), isFalse);
    expect(
      isUnsupportedBridgeCommandError(
          StateError('Unexpected one-shot request: GetExternalTools')),
      isFalse,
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
              'name': 'RustDesk',
              'executable_path': '/usr/share/rustdesktiny/rustdesktiny',
              'default_port': 21118,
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

    expect(find.text('RustDesk'), findsOneWidget);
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

    expect(find.text('首次点击按需下载'), findsOneWidget);
    await tester.tap(find.text('RustDesk'));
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

    expect(find.text('RustDesk'), findsNothing);
    expect(find.text('首次使用需按需下载'), findsNothing);
  });

  testWidgets(
      'On-demand install retries after verifying failure, recreates polling, syncs tools, and auto-launches connection',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend();
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 5 * 1024 * 1024),
      _compSnapshot(state: 'verifying', downloaded: 23799296),
      _compSnapshot(state: 'failed', error: '组件 SHA-256 校验失败'),
    ]);
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 10 * 1024 * 1024),
      _compSnapshot(state: 'verifying', downloaded: 23799296),
      _compSnapshot(state: 'installing', downloaded: 23799296),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    await tester.pumpWidget(ClientApp(bridge: bridge));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Office-Linux').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('RustDesk'));
    await tester.pumpAndSettle();

    expect(find.text('下载远程桌面组件'), findsOneWidget);
    await tester.tap(find.text('下载并启动'));
    await tester.pump();

    // 首次运行进入 verifying（校验阶段不允许取消）并随后在校验分界点失败。
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('正在校验 SHA-256 完整性…'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.text('取消下载'), findsNothing);

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('组件 SHA-256 校验失败'), findsOneWidget);
    expect(find.text('重试下载'), findsOneWidget);

    // 失败后轮询应已停止，不会继续空转查询状态。
    final pollsAtFailure = bridge.statusPollCount;
    await tester.pump(const Duration(milliseconds: 900));
    expect(bridge.statusPollCount, pollsAtFailure);

    // 点击重试下载：重新启动安装并重建轮询计时器，完整走完校验/安装/自动同步并继续发起连接。
    await tester.tap(find.text('重试下载'));
    await tester.pump();
    expect(bridge.installCallCount, 2);

    await tester.pump(const Duration(milliseconds: 450));
    expect(bridge.statusPollCount, greaterThan(pollsAtFailure));
    expect(find.text('正在校验 SHA-256 完整性…'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.text('取消下载'), findsNothing);

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('正在静默安装并注册服务…'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.text('取消下载'), findsNothing);

    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    expect(find.text('下载远程桌面组件'), findsNothing);
    expect(bridge.syncExternalToolsCalls, 1);
    expect(bridge.launchExternalCalled, isTrue);
    expect(bridge.lastLaunchArgs?['tool_id'], 'rustdesk-tiny');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'OnDemandComponentInstallDialog allows cancelling during downloading but hides cancel during verifying and installing',
      (tester) async {
    clientLocale.value = const Locale('zh', 'CN');
    final cancelBridge = _StatefulRemoteToolsBackend();
    cancelBridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 4 * 1024 * 1024),
      _compSnapshot(state: 'downloading', downloaded: 8 * 1024 * 1024),
    ]);

    bool? dialogResult;
    await tester.pumpWidget(_zhApp(
      Builder(
        builder: (context) => FilledButton(
          onPressed: () async {
            dialogResult = await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (_) => OnDemandComponentInstallDialog(
                bridge: cancelBridge,
                initialStatus: _compSnapshot(state: 'not_installed'),
              ),
            );
          },
          child: const Text('打开安装弹窗'),
        ),
      ),
    ));

    await tester.tap(find.text('打开安装弹窗'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载并启动'));
    await tester.pump();

    expect(find.text('取消下载'), findsOneWidget);
    await tester.tap(find.text('取消下载'));
    await tester.pumpAndSettle();

    expect(cancelBridge.cancelCallCount, 1);
    expect(dialogResult, isFalse);

    // 校验/安装阶段不得提供可误关窗的取消按钮。
    final nonCancelBridge = _StatefulRemoteToolsBackend();
    nonCancelBridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 12 * 1024 * 1024),
      _compSnapshot(state: 'verifying', downloaded: 23799296),
      _compSnapshot(state: 'installing', downloaded: 23799296),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    bool? secondResult;
    await tester.pumpWidget(_zhApp(
      Builder(
        builder: (context) => FilledButton(
          onPressed: () async {
            secondResult = await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (_) => OnDemandComponentInstallDialog(
                bridge: nonCancelBridge,
                initialStatus: _compSnapshot(state: 'not_installed'),
              ),
            );
          },
          child: const Text('打开第二次安装弹窗'),
        ),
      ),
    ));

    await tester.tap(find.text('打开第二次安装弹窗'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载并启动'));
    await tester.pump();
    expect(find.text('取消下载'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('正在校验 SHA-256 完整性…'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.text('取消下载'), findsNothing);

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('正在静默安装并注册服务…'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.text('取消下载'), findsNothing);

    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(secondResult, isTrue);
  });

  testWidgets(
      'RemoteToolsForm polling queries component only, preserves busy state on transient read error, and syncs tools once installed',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend();
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 6 * 1024 * 1024),
      const _PollFailure('IPC 临时超时'),
      _compSnapshot(state: 'verifying', downloaded: 23799296),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    var changedNotifications = 0;
    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(
          bridge: bridge,
          onChanged: () => changedNotifications++,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final initialGetToolsCalls = bridge.getExternalToolsCalls;
    expect(initialGetToolsCalls, 1);
    expect(bridge.syncExternalToolsCalls, 0);

    await tester.tap(find.text('下载并安装'));
    await tester.pump();
    expect(find.text('取消'), findsOneWidget);

    // 第 1 次 500ms 轮询抛出组件读取异常：必须保留上次下载忙态、显示错误，且不终止轮询、不查外置工具。
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.text('IPC 临时超时'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('下载并安装'), findsNothing);
    expect(bridge.getExternalToolsCalls, initialGetToolsCalls);
    expect(bridge.syncExternalToolsCalls, 0);

    // 第 2 次 500ms 轮询恢复：进入 verifying，错误清除，仍不查外置工具。
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.text('IPC 临时超时'), findsNothing);
    expect(find.text('正在校验 SHA-256 完整性…'), findsOneWidget);
    expect(bridge.getExternalToolsCalls, initialGetToolsCalls);
    expect(bridge.syncExternalToolsCalls, 0);

    // 第 3 次 500ms 轮询完成安装：统一调用 SyncExternalTools 刷新工具并通知设备面板快照更新。
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pumpAndSettle();
    expect(find.text('卸载'), findsOneWidget);
    expect(find.text('RustDesk'), findsOneWidget);
    expect(bridge.syncExternalToolsCalls, 1);
    expect(changedNotifications, 1);
    expect(bridge.getExternalToolsCalls, initialGetToolsCalls);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'ClientHome and RemoteToolsForm surface real external_tools.json errors without wiping valid snapshot',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend(
      initialTools: [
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
      ],
    );

    // 1. 首次读取配置损坏：主界面设备面板明确展示错误而非静默吞成空列表。
    bridge.externalToolsReadError = '解析 external_tools.json 失败：unexpected EOF';
    await tester.pumpWidget(ClientApp(bridge: bridge));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Office-Linux').first);
    await tester.pumpAndSettle();
    expect(
        find.text('解析 external_tools.json 失败：unexpected EOF'), findsOneWidget);

    // 2. 修复后点击重试：成功加载有效快照 TigerVNC 且错误清除。
    bridge.externalToolsReadError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('解析 external_tools.json 失败：unexpected EOF'), findsNothing);
    expect(find.text('TigerVNC'), findsOneWidget);

    // 3. 已有合法快照 TigerVNC 后再次同步/读取失败：主界面展示错误且不破坏已有快照。
    bridge.externalToolsReadError = '读取外置工具配置失败：permission denied';
    bridge.currentComponent =
        _compSnapshot(state: 'installed', installed: true);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('读取外置工具配置失败：permission denied'), findsOneWidget);
    expect(find.text('TigerVNC'), findsOneWidget);

    // 4. RemoteToolsForm 首次读取失败时展示错误，不误导显示“尚未配置外置工具”空列表提示。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(bridge: bridge),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('读取外置工具配置失败：permission denied'), findsOneWidget);
    expect(find.textContaining('尚未配置外置工具'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'RemoteToolsForm delete resolves target by stable id after managed tool is inserted at index 0',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend(
      initialTools: [
        {
          'id': 'my-vnc',
          'managed': false,
          'enabled': true,
          'name': 'TigerVNC',
          'executable_path': '/usr/bin/vncviewer',
          'default_port': 5900,
          'icon': {'type': 'preset', 'value': 'vnc'},
          'target_platforms': <String>[],
          'executable_exists': true,
        },
        {
          'id': 'my-ssh',
          'managed': false,
          'enabled': true,
          'name': 'OpenSSH',
          'executable_path': '/usr/bin/ssh',
          'default_port': 22,
          'icon': {'type': 'preset', 'value': 'terminal'},
          'target_platforms': <String>[],
          'executable_exists': true,
        },
      ],
    );
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 6 * 1024 * 1024),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(bridge: bridge),
      ),
    ));
    await tester.pumpAndSettle();

    // 触发后台安装（进入 downloading 并开启 500ms 轮询）。
    await tester.tap(find.text('下载并安装'));
    await tester.pump();

    // 打开原 index 0 工具 TigerVNC 的删除确认弹窗。
    await tester.tap(find.byTooltip('删除').first);
    await tester.pumpAndSettle();
    expect(find.text('删除外置工具'), findsOneWidget);

    // 确认前后台安装完成并同步列表，在 index 0 插入托管 RustDesk，TigerVNC 后移到 index 1。
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pumpAndSettle();
    expect(bridge.syncExternalToolsCalls, 1);

    // 确认删除：必须按稳定 id 仅移除 TigerVNC，绝不能误删 index 0 的托管 RustDesk。
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(bridge.saveExternalToolsCalls, 1);
    expect(
      bridge.savedTools.map((t) => t['id']).toList(),
      ['rustdesk-tiny', 'my-ssh'],
    );
    expect(bridge.savedTools.first['managed'], isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'RemoteToolsForm edit resolves target by stable id after managed tool is inserted at index 0',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend(
      initialTools: [
        {
          'id': 'my-vnc',
          'managed': false,
          'enabled': true,
          'name': 'TigerVNC',
          'executable_path': '/usr/bin/vncviewer',
          'default_port': 5900,
          'icon': {'type': 'preset', 'value': 'vnc'},
          'target_platforms': <String>[],
          'executable_exists': true,
        },
        {
          'id': 'my-ssh',
          'managed': false,
          'enabled': true,
          'name': 'OpenSSH',
          'executable_path': '/usr/bin/ssh',
          'default_port': 22,
          'icon': {'type': 'preset', 'value': 'terminal'},
          'target_platforms': <String>[],
          'executable_exists': true,
        },
      ],
    );
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 6 * 1024 * 1024),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(bridge: bridge),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载并安装'));
    await tester.pump();

    // 打开原 index 0 工具 TigerVNC 的编辑弹窗。
    await tester.tap(find.byTooltip('编辑').first);
    await tester.pumpAndSettle();
    expect(find.text('编辑外置工具'), findsOneWidget);

    // 确认前后台安装完成并在 index 0 插入托管 RustDesk，TigerVNC 后移到 index 1。
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pumpAndSettle();
    expect(bridge.syncExternalToolsCalls, 1);

    // 修改名称并保存：必须更新 my-vnc，不能覆盖 index 0 的托管 RustDesk。
    await tester.enterText(
      find.widgetWithText(TextField, 'TigerVNC'),
      'TigerVNC Pro',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(bridge.saveExternalToolsCalls, 1);
    expect(
      bridge.savedTools.map((t) => '${t['id']}:${t['name']}').toList(),
      ['rustdesk-tiny:RustDesk', 'my-vnc:TigerVNC Pro', 'my-ssh:OpenSSH'],
    );
    expect(bridge.savedTools.first['managed'], isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'RemoteToolsForm aborts delete safely without saving when target tool disappears during confirmation',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    clientLocale.value = const Locale('zh', 'CN');
    final bridge = _StatefulRemoteToolsBackend(
      initialTools: [
        {
          'id': 'my-vnc',
          'managed': false,
          'enabled': true,
          'name': 'TigerVNC',
          'executable_path': '/usr/bin/vncviewer',
          'default_port': 5900,
          'icon': {'type': 'preset', 'value': 'vnc'},
          'target_platforms': <String>[],
          'executable_exists': true,
        },
      ],
    );
    bridge.onSyncExternalTools = (tools) {
      tools.removeWhere((t) => t['id'] == 'my-vnc');
    };
    bridge.enqueueInstallRun([
      _compSnapshot(state: 'downloading', downloaded: 6 * 1024 * 1024),
      _compSnapshot(state: 'installed', installed: true, downloaded: 23799296),
    ]);

    await tester.pumpWidget(_zhApp(
      SizedBox(
        width: 720,
        height: 600,
        child: RemoteToolsForm(bridge: bridge),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载并安装'));
    await tester.pump();

    await tester.tap(find.byTooltip('删除').first);
    await tester.pumpAndSettle();

    // 后台刷新后仅剩 index 0 的托管 rustdesk-tiny，原目标 my-vnc 已被移除。
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(bridge.saveExternalToolsCalls, 0);
    expect(bridge.savedTools.map((t) => t['id']).toList(), ['rustdesk-tiny']);
    expect(find.text('该工具已不存在，已取消删除'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

class _PollFailure {
  const _PollFailure(this.message);
  final String message;
}

Map<String, dynamic> _compSnapshot({
  required String state,
  bool installed = false,
  int downloaded = 0,
  String? error,
}) =>
    {
      'supported': true,
      'installed': installed,
      'service_running': installed,
      'executable_path': installed
          ? '/opt/p2premote/resources/RustDeskTiny/RustDeskTiny.exe'
          : null,
      'target': 'windows-x64',
      'installed_version': installed ? '1.5.1' : null,
      'target_version': '1.5.1',
      'size_bytes': 23799296,
      'update_available': false,
      'state': state,
      'downloaded_bytes': downloaded,
      'total_bytes': 23799296,
      'error': error,
    };

class _StatefulRemoteToolsBackend extends WidgetBackend {
  _StatefulRemoteToolsBackend({List<Map<String, dynamic>>? initialTools})
      : savedTools = initialTools == null
            ? []
            : [for (final t in initialTools) Map<String, dynamic>.from(t)];

  final List<List<Object>> _installRuns = [];
  List<Object> _activeRun = const [];
  int _runCursor = 0;
  Map<String, dynamic> currentComponent =
      _compSnapshot(state: 'not_installed');

  List<Map<String, dynamic>> savedTools;
  String? externalToolsReadError;
  int installCallCount = 0;
  int cancelCallCount = 0;
  int statusPollCount = 0;
  int getExternalToolsCalls = 0;
  int syncExternalToolsCalls = 0;
  int saveExternalToolsCalls = 0;
  void Function(List<Map<String, dynamic>> tools)? onSyncExternalTools;
  bool launchExternalCalled = false;
  Map<String, dynamic>? lastLaunchArgs;

  void enqueueInstallRun(List<Object> steps) {
    _installRuns.add(steps);
  }

  Map<String, dynamic> _managedRustDeskTool(String path) => {
        'id': 'rustdesk-tiny',
        'managed': true,
        'enabled': true,
        'order': 0,
        'name': 'RustDesk',
        'executable_path': path,
        'default_port': 21118,
        'args_template': ['--connect', '{ip}:{port}'],
        'icon': {'type': 'preset', 'value': 'rustdesk-tiny'},
        'copy_address_on_launch': true,
        'target_platforms': <String>[],
        'executable_exists': true,
      };

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetDesktopComponentStatus':
        statusPollCount++;
        if (_activeRun.isNotEmpty && _runCursor < _activeRun.length) {
          final step = _activeRun[_runCursor++];
          if (step is _PollFailure) {
            throw ClientException(step.message);
          }
          currentComponent = Map<String, dynamic>.from(step as Map);
        }
        return Map<String, dynamic>.from(currentComponent);
      case 'InstallDesktopComponent':
        installCallCount++;
        if (_installRuns.isNotEmpty) {
          _activeRun = _installRuns.removeAt(0);
          _runCursor = 0;
          final first = _activeRun[_runCursor++];
          if (first is _PollFailure) {
            throw ClientException(first.message);
          }
          currentComponent = Map<String, dynamic>.from(first as Map);
        }
        return Map<String, dynamic>.from(currentComponent);
      case 'CancelDesktopComponentInstall':
        cancelCallCount++;
        _activeRun = const [];
        currentComponent = _compSnapshot(state: 'not_installed');
        return Map<String, dynamic>.from(currentComponent);
      case 'GetExternalTools':
        getExternalToolsCalls++;
        if (externalToolsReadError != null) {
          throw ClientException(externalToolsReadError!);
        }
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': [for (final t in savedTools) Map<String, dynamic>.from(t)],
        };
      case 'SyncExternalTools':
        syncExternalToolsCalls++;
        if (externalToolsReadError != null) {
          throw ClientException(externalToolsReadError!);
        }
        final path = content?['rustdesk_tiny_path']?.toString();
        if (path != null && path.isNotEmpty) {
          if (!savedTools.any((t) => t['id'] == 'rustdesk-tiny')) {
            savedTools.insert(0, _managedRustDeskTool(path));
          }
        } else {
          savedTools.removeWhere(
              (t) => t['id'] == 'rustdesk-tiny' && t['managed'] == true);
        }
        onSyncExternalTools?.call(savedTools);
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': [for (final t in savedTools) Map<String, dynamic>.from(t)],
        };
      case 'SaveExternalTools':
        saveExternalToolsCalls++;
        savedTools = (content?['tools'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': [for (final t in savedTools) Map<String, dynamic>.from(t)],
        };
      case 'Status':
        return {
          'service_session_id': 'sess-stateful-1',
          'logged_in': true,
          'device_id': 1,
          'locale': 'zh-CN',
          'ws_connected': true,
          'desktop_component': Map<String, dynamic>.from(currentComponent),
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
        return {
          'prefer_ipv6': true,
          'prefer_tcp': false,
          'bypass_virtual_nic': false
        };
      case 'CheckUpdate':
        return {'mode': 'none', 'current': '1.15.2'};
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
