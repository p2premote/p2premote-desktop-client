import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge_native.dart';
import 'package:p2premote_client/client_exception.dart';
import 'package:p2premote_client/native_web_envelope.dart';

void main() {
  group('NativeWebHostInfo', () {
    test('parses macOS host metadata with version and home directory', () {
      final info = NativeWebHostInfo.tryParse({
        'platform': 'macOS',
        'version': '1.14.1',
        'homeDir': '/Users/tester',
      });
      expect(info, isNotNull);
      expect(info!.isMacOS, isTrue);
      expect(info.version, '1.14.1');
      expect(info.environment, {'HOME': '/Users/tester'});
    });

    test('returns null when host metadata is absent or incomplete', () {
      expect(NativeWebHostInfo.tryParse(null), isNull);
      expect(NativeWebHostInfo.tryParse('macos'), isNull);
      expect(NativeWebHostInfo.tryParse({'platform': ''}), isNull);
    });

    test('omits empty optional version and homeDir fields', () {
      final info = NativeWebHostInfo.tryParse({
        'platform': 'macos',
        'version': '  ',
        'homeDir': '',
      });
      expect(info, isNotNull);
      expect(info!.version, isNull);
      expect(info.environment, isEmpty);
    });
  });

  group('decodeNativeWebCommandResponse', () {
    test('unwraps successful native FFI envelope and command response', () {
      final inner = jsonEncode({
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'status': {'logged_in': true, 'device_id': 42},
        },
      });
      final raw = jsonEncode({'response': inner});
      final decoded = decodeNativeWebCommandResponse(raw);
      expect(decoded['t'], 'CommandResponse');
      expect((decoded['c'] as Map)['ok'], isTrue);
      expect(((decoded['c'] as Map)['status'] as Map)['device_id'], 42);
    });

    test('throws ClientException on native outer error', () {
      final raw = jsonEncode({'error': '无法连接后台服务'});
      expect(
        () => decodeNativeWebCommandResponse(raw),
        throwsA(isA<ClientException>()
            .having((e) => e.message, 'message', '无法连接后台服务')),
      );
    });

    test('throws ClientException when CommandResponse ok is false', () {
      final inner = jsonEncode({
        't': 'CommandResponse',
        'c': {'ok': false, 'message': '账号密码错误'},
      });
      final raw = jsonEncode({'response': inner});
      expect(
        () => decodeNativeWebCommandResponse(raw),
        throwsA(isA<ClientException>()
            .having((e) => e.message, 'message', '账号密码错误')
            .having((e) => e.code, 'code', isNull)),
      );
    });

    test('throws ClientException on malformed json or missing response', () {
      expect(() => decodeNativeWebCommandResponse('not-json'),
          throwsA(isA<ClientException>()));
      expect(() => decodeNativeWebCommandResponse(jsonEncode({})),
          throwsA(isA<ClientException>()));
    });
  });

  group('PR guardrail #2: unified ClientException across Native, WKWebView, and Browser Web',
      () {
    test('projects identical success payload across all three transport paths',
        () {
      final ipcOk = {
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'message': 'ok',
          'data': {'value': 42},
        },
      };
      final ffiEnvelope = jsonEncode({'response': jsonEncode(ipcOk)});
      final webOk = <String, dynamic>{
        'ok': true,
        'value': ipcOk,
      };

      final nativeDecoded =
          decodeNativeCommandResponse(unwrapNativeFfiEnvelope(ffiEnvelope));
      final wkDecoded = decodeNativeWebCommandResponse(ffiEnvelope);
      final webEnvelope = decodeWebApiResponse(200, webOk);
      final webInner = Map<String, dynamic>.from(webEnvelope['value'] as Map);

      expect(((nativeDecoded['c'] as Map)['data'] as Map)['value'], 42);
      expect(((wkDecoded['c'] as Map)['data'] as Map)['value'], 42);
      expect(((webInner['c'] as Map)['data'] as Map)['value'], 42);
    });

    test(
        'projects identical structured SCOPE_EXPANDED_BY_ANY ClientException across all three paths',
        () {
      const expectedMessage =
          'SCOPE_EXPANDED_BY_ANY: adding 192.168.2.50/32 expands unconfirmed forwarding Any rules';
      final details = {
        'target': '192.168.2.50/32',
        'inherited_any_rules': [
          {
            'target': 'any',
            'protocol': 'tcp',
            'port_any': false,
            'ports': [
              {'start': 22, 'end': 22}
            ],
          }
        ],
      };

      final ipcFailure = {
        't': 'CommandResponse',
        'c': {
          'ok': false,
          'message': expectedMessage,
          'error': {'code': 'SCOPE_EXPANDED_BY_ANY', 'retryable': false},
          'status': null,
          'data': details,
        },
      };
      final ffiEnvelope = jsonEncode({'response': jsonEncode(ipcFailure)});

      final webFailure = <String, dynamic>{
        'ok': false,
        'error': {
          'code': 'SCOPE_EXPANDED_BY_ANY',
          'message': expectedMessage,
          'retryable': false,
          'details': details,
        },
      };

      ClientException capture(void Function() fn) {
        try {
          fn();
        } on ClientException catch (e) {
          return e;
        }
        fail('Expected ClientException');
      }

      final nativeErr = capture(() =>
          decodeNativeCommandResponse(unwrapNativeFfiEnvelope(ffiEnvelope)));
      final wkErr = capture(() => decodeNativeWebCommandResponse(ffiEnvelope));
      final webErr = capture(() => decodeWebApiResponse(500, webFailure));

      for (final err in [nativeErr, wkErr, webErr]) {
        expect(err.code, 'SCOPE_EXPANDED_BY_ANY');
        expect(err.message, expectedMessage);
        expect(err.retryable, isFalse);
        expect(err.details, details);
        expect(err.hasCode('SCOPE_EXPANDED_BY_ANY'), isTrue);
        expect(ClientException.matchesCode(err, 'SCOPE_EXPANDED_BY_ANY'), isTrue);
      }
    });

    test(
        'projects generic COMMAND_FAILED and legacy string web auth codes consistently',
        () {
      final ipcGeneric = {
        't': 'CommandResponse',
        'c': {
          'ok': false,
          'message': 'unexpected failure',
          'error': {'code': 'COMMAND_FAILED', 'retryable': false},
        },
      };
      final ffiEnvelope = jsonEncode({'response': jsonEncode(ipcGeneric)});
      final webGeneric = <String, dynamic>{
        'ok': false,
        'error': {
          'code': 'COMMAND_FAILED',
          'message': 'unexpected failure',
          'retryable': false,
        },
      };

      final matcher = isA<ClientException>()
          .having((e) => e.code, 'code', 'COMMAND_FAILED')
          .having((e) => e.message, 'message', 'unexpected failure')
          .having((e) => e.retryable, 'retryable', isFalse);

      expect(
        () => decodeNativeCommandResponse(unwrapNativeFfiEnvelope(ffiEnvelope)),
        throwsA(matcher),
      );
      expect(() => decodeNativeWebCommandResponse(ffiEnvelope), throwsA(matcher));
      expect(() => decodeWebApiResponse(500, webGeneric), throwsA(matcher));

      // 兼容 Web 鉴权接口返回的短错误码字符串。
      expect(
        () => decodeWebApiResponse(
          401,
          {'ok': false, 'error': 'invalid_security_code'},
          translateCode: (code) =>
              code == 'invalid_security_code' ? '安全码错误' : code,
        ),
        throwsA(isA<ClientException>()
            .having((e) => e.code, 'code', 'invalid_security_code')
            .having((e) => e.message, 'message', '安全码错误')),
      );
    });

    test('treats outer envelope with explicit null error as success', () {
      final inner = jsonEncode({
        't': 'CommandResponse',
        'c': {
          'ok': true,
          'message': '',
          'data': {'value': 42},
        },
      });
      final envelope = jsonEncode({'error': null, 'response': inner});
      final decoded = decodeNativeWebCommandResponse(envelope);
      expect(decoded['t'], 'CommandResponse');
      expect(((decoded['c'] as Map)['data'] as Map)['value'], 42);
    });

    test(
        'unwrapNativeCommandEnvelope and structured error parsers preserve priority rules',
        () {
      final inner = jsonEncode({
        't': 'CommandResponse',
        'c': {'ok': true},
      });
      final envelope = jsonEncode({'response': inner});
      expect(unwrapNativeCommandEnvelope(envelope), inner);
      expect(unwrapNativeFfiEnvelope(envelope), inner);

      // parseCommandResponseError: top-level message overrides error.message; error.details overrides body.data.
      final ipcErr = parseCommandResponseError({
        'ok': false,
        'message': '顶层可读消息',
        'data': {'fallback': true},
        'error': {
          'code': 'SCOPE_EXPANDED_BY_ANY',
          'message': '内层错误消息',
          'retryable': false,
          'details': {'target': '192.168.1.10/32'},
        },
      });
      expect(ipcErr.message, '顶层可读消息');
      expect(ipcErr.code, 'SCOPE_EXPANDED_BY_ANY');
      expect(ipcErr.retryable, isFalse);
      expect(ipcErr.details, {'target': '192.168.1.10/32'});

      // When error.details is absent, falls back to body.data; when body.message is absent, uses error.message.
      final ipcFallbackErr = parseCommandResponseError({
        'ok': false,
        'data': {'from_data': 1},
        'error': {
          'code': 'RATE_LIMITED',
          'message': '请求过于频繁',
          'retryable': true,
        },
      });
      expect(ipcFallbackErr.message, '请求过于频繁');
      expect(ipcFallbackErr.code, 'RATE_LIMITED');
      expect(ipcFallbackErr.retryable, isTrue);
      expect(ipcFallbackErr.details, {'from_data': 1});

      // parseStructuredError: translates when message equals code, keeps explicit custom message otherwise.
      final translatedErr = parseStructuredError(
        {'code': 'invalid_security_code', 'message': 'invalid_security_code'},
        translateCode: (c) => c == 'invalid_security_code' ? '安全码错误' : c,
      );
      expect(translatedErr.code, 'invalid_security_code');
      expect(translatedErr.message, '安全码错误');

      final customMsgErr = parseStructuredError(
        {'code': 'invalid_security_code', 'message': '自定义提示'},
        translateCode: (c) => c == 'invalid_security_code' ? '安全码错误' : c,
      );
      expect(customMsgErr.code, 'invalid_security_code');
      expect(customMsgErr.message, '自定义提示');
    });
  });
}
