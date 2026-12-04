import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/assistance_form.dart';
import 'widget_backend.dart';

class AssistanceBackend extends WidgetBackend {
  bool valid = true;
  Map<String, dynamic>? connection;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'Status') return {'logged_in': false};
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
    expect(type, 'StartAnonymousActiveTunnelJob');
    connection = content;
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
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
}
