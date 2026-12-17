import 'dart:io';
import 'package:flutter/services.dart';

const _windowChannel = MethodChannel('top.p2premote/window');

class ClientPlatform {
  static bool get isWindows => Platform.isWindows;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isLinux => Platform.isLinux;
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

Future<void> syncClientWindowLocale(String languageCode) async {
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) return;
  try {
    await _windowChannel.invokeMethod<void>('SetWindowLocale', languageCode);
  } on MissingPluginException {
    // Widget tests or older runners may not register this method.
  }
}

Future<void> quitClientInterface() async {
  await _windowChannel.invokeMethod<void>('QuitInterface');
}

Future<void> hideClientWindow() async {
  try {
    await _windowChannel.invokeMethod<void>('HideWindow');
  } on MissingPluginException {
    // Ignore when no native window host is attached.
  }
}

void Function() registerClientOpenApprovalsHandler(
    Future<void> Function() handler) {
  return () {};
}

void Function() registerClientTrayActionHandler(
    Future<void> Function(String action, bool wasHidden) handler) {
  return () {};
}

void flashClientTitle() {}
