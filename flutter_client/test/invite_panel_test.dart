import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/invite_panel.dart';

class InviteBackend extends WidgetBackend {
  String password = '123456';
  String code = 'ABC123';
  int passwordWrites = 0;
  int codeGenerations = 0;
  bool loggedIn = true;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': loggedIn,
          'device_id': 12,
          'invite_temporary_password': password
        };
      case 'GetDeviceList':
        return [
          {'device_id': 12, 'connect_code': code}
        ];
      case 'GenerateConnectCode':
        codeGenerations++;
        return {'connect_code': 'NEW123'};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    if (type != 'SetDevicePassword') throw StateError(type);
    passwordWrites++;
    expect(content!['device_id'], 12);
    password = content['password'] as String;
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  for (final language in ['zh', 'en']) {
    testWidgets('Copied $language invitation uses the native client format',
        (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      await tester.pumpWidget(MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: InvitePanel(bridge: InviteBackend()))));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byTooltip(language == 'zh' ? '复制设备代码' : 'Copy device code'));
      await tester.pump();
      expect(copied, 'ABC123');
      await tester.tap(find
          .byTooltip(language == 'zh' ? '复制临时密码' : 'Copy temporary password'));
      await tester.pump();
      expect(copied, '123456');
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(
          copied,
          language == 'zh'
              ? '✦ P2P Remote｜远程协助邀请\n\n设备代码: ABC123\n临时密码: 123456\n\n操作指引:\n1. 打开 P2P Remote，进入「远程协助」\n2. 粘贴本邀请信息，点击「建立远程连接」\n\n⚠ 临时密码仅可使用一次，请勿转发给无关人员。'
              : '✦ P2P Remote | Remote Assistance Invitation\n\nDevice code: ABC123\nTemporary password: 123456\n\nHow to connect:\n1. Open P2P Remote and go to Remote Assistance.\n2. Paste this invitation, then select Establish remote connection.\n\n⚠ This temporary password works once. Do not share it with anyone else.');
      await tester.pumpWidget(const SizedBox());
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  Future<void> open(WidgetTester tester, InviteBackend backend) async {
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: InvitePanel(bridge: backend))));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'Existing invitation survives opening and password consumption updates the display',
      (tester) async {
    final backend = InviteBackend();
    await open(tester, backend);
    expect(find.text('ABC123'), findsOneWidget);
    expect(find.text('123456'), findsOneWidget);
    expect(backend.passwordWrites, 0);
    expect(backend.codeGenerations, 0);
    backend.password = '654321';
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('654321'), findsOneWidget);
    expect(find.text('123456'), findsNothing);
    expect(backend.passwordWrites, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('First invitation creates a code and saves a six-digit password',
      (tester) async {
    final backend = InviteBackend()
      ..code = ''
      ..password = '';
    await open(tester, backend);
    expect(find.text('NEW123'), findsOneWidget);
    expect(backend.password, matches(RegExp(r'^\d{6}$')));
    expect(backend.passwordWrites, 1);
    expect(backend.codeGenerations, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Signing out removes invitation credentials and disables sharing',
      (tester) async {
    final backend = InviteBackend();
    await open(tester, backend);
    backend.loggedIn = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('ABC123'), findsNothing);
    expect(find.text('123456'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
