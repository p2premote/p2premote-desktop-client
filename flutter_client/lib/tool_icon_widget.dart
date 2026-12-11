import 'package:flutter/material.dart';
import 'tool_icon_widget_stub.dart'
    if (dart.library.io) 'tool_icon_widget_io.dart' as impl;

/// 渲染外置远程控制工具图标（支持内置预设、本地 PNG/JPG/ICO 与 SVG，Web 端安全回退）。
Widget buildToolIcon(
  BuildContext context,
  Map? icon, {
  double size = 24,
  Color? color,
}) =>
    impl.buildToolIconImpl(context, icon, size: size, color: color);

/// 预设图标列表（设置页图标选择器使用）。
const toolPresetIcons = <String, String>{
  'rustdesk-tiny': 'p2pRemote 桌面',
  'desktop': '远程桌面',
  'vnc': 'VNC 远程控制',
  'moonlight': '串流 / Moonlight',
  'terminal': 'SSH / 终端',
  'browser': '浏览器 / Web',
  'app': '通用应用',
};
