import 'package:flutter/material.dart';

Widget buildPresetToolIcon(
  BuildContext context,
  String preset, {
  double size = 24,
  Color? color,
}) {
  if (preset == 'rustdesk-tiny') {
    return Image.asset('assets/icons/rustdesk-tiny.png',
        width: size, height: size);
  }
  if (preset == 'rdp') {
    return Image.asset('assets/icons/mstsc.png', width: size, height: size);
  }
  final iconData = switch (preset) {
    'vnc' => Icons.desktop_windows_outlined,
    'moonlight' => Icons.sports_esports_outlined,
    'terminal' => Icons.terminal_outlined,
    'browser' => Icons.language_outlined,
    'app' => Icons.apps_outlined,
    _ => Icons.connected_tv_outlined,
  };
  return Icon(iconData,
      size: size, color: color ?? Theme.of(context).colorScheme.primary);
}

Widget buildToolIconImpl(
  BuildContext context,
  Map? icon, {
  double size = 24,
  Color? color,
}) {
  final value = icon?['value']?.toString() ?? 'desktop';
  return buildPresetToolIcon(context, value, size: size, color: color);
}
