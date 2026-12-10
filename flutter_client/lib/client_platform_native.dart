import 'dart:io';
import 'package:flutter/services.dart';

const _windowChannel = MethodChannel('top.p2premote/window');

class ClientPlatform {
  static bool get isWindows => Platform.isWindows;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isLinux => Platform.isLinux;
  static bool get isAndroid => Platform.isAndroid;
  static bool get isIOS => Platform.isIOS;
  static bool get isNativeWebHost => false;
  static bool get isBrowserWeb => false;
  static String? get hostVersion => null;
  static Map<String, String> get environment => Platform.environment;
}

Future<void> openClientUrl(String url) async {
  await Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [url]);
}

Future<void> notifyClientApproval(String message) async {
  await _windowChannel.invokeMethod<bool>('NotifyApproval', message);
}

void Function() registerClientOpenApprovalsHandler(
    Future<void> Function() handler) {
  return () {};
}

void flashClientTitle() {}
