import 'dart:convert';

import 'client_exception.dart';

/// 解析原生桌面宿主（例如 macOS WKWebView 回退容器）注入的运行信息。
class NativeWebHostInfo {
  const NativeWebHostInfo({
    required this.platform,
    this.version,
    this.homeDir,
  });

  final String platform;
  final String? version;
  final String? homeDir;

  bool get isMacOS => platform == 'macos';

  Map<String, String> get environment =>
      homeDir == null || homeDir!.isEmpty ? const {} : {'HOME': homeDir!};

  static NativeWebHostInfo? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final platform = raw['platform']?.toString().trim().toLowerCase() ?? '';
    if (platform.isEmpty) return null;
    final versionText = raw['version']?.toString().trim();
    final homeText = raw['homeDir']?.toString().trim();
    return NativeWebHostInfo(
      platform: platform,
      version: versionText == null || versionText.isEmpty ? null : versionText,
      homeDir: homeText == null || homeText.isEmpty ? null : homeText,
    );
  }
}

/// 解包 `p2premote_command` 返回的 C ABI JSON 外层信封及内层命令响应，
/// 保持与桌面 FFI (`client_bridge_native.dart`) 一致的错误处理语义。
Map<String, dynamic> decodeNativeWebCommandResponse(String raw) {
  final Object? outerDecoded;
  try {
    outerDecoded = jsonDecode(raw);
  } catch (_) {
    throw ClientException('原生命令返回格式无效');
  }
  if (outerDecoded is! Map) {
    throw ClientException('原生命令返回格式无效');
  }
  if (outerDecoded.containsKey('error') && outerDecoded['error'] != null) {
    throw ClientException(outerDecoded['error'].toString());
  }
  final responseText = outerDecoded['response'];
  if (responseText is! String) {
    throw ClientException('客户端后台没有返回结果');
  }
  final Object? innerDecoded;
  try {
    innerDecoded = jsonDecode(responseText);
  } catch (_) {
    throw ClientException('客户端响应解析失败');
  }
  if (innerDecoded is! Map) {
    throw ClientException('客户端响应解析失败');
  }
  final envelope = Map<String, dynamic>.from(innerDecoded);
  final body = envelope['c'];
  if (envelope['t'] == 'CommandResponse' &&
      body is Map &&
      body['ok'] != true) {
    throw ClientException(body['message']?.toString() ?? '操作失败');
  }
  return envelope;
}
