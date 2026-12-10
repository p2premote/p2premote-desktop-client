import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class ApprovalBackend extends WidgetBackend {
  String attempt = 'request-1';
  bool hasApproval = true;
  final List<String> commands = [];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': true,
          'device_id': 1,
          'locale': 'en',
          'pending_inbound_approvals': hasApproval
              ? [
                  {
                    'attempt_id': attempt,
                    'source_username': 'Remote user',
                    'source_device_name': 'Remote device',
                    'expires_at':
                        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30,
                  }
                ]
              : [],
          'active_tunnel_jobs': [
            for (var id = 2; id < 22; id++)
              {
                'peer_device_id': id,
                'state': 'running',
                'message': 'Establishing connection',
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
    commands.add(type);
    if (type == 'ApproveInboundTunnel' || type == 'RejectInboundTunnel') {
      hasApproval = false;
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    if (type != 'RegisterDevice') throw StateError(type);
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  const channel = MethodChannel('top.p2premote/window');
  final supportsNotifications =
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  final notifications = <MethodCall>[];

  setUp(() {
    notifications.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'GetUiPreferences') {
        return {'theme': 'system', 'collapsed': false};
      }
      if (call.method == 'GetVersion') return '1.14.1';
      if (call.method == 'NotifyApproval') notifications.add(call);
      return true;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('A pending approval notifies once until a new request arrives',
      (tester) async {
    final backend = ApprovalBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(notifications.map((call) => call.method), ['NotifyApproval']);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(notifications, hasLength(1));
    backend.attempt = 'request-2';
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(notifications, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  }, skip: !supportsNotifications);

  testWidgets('Opening approvals leaves assistance and dismisses a dialog',
      (tester) async {
    final backend = ApprovalBackend()..hasApproval = false;
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote assistance'));
    await tester.pumpAndSettle();
    expect(find.text('Invitation'), findsOneWidget);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    backend.hasApproval = true;
    await tester.pump(const Duration(seconds: 1));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('OpenApprovals')),
        (_) {});
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Allow connection').hitTestable(), findsOneWidget);
    expect(find.textContaining('will be rejected in'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, skip: !supportsNotifications);

  testWidgets(
      'Inbound approval status push appears above an open Settings dialog without OpenApprovals',
      (tester) async {
    final backend = ApprovalBackend()..hasApproval = false;
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    backend.hasApproval = true;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final approve = find.text('Allow connection');
    expect(approve.hitTestable(), findsOneWidget);
    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(backend.commands, contains('ApproveInboundTunnel'));
    expect(find.text('Allow connection'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  }, skip: !supportsNotifications);
}
