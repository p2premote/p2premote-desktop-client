import 'dart:convert';

/// 客户端统一异常：保留可选结构化错误码 `code`、可读 `message` 及附加元数据。
class ClientException implements Exception {
  ClientException(
    this.message, {
    this.code,
    this.retryable,
    this.details,
  });

  final String message;
  final String? code;
  final bool? retryable;
  final Object? details;

  /// 判断当前异常是否命中指定错误码（优先比对结构化 `code`，缺失时兼容旧纯文本匹配）。
  bool hasCode(String expected) {
    final normalized = expected.trim();
    if (normalized.isEmpty) return false;
    final currentCode = code?.trim() ?? '';
    if (currentCode.isNotEmpty) {
      return currentCode == normalized;
    }
    return message.contains(normalized);
  }

  /// 便捷判断任意异常对象是否匹配指定结构化错误码。
  static bool matchesCode(Object error, String expected) {
    if (error is ClientException) {
      return error.hasCode(expected);
    }
    return error.toString().contains(expected);
  }

  @override
  String toString() => message;
}

/// 解析 IPC `CommandResponse`（`ok != true`）中的结构化错误对象与可读消息。
ClientException parseCommandResponseError(
  Map body, {
  String fallbackMessage = '操作失败',
}) {
  final rawError = body['error'];
  String? code;
  bool? retryable;
  Object? details = body['data'];
  String? errorMessage;

  if (rawError is Map) {
    final rawCode = rawError['code']?.toString().trim() ?? '';
    if (rawCode.isNotEmpty) code = rawCode;
    if (rawError['retryable'] is bool) {
      retryable = rawError['retryable'] as bool;
    }
    final rawErrMsg = rawError['message']?.toString().trim() ?? '';
    if (rawErrMsg.isNotEmpty) errorMessage = rawErrMsg;
    if (rawError.containsKey('details') && rawError['details'] != null) {
      details = rawError['details'];
    }
  } else if (rawError is String && rawError.trim().isNotEmpty) {
    errorMessage = rawError.trim();
  }

  final rawBodyMsg = body['message']?.toString().trim() ?? '';
  final message = rawBodyMsg.isNotEmpty
      ? rawBodyMsg
      : (errorMessage ?? code ?? fallbackMessage);

  return ClientException(
    message,
    code: code,
    retryable: retryable,
    details: details,
  );
}

/// 解析结构化错误对象或纯文本错误（用于 Web Admin 响应与 FFI 外层错误信封）。
ClientException parseStructuredError(
  Object? rawError, {
  String fallbackMessage = '操作失败',
  String Function(String code)? translateCode,
}) {
  if (rawError is Map) {
    final rawCode = rawError['code']?.toString().trim() ?? '';
    final code = rawCode.isEmpty ? null : rawCode;
    final rawMsg = rawError['message']?.toString().trim() ?? '';
    final retryable =
        rawError['retryable'] is bool ? rawError['retryable'] as bool : null;
    final details = rawError['details'];

    String message;
    if (rawMsg.isNotEmpty) {
      final translated =
          (code != null && translateCode != null) ? translateCode(code) : null;
      if (translated != null && translated != code && rawMsg == code) {
        message = translated;
      } else {
        message = rawMsg;
      }
    } else if (code != null) {
      message = translateCode != null ? translateCode(code) : code;
    } else {
      message = fallbackMessage;
    }

    return ClientException(
      message,
      code: code,
      retryable: retryable,
      details: details,
    );
  }
  if (rawError is String) {
    final text = rawError.trim();
    if (text.isNotEmpty) {
      final translated = translateCode != null ? translateCode(text) : text;
      final isKnownCode = translated != text;
      return ClientException(
        translated,
        code: isKnownCode ? text : null,
      );
    }
  }
  return ClientException(fallbackMessage);
}

/// 解码单条 IPC `CommandResponse` JSON 字符串，失败时抛出统一 `ClientException`。
Map<String, dynamic> decodeIpcCommandResponse(
  String responseText, {
  String invalidFormatMessage = '客户端响应解析失败',
  String fallbackMessage = '操作失败',
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(responseText);
  } catch (_) {
    throw ClientException(invalidFormatMessage);
  }
  if (decoded is! Map) {
    throw ClientException(invalidFormatMessage);
  }
  final envelope = Map<String, dynamic>.from(decoded);
  final body = envelope['c'];
  if (envelope['t'] == 'CommandResponse' &&
      body is Map &&
      body['ok'] != true) {
    throw parseCommandResponseError(body, fallbackMessage: fallbackMessage);
  }
  return envelope;
}

/// 校验并解包 Web Admin HTTP JSON 响应，失败时抛出统一 `ClientException`。
Map<String, dynamic> decodeWebApiResponse(
  int statusCode,
  Map<String, dynamic> result, {
  String Function(String code)? translateCode,
}) {
  if (statusCode >= 400 || result['ok'] == false) {
    final fallback = '请求失败 ($statusCode)';
    throw parseStructuredError(
      result['error'],
      fallbackMessage: translateCode != null ? translateCode(fallback) : fallback,
      translateCode: translateCode,
    );
  }
  return result;
}
