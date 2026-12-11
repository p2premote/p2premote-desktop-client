import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'tool_icon_widget_stub.dart';

Widget buildToolIconImpl(
  BuildContext context,
  Map? icon, {
  double size = 24,
  Color? color,
}) {
  final kind = icon?['type']?.toString() ?? 'preset';
  final value = icon?['value']?.toString() ?? 'desktop';
  if ((kind == 'file' || kind == 'auto') && value.trim().isNotEmpty) {
    final file = File(value);
    if (file.existsSync()) {
      final lower = value.toLowerCase();
      if (lower.endsWith('.svg')) {
        return SvgPicture.file(
          file,
          width: size,
          height: size,
          placeholderBuilder: (_) =>
              buildPresetToolIcon(context, 'desktop', size: size, color: color),
        );
      }
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Image.file(
          file,
          width: size,
          height: size,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) =>
              buildPresetToolIcon(context, 'desktop', size: size, color: color),
        ),
      );
    }
  }
  return buildPresetToolIcon(context, value, size: size, color: color);
}
