import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

final clientThemeMode = ValueNotifier(ThemeMode.system);
final sidebarCollapsed = ValueNotifier(false);
const _window = MethodChannel('top.p2premote/window');

Future<void> restoreUiPreferences() async {
  if (!Platform.isWindows) return;
  final saved =
      await _window.invokeMapMethod<String, dynamic>('GetUiPreferences');
  clientThemeMode.value = switch (saved?['theme']) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system
  };
  sidebarCollapsed.value = saved?['collapsed'] == true;
}

Future<void> saveUiPreferences() async {
  if (!Platform.isWindows) return;
  await _window.invokeMethod<void>('SetUiPreferences', {
    'theme': clientThemeMode.value.name,
    'collapsed': sidebarCollapsed.value
  });
}
