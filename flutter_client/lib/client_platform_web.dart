// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'dart:async';

/// Browser capabilities are independent of the server's operating system.
class ClientPlatform {
  static const isWindows = false;
  static const isMacOS = false;
  static const isLinux = false;
  static const isAndroid = false;
  static const isIOS = false;
  static const Map<String, String> environment = {};
}

Future<void> openClientUrl(String url) async {
  html.window.open(url, '_blank');
}

Timer? _titleReset;
void flashClientTitle() {
  _titleReset?.cancel();
  html.document.title = '● p2pRemote';
  _titleReset = Timer(
      const Duration(seconds: 5), () => html.document.title = 'p2pRemote');
}
