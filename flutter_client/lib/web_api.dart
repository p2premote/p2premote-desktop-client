// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'package:flutter/foundation.dart';
import 'client_exception.dart';
import 'localization.dart';

final webAuthenticationRequired = ValueNotifier(false);
int webSessionRevision = 0;
String? webAccessReconnectMessage;

void requireWebAuthentication() {
  if (!webAuthenticationRequired.value) {
    webSessionRevision++;
    webAuthenticationRequired.value = true;
  }
}

void webSessionUnlocked() {
  webSessionRevision++;
  webAuthenticationRequired.value = false;
}

String webErrorMessage(String code) {
  const messages = {
    'invalid_security_code': '安全码错误',
    'temporarily_locked': '失败次数过多，请一分钟后重试',
    'invalid_current_security_code': '当前安全码错误',
    'current_security_code_required': '请输入当前安全码',
    'invalid_new_security_code': '新安全码至少需要 4 个字符，且不能为 0000',
    'security_code_unchanged': '新安全码不能与当前安全码相同',
    'first_trust_claimed': '另一台设备正在进行首次设置，请稍后重试。',
    'first_trust_claim_expired': '首次设置会话已过期，请重新提交。',
    'invalid_allowed_ip': '请输入有效的 IPv4 地址或 CIDR 网段',
    'security_code_required': '启用远程访问前必须先设置安全码',
  };
  final text = messages[code] ?? code;
  return clientLocale.value.languageCode == 'en' ? english[text] ?? text : text;
}

Future<Map<String, dynamic>> webRequest(String path,
    [Map<String, dynamic>? body]) async {
  // A response from the previous session must not lock a newly unlocked page.
  final revision = webSessionRevision;
  final request = html.HttpRequest();
  request.open(body == null ? 'GET' : 'POST', path);
  if (body != null) {
    request.setRequestHeader('Content-Type', 'application/json');
  }
  final completed = Completer<void>();
  request.onLoad.first.then((_) => completed.complete());
  request.onError.first.then((_) => completed.completeError(
      ClientException(webErrorMessage('暂时无法连接本地服务，请确认客户端服务正在运行后重试'))));
  request.send(body == null ? null : jsonEncode(body));
  await completed.future;
  if (request.status == 401 &&
      !path.startsWith('/api/web-auth/') &&
      revision == webSessionRevision) {
    requireWebAuthentication();
  }
  Map<String, dynamic> result;
  try {
    result = jsonDecode(request.responseText ?? '') as Map<String, dynamic>;
  } catch (_) {
    throw ClientException(
        '${webErrorMessage('暂时无法连接本地服务，请确认客户端服务正在运行后重试')} (${request.status})');
  }
  if (request.status! >= 400 || result['ok'] == false) {
    final error = result['error'];
    throw ClientException(webErrorMessage(error is Map
        ? '${error['code']}'
        : '${error ?? '请求失败 (${request.status})'}'));
  }
  return result;
}

void downloadWebLogs() {
  html.AnchorElement(href: '/api/web-admin/logs.zip')
    ..download = 'p2premote-logs.zip'
    ..click();
}
