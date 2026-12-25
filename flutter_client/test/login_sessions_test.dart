import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'parity_forms_settings_test.dart' show SettingsBackend;
import 'package:p2premote_client/client_exception.dart';
import 'package:p2premote_client/desktop_titlebar.dart';
import 'package:p2premote_client/login_sessions.dart';
import 'package:p2premote_client/settings_form.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

bool _isValidRevokeTarget(String id) {
  if (id == 'current' || id == 'others') return true;
  if (id.startsWith('device:')) {
    final raw = id.substring('device:'.length);
    return RegExp(r'^[1-9]\d*$').hasMatch(raw);
  }
  return RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
      .hasMatch(id);
}

class SessionBridge extends SettingsBackend {
  final sessions = <Map<String, dynamic>>[
    {
      'id': 'device:101',
      'name': 'Current PC',
      'current': true,
      'created_at': '2026-12-17T05:00:00Z',
    },
    {
      'id': 'device:123',
      'name': 'Office Laptop',
      'current': false,
      'created_at': '2026-12-17T05:00:00Z',
    },
    {
      'id': '550e8400-e29b-41d4-a716-446655440000',
      'name': 'Work Phone',
      'current': false,
      'created_at': '2026-12-17T05:00:00Z',
    },
  ];
  final List<String> revokedIds = [];
  int getCalls = 0;
  bool failNextGetAfterRevoke = false;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'GetLoginSessions') {
      getCalls++;
      if (failNextGetAfterRevoke) {
        failNextGetAfterRevoke = false;
        throw ClientException('temporary network error', code: 'NETWORK_TIMEOUT');
      }
      return sessions.toList();
    }
    if (type != 'RevokeLoginSession') return super.value(type, content);
    final id = content!['id'] as String;
    if (!_isValidRevokeTarget(id)) {
      throw ClientException('invalid device session target: $id');
    }
    revokedIds.add(id);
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
    expect(bridge.revokedIds, isEmpty);

    await tester.tap(find.text('退出登录').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('Office Laptop'), findsNothing);
    expect(find.text('Work Phone'), findsOneWidget);
    expect(bridge.revokedIds, ['device:123']);

    await tester.tap(find.text('退出其他所有设备'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(bridge.sessions.single['id'], 'device:101');
    expect(bridge.revokedIds, ['device:123', 'others']);
    expect(find.text('退出登录'), findsNothing);
  });

  testWidgets(
      'PR guardrail #3: revoke succeeds when list refresh fails and retry only refreshes',
      (tester) async {
    final bridge = SessionBridge();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh')],
      home: Scaffold(body: LoginSessions(bridge: bridge)),
    ));
    await tester.pumpAndSettle();
    expect(bridge.getCalls, 1);

    bridge.failNextGetAfterRevoke = true;
    await tester.tap(find.text('退出登录').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();

    // 吊销已提交成功，仅列表刷新失败：不误报退出失败，也不清空当前会话。
    expect(bridge.revokedIds, ['device:123']);
    expect(find.text('已退出登录，但设备列表刷新失败'), findsOneWidget);
    expect(find.text('重试刷新'), findsOneWidget);
    expect(find.text('Current PC'), findsOneWidget);
    expect(find.text('Office Laptop'), findsNothing);

    // 点击重试刷新只调用只读 GetLoginSessions，不再重复提交 RevokeLoginSession。
    final getCallsBeforeRetry = bridge.getCalls;
    await tester.tap(find.text('重试刷新'));
    await tester.pumpAndSettle();
    expect(bridge.getCalls, getCallsBeforeRetry + 1);
    expect(bridge.revokedIds, ['device:123']);
    expect(find.text('已退出登录，但设备列表刷新失败'), findsNothing);
    expect(find.text('Current PC'), findsOneWidget);
    expect(find.text('Work Phone'), findsOneWidget);
  });

  testWidgets('normal refresh failure preserves loaded rows and retries read-only',
      (tester) async {
    final bridge = SessionBridge();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh')],
      home: Scaffold(body: LoginSessions(bridge: bridge)),
    ));
    await tester.pumpAndSettle();
    expect(bridge.getCalls, 1);

    bridge.failNextGetAfterRevoke = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();

    expect(find.text('刷新登录设备列表失败，请重试'), findsOneWidget);
    expect(find.text('Current PC'), findsOneWidget);
    expect(find.text('Office Laptop'), findsOneWidget);

    await tester.tap(find.text('重试刷新'));
    await tester.pumpAndSettle();
    expect(bridge.getCalls, 3);
    expect(bridge.revokedIds, isEmpty);
    expect(find.text('刷新登录设备列表失败，请重试'), findsNothing);
  });
}
