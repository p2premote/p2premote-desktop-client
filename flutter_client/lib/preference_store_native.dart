import 'dart:io';
import 'package:flutter/services.dart';

const _window = MethodChannel('top.p2premote/window');
Future<Map<String, dynamic>?> readUiPreferences() async => Platform.isWindows
    ? _window.invokeMapMethod<String, dynamic>('GetUiPreferences')
    : null;
Future<void> writeUiPreferences(Map<String, dynamic> preferences) async {
  if (Platform.isWindows) {
    await _window.invokeMethod<void>('SetUiPreferences', preferences);
  }
}
