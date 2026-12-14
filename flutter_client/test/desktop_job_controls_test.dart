import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class JobBackend extends WidgetBackend {
  String state = 'running';
  String message = 'Establishing peer connection';
  final commands = <String>[];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': true,
          'device_id': 1,
          'locale': 'en',
          'active_tunnel_jobs': [
            {
              'peer_device_id': 2,
              'peer_device_uuid': 'test-peer',
              'state': state,
              'message': message,
            }
          ],
        };
      case 'GetDeviceList':
        return [];
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    if (type == 'RegisterDevice') {
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    commands.add(type);
    expect(content!['peer_device_id'], 2);
    if (type == 'StopActiveTunnelJob') {
      state = 'cancelled';
      message = 'Cancelled by user';
    } else if (type == 'StartActiveTunnelJob') {
      expect(content['peer_device_uuid'], 'test-peer');
      state = 'running';
      message = 'Establishing peer connection';
    } else {
      throw StateError(type);
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

class SessionBackend extends JobBackend {
  bool desktopAvailable = false;
  String network = 'udp4';
  double? loss;
  double? retransmit;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'GetDeviceList') {
      return [
        {
          'device_id': 2,
          'device_uuid': 'test-peer',
          'device_name': 'Linux peer',
          'device_type': 'linux-gui',
          'status': 'online',
          'capabilities': desktopAvailable ? ['rustdesk_tiny'] : [],
          'remote_access': {
            'enabled': desktopAvailable,
            'protocol': 'rdp',
            'port': 3389,
          },
        }
      ];
    }
    final result = await super.value(type, content);
    if (type == 'Status') {
      result['active_tunnel_jobs'] = [];
      result['wgvpn_sessions'] = [
        {
          'peer_device_id': 2,
          'is_active': true,
          'health_state': 'connected',
          'latency_ms': 1,
          'network': network,
          'rx_packet_loss_percent': loss,
          'tx_retransmit_percent': retransmit,
          'peer_virtual_ip': '100.99.71.2',
        }
      ];
    }
    return result;
  }
}

void main() {
  testWidgets('Device details distinguish UDP loss and TCP retransmissions',
      (tester) async {
    final backend = SessionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.text('Packet loss：—'), findsOneWidget);
    for (final network in ['udp4', 'udp6', 'tcp4', 'tcp6']) {
      backend.network = network;
      backend.loss = 2.34;
      backend.retransmit = 0.125;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Packet loss：2.3%'),
          network.startsWith('udp') ? findsOneWidget : findsNothing);
      expect(find.text('Upload retransmission rate：0.13%'),
          network.startsWith('tcp') ? findsOneWidget : findsNothing);
    }
    backend.retransmit = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('Upload retransmission rate'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Remote desktop actions follow the peer advertised capabilities',
      (tester) async {
    final backend = SessionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    final desktop =
        find.widgetWithText(OutlinedButton, 'Connect p2pRemote desktop');
    expect(tester.widget<OutlinedButton>(desktop).onPressed, isNotNull);
    await tester.tap(desktop);
    await tester.pumpAndSettle();
    expect(
        find.textContaining('p2pRemote Remote Desktop'),
        findsOneWidget);
    backend.desktopAvailable = true;
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Connect Remote Desktop'),
        Platform.isWindows ? findsOneWidget : findsNothing);
    expect(tester.widget<OutlinedButton>(desktop).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cancellation becomes a retry action after the task stops',
      (tester) async {
    final backend = JobBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(backend.commands, ['StopActiveTunnelJob']);
    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(backend.commands, ['StopActiveTunnelJob', 'StartActiveTunnelJob']);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Failed task retains its backend reason and offers retry',
      (tester) async {
    final backend = JobBackend()
      ..state = 'failed'
      ..message = 'Peer is offline';
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection failed'), findsOneWidget);
    expect(find.textContaining('Peer is offline'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    backend.state = 'succeeded';
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
