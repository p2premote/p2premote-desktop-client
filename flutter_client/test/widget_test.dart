import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/main.dart';
import 'package:p2premote_client/client_platform.dart';
import 'package:p2premote_client/localization.dart';
import 'widget_backend.dart';

class SignInBackend extends WidgetBackend {
  bool unavailable = false;
  @override
  Stream<Map<String, dynamic>> watchChanges() => unavailable
      ? Stream.value({
          'kind': 'startup_error',
          'data': {'message': 'Service unavailable'}
        })
      : super.watchChanges();
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {'logged_in': false, 'locale': clientLocale.value.languageCode};
      case 'GetLoginPreferences':
        return {'remember_me': false, 'auto_login': false};
      case 'GetSavedLogin':
        return null;
      default:
        throw StateError(type);
    }
  }
}

void main() {
  setUp(() => clientLocale.value = const Locale('zh', 'CN'));
  testWidgets('English locale renders the sign-in form', (tester) async {
    clientLocale.value = const Locale('en');
    await tester.pumpWidget(ClientApp(bridge: SignInBackend()));
    await tester.pumpAndSettle();
    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Registration requires account fields before sending a request',
      (tester) async {
    await tester.pumpWidget(ClientApp(bridge: SignInBackend()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('注册账号'));
    await tester.tap(find.text('注册账号'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '注册'));
    await tester.tap(find.widgetWithText(FilledButton, '注册'));
    await tester.pump();
    expect(find.text('请输入用户名'), findsOneWidget);
    expect(find.text('请输入邮箱'), findsWidgets);
    expect(find.text('请输入邮件验证码'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Unavailable service presents the startup recovery action',
      (tester) async {
    await tester
        .pumpWidget(ClientApp(bridge: SignInBackend()..unavailable = true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Service unavailable'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重新检查'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, skip: !ClientPlatform.isWindows);
}
