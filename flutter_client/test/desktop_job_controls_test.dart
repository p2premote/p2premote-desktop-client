import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/desktop_device_panel.dart';
import 'package:p2premote_client/desktop_tunnel_panel.dart';
import 'package:p2premote_client/localization.dart';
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

  testWidgets('Remote desktop split actions render and launch cleanly',
      (tester) async {
    final backend = SessionBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    final desktop = find.text('RustDesk');
    expect(desktop, findsOneWidget);
    expect(find.text('Remote Desktop (RDP)'),
        Platform.isWindows ? findsOneWidget : findsNothing);
    if (Platform.isWindows) {
      expect(find.text('Built-in'), findsOneWidget);
      clientLocale.value = const Locale('zh', 'CN');
      await tester.pumpAndSettle();
      expect(find.text('系统内置'), findsOneWidget);
      expect(find.text('RDP 远程桌面'), findsOneWidget);
      clientLocale.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('Built-in'), findsOneWidget);
      expect(find.text('系统内置'), findsNothing);
    }
    await tester.tap(desktop);
    await tester.pumpAndSettle();
    backend.desktopAvailable = true;
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Remote Desktop (RDP)'),
        Platform.isWindows ? findsOneWidget : findsNothing);
    expect(desktop, findsOneWidget);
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

  testWidgets('Signal probe attempt 0 omits attempt counter in device and tunnel panels',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light),
        home: Scaffold(
            body: DesktopDevicePanel(
          device: const {
            'device_id': 2,
            'device_uuid': 'test-peer',
            'device_name': 'Peer',
            'device_type': 'linux-gui',
            'status': 'online',
          },
          local: false,
          job: const {
            'peer_device_id': 2,
            'state': 'running',
            'attempt': 0,
            'max_attempts': 30,
            'message': 'Checking signaling connection',
          },
          busy: false,
          waking: false,
          pro: true,
          onRename: () {},
          onDelete: () {},
          onConnect: () {},
          onDisconnect: () {},
          onCancel: () {},
          onWake: () {},
          onRebuild: () {},
          onKeep: (_) {},
          onMembership: () {},
          onDisableTcpRetry: () {},
          onNetworkHelp: () {},
          onRdp: () {},
          onRemote: () {},
          onSpeed: () {},
          onCopy: (_) {},
        ))));
    await tester.pump();
    expect(find.text('Checking signaling connection'), findsOneWidget);
    expect(find.textContaining('0/30'), findsNothing);

    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light),
        home: Scaffold(
            body: DesktopTunnelPanel(
          status: const {
            'wgvpn_sessions': [],
            'tunnel_lifecycles': [
              {
                'peer_device_id': 2,
                'role': 'active',
                'state': 'connecting',
                'attempt': 0,
                'max_attempts': 30,
                'message': 'Checking signaling connection',
              }
            ],
          },
          devices: const [
            {
              'device_id': 2,
              'device_name': 'Peer',
              'device_type': 'linux-gui',
            }
          ],
          busy: false,
          onRefresh: () {},
          onDisconnect: (_) {},
          onRetry: (_) {},
          onCopy: (_) {},
          onCancel: (_) {},
        ))));
    await tester.pumpAndSettle();
    expect(find.text('Connecting'), findsOneWidget);
    expect(find.textContaining('0/30'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Confirming session does not style disconnect tile as primary',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: clientTheme(Brightness.light),
        home: Scaffold(
            body: DesktopDevicePanel(
          device: const {
            'device_id': 2,
            'device_uuid': 'test-peer',
            'device_name': 'Peer',
            'device_type': 'linux-gui',
            'status': 'online',
          },
          local: false,
          session: const {
            'peer_device_id': 2,
            'is_active': true,
            'health_state': 'connected',
            'latency_ms': null,
            'peer_virtual_ip': '100.99.71.2',
          },
          busy: false,
          waking: false,
          pro: true,
          onRename: () {},
          onDelete: () {},
          onConnect: () {},
          onDisconnect: () {},
          onCancel: () {},
          onWake: () {},
          onRebuild: () {},
          onKeep: (_) {},
          onMembership: () {},
          onDisableTcpRetry: () {},
          onNetworkHelp: () {},
          onRdp: () {},
          onRemote: () {},
          onSpeed: () {},
          onCopy: (_) {},
        ))));
    await tester.pumpAndSettle();
    final tile = tester.widget<ActionTile>(
        find.widgetWithText(ActionTile, 'Disconnect tunnel'));
    expect(tile.primary, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  group('DesktopDevicePanel auto-keep switch', () {
    Widget buildPanel({
      required bool pro,
      required bool enabled,
      required String role,
      required ValueChanged<bool> onKeep,
    }) =>
        MaterialApp(
          theme: clientTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: DesktopDevicePanel(
                device: const {
                  'device_id': 3,
                  'device_uuid': 'peer-3',
                  'device_name': 'Peer-3',
                  'device_type': 'linux-gui',
                  'status': 'online',
                  'capabilities': ['structured_tunnel_stop_reason'],
                },
                local: false,
                session: {
                  'peer_device_id': 3,
                  'is_active': role == 'active',
                  'health_state': 'connected',
                  'latency_ms': 12,
                  'peer_virtual_ip': '100.99.71.3',
                },
                lifecycle: {
                  'peer_device_id': 3,
                  'role': role,
                  'state': 'connected',
                },
                autoKeep: {
                  'target_device_id': 3,
                  'enabled': enabled,
                  'state': enabled ? 'active' : 'stopped',
                },
                busy: false,
                waking: false,
                pro: pro,
                onRename: () {},
                onDelete: () {},
                onConnect: () {},
                onDisconnect: () {},
                onCancel: () {},
                onWake: () {},
                onRebuild: () {},
                onKeep: onKeep,
                onMembership: () {},
                onDisableTcpRetry: () {},
                onNetworkHelp: () {},
                onRdp: () {},
                onRemote: () {},
                onSpeed: () {},
                onCopy: (_) {},
              ),
            ),
          ),
        );

    testWidgets(
        'A connected active Pro peer can enable automatic reconnection',
        (tester) async {
      final changes = <bool>[];
      await tester.pumpWidget(buildPanel(
        pro: true,
        enabled: false,
        role: 'active',
        onKeep: changes.add,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FluentSwitch));
      await tester.pumpAndSettle();
      expect(changes, [true]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('A passive connection cannot enable automatic reconnection',
        (tester) async {
      await tester.pumpWidget(buildPanel(
        pro: true,
        enabled: false,
        role: 'passive',
        onKeep: (_) {},
      ));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluentSwitch>(find.byType(FluentSwitch)).onChanged,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('An expired membership can disable an existing setting',
        (tester) async {
      final changes = <bool>[];
      await tester.pumpWidget(buildPanel(
        pro: false,
        enabled: true,
        role: 'active',
        onKeep: changes.add,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FluentSwitch));
      await tester.pumpAndSettle();
      expect(changes, [false]);

      await tester.pumpWidget(buildPanel(
        pro: false,
        enabled: false,
        role: 'active',
        onKeep: changes.add,
      ));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluentSwitch>(find.byType(FluentSwitch)).onChanged,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
}
