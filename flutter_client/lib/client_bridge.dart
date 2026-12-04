import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:ffi/ffi.dart';

class ClientException implements Exception {
  ClientException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ClientBridge {
  Stream<Map<String, dynamic>> watchChanges() => Platform.isWindows
      ? _windowsEvents()
      : const EventChannel('top.p2premote/events')
          .receiveBroadcastStream()
          .map((event) => jsonDecode(event as String) as Map<String, dynamic>);
  static const _channel = MethodChannel('top.p2premote/client');

  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    final request = jsonEncode({'t': type, if (content != null) 'c': content});
    final String response;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        response = await _channel.invokeMethod<String>('command', request) ??
            (throw ClientException('客户端后台没有返回结果'));
      } on PlatformException catch (error) {
        throw ClientException(error.message ?? '客户端操作失败');
      }
    } else {
      response = await Isolate.run(() => _desktopCommand(request));
    }
    final envelope = jsonDecode(response) as Map<String, dynamic>;
    final body = envelope['c'];
    if (envelope['t'] == 'CommandResponse' &&
        body is Map &&
        body['ok'] != true) {
      throw ClientException(body['message']?.toString() ?? '操作失败');
    }
    return envelope;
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
      final envelope =
          jsonDecode(output.toDartString()) as Map<String, dynamic>;
      if (envelope.containsKey('error')) {
        throw ClientException(envelope['error'] as String);
      }
      return envelope['response'] as String;
    } finally {
      release(output);
    }
  } finally {
    malloc.free(input);
  }
}
