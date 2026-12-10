import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/account_form.dart';
import 'widget_backend.dart';

/// Track B 注册表单对齐测试：注册失败刷新图形验证码、邮箱验证码 6 位上限、
/// 发送验证码与提交注册使用独立 loading 状态。
class AccountBackend extends WidgetBackend {
  Completer<void>? registerGate, sendGate;
  bool failRegister = false;
  int sends = 0, registers = 0;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async =>
      throw StateError(type);
  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'SendVerificationCode':
        sends++;
        if (sendGate != null) await sendGate!.future;
        return {'t': 'CommandResponse', 'c': {'ok': true}};
      case 'RegisterByEmailCode':
        registers++;
        if (registerGate != null) await registerGate!.future;
        if (failRegister) throw ClientException('register rejected');
        return {'t': 'CommandResponse', 'c': {'ok': true}};
      default:
        throw StateError(type);
    }
  }
}

/// 读取图形验证码当前文本（_CaptchaPainter.text 经动态访问）。
String captchaText(WidgetTester tester) => (tester
        .widget<CustomPaint>(find.byWidgetPredicate(
            (w) => w is CustomPaint && w.size == const Size(100, 42)))
        .painter as dynamic)
    .text as String;

Future<void> fillForm(WidgetTester tester) async {
  await tester.enterText(
      find.widgetWithText(TextField, 'Enter a username (3–30 characters)'),
      'owner');
  await tester.enterText(
      find.widgetWithText(TextField, 'Enter your email address'),
      'owner@example.com');
  await tester.enterText(
      find.widgetWithText(TextField, 'Enter the 6-digit verification code'),
      '123456');
  await tester.enterText(
      find.widgetWithText(
          TextField, 'Enter a password (at least 6 characters)'),
      'abcd1234');
  await tester.enterText(
      find.widgetWithText(TextField, 'Enter the password again'), 'abcd1234');
}

Future<void> renderAccount(WidgetTester tester, AccountBackend backend) async {
  // 注册表单较高，放大测试画布确保所有按钮可点。
  await tester.binding.setSurfaceSize(const Size(1000, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
      theme: clientTheme(Brightness.light, mobile: false),
      home: Scaffold(
          body: AccountForm(reset: false, embedded: true, bridge: backend))));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'Registration failure refreshes the image captcha and clears its input',
      (tester) async {
    final backend = AccountBackend()..failRegister = true;
    await renderAccount(tester, backend);
    await fillForm(tester);
    final captchaField =
        find.widgetWithText(TextField, 'Enter the image verification code');
    final before = captchaText(tester);
    await tester.enterText(captchaField, before);
    await tester.tap(find.widgetWithText(FilledButton, 'Register'));
    await tester.pumpAndSettle();
    expect(backend.registers, 1);
    expect(find.text('register rejected'), findsOneWidget);
    // 验证码输入被清空，图形验证码已刷新（对齐主线 Register.vue）。
    expect(tester.widget<TextField>(captchaField).controller!.text, isEmpty);
    expect(captchaText(tester), isNot(before));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Email verification code input is limited to 6 characters',
      (tester) async {
    final backend = AccountBackend();
    await renderAccount(tester, backend);
    final codeField =
        find.widgetWithText(TextField, 'Enter the 6-digit verification code');
    await tester.enterText(codeField, '12345678');
    await tester.pump();
    expect(tester.widget<TextField>(codeField).controller!.text, '123456');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Pending registration disables only the submit button',
      (tester) async {
    final backend = AccountBackend();
    final registerGate = Completer<void>();
    backend.registerGate = registerGate;
    await renderAccount(tester, backend);
    await fillForm(tester);
    await tester.enterText(
        find.widgetWithText(TextField, 'Enter the image verification code'),
        captchaText(tester));
    final submit = find.widgetWithText(FilledButton, 'Register');
    await tester.tap(submit);
    await tester.pump(); // submitting=true，命令挂起中。
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    // 发送验证码按钮不受提交状态影响，两个 loading 状态相互独立。
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNotNull);
    registerGate.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(backend.registers, 1);
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Pending code sending disables only the send button',
      (tester) async {
    final backend = AccountBackend();
    final sendGate = Completer<void>();
    backend.sendGate = sendGate;
    await renderAccount(tester, backend);
    await tester.enterText(
        find.widgetWithText(TextField, 'Enter your email address'),
        'owner@example.com');
    final send = find.byType(OutlinedButton);
    await tester.tap(send);
    await tester.pump(); // sendingCode=true，命令挂起中。
    expect(tester.widget<OutlinedButton>(send).onPressed, isNull);
    // 提交按钮不受发送状态影响；并发注册失败也不得清掉正在进行中的发送 loading。
    backend.failRegister = true;
    await fillForm(tester);
    final captchaField =
        find.widgetWithText(TextField, 'Enter the image verification code');
    await tester.enterText(captchaField, captchaText(tester));
    await tester.tap(find.widgetWithText(FilledButton, 'Register'));
    await tester.pump();
    expect(backend.registers, 1);
    expect(tester.widget<OutlinedButton>(send).onPressed, isNull);
    sendGate.completeError(StateError('abandoned'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(backend.sends, 1);
    expect(find.textContaining('abandoned'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(send).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}