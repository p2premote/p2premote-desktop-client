import 'dart:async';
import 'package:p2premote_client/client_bridge.dart';

/// Emits snapshots from the in-memory test service, without loading native code.
abstract class WidgetBackend extends ClientBridge {
  StreamController<Map<String, dynamic>>? activeEvents;
  @override
  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    try {
      return await handleCommand(type, content);
    } finally {
      if (activeEvents?.hasListener == true) {
        activeEvents!.add({'kind': 'status', 'data': await value('Status')});
      }
    }
  }

  Future<Map<String, dynamic>> handleCommand(String type,
          [Map<String, dynamic>? content]) =>
      super.command(type, content);
  @override
  Stream<Map<String, dynamic>> watchChanges() {
    Timer? timer;
    late StreamController<Map<String, dynamic>> controller;
    controller = StreamController(onListen: () async {
      activeEvents = controller;
      controller.add({
        'kind': 'connection',
        'data': {'connected': true}
      });
      controller.add(
          {'kind': 'status', 'data': await value('Status'), 'initial': true});
      if (controller.isClosed) return;
      timer = Timer.periodic(const Duration(seconds: 1), (_) async {
        final data = await value('Status');
        if (!controller.isClosed) {
          controller.add({'kind': 'status', 'data': data});
        }
      });
    }, onCancel: () {
      timer?.cancel();
      activeEvents = null;
      controller.close();
    });
    return controller.stream;
  }
}
