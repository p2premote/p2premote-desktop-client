import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/desktop_device_panel.dart';
import 'package:p2premote_client/device_display.dart';

Widget _wrapDevicePanel({
  required Map<String, dynamic> device,
  required bool local,
  required VoidCallback onConnect,
}) =>
    MaterialApp(
      theme: clientTheme(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: DesktopDevicePanel(
            device: device,
            local: local,
            busy: false,
            pro: true,
            onConnect: onConnect,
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
      ),
    );

void main() {
  test('Empty backend alias falls back to the device name', () {
    expect(
        deviceDisplayName({
          'device_id': 49,
          'device_alias': '',
          'device_name': 'HP-OMEN',
        }),
        'HP-OMEN');
  });

  testWidgets(
      'Device panel enables tunnel button only for online remote devices and hides auto-keep for Android',
      (tester) async {
    var connectCalls = 0;
    final onlineDevice = <String, dynamic>{
      'device_id': 198,
      'device_name': 'Win-Peer',
      'device_type': 'win10',
      'status': 'online',
      'capabilities': ['structured_tunnel_stop_reason'],
    };

    // 在线远端设备：启用“建立隧道”按钮并可触发连接。
    await tester.pumpWidget(_wrapDevicePanel(
      device: onlineDevice,
      local: false,
      onConnect: () => connectCalls++,
    ));
    await tester.pumpAndSettle();
    final onlineTile = tester.widget<ActionTile>(
        find.widgetWithText(ActionTile, 'Establish tunnel'));
    expect(onlineTile.onTap, isNotNull);
    expect(find.byType(FluentSwitch), findsOneWidget);
    await tester.tap(find.widgetWithText(ActionTile, 'Establish tunnel'));
    await tester.pump();
    expect(connectCalls, 1);

    // 离线远端设备：“建立隧道”按钮禁用。
    await tester.pumpWidget(_wrapDevicePanel(
      device: {...onlineDevice, 'status': 'offline'},
      local: false,
      onConnect: () => connectCalls++,
    ));
    await tester.pumpAndSettle();
    final offlineTile = tester.widget<ActionTile>(
        find.widgetWithText(ActionTile, 'Establish tunnel'));
    expect(offlineTile.onTap, isNull);

    // 本机设备：不显示隧道连接按钮。
    await tester.pumpWidget(_wrapDevicePanel(
      device: onlineDevice,
      local: true,
      onConnect: () => connectCalls++,
    ));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ActionTile, 'Establish tunnel'), findsNothing);

    // Android 远端设备：识别为 Android 并隐藏自动保持开关。
    final androidDevice = {...onlineDevice, 'device_type': 'android'};
    expect(isAndroidDevice(androidDevice), isTrue);
    await tester.pumpWidget(_wrapDevicePanel(
      device: androidDevice,
      local: false,
      onConnect: () => connectCalls++,
    ));
    await tester.pumpAndSettle();
    expect(find.byType(FluentSwitch), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
