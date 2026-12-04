import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/main.dart';
import 'package:flutter/widgets.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android reaches the desktop health service through VPN',
      (tester) async {
    const identifier = String.fromEnvironment('P2P_TEST_IDENTIFIER');
    const password = String.fromEnvironment('P2P_TEST_PASSWORD');
    const peerId = int.fromEnvironment('P2P_TEST_PEER_DEVICE_ID');
    expect(identifier, isNotEmpty);
    expect(password, isNotEmpty);
    expect(peerId, greaterThan(0));
    final bridge = ClientBridge();
    await tester.pumpWidget(const ClientApp());
    try {
      await bridge
          .command('Login', {'identifier': identifier, 'password': password});
      final devices = await bridge.value('GetDeviceList') as List;
      final peer =
          devices.firstWhere((device) => device['device_id'] == peerId);
      await bridge.command('StartActiveTunnelJob', {
        'peer_device_id': peerId,
        'peer_device_uuid': peer['device_uuid'],
      });
      Map? connected;
      bool started = false;
      for (var attempt = 0; attempt < 60; attempt++) {
        final status = await bridge.value('Status') as Map;
        final tunnel = status['mobile_tunnel'] as Map;
        if (tunnel['state'] != null && tunnel['state'] != 'stopped') {
          started = true;
        }
        if (tunnel['state'] == 'connected' && tunnel['health_ready'] == true) {
          connected = tunnel;
          break;
        }
        if (tunnel['state'] == 'failed' ||
            (started && tunnel['state'] == 'stopped')) {
          fail(tunnel['message']?.toString() ?? 'VPN connection failed');
        }
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      expect(connected, isNotNull, reason: 'VPN must reach connected state');
      final socket = await Socket.connect(
          connected!['peer_virtual_ip'] as String,
          connected['peer_health_port'] as int,
          timeout: const Duration(seconds: 5));
      socket.destroy();

      await tester.pumpWidget(const SizedBox());
      final retained = await bridge.value('Status') as Map;
      expect((retained['mobile_tunnel'] as Map)['health_ready'], isTrue);
      await tester.pumpWidget(const ClientApp());
      await bridge.command('RefreshTunnelStatus');
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('当前连接').evaluate().isNotEmpty ||
            find.text('Current connection').evaluate().isNotEmpty) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final activeEntry = find.text('当前连接').evaluate().isNotEmpty
          ? find.text('当前连接')
          : find.text('Current connection');
      expect(activeEntry, findsOneWidget,
          reason: 'Reopened interface must restore the running VPN session');
      await tester.tap(activeEntry);
      await tester.pump();
      expect(find.text(connected['peer_virtual_ip'] as String), findsOneWidget);

      await bridge.command('TestTunnelSpeed');
      Map? speed;
      for (var attempt = 0; attempt < 40; attempt++) {
        final status = await bridge.value('Status') as Map;
        final result = status['speed_test'] as Map;
        if (result.isNotEmpty) {
          speed = result;
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      expect(speed, isNotNull, reason: 'Speed test must return a result');
      expect(speed!['speed_success'], isTrue,
          reason: speed['message']?.toString());
      expect(speed['speed_download_mbps'], greaterThan(0));
      expect(speed['speed_upload_mbps'], greaterThan(0));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await bridge.command('DisconnectActiveTunnel');
    } finally {
      await bridge.command('DisconnectActiveTunnel');
      await bridge.command('Logout');
      await tester.pumpWidget(const SizedBox());
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}
