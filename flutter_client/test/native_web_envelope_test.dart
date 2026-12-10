import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
            .having((e) => e.message, 'message', '账号密码错误')),
      );
    });

    test('throws ClientException on malformed json or missing response', () {
      expect(() => decodeNativeWebCommandResponse('not-json'),
          throwsA(isA<ClientException>()));
      expect(() => decodeNativeWebCommandResponse(jsonEncode({})),
          throwsA(isA<ClientException>()));
    });
  });
}
