import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/client_platform.dart';
import 'package:p2premote_client/main.dart';
import 'package:p2premote_client/localization.dart';

class EventBackend extends ClientBridge {
  final events = StreamController<Map<String, dynamic>>();
  final deviceReply = Completer<List<Map<String, dynamic>>>();
  bool failStartup = false;
  bool startupSteps = false;
  int subscriptions = 0;
  final snapshot = <String, dynamic>{
    'logged_in': true,
    'device_id': 1,
    'locale': 'en',
    'service_session_id': 'first',
    'ws_connected': true,
  };

  @override
  Stream<Map<String, dynamic>> watchChanges() async* {
    subscriptions++;
    if (startupSteps) {
      for (final step in [
        ('verifying_files', 0),
        ('checking_service', 25),
        ('connecting_events', 40),
        ('ready', 75),
      ]) {
        yield {
          'kind': 'startup',
          'data': {'step': step.$1, 'progress': step.$2}
        };
      }
    }
    if (failStartup) {
      yield {
        'kind': 'startup_error',
        'data': {'message': 'Service unavailable'}
      };
      return;
    }
    yield {
      'kind': 'connection',
      'data': {'connected': true}
    };
    yield {
      'kind': 'status',
      'data': {...snapshot},
      'initial': true
    };
    yield* events.stream;
  }

  void connection(bool connected) => events.add({
        'kind': 'connection',
        'data': {'connected': connected}
      });

  void update(Map<String, dynamic> value) {
    snapshot.addAll(value);
    events.add({
      'kind': 'status',
      'data': {...snapshot}
    });
  }

