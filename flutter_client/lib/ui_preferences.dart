import 'package:flutter/material.dart';
import 'preference_store.dart';
import 'localization.dart';

final clientThemeMode = ValueNotifier(ThemeMode.system);
final sidebarCollapsed = ValueNotifier(false);

Future<void> restoreUiPreferences() async {
  final saved = await readUiPreferences();
  if (saved?['locale'] is String) {
    clientLocale.value = saved?['locale'] == 'en'
        ? const Locale('en')
        : const Locale('zh', 'CN');
  }
  clientThemeMode.value = switch (saved?['theme']) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system
  };
  sidebarCollapsed.value = saved?['collapsed'] == true;
}

Future<void> saveUiPreferences() async {
  await writeUiPreferences({
    'theme': clientThemeMode.value.name,
    'collapsed': sidebarCollapsed.value
  });
}
