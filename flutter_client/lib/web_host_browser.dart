import 'dart:async';
import 'package:flutter/material.dart';
import 'client_platform.dart';
import 'web_api.dart';
import 'localization.dart';
import 'client_style.dart';

class WebHost extends StatefulWidget {
  const WebHost({super.key, required this.child});
  final Widget child;
  @override
  State<WebHost> createState() => _WebHostState();
}

class _WebHostState extends State<WebHost> {
  Map<String, dynamic>? auth;
  String? error;
  bool busy = false;
  Timer? reconnect;
  final code = TextEditingController();
  final confirm = TextEditingController();
  final cidr = TextEditingController();
  @override
  void initState() {
    super.initState();
    if (ClientPlatform.isNativeWebHost) return;
    webAuthenticationRequired.addListener(expired);
    check();
  }

  Future<void> expired() async {
    if (webAuthenticationRequired.value) {
      reconnect?.cancel();
      final closing = <Future<dynamic>>[];
      Navigator.of(context).popUntil((route) {
        if (route.isFirst) return true;
        if (route is TransitionRoute<dynamic>) closing.add(route.completed);
        return false;
      });
      code.clear();
      confirm.clear();
      setState(() {
        auth = null;
        error = null;
      });
      await Future.wait(closing);
      if (mounted) await check();
    }
  }

  Future<void> check() async {
    reconnect?.cancel();
    if (webAccessReconnectMessage != null) {
      setState(() {
        auth = null;
        error = webAccessReconnectMessage;
      });
      return;
    }
    try {
      final result = await webRequest('/api/web-auth/status');
      if (result['first_trust_pending'] == true) {
        await webRequest('/api/web-auth/claim-first-trust', {});
        if (cidr.text.isEmpty) cidr.text = '${result['source_ip']}/32';
      }
      if (mounted) {
        setState(() {
          auth = result;
          error = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
      if (mounted) reconnect = Timer(const Duration(seconds: 2), check);
    }
  }

  Future<void> unlock() async {
    if (busy) return;
    final first = auth?['first_trust_pending'] == true;
    final setup = first || auth?['security_code_required'] == false;
    if (setup && code.text != confirm.text) {
      setState(() => error = context.tr('两次输入的安全码不一致'));
      return;
    }
    FocusScope.of(context).unfocus();
    if (first) {
      final accepted = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                title: Text(context.tr('确认首次访问设置')),
                content: Text(
                    '${context.tr('允许访问范围')}：${cidr.text.trim()}\n\n${context.tr('安全码保存后无法查看或恢复，请将它保存在安全的位置。')}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(context.tr('返回修改'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(context.tr('确认保存'))),
                ],
              ));
      if (accepted != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (first) {
        final result = await webRequest('/api/web-auth/complete-first-trust', {
          'new_security_code': code.text,
          'allowed_cidr': cidr.text.trim(),
        });
        if (result['source_allowed'] == false) {
          webAccessReconnectMessage = webErrorMessage(
              '当前浏览器已不在允许范围内。请从允许范围内的设备重新访问，或在服务所在机器打开 http://127.0.0.1:48083 修改设置。');
        }
      } else if (setup) {
        await webRequest('/api/web-auth/change-security-code', {
          'current_security_code': null,
          'new_security_code': code.text,
        });
      } else {
        await webRequest('/api/web-auth/unlock', {'security_code': code.text});
      }
      code.clear();
      confirm.clear();
      webSessionUnlocked();
      await check();
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    webAuthenticationRequired.removeListener(expired);
    reconnect?.cancel();
    code.dispose();
    confirm.dispose();
    cidr.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ClientPlatform.isNativeWebHost) return widget.child;
    if (auth?['authenticated'] == true &&
        auth?['security_code_required'] == true &&
        auth?['first_trust_pending'] != true &&
        !webAuthenticationRequired.value) return widget.child;
    final first = auth?['first_trust_pending'] == true;
    final setup = first || auth?['security_code_required'] == false;
    return Scaffold(
        body: Center(
            child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: SizedBox(
          width: 400,
          child: Card(
              child: Padding(
            padding: const EdgeInsets.all(32),
            child: Semantics(
                container: true,
                explicitChildNodes: true,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const ClientLogo(size: 48),
                  const SizedBox(height: 16),
                  Text('p2pRemote',
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 12),
                  Text(context.tr(setup ? '设置 Web 管理安全码' : '解锁 Web 管理界面')),
                  const SizedBox(height: 24),
                  if (auth != null) ...[
                    TextField(
                        controller: code,
                        obscureText: true,
                        onSubmitted: (_) => unlock(),
                        decoration:
                            InputDecoration(labelText: context.tr('安全码'))),
                    if (setup) ...[
                      const SizedBox(height: 12),
                      TextField(
                          controller: confirm,
                          obscureText: true,
                          decoration:
                              InputDecoration(labelText: context.tr('确认安全码'))),
                    ],
                    if (first) ...[
                      const SizedBox(height: 12),
                      TextField(
                          controller: cidr,
                          decoration: InputDecoration(
                              labelText: context.tr('允许访问的 IP / CIDR'))),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                        onPressed: busy ? null : unlock,
                        child: Text(context.tr(setup ? '保存安全码' : '解锁'))),
                  ] else if (error == null)
                    const CircularProgressIndicator(),
                  if (error != null) ...[
                    const SizedBox(height: 16),
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                    TextButton(
                        onPressed: busy ? null : check,
                        child: Text(context.tr('重试'))),
                  ],
                ])),
          ))),
    )));
  }
}

