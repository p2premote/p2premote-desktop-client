import 'dart:io';

class ClientPlatform {
  static bool get isWindows => Platform.isWindows;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isLinux => Platform.isLinux;
  static bool get isAndroid => Platform.isAndroid;
  static bool get isIOS => Platform.isIOS;
  static Map<String, String> get environment => Platform.environment;
}

Future<void> openClientUrl(String url) async {
  await Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [url]);
}

void flashClientTitle() {}
