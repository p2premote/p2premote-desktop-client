import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class DialogBackend extends WidgetBackend {
  bool connected = true, keep = true, refuseAlias = true;
  Map<String, dynamic>? disconnect;
  int aliasWrites = 0;
  final peer = <String, dynamic>{
    'device_id': 2,
    'device_uuid': 'office',
    'device_name': 'Office PC',
    'device_alias': 'Office',
    'device_type': 'win11',
    'status': 'online',
    'capabilities': ['rustdesk_tiny', 'structured_tunnel_stop_reason']
  };
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': true,
          'device_id': 1,
          'locale': 'en',
          'wgvpn_sessions': [
            if (connected)
              {
                'peer_device_id': 2,
                'is_active': true,
                'latency_ms': 12,
                'health_state': 'healthy',
                'peer_virtual_ip': '100.64.1.2'
              }
          ],
          'auto_keep_statuses': [
            {'target_device_id': 2, 'enabled': keep, 'state': 'active'}
          ]
        };
      case 'GetDeviceList':
        return [peer];
      case 'GetUserProfile':
        return {'username': 'owner', 'is_pro': true, 'member_level': 'pro'};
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
    if (type == 'UpdateDeviceAlias') {
      aliasWrites++;
      if (refuseAlias) throw ClientException('Alias save refused');
      peer['device_alias'] = content!['alias'];
    } else if (type == 'DisconnectActiveTunnel') {
      disconnect = content;
      connected = false;
      keep = content!['auto_keep_enabled'] == true;
    } else if (type != 'RegisterDevice') {
      throw StateError(type);
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  testWidgets(
      'Alias failure preserves the editable draft and an empty alias can be saved',
      (tester) async {
    final backend = DialogBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set alias'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Device alias');
    await tester.enterText(field, '');
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(backend.aliasWrites, 1);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.text('Alias save refused'), findsWidgets);
    backend.refuseAlias = false;
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(backend.peer['device_alias'], '');
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Disconnect confirmation retains the explicit automatic reconnection choice',
      (tester) async {
    final backend = DialogBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Disconnect tunnel'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect tunnel'));
    await tester.pumpAndSettle();
    expect(
        backend.disconnect, {'peer_device_id': 2, 'auto_keep_enabled': false});
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