class WebAdminSettings extends StatefulWidget {
  const WebAdminSettings({super.key});
  @override
  State<WebAdminSettings> createState() => _WebAdminSettingsState();
}

class _WebAdminSettingsState extends State<WebAdminSettings> {
  final cidr = TextEditingController();
  final current = TextEditingController();
  final next = TextEditingController();
  final confirm = TextEditingController();
  bool remote = false, busy = true, requiredCode = false;
  String sourceIp = '';
  String? message;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    await action(() async {
      final settings = await webRequest('/api/web-admin/settings');
      final auth = await webRequest('/api/web-auth/status');
      remote = settings['mode'] == 'remote';
      sourceIp = '${settings['source_ip'] ?? ''}';
      cidr.text = '${settings['allowed_cidr'] ?? ''}';
      requiredCode = auth['security_code_required'] == true;
    });
  }

  Future<void> action(Future<void> Function() operation) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await operation();
    } catch (failure) {
      if (mounted) setState(() => message = '$failure');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> saveAccess() => action(() async {
        final reconnectMessage = context.tr(
            '当前浏览器已不在允许范围内。请从允许范围内的设备重新访问，或在服务所在机器打开 http://127.0.0.1:48083 修改设置。');
        bool sourceAllowed = sourceIp == '127.0.0.1' || sourceIp == '::1';
        if (remote) {
          final parts = cidr.text.trim().split('/');
          int? address(String value) {
            final octets = value.split('.').map(int.tryParse).toList();
            if (octets.length != 4 ||
                octets.any((n) => n == null || n < 0 || n > 255)) return null;
            return octets.fold<int>(0, (value, n) => (value << 8) | n!);
          }

          final network = address(parts.first);
          final prefix = parts.length == 1 ? 32 : int.tryParse(parts.last);
          if (network == null ||
              parts.length > 2 ||
              prefix == null ||
              prefix < 0 ||
              prefix > 32) {
            throw context.tr('请输入有效的 IPv4 地址或 CIDR 网段');
          }
          final source = address(sourceIp);
          final mask = prefix == 0 ? 0 : 0xffffffff << (32 - prefix);
          sourceAllowed = sourceAllowed ||
              source != null && (source & mask) == (network & mask);
        }
        if (!sourceAllowed) {
          final accepted = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                    title: Text(context.tr('当前连接将断开')),
                    content:
                        Text(context.tr('应用后当前浏览器将不再被允许访问，且无法自动撤销。确定继续吗？')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: Text(context.tr('取消'))),
                      FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: Text(context.tr('确定'))),
                    ],
                  ));
          if (accepted != true || !mounted) return;
        }
        final result = await webRequest('/api/web-admin/access', {
          'mode': remote ? 'remote' : 'local',
          'allowed_cidr': remote ? cidr.text.trim() : null,
        });
        if (result['source_allowed'] == false) {
          webAccessReconnectMessage = reconnectMessage;
          if (mounted) requireWebAuthentication();
        } else if (result['changed'] == true) {
          if (mounted) requireWebAuthentication();
        } else if (mounted) {
          setState(() => message = context.tr('访问配置未发生变化'));
        }
      });

  @override
  void dispose() {
    cidr.dispose();
    current.dispose();
    next.dispose();
    confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(context.tr('Web 管理访问'),
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Text('${context.tr('当前来源 IP')}：$sourceIp'),
        DesktopToggleRow(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('允许远程浏览器访问')),
            value: remote,
            onChanged: busy ? null : (value) => setState(() => remote = value)),
        if (remote)
          TextField(
              controller: cidr,
              decoration:
                  InputDecoration(labelText: context.tr('允许访问的 IP / CIDR'))),
        if (remote)
          Text(context.tr('远程访问使用 HTTP，仅应在可信网络或加密隧道内启用。'),
              style: Theme.of(context).textTheme.bodySmall),
        TextButton(
            onPressed: busy ? null : saveAccess,
            child: Text(context.tr('保存访问设置'))),
        const Divider(),
        if (requiredCode)
          TextField(
              controller: current,
              obscureText: true,
              decoration: InputDecoration(labelText: context.tr('当前安全码'))),
        TextField(
            controller: next,
            obscureText: true,
            decoration: InputDecoration(labelText: context.tr('新安全码'))),
        TextField(
            controller: confirm,
            obscureText: true,
            decoration: InputDecoration(labelText: context.tr('确认安全码'))),
        TextButton(
            onPressed: busy
                ? null
                : () => action(() async {
                      if (next.text != confirm.text) {
                        throw context.tr('两次输入的安全码不一致');
                      }
                      await webRequest('/api/web-auth/change-security-code', {
                        'current_security_code':
                            requiredCode ? current.text : null,
                        'new_security_code': next.text,
                      });
                      if (!mounted) return;
                      current.clear();
                      next.clear();
                      confirm.clear();
                      if (mounted) requireWebAuthentication();
                    }),
            child: Text(context.tr('修改安全码'))),
        TextButton(
            onPressed: busy || !requiredCode
                ? null
                : () => action(() async {
                      await webRequest('/api/web-auth/logout', {});
                      if (mounted) requireWebAuthentication();
                    }),
            child: Text(context.tr('锁定 Web 界面'))),
        if (message != null) Text(message!),
      ]);
}
