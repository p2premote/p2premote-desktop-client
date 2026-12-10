// Browser and macOS WKWebView transport, selected through client_bridge.dart.
// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'client_exception.dart';
import 'client_platform_web.dart';
import 'native_web_envelope.dart';
import 'web_api.dart';

class ClientBridge {
  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    if (ClientPlatform.isNativeWebHost) {
      final request =
          jsonEncode({'t': type, if (content != null) 'c': content});
      final raw = await invokeNativeWebHost('command', request);
      return decodeNativeWebCommandResponse(raw);
    }
    if (type == 'ExportLogs') {
      downloadWebLogs();
      return {
        't': 'CommandResponse',
        'c': {'ok': true}
      };
    }
    if (type == 'ParseInviteInfo') {
      final result =
          await webRequest('/api/invoke/parse_invite_info', content ?? {});
      return {
        't': 'CommandResponse',
        'c': {'ok': true, 'data': result['value']}
      };
    }
    if (type == 'SetAutoStart') {
      final result =
          await webRequest('/api/invoke/set_auto_start', content ?? {});
      return {
        't': 'CommandResponse',
        'c': {'ok': true, 'data': result['value']}
      };
    }
    final result = await webRequest('/api/invoke/flutter_command', {
      't': type,
      if (content != null) 'c': content,
    });
    final response = Map<String, dynamic>.from(result['value'] as Map);
    final body = response['c'];
    if (response['t'] == 'CommandResponse' &&
        body is Map &&
        body['ok'] != true) {
      throw ClientException('${body['message'] ?? '操作失败'}');
    }
    return response;
  }

  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    final response = await command(type, content);
    final body = response['c'];
    return response['t'] == 'CommandResponse' && body is Map
        ? body['data'] ?? body['status']
        : body;
  }

  Stream<Map<String, dynamic>> watchChanges() {
    if (ClientPlatform.isNativeWebHost) {
      return const Stream.empty();
    }
    html.WebSocket? socket;
    Timer? retry;
    StreamSubscription? messages, close, errors;
    bool cancelled = false;
    late StreamController<Map<String, dynamic>> controller;
    void connect() {
      if (cancelled || webAuthenticationRequired.value) return;
      final uri = Uri(
          scheme: Uri.base.scheme == 'https' ? 'wss' : 'ws',
          host: Uri.base.host,
          port: Uri.base.port,
          path: '/api/events');
      socket = html.WebSocket(uri.toString());
      final revision = webSessionRevision;
      messages = socket!.onMessage.listen((event) {
        final message = jsonDecode(event.data as String) as Map;
        if (message['event'] == 'service-status-changed') {
          controller.add({'kind': 'status', 'data': message['payload']});
        }
      });
      errors = socket!.onError.listen((_) {});
      close = socket!.onClose.listen((event) {
        if (event.code == 4001) {
          if (revision == webSessionRevision) requireWebAuthentication();
        } else if (!cancelled) {
          controller.add({'kind': 'disconnected'});
          retry = Timer(const Duration(seconds: 2), connect);
        }
      });
    }

    controller = StreamController(
        onListen: connect,
        onCancel: () async {
          cancelled = true;
          retry?.cancel();
          await messages?.cancel();
          await close?.cancel();
          await errors?.cancel();
          socket?.close();
        });
    return controller.stream;
  }
}
