import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/assistance_form.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/localization.dart';
import 'widget_backend.dart';

const local = <String, dynamic>{
  'device_id': 1,
  'device_name': 'Local',
  'device_type': 'Windows',
  'status': 'online',
  'connect_code': 'LOCAL',
};
const peer = <String, dynamic>{
  'device_id': 2,
  'device_name': 'Peer',
  'device_type': 'Windows',
  'status': 'online',
};

class DesktopAssistanceBackend extends WidgetBackend {
  String? stopped;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async =>
      switch (type) {
        'GetDeviceList' => [local],
        'ParseInviteInfo' => {
            'deviceCode': 'PEER',
            'temporaryPassword': '123456'
          },
        _ => throw StateError(type),
      };
  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    if (type == 'StopActiveTunnelJob' || type == 'StopActiveTunnel') {
      expect(content?['peer_device_id'], 2);
      stopped = type;
    }
    return {
      'c': {
        'ok': true,
        'data': {'device': peer}
      }
    };
  }
}

void main() {
  String tr(String text) => english[text] ?? text;
  Future<void> render(
      WidgetTester tester, DesktopAssistanceBackend backend, Map? job) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light),
        home: Scaffold(
            body: AssistanceForm(
          key: const ValueKey('assistance'),
          bridge: backend,
          embedded: true,
          devices: const [local],
          status: {
            'logged_in': true,
            'device_id': 1,
            'invite_temporary_password': '654321',
            'active_tunnel_jobs': [if (job != null) job]
          },
        ))));
    await tester.pumpAndSettle();
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).last, 'invite');
    await tester.tap(find.text(tr('建立远程连接')));
    await tester.pumpAndSettle();
  }

  void expectEditable(WidgetTester tester, bool editable) {
    expect(tester.widget<TextField>(find.byType(TextField).last).enabled,
        editable);
    final button = find.widgetWithText(FilledButton, tr('建立远程连接'));
    expect(tester.widget<FilledButton>(button).onPressed != null, editable);
  }

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('Assistance keeps action tiles disabled until job succeeds',
      (tester) async {
    final backend = DesktopAssistanceBackend();
    await render(tester, backend, null);
    expect(find.text(tr('复制连接地址')), findsNothing);
    await connect(tester);
    final copy = find.ancestor(
        of: find.text(tr('复制连接地址')), matching: find.byType(OutlinedButton));
    expect(tester.widget<OutlinedButton>(copy).onPressed, isNull);
    expect(find.text(tr('取消建立')), findsNothing);
    await render(tester, backend, {
      'peer_device_id': 2,
      'state': 'waiting',
      'attempt': 1,
      'max_attempts': 3
    });
    expect(find.text(tr('取消建立')), findsOneWidget);
    expectEditable(tester, false);
    expect(tester.widget<OutlinedButton>(copy).onPressed, isNull);
    await tester.tap(find.text(tr('取消建立')));
    await tester.pumpAndSettle();
    expect(backend.stopped, 'StopActiveTunnelJob');
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
      'Successful assistance copies exact service address without a session',
      (tester) async {
    final backend = DesktopAssistanceBackend();
    String? clipboard;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String;
      }
      return null;
    });
    await render(tester, backend, null);
    await connect(tester);
    await render(tester, backend, {
      'peer_device_id': 2,
      'state': 'succeeded',
      'result': {'remote_address': '10.42.0.2:5901', 'remote_protocol': 'vnc'}
    });
    expect(find.text('10.42.0.2:5901'), findsOneWidget);
    expect(
        find.text(tr('该 VNC 地址可用于 macOS“屏幕共享”或其他 VNC 客户端。')), findsOneWidget);
    await tester.tap(find.text(tr('复制连接地址')));
    await tester.pumpAndSettle();
    expect(clipboard, '10.42.0.2:5901');
    await tester.tap(find.text(tr('断开隧道')));
    await tester.pumpAndSettle();
    expect(backend.stopped, 'StopActiveTunnel');
    expectEditable(tester, true);
    expect(find.text(tr('断开隧道')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
      'Success without an address keeps disconnect enabled and explains result',
      (tester) async {
    final backend = DesktopAssistanceBackend();
    await render(tester, backend, null);
    await connect(tester);
    await render(tester, backend, {'peer_device_id': 2, 'state': 'succeeded'});
    expectEditable(tester, false);
    final copy = find.ancestor(
        of: find.text(tr('复制连接地址')), matching: find.byType(OutlinedButton));
    final disconnect = find.ancestor(
        of: find.text(tr('断开隧道')), matching: find.byType(OutlinedButton));
    expect(tester.widget<OutlinedButton>(copy).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(disconnect).onPressed, isNotNull);
    expect(find.text(tr('隧道已建立，但暂未返回连接地址。')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('Assistance hides attempt prefix while checking signaling connection',
      (tester) async {
    final backend = DesktopAssistanceBackend();
    await render(tester, backend, null);
    await connect(tester);
    await render(tester, backend, {
      'peer_device_id': 2,
      'state': 'running',
      'attempt': 0,
      'max_attempts': 30,
      'message': 'Checking signaling connection',
    });
    expect(find.text('Checking signaling connection'), findsOneWidget);
    expectEditable(tester, false);
    expect(find.textContaining('0/30'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets('Editing a failed invitation removes the previous retry action',
      (tester) async {
    final backend = DesktopAssistanceBackend();
    await render(tester, backend, null);
    await connect(tester);
    await render(tester, backend, {
      'peer_device_id': 2,
      'state': 'failed',
      'tcp_retry_recommended': true,
    });
    expectEditable(tester, true);
    final retry = find.text(tr('关闭 TCP 优先并重试'));
    expect(retry, findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'another invite');
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.text('Peer'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
}
