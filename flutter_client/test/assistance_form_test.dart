import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/assistance_form.dart';
import 'widget_backend.dart';

class AssistanceBackend extends WidgetBackend {
  bool valid = true;
  Map<String, dynamic>? connection;
  Map<String, dynamic> preferences = {
    'prefer_ipv6': true,
    'prefer_tcp': true,
    'bypass_virtual_nic': true,
  };
  final List<Map<String, dynamic>> commands = [];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'Status') {
      return {
        'logged_in': true,
        'device_id': 1,
        'invite_temporary_password': '654321',
      };
    }
    if (type == 'GetDeviceList') {
      return [
        {
          'device_id': 1,
          'device_name': 'Local-PC',
          'device_type': 'win10',
          'status': 'online',
          'connect_code': 'LOCAL1',
        }
      ];
    }
    if (type == 'GetConnectionPreferences') {
      return preferences;
    }
    if (type == 'ParseInviteInfo') {
      expect(
          content!['input'], 'Device code: ABC123\nTemporary password: 123456');
      return valid
          ? {'deviceCode': 'ABC123', 'temporaryPassword': '123456'}
          : null;
    }
    throw StateError(type);
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    commands.add({'t': type, 'c': content});
    if (type == 'StartAnonymousActiveTunnelJob') {
      connection = content;
      return {
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'data': {
            'device': {
              'device_id': 9,
              'device_name': 'Remote-PC',
              'device_type': 'win10',
              'status': 'online',
            },
          },
        }
      };
    }
    if (type == 'SaveConnectionPreferences' || type == 'StopActiveTunnel') {
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    throw StateError(type);
  }
}

void main() {
  Future<void> open(WidgetTester tester, AssistanceBackend backend) async {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': 'Device code: ABC123\nTemporary password: 123456'};
      }
      return null;
    });
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => AssistanceForm(bridge: backend)),
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('Pasted invitation fills the fields and starts assistance',
      (tester) async {
    final backend = AssistanceBackend();
    await open(tester, backend);
    await tester.tap(find.text('Paste invitation'));
    await tester.pumpAndSettle();
    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[0].controller!.text, 'ABC123');
    expect(fields[1].controller!.text, '123456');
    await tester.tap(find.byType(FilledButton).first);
    await tester.pumpAndSettle();
    expect(backend.connection,
        {'connect_code': 'ABC123', 'temporary_password': '123456'});
    expect(find.byType(AssistanceForm), findsNothing);
  });

  testWidgets('Invalid invitation stays editable without starting a connection',
      (tester) async {
    final backend = AssistanceBackend()..valid = false;
    await open(tester, backend);
    await tester.tap(find.text('Paste invitation'));
    await tester.pumpAndSettle();
    expect(find.text('Invalid invitation format'), findsOneWidget);
    expect(backend.connection, isNull);
    expect(find.byType(AssistanceForm), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Embedded assistance disables TCP preference, stops active tunnel, and reconnects',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final backend = AssistanceBackend();
    Map<String, dynamic> status = {
      'logged_in': true,
      'device_id': 1,
      'invite_temporary_password': '654321',
      'active_tunnel_jobs': <Map<String, dynamic>>[],
    };
    late StateSetter setHostState;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, setState) {
            setHostState = setState;
            return AssistanceForm(
              bridge: backend,
              embedded: true,
              status: status,
              devices: const [
                {
                  'device_id': 1,
                  'device_name': 'Local-PC',
                  'device_type': 'win10',
                  'status': 'online',
                }
              ],
            );
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField).last,
      'Device code: ABC123\nTemporary password: 123456',
    );
    await tester.tap(find.text('Establish remote connection'));
    await tester.pumpAndSettle();

    setHostState(() {
      status = {
        ...status,
        'active_tunnel_jobs': [
          {
            'peer_device_id': 9,
            'state': 'failed',
            'tcp_retry_recommended': true,
            'message': 'TCP punch failed',
          }
        ],
      };
    });
    await tester.pumpAndSettle();

    backend.commands.clear();
    await tester.tap(find.text('Disable TCP preference and retry'));
    await tester.pumpAndSettle();

    expect(
      backend.commands.map((c) => c['t']).toList(),
      [
        'SaveConnectionPreferences',
        'StopActiveTunnel',
        'StartAnonymousActiveTunnelJob',
      ],
    );
    expect(backend.commands[0]['c'], {
      'prefer_ipv6': true,
      'prefer_tcp': false,
      'bypass_virtual_nic': true,
    });
    expect(backend.commands[1]['c'], {'peer_device_id': 9});
    expect(backend.commands[2]['c'], {
      'connect_code': 'ABC123',
      'temporary_password': '123456',
    });
    await tester.pumpWidget(const SizedBox());
  });
}
