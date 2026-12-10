import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/localization.dart';
import 'package:p2premote_client/main.dart';

class LoginBackend extends WidgetBackend {
  bool loggedIn = false;
  bool saved = true;
  Map<String, dynamic> preferences = {'remember_me': true, 'auto_login': false};
  final List<Map<String, dynamic>> requests = [];
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {'logged_in': loggedIn, 'device_id': loggedIn ? 12 : null};
      case 'GetLoginPreferences':
        return preferences;
      case 'GetSavedLogin':
        return saved
            ? {'identifier': 'owner@example.com', 'auto_login': false}
            : null;
      case 'GetDeviceList':
        return [];
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    requests.add({'t': type, 'c': content});
    switch (type) {
      case 'Login':
      case 'ResumeSavedSession':
        loggedIn = true;
        break;
      case 'SaveLoginSettings':
        preferences = {...content!};
        break;
      case 'RegisterDevice':
        break;
      case 'Logout':
        loggedIn = false;
        saved = false;
        break;
      default:
        throw StateError(type);
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  setUp(() => clientLocale.value = const Locale('zh', 'CN'));
  testWidgets(
      'Saved session restores the account without fabricating a password',
      (tester) async {
    final backend = LoginBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.text('owner@example.com'), findsOneWidget);
    final password = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((field) => field.obscureText);
    expect(password.controller!.text, isEmpty);
    await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(backend.requests.map((request) => request['t']),
        ['ResumeSavedSession']);
    expect(backend.requests.first['c'], {'auto_login': false});
    await tester.tap(find.byTooltip('用户'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('确定要退出登录吗？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await tester.pumpAndSettle();
    expect(find.textContaining('继续使用已保存的会话'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'Password login saves session preferences without saving the password',
      (tester) async {
    final backend = LoginBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动登录'));
    await tester.pump();
    await tester.enterText(
        find.byWidgetPredicate(
            (widget) => widget is TextField && widget.obscureText),
        'test-password');
    final login = find.widgetWithText(FilledButton, '登录');
    await tester.ensureVisible(login);
    await tester.tap(login);
    await tester.pumpAndSettle();
    expect(backend.requests.map((request) => request['t']),
        ['SaveLoginSettings', 'Login', 'SaveLoginSettings', 'RegisterDevice']);
    expect(backend.requests[0]['c'], {
      'identifier': '',
      'remember_me': true,
      'auto_login': true
    });
    expect(backend.requests[2]['c'], {
      'identifier': 'owner@example.com',
      'remember_me': true,
      'auto_login': true
    });
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Automatic sign-in requires remembering the account session',
      (tester) async {
    await tester.pumpWidget(ClientApp(bridge: LoginBackend()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('记住密码'));
    await tester.pump();
    final automatic = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, '自动登录'));
    expect(automatic.value, isFalse);
    expect(automatic.onChanged, isNull);
    expect(find.textContaining('继续使用已保存的会话'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