  bool rememberMe = false;
  bool autoLogin = false;
  String? savedIdentifier;
  int savedLoginQueries = 0;
  int deviceListCalls = 0;
  Future<List<Map<String, dynamic>>> Function(int callIndex)? onGetDeviceList;
  Future<void> Function(String type)? onCommand;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {...snapshot};
      case 'GetLoginPreferences':
        return {'remember_me': rememberMe, 'auto_login': autoLogin};
      case 'GetSavedLogin':
        savedLoginQueries++;
        return savedIdentifier == null ? null : {'identifier': savedIdentifier};
      case 'GetUserProfile':
        return {'username': 'Owner'};
      case 'GetDeviceList':
        deviceListCalls++;
        if (onGetDeviceList != null) {
          return onGetDeviceList!(deviceListCalls);
        }
        return deviceReply.future;
      case 'GetExternalTools':
      case 'SyncExternalTools':
        return {
          'version': 1,
          'config_path': '/tmp/external_tools.json',
          'tools': <Map<String, dynamic>>[],
        };
      case 'CheckUpdate':
        return {'mode': 'none', 'current': '1.15.0'};
      default:
        throw StateError('Unexpected one-shot request: $type');
    }
  }

  @override
  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    if (onCommand != null) {
      await onCommand!(type);
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  group('Windows startup and events', () {
    testWidgets(
        'Startup waits for a presented window before starting backend checks',
        (tester) async {
      final presented = Completer<void>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('top.p2premote/window'), (call) async {
        if (call.method == 'WaitForFirstFrame') await presented.future;
        return null;
      });
      final backend = EventBackend();
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pump(const Duration(seconds: 2));
      expect(backend.subscriptions, 0);
      expect(find.text('0%'), findsOneWidget);
      presented.complete();
      await tester.pumpAndSettle();
      expect(backend.subscriptions, 1);
      expect(find.text('My devices'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });
    testWidgets(
        'Fast local checks still paint each startup step before opening workspace',
        (tester) async {
      clientLocale.value = const Locale('zh', 'CN');
      final backend = EventBackend()..startupSteps = true;
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pump();
      expect(find.text('正在校验必要文件...'), findsOneWidget);
      expect(find.text('My devices'), findsNothing);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('正在检查后台服务...'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('正在连接后台事件...'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('运行环境已就绪'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('My devices'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });
    testWidgets(
        'Signed-out service does not present its idle signal channel as a network failure',
        (tester) async {
      final backend = EventBackend();
      backend.snapshot.addAll(
          {'logged_in': false, 'device_id': null, 'ws_connected': false});
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pumpAndSettle();
      expect(find.text('Email or username'), findsOneWidget);
      expect(find.text('Network disconnected. Reconnecting…'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });
    testWidgets('Local startup completes before the device HTTP request',
        (tester) async {
      final backend = EventBackend();
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pumpAndSettle();
      expect(find.text('My devices'), findsWidgets);
      expect(find.text('Preparing runtime environment'), findsNothing);
      backend.update({'ws_connected': false});
      await tester.pumpAndSettle();
      expect(find.text('Network disconnected. Reconnecting…'), findsOneWidget);
      backend.deviceReply.complete([
        {'device_id': 1, 'device_name': 'My PC', 'status': 'online'}
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Network disconnected. Reconnecting…'), findsOneWidget);
      expect(find.text('My PC'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });

    testWidgets(
        'Service loss keeps the workspace and recovery clears the banner',
        (tester) async {
      final backend = EventBackend();
      backend.deviceReply.complete([
        {'device_id': 1, 'device_name': 'My PC', 'status': 'online'}
      ]);
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pumpAndSettle();
      backend.connection(false);
      await tester.pumpAndSettle();
      expect(find.text('Background service disconnected. Reconnecting…'),
          findsOneWidget);
      expect(find.text('My PC'), findsWidgets);
      backend.connection(true);
      backend.update({'service_session_id': 'second'});
      await tester.pumpAndSettle();
      expect(find.text('Background service disconnected. Reconnecting…'),
          findsNothing);
      expect(find.text('My PC'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });

    testWidgets('Startup failure can start a fresh event subscription',
        (tester) async {
      final backend = EventBackend()..failStartup = true;
      backend.deviceReply.complete([]);
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pumpAndSettle();
      expect(find.text('Service unavailable'), findsOneWidget);
      backend.failStartup = false;
      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(backend.subscriptions, 2);
      expect(find.text('My devices'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });

    testWidgets(
        'Windows event session expiry clears remembered savedIdentifier and reloads login state',
        (tester) async {
      final backend = EventBackend()
        ..rememberMe = true
        ..savedIdentifier = 'alice@example.com';
      backend.deviceReply.complete([
        {'device_id': 1, 'device_name': 'My PC', 'status': 'online'}
      ]);
      await tester.pumpWidget(ClientApp(bridge: backend));
      await tester.pumpAndSettle();
      expect(find.text('My PC'), findsWidgets);
      final queriesBeforeExpiry = backend.savedLoginQueries;

      // 服务端撤销已保存凭证并通过 Windows 事件先推送 logged_in=false。
      backend.savedIdentifier = null;
      backend.update({
        'logged_in': false,
        'device_id': null,
        'last_error': 'session expired',
      });
      await tester.pumpAndSettle();

      expect(find.text('Email or username'), findsOneWidget);
      expect(find.text('●●●●●●●●●●●●'), findsNothing);
      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields.first.controller?.text, isEmpty);
      expect(backend.savedLoginQueries, greaterThan(queriesBeforeExpiry));
      expect(find.textContaining('Session expired'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      unawaited(backend.events.close());
    });
  }, skip: !ClientPlatform.isWindows);

  testWidgets(
      'Browser event session expiry clears remembered savedIdentifier and reloads login state',
      (tester) async {
    final backend = EventBackend()
      ..rememberMe = true
      ..savedIdentifier = 'alice@example.com';
    backend.deviceReply.complete([
      {'device_id': 1, 'device_name': 'My PC', 'status': 'online'}
    ]);
    await tester
        .pumpWidget(ClientApp(bridge: backend, browserEventsOverride: true));
    await tester.pumpAndSettle();
    expect(find.text('My PC'), findsWidgets);
    final queriesBeforeExpiry = backend.savedLoginQueries;

    // 服务端撤销已保存凭证并通过浏览器事件先推送 logged_in=false。
    backend.savedIdentifier = null;
    backend.update({
      'logged_in': false,
      'device_id': null,
      'last_error': 'session expired',
    });
    await tester.pumpAndSettle();

    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('●●●●●●●●●●●●'), findsNothing);
    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.first.controller?.text, isEmpty);
    expect(backend.savedLoginQueries, greaterThan(queriesBeforeExpiry));
    expect(find.textContaining('Session expired'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    unawaited(backend.events.close());
  });

  testWidgets(
      'Browser refresh discards late GetDeviceList response after SSE logout push',
      (tester) async {
    final staleDevices = Completer<List<Map<String, dynamic>>>();
    final backend = EventBackend()
      ..onGetDeviceList = (callIndex) {
        if (callIndex == 1) return staleDevices.future;
        return Future.value([]);
      };
    await tester
        .pumpWidget(ClientApp(bridge: backend, browserEventsOverride: true));
    await tester.pump();
    await tester.pump();
    expect(backend.deviceListCalls, 1);

    // 刷新在途等待 GetDeviceList 期间收到 SSE 退出推送。
    backend.update({
      'logged_in': false,
      'device_id': null,
      'last_error': 'session expired',
    });
    await tester.pumpAndSettle();
    expect(find.text('Email or username'), findsOneWidget);

    // 旧 GetDeviceList 晚到：不得恢复已登录页面或旧设备列表。
    staleDevices.complete([
      {'device_id': 1, 'device_name': 'Stale PC', 'status': 'online'}
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('My devices'), findsNothing);
    expect(find.text('Stale PC'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    unawaited(backend.events.close());
  });

  testWidgets(
      'Non-Windows manual logout discards in-flight GetDeviceList response without restoring workspace',
      (tester) async {
    final secondRefreshDevices = Completer<List<Map<String, dynamic>>>();
    final backend = EventBackend();
    backend.onGetDeviceList = (callIndex) {
      if (callIndex == 1) {
        return Future.value([
          {'device_id': 1, 'device_name': 'Initial PC', 'status': 'online'}
        ]);
      }
      return secondRefreshDevices.future;
    };
    backend.onCommand = (type) async {
      if (type == 'Logout') {
        backend.snapshot['logged_in'] = false;
        backend.snapshot['device_id'] = null;
      }
    };

    await tester
        .pumpWidget(ClientApp(bridge: backend, browserEventsOverride: true));
    await tester.pumpAndSettle();
    expect(find.text('Initial PC'), findsWidgets);

    // 触发 3 秒定时刷新，使第 2 次 refresh 停留在等待 GetDeviceList。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(backend.deviceListCalls, 2);

    // 在途刷新尚未返回时用户主动退出登录（不依赖 SSE 推送）。
    await tester.tap(find.byTooltip('User'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(find.text('Email or username'), findsOneWidget);

    // 旧 GetDeviceList 晚到：不得回写已登录状态或旧设备列表。
    secondRefreshDevices.complete([
      {'device_id': 2, 'device_name': 'Stale PC', 'status': 'online'}
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('My devices'), findsNothing);
    expect(find.text('Stale PC'), findsNothing);
    expect(find.text('Initial PC'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    unawaited(backend.events.close());
  });

  testWidgets(
      'Browser SSE status push is not overwritten by an older in-flight refresh',
      (tester) async {
    final staleDevices = Completer<List<Map<String, dynamic>>>();
    final backend = EventBackend()
      ..onGetDeviceList = (callIndex) {
        if (callIndex == 1) return staleDevices.future;
        return Future.value([
          {'device_id': 1, 'device_name': 'Fresh PC', 'status': 'online'}
        ]);
      };

    await tester
        .pumpWidget(ClientApp(bridge: backend, browserEventsOverride: true));
    await tester.pump();
    await tester.pump();
    expect(backend.deviceListCalls, 1);

    // 首次 refresh 已拿到旧 Status(ws_connected=true) 并停留在 GetDeviceList，期间 SSE 推送断网态。
    backend.update({'ws_connected': false});
    await tester.pumpAndSettle();
    expect(find.text('Network disconnected. Reconnecting…'), findsOneWidget);

    // 旧 GetDeviceList 晚到：旧 Status(ws_connected=true) 不得覆盖更新的推送，且补刷加载最新设备。
    staleDevices.complete([
      {'device_id': 9, 'device_name': 'Stale PC', 'status': 'online'}
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Network disconnected. Reconnecting…'), findsOneWidget);
    expect(find.text('Fresh PC'), findsWidgets);
    expect(find.text('Stale PC'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    unawaited(backend.events.close());
  });
}
