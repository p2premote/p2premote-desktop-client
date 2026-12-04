// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:convert';
import 'dart:html' as html;
import 'localization.dart';

Future<Map<String, dynamic>?> readUiPreferences() async {
  final saved = html.window.localStorage['p2premote-ui'];
  if (saved == null) return null;
  return jsonDecode(saved) as Map<String, dynamic>;
}

Future<void> writeUiPreferences(Map<String, dynamic> preferences) async {
  html.window.localStorage['p2premote-ui'] = jsonEncode({
    ...preferences,
    'locale': clientLocale.value.languageCode,
  });
}
