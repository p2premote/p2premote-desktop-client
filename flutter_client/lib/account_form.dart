import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';

class AccountForm extends StatefulWidget {
  const AccountForm(
      {super.key,
      required this.reset,
      required this.bridge,
      this.embedded = false,
      this.onBack});
  final bool reset, embedded;
  final ClientBridge bridge;
  final VoidCallback? onBack;
  @override
  State<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<AccountForm> {
  final form = GlobalKey<FormState>();
  final username = TextEditingController(),
      email = TextEditingController(),
      password = TextEditingController(),
      confirmPassword = TextEditingController(),
      verificationCode = TextEditingController(),
      inviteCode = TextEditingController(),
      captcha = TextEditingController();
  // 发送验证码与提交注册/重置使用各自独立的 loading 状态，
  // 避免共用单一 busy 导致两个按钮状态混淆（对齐主线 Register.vue 的 sendingCode/loading）。
  bool submitting = false,
      sendingCode = false,
      showPassword = false,
      showConfirmation = false;
  bool get busy => submitting || sendingCode;
  String? message;
  bool messageError = false;
  int seconds = 0;
  Timer? timer;
  late String captchaText = newCaptcha();
  String newCaptcha() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789';
    final random = Random();
    return List.generate(4, (_) => chars[random.nextInt(chars.length)]).join();
  }

