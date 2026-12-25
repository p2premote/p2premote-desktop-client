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
  });
}
