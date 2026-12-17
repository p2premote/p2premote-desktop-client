import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'parity_forms_settings_test.dart' show SettingsBackend;
import 'package:p2premote_client/desktop_titlebar.dart';
import 'package:p2premote_client/settings_form.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

class SessionBridge extends SettingsBackend {
  final sessions = [
    for (final id in ['self', 'laptop', 'phone'])
      {
        'id': id,
        'name': id,
        'current': id == 'self',
        'created_at': '2026-12-17T05:00:00Z'
      },
  ];

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'GetLoginSessions') return sessions.toList();
    if (type != 'RevokeLoginSession') return super.value(type, content);
    final id = content!['id'];
    sessions.removeWhere(
        (row) => id == 'others' ? row['current'] == false : row['id'] == id);
  }
}

void main() {
  testWidgets('current session stays signed in after targeted and bulk logout',
      (tester) async {
    final bridge = SessionBridge();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh')],
      home: Builder(
          builder: (context) => Scaffold(
                appBar: DesktopTitlebar(
                  maximized: false,
                  user: const {'username': 'Alice'},
                  onSettings: () => showDialog<void>(
                      context: context,
                      builder: (_) => SettingsForm(bridge: bridge, loggedIn: true)),
                  onHelp: () {},
                  onLogout: () => fail('Current login was signed out'),
                ),
              )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(find.text('登录设备管理'), findsNothing);
    await tester.tapAt(const Offset(10, 300));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登录设备管理'));
    await tester.pumpAndSettle();
    expect(find.text('当前登录'), findsOneWidget);
    expect(find.text('退出登录'), findsNWidgets(2));
    await tester.tap(find.text('退出登录').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(bridge.sessions, hasLength(3));
    await tester.tap(find.text('退出登录').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('laptop'), findsNothing);
    expect(find.text('phone'), findsOneWidget);
    await tester.tap(find.text('退出其他所有设备'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(bridge.sessions.single['id'], 'self');
    expect(find.text('退出登录'), findsNothing);
  });
}
