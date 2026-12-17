// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:html' as html;
import 'dart:js_util' as js_util;
import 'client_exception.dart';
import 'native_web_envelope.dart';

Object? _nativeHostObject() {
  if (!js_util.hasProperty(html.window, '__p2premoteNativeHost')) return null;
  return js_util.getProperty<Object?>(html.window, '__p2premoteNativeHost');
}

NativeWebHostInfo? _readNativeHostInfo() {
  final host = _nativeHostObject();
  if (host == null) return null;
  return NativeWebHostInfo.tryParse({
    'platform': js_util.getProperty<Object?>(host, 'platform'),
    'version': js_util.getProperty<Object?>(host, 'version'),
    'homeDir': js_util.getProperty<Object?>(host, 'homeDir'),
  });
}

/// 当由原生桌面 WKWebView 容器承载（如无 Metal 的 macOS 虚拟机）时，
/// 暴露宿主的平台能力；普通浏览器场景仍独立于服务端系统。
class ClientPlatform {
  static bool get isWindows => false;
  static bool get isMacOS => _readNativeHostInfo()?.isMacOS ?? false;
  static bool get isLinux => false;
  static bool get isNativeWebHost => _readNativeHostInfo() != null;
  static bool get isBrowserWeb => !isNativeWebHost;
  static String? get hostVersion => _readNativeHostInfo()?.version;
  static Map<String, String> get environment =>
      _readNativeHostInfo()?.environment ?? const {};
}

/// 调用原生 WebView 宿主注入的异步桥接接口。
Future<String> invokeNativeWebHost(String action, [String payload = '']) async {
  final host = _nativeHostObject();
  if (host == null) {
    throw ClientException('原生宿主桥接不可用');
  }
  try {
    final promise =
        js_util.callMethod<Object>(host, 'invoke', [action, payload]);
    final result = await js_util.promiseToFuture<Object?>(promise);
    return result?.toString() ?? '';
  } catch (error) {
    throw ClientException('$error');
  }
}

Future<void> openClientUrl(String url) async {
  if (ClientPlatform.isNativeWebHost) {
    await invokeNativeWebHost('openExternal', url);
    return;
  }
  html.window.open(url, '_blank');
}

Future<void> notifyClientApproval(String message) async {
  if (ClientPlatform.isNativeWebHost) {
    await invokeNativeWebHost('notifyApproval', message);
    return;
  }
  flashClientTitle();
}

Future<void> syncClientWindowLocale(String languageCode) async {
  if (ClientPlatform.isNativeWebHost) {
    await invokeNativeWebHost('setWindowLocale', languageCode);
  }
}

Future<void> quitClientInterface() async {
  if (ClientPlatform.isNativeWebHost) {
    await invokeNativeWebHost('quitInterface');
  }
}

Future<void> hideClientWindow() async {
  if (ClientPlatform.isNativeWebHost) {
    await invokeNativeWebHost('hideWindow');
  }
}

void Function() registerClientOpenApprovalsHandler(
    Future<void> Function() handler) {
  if (!ClientPlatform.isNativeWebHost) return () {};
  js_util.setProperty(html.window, '__p2premoteOnOpenApprovals',
      js_util.allowInterop(() {
    unawaited(handler());
  }));
  return () {
    js_util.setProperty(html.window, '__p2premoteOnOpenApprovals', null);
  };
}

void Function() registerClientTrayActionHandler(
    Future<void> Function(String action, bool wasHidden) handler) {
  if (!ClientPlatform.isNativeWebHost) return () {};
  js_util.setProperty(html.window, '__p2premoteOnTrayAction',
      js_util.allowInterop((Object? payload) {
    if (payload == null) return;
    final action = js_util.hasProperty(payload, 'action')
        ? js_util.getProperty<Object?>(payload, 'action')?.toString() ?? ''
        : payload.toString();
    final wasHidden = js_util.hasProperty(payload, 'was_hidden') &&
        js_util.getProperty<Object?>(payload, 'was_hidden') == true;
    unawaited(handler(action, wasHidden));
  }));
  return () {
    js_util.setProperty(html.window, '__p2premoteOnTrayAction', null);
  };
}

Timer? _titleReset;
void flashClientTitle() {
  _titleReset?.cancel();
  html.document.title = '● p2pRemote';
  _titleReset = Timer(
      const Duration(seconds: 5), () => html.document.title = 'p2pRemote');
}
