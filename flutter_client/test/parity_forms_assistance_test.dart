import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/assistance_form.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/localization.dart';
import 'widget_backend.dart';

/// Track B 远程协助对齐测试：新验证前清旧状态、
/// TCP 重试保存偏好时透传 bypass_virtual_nic。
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

class StaleAssistanceBackend extends WidgetBackend {
  int connects = 0;
  bool failSecond = true;
  Map<String, dynamic>? savedPreferences;
  Object? stoppedTunnel;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async =>
      switch (type) {
        'ParseInviteInfo' => content?['input'] == 'bad-format'
            ? null
            : {'deviceCode': 'PEER', 'temporaryPassword': '123456'},
        // InvitePanel 加载本机邀请信息时需要设备列表。
        'GetDeviceList' => [local],
        'GetConnectionPreferences' => {
            'prefer_ipv6': false,
            'prefer_tcp': true,
            'bypass_virtual_nic': true
          },
        _ => throw StateError(type),
      };
  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'StartAnonymousActiveTunnelJob':
        connects++;
        if (connects > 1 && failSecond) {
          throw ClientException('peer offline');
        }
        return {
          't': 'CommandResponse',
          'c': {
            'ok': true,
            'data': {'device': peer}
          }
        };
      case 'SaveConnectionPreferences':
        savedPreferences = Map<String, dynamic>.from(content!);
        return {'t': 'CommandResponse', 'c': {'ok': true}};
      case 'StopActiveTunnel':
        stoppedTunnel = content!['peer_device_id'];
        return {'t': 'CommandResponse', 'c': {'ok': true}};
      default:
        throw StateError(type);
    }
  }
}

void main() {
  String tr(String text) => english[text] ?? text;
  Future<void> render(
      WidgetTester tester, StaleAssistanceBackend backend, List<Map>? jobs) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light, mobile: false),
        home: Scaffold(
            body: AssistanceForm(
          bridge: backend,
          embedded: true,
          devices: const [local],
          status: {
            'logged_in': true,
            'device_id': 1,
            'invite_temporary_password': '654321',
            'active_tunnel_jobs': jobs ?? <Map>[]
          },
        ))));
    await tester.pumpAndSettle();
  }

  Future<void> connect(WidgetTester tester, String invitation) async {
    await tester.enterText(find.byType(TextField).last, invitation);
    await tester.tap(find.text(tr('建立远程连接')));
    await tester.pumpAndSettle();
  }

  testWidgets('A new failed attempt clears the previous verified device',
      (tester) async {
    final backend = StaleAssistanceBackend();
    await render(tester, backend, null);
    // 第一次连接成功，右侧显示对端设备详情。
    await connect(tester, 'invite');
    expect(backend.connects, 1);
    expect(find.text('Peer'), findsWidgets);
    expect(find.text(tr('远程设备')), findsOneWidget);
    // 第二次连接失败：先清掉旧验证详情，右侧回落到本机设备。
    await connect(tester, 'invite-2');
    expect(backend.connects, 2);
    expect(find.text('peer offline'), findsOneWidget);
    expect(find.text('Peer'), findsNothing);
    expect(find.text(tr('远程设备')), findsNothing);
    expect(find.text('Local'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Invalid invitation format clears the previous verified device',
      (tester) async {
    final backend = StaleAssistanceBackend();
    await render(tester, backend, null);
    await connect(tester, 'invite');
    expect(find.text('Peer'), findsWidgets);
    await connect(tester, 'bad-format');
    expect(find.text('Peer'), findsNothing);
    expect(find.text(tr('邀请信息格式不正确')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TCP retry passes bypass_virtual_nic through when saving',
      (tester) async {
    final backend = StaleAssistanceBackend();
    await render(tester, backend, [
      {
        'peer_device_id': 2,
        'state': 'failed',
        'attempt': 1,
        'max_attempts': 3,
        'tcp_retry_recommended': true
      }
    ]);
    // 先建立已验证设备，右侧才会出现 TCP 重试按钮。
    await connect(tester, 'invite');
    final retry = find.text(tr('关闭 TCP 优先并重试'));
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    // 保存偏好时完整透传三项，包括 bypass_virtual_nic。
    expect(backend.savedPreferences, {
      'prefer_ipv6': false,
      'prefer_tcp': false,
      'bypass_virtual_nic': true
    });
    expect(backend.stoppedTunnel, 2);
    // 重试会重新发起一次连接（第二次失败，旧状态已清空）。
    expect(backend.connects, 2);
    expect(find.text('peer offline'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}