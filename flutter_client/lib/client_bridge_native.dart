import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

import 'client_exception.dart';

/// 解码原生 FFI 通道返回的内层 `CommandResponse` JSON。
Map<String, dynamic> decodeNativeCommandResponse(String response) =>
    decodeIpcCommandResponse(response);

/// 解包原生 FFI `p2premote_command` 外层信封并提取内层响应字符串。
String unwrapNativeFfiEnvelope(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    throw ClientException('原生命令返回格式无效');
  }
  if (decoded is! Map) {
    throw ClientException('原生命令返回格式无效');
  }
  if (decoded.containsKey('error') && decoded['error'] != null) {
    throw parseStructuredError(decoded['error']);
  }
  final response = decoded['response'];
  if (response is! String) {
    throw ClientException('客户端后台没有返回结果');
  }
  return response;
}

class ClientBridge {
  Stream<Map<String, dynamic>> watchChanges() =>
      Platform.isWindows ? _windowsEvents() : const Stream.empty();

  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    final request = jsonEncode({'t': type, if (content != null) 'c': content});
    final response = await Isolate.run(() => _desktopCommand(request));
    return decodeNativeCommandResponse(response);
  }

  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    final response = await command(type, content);
    final body = response['c'];
    return response['t'] == 'CommandResponse' && body is Map
        ? body['data'] ?? body['status']
        : body;
  }
}

Stream<Map<String, dynamic>> _windowsEvents() {
  final port = ReceivePort();
  final started = Completer<void>();
  Isolate? worker;
  bool nativeStarted = false;
  late StreamController<Map<String, dynamic>> controller;
  controller = StreamController<Map<String, dynamic>>(
    onListen: () async {
      port.listen((message) {
        if (message == 'started') {
          nativeStarted = true;
          if (!started.isCompleted) started.complete();
        } else if (message == null) {
          if (!started.isCompleted) started.complete();
          controller.close();
        } else {
          controller.add(jsonDecode(message as String) as Map<String, dynamic>);
        }
      });
      try {
        worker = await Isolate.spawn(_desktopEventPump, port.sendPort);
      } catch (error) {
        if (!started.isCompleted) started.complete();
        controller.add({
          'kind': 'startup_error',
          'data': {'message': '$error'}
        });
        controller.close();
      }
    },
    onCancel: () async {
      await started.future;
      if (nativeStarted) {
        await Isolate.run(() {
          final directory = File(Platform.resolvedExecutable).parent.path;
          final library =
              DynamicLibrary.open('$directory/p2premote_flutter.dll');
          library.lookupFunction<Void Function(), void Function()>(
              'p2premote_events_stop')();
        });
      }
      worker?.kill(priority: Isolate.immediate);
      port.close();
    },
  );
  return controller.stream;
}

void _desktopEventPump(SendPort port) {
  try {
    final directory = File(Platform.resolvedExecutable).parent.path;
    final library = DynamicLibrary.open('$directory/p2premote_flutter.dll');
    final start = library.lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)>('p2premote_events_start');
    final next = library.lookupFunction<Pointer<Utf8> Function(),
        Pointer<Utf8> Function()>('p2premote_events_next');
    final release = library.lookupFunction<Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)>('p2premote_free');
    final input = directory.toNativeUtf8();
    late Map result;
    try {
      final output = start(input);
      try {
        result = jsonDecode(output.toDartString()) as Map;
      } finally {
        release(output);
      }
    } finally {
      malloc.free(input);
    }
    port.send('started');
    if (result['error'] != null) throw ClientException('${result['error']}');
    while (true) {
      final output = next();
      if (output == nullptr) break;
      try {
        port.send(output.toDartString());
      } finally {
        release(output);
      }
    }
  } catch (error) {
    port.send(jsonEncode({
      'kind': 'startup_error',
      'data': {'message': '$error'}
    }));
  } finally {
    port.send(null);
  }
}

String _desktopCommand(String request) {
  final filename = Platform.isWindows
      ? 'p2premote_flutter.dll'
      : Platform.isMacOS
          ? 'libp2premote_flutter.dylib'
          : 'libp2premote_flutter.so';
  final directory = File(Platform.resolvedExecutable).parent.path;
  final library = DynamicLibrary.open('$directory/$filename');
  final invoke = library.lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>)>('p2premote_command');
  final release = library.lookupFunction<Void Function(Pointer<Utf8>),
      void Function(Pointer<Utf8>)>('p2premote_free');
  final input = request.toNativeUtf8();
  try {
    final output = invoke(input);
    try {
      return unwrapNativeFfiEnvelope(output.toDartString());
    } finally {
      release(output);
    }
  } finally {
    malloc.free(input);
  }
}
