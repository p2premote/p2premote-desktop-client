import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/ui_preferences.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.platformDispatcher.views.first.physicalSize = const Size(1000, 700);
    binding.platformDispatcher.views.first.devicePixelRatio = 1;
    clientThemeMode.value = ThemeMode.system;
    sidebarCollapsed.value = false;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('top.p2premote/window'), (call) async {
      if (call.method == 'GetUiPreferences') {
        return {'theme': 'system', 'collapsed': false};
      }
      if (call.method == 'GetVersion') return '1.14.1';
      return null;
    });
  });
  await testMain();
}