  @override
  void dispose() {
    timer?.cancel();
    for (final field in [
      username,
      email,
      password,
      confirmPassword,
      verificationCode,
      inviteCode,
      captcha
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  void back() =>
      widget.embedded ? widget.onBack?.call() : Navigator.pop(context);
  Future<void> submit({bool sendCode = false}) async {
    if (sendCode && sendingCode) return;
    if (!sendCode && submitting) return;
    if (sendCode) {
      if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(email.text.trim())) {
        setState(() {
          message = context.tr('请输入有效邮箱');
          messageError = true;
        });
        return;
      }
    } else if (!form.currentState!.validate()) {
      return;
    }
    setState(() {
      if (sendCode) {
        sendingCode = true;
      } else {
        submitting = true;
      }
      message = null;
      messageError = false;
    });
    try {
      if (sendCode) {
        await widget.bridge.command('SendVerificationCode', {
          'email': email.text.trim(),
          'purpose': widget.reset ? 'reset_password' : 'register'
        });
      } else if (widget.reset) {
        await widget.bridge.command('ResetPasswordByEmailCode', {
          'email': email.text.trim(),
          'verification_code': verificationCode.text.trim(),
          'new_password': password.text
        });
      } else {
        await widget.bridge.command('RegisterByEmailCode', {
          'username': username.text.trim(),
          'email': email.text.trim(),
          'password': password.text,
          'verification_code': verificationCode.text.trim(),
          'invite_code': inviteCode.text.trim()
        });
      }
      if (!mounted) return;
      if (sendCode) {
        setState(() {
          message = context.tr(widget.reset
              ? '如果该邮箱已注册，验证码将发送到邮箱，请注意查收'
              : '验证码已发送，请在 5 分钟内完成注册');
          seconds = 60;
        });
        timer?.cancel();
        timer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted) return;
          setState(() => seconds--);
          if (seconds <= 0) timer?.cancel();
        });
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                context.tr(widget.reset ? '密码重置成功' : '注册成功，账号已激活，即将前往登录页面'))));
        back();
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          message = failure.toString();
          messageError = true;
          // 对齐主线 Register.vue：注册请求失败后刷新图形验证码并清空输入，
          // 防止旧验证码被反复提交。
          if (!sendCode && !widget.reset) {
            captchaText = newCaptcha();
            captcha.clear();
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          if (sendCode) {
            sendingCode = false;
          } else {
            submitting = false;
          }
        });
      }
    }
  }

  String? validate(String label, String value) {
    if (label == '邀请码（选填）') return null;
    if (value.trim().isEmpty) {
      return context.tr({
            '用户名': '请输入用户名',
            '邮箱': '请输入邮箱',
            '邮箱验证码': '请输入邮件验证码',
            '密码': '请输入密码',
            '新密码': '密码至少 6 位，且必须同时包含英文字母和数字',
            '确认密码': widget.reset ? '请再次输入新密码' : '请确认密码',
            '验证码': '请输入图片验证码'
          }[label] ??
          '${context.tr('请填写')}${context.tr(label)}');
    }
    if (label == '用户名' &&
        (value.trim().length < 3 || value.trim().length > 30)) {
      return context.tr('用户名须为 3-30 个字符');
    }
    if (label == '邮箱' && !RegExp(r'^\S+@\S+\.\S+$').hasMatch(value.trim())) {
      return context.tr('请输入有效邮箱');
    }
    if (label == '邮箱验证码' && !RegExp(r'^\d{6}$').hasMatch(value.trim())) {
      return context.tr('验证码必须为 6 位数字');
    }
    if ((label == '密码' || label == '新密码') &&
        (value.length < 6 ||
            (widget.reset &&
                (!RegExp('[A-Za-z]').hasMatch(value) ||
                    !RegExp('[0-9]').hasMatch(value))))) {
      return context.tr(widget.reset ? '密码至少 6 位，须包含字母和数字' : '密码长度不能少于 6 位');
    }
    if (label == '确认密码' && value != password.text) {
      return context.tr('两次输入的密码不一致');
    }
    if (label == '验证码' &&
        value.trim().toLowerCase() != captchaText.toLowerCase()) {
      setState(() => captchaText = newCaptcha());
      return context.tr('图片验证码错误');
    }
    return null;
  }

  Widget field(TextEditingController controller, String label,
      {bool secret = false, bool confirmation = false}) {
    final placeholder = widget.reset
        ? {
              '邮箱': '注册邮箱',
              '邮箱验证码': '6 位邮件验证码',
              '新密码': '新密码（至少 6 位）',
              '确认密码': '再次输入新密码'
            }[label] ??
            label
        : {
              '用户名': '请输入用户名（3-30 个字符）',
              '邮箱': '请输入邮箱',
              '邮箱验证码': '请输入 6 位数字验证码',
              '邀请码（选填）': '选填，填写推荐人的邀请码',
              '密码': '请输入密码（至少6位）',
              '确认密码': '请再次输入密码',
              '验证码': '请输入图片验证码'
            }[label] ??
            label;
    final fieldLabel =
        {'邮箱验证码': '邮件验证码', '邀请码（选填）': '邀请码', '验证码': '图片验证'}[label] ?? label;
    final input = TextFormField(
        controller: controller,
        enabled: !submitting && (controller != email || (!sendingCode && seconds == 0)),
        // 邮箱验证码固定为 6 位数字，限制输入长度（对齐主线 maxlength="6"）。
        inputFormatters: controller == verificationCode
            ? [LengthLimitingTextInputFormatter(6)]
            : null,
        keyboardType: controller == email
            ? TextInputType.emailAddress
            : controller == verificationCode
                ? TextInputType.number
                : null,
        obscureText:
            secret && !(confirmation ? showConfirmation : showPassword),
        decoration: InputDecoration(
            hintText: context.tr(placeholder),
            suffixIcon: secret
                ? IconButton(
                    tooltip: context.tr('显示密码'),
                    icon: Icon(
                        (confirmation ? showConfirmation : showPassword)
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 18),
                    onPressed: () => setState(() {
                          if (confirmation) {
                            showConfirmation = !showConfirmation;
                          } else {
                            showPassword = !showPassword;
                          }
                        }))
                : null),
        validator: (value) => validate(label, value ?? ''));
    if (widget.reset || !widget.embedded) return input;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
          width: 80,
          child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(context.tr(fieldLabel),
                  style: Theme.of(context).textTheme.bodyLarge))),
      Expanded(child: input)
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final fields = Form(
        key: form,
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.reset) ...[
                field(username, '用户名'),
                const SizedBox(height: 18)
              ],
              field(email, '邮箱'),
              const SizedBox(height: 18),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: field(verificationCode, '邮箱验证码')),
                const SizedBox(width: 8),
                ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxWidth: 156, minHeight: 44),
                    child: SizedBox(
                        height: 44,
                        child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12)),
                            // 发送验证码按钮只受 sendingCode 与倒计时控制，
                            // 与提交按钮的 submitting 状态相互独立。
                            onPressed: sendingCode || seconds > 0
                                ? null
                                : () => submit(sendCode: true),
                            child: sendingCode
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : Text(
                                    seconds > 0
                                        ? '${seconds}s'
                                        : context.tr('发送验证码'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis))))
              ]),
              const SizedBox(height: 18),
              if (!widget.reset) ...[
                field(inviteCode, '邀请码（选填）'),
                const SizedBox(height: 18)
              ],
              field(password, widget.reset ? '新密码' : '密码', secret: true),
              const SizedBox(height: 18),
              field(confirmPassword, '确认密码', secret: true, confirmation: true),
              const SizedBox(height: 18),
              if (!widget.reset && widget.embedded) ...[
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: field(captcha, '验证码')),
                  const SizedBox(width: 8),
                  Tooltip(
                      message: context.tr('点击刷新验证码'),
                      child: InkWell(
                          onTap: () =>
                              setState(() => captchaText = newCaptcha()),
                          child: CustomPaint(
                              size: const Size(100, 42),
                              painter: _CaptchaPainter(captchaText))))
                ]),
                const SizedBox(height: 18)
              ],
              if (message != null)
                Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(message!,
                        style: TextStyle(
                            color: messageError
                                ? Theme.of(context).colorScheme.error
                                : FluentPalette.of(context).success))),
              if (busy) const LinearProgressIndicator(),
              SizedBox(
                  height: 42,
                  child: FilledButton(
                      // 提交按钮只受 submitting 控制，发送验证码进行中不占用它。
                      onPressed: submitting ? null : submit,
                      child: Text(context.tr(widget.reset ? '重置密码' : '注册')))),
              const SizedBox(height: 18),
              Align(
                  child: TextButton(
                      onPressed: busy ? null : back,
                      child: Text(context.tr(!widget.reset && widget.embedded
                          ? '已有账号？去登录'
                          : '返回登录')))),
            ]));
    if (widget.embedded) {
      return LoginFrame(
          child: Padding(
              padding: EdgeInsets.fromLTRB(
                  widget.reset ? 20 : 42, 26, widget.reset ? 20 : 42, 34),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (!widget.reset) ...[
                  const ClientLogo(size: 36),
                  const SizedBox(height: 10),
                  Text('p2pRemote', style: desktopHeadingStyle(context, 24)),
                  const SizedBox(height: 4)
                ],
                Text(context.tr(widget.reset ? '重置密码' : '创建账号'),
                    style: widget.reset
                        ? Theme.of(context).textTheme.titleLarge
                        : Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                const SizedBox(height: 28),
                fields,
              ])));
    }
    return AlertDialog(
        title: Text(context.tr(widget.reset ? '找回密码' : '注册账号')),
        content:
            SizedBox(width: 420, child: SingleChildScrollView(child: fields)));
  }
}

class _CaptchaPainter extends CustomPainter {
  _CaptchaPainter(this.text);
  final String text;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xfff0f0f0));
    final random = Random(text.codeUnits.fold<int>(0, (a, b) => a * 31 + b));
    for (var i = 0; i < 3; i++) {
      canvas.drawLine(
          Offset(random.nextDouble() * size.width,
              random.nextDouble() * size.height),
          Offset(random.nextDouble() * size.width,
              random.nextDouble() * size.height),
          Paint()..color = const Color(0x665b5b5b));
    }
    for (var i = 0; i < text.length; i++) {
      final painter = TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
              text: text[i],
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                  color: Color.fromARGB(255, 40 + random.nextInt(120),
                      40 + random.nextInt(120), 40 + random.nextInt(120)))))
        ..layout();
      painter.paint(canvas, Offset(8 + i * 22, 5 + random.nextDouble() * 5));
    }
  }

  @override
  bool shouldRepaint(_CaptchaPainter oldDelegate) => oldDelegate.text != text;
}
