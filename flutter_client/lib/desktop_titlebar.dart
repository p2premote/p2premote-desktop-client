import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_style.dart';
import 'localization.dart';

const desktopWindow = MethodChannel('top.p2premote/window');

class DesktopResizeFrame extends StatelessWidget {
  const DesktopResizeFrame(
      {super.key, required this.child, required this.maximized});
  final Widget child;
  final bool maximized;
  Widget edge(int direction, MouseCursor cursor,
          {double? left,
          double? top,
          double? right,
          double? bottom,
          double? width,
          double? height}) =>
      Positioned(
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          width: width,
          height: height,
          child: MouseRegion(
              cursor: cursor,
              child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) {
                    if (event.buttons == 1) {
                      desktopWindow.invokeMethod<void>('BeginResize', {
                        'direction': direction,
                        'x': event.position.dx,
                        'y': event.position.dy
                      });
                    }
                  },
                  onPointerMove: (event) {
                    if (event.buttons == 1) {
                      desktopWindow.invokeMethod<void>('UpdateResize');
                    }
                  },
                  onPointerUp: (_) =>
                      desktopWindow.invokeMethod<void>('EndResize'),
                  onPointerCancel: (_) =>
                      desktopWindow.invokeMethod<void>('EndResize'),
                  child: const SizedBox.expand())));
  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        child,
        if (ClientPlatform.isWindows && !maximized) ...[
          edge(1, SystemMouseCursors.resizeLeftRight,
              left: 0, top: 8, bottom: 8, width: 6),
          edge(2, SystemMouseCursors.resizeLeftRight,
              right: 0, top: 8, bottom: 8, width: 6),
          edge(3, SystemMouseCursors.resizeUpDown,
              top: 0, left: 8, right: 8, height: 6),
          edge(6, SystemMouseCursors.resizeUpDown,
              bottom: 0, left: 8, right: 8, height: 6),
          edge(4, SystemMouseCursors.resizeUpLeftDownRight,
              left: 0, top: 0, width: 8, height: 8),
          edge(5, SystemMouseCursors.resizeUpRightDownLeft,
              right: 0, top: 0, width: 8, height: 8),
          edge(7, SystemMouseCursors.resizeUpRightDownLeft,
              left: 0, bottom: 0, width: 8, height: 8),
          edge(8, SystemMouseCursors.resizeUpLeftDownRight,
              right: 0, bottom: 0, width: 8, height: 8),
        ],
      ]);
}

class DesktopTitlebar extends StatelessWidget implements PreferredSizeWidget {
  const DesktopTitlebar(
      {super.key,
      required this.maximized,
      required this.onSettings,
      required this.onHelp,
      required this.onLogout,
      this.user,
      this.connectionStatusLabel,
      this.onError});
  final bool maximized;
  final VoidCallback onSettings, onHelp, onLogout;
  final Map? user;
  final String? connectionStatusLabel;
  final ValueChanged<String>? onError;
  @override
  Size get preferredSize => const Size.fromHeight(48);

  Future<void> windowAction(String action) async {
    try {
      await desktopWindow.invokeMethod<void>(action);
    } on PlatformException catch (error) {
      onError?.call(error.message ?? error.code);
    }
  }

  @override
  Widget build(BuildContext context) => Container(
      height: 48,
      decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          border: Border(
              bottom: BorderSide(color: FluentPalette.of(context).stroke))),
      child: Row(children: [
        Expanded(
            child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: ClientPlatform.isWindows
                    ? (_) => windowAction('BeginMove')
                    : null,
                onDoubleTap: ClientPlatform.isWindows
                    ? () => windowAction('ToggleMaximize')
                    : null,
                child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      const ClientLogo(size: 24),
                      const SizedBox(width: 6),
                      Text('p2pRemote', style: desktopHeadingStyle(context, 14)),
                      if (connectionStatusLabel != null) ...[
                        const SizedBox(width: 10),
                        Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                                color: FluentPalette.of(context)
                                    .warning
                                    .withOpacity(.14),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                    color: FluentPalette.of(context)
                                        .warning
                                        .withOpacity(.36))),
                            child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.circle,
                                      size: 7,
                                      color: FluentPalette.of(context).warning),
                                  const SizedBox(width: 5),
                                  Text(connectionStatusLabel!,
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          color: FluentPalette.of(context)
                                              .warning)),
                                ])),
                      ],
                    ])))),
        IconButton(
            tooltip: context.tr('使用帮助'),
            onPressed: onHelp,
            icon: const SourceIcon('QuestionFilled', size: 17),
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero),
        IconButton(
            tooltip: context.tr('设置'),
            onPressed: onSettings,
            icon: const SourceIcon('Setting', size: 17),
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero),
        if (user != null)
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: PopupMenuButton<String>(
                  popUpAnimationStyle: clientMenuMotion(context),
                  tooltip: context.tr('用户'),
                  onSelected: (_) => onLogout(),
                  itemBuilder: (_) => [
                        PopupMenuItem(
                            height: 32,
                            value: 'logout',
                            child: Text(context.tr('退出登录')))
                      ],
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const SourceIcon('User', size: 16),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 150),
                        child: Text(
                            '${user?['username'] ?? user?['email'] ?? ''}',
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 6),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                            color: FluentPalette.of(context).accentLight,
                            borderRadius: BorderRadius.circular(999)),
                        child: Text(
                            context.tr(user?['member_level'] == 'pro'
                                ? 'Pro'
                                : user?['is_pro'] == true
                                    ? 'Pro 试用'
                                    : 'Free'),
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).colorScheme.primary))),
                    const SizedBox(width: 4),
                    const Icon(Icons.keyboard_arrow_down, size: 14)
                  ]))),
        if (ClientPlatform.isWindows) ...[
          _WindowButton(
              label: context.tr('最小化窗口'),
              glyph: '−',
              onTap: () => windowAction('Minimize')),
          _WindowButton(
              label: context.tr(maximized ? '还原窗口' : '最大化窗口'),
              glyph: maximized ? '❐' : '□',
              onTap: () => windowAction('ToggleMaximize')),
          _WindowButton(
              label: context.tr('关闭窗口'),
              glyph: '×',
              close: true,
              onTap: () => windowAction('Close')),
        ] else
          const SizedBox(width: 16),
      ]));
}

class _WindowButton extends StatelessWidget {
  const _WindowButton(
      {required this.label,
      required this.glyph,
      required this.onTap,
      this.close = false});
  final String label, glyph;
  final VoidCallback onTap;
  final bool close;
  @override
  Widget build(BuildContext context) => Tooltip(
      message: label,
      child: SizedBox(
          width: 46,
          height: 48,
          child: TextButton(
              onPressed: onTap,
              style: ButtonStyle(
                  padding: MaterialStateProperty.all(EdgeInsets.zero),
                  shape:
                      MaterialStateProperty.all(const RoundedRectangleBorder()),
                  foregroundColor: MaterialStateProperty.resolveWith((states) =>
                      close &&
                              (states.contains(MaterialState.hovered) ||
                                  states.contains(MaterialState.pressed))
                          ? FluentPalette.of(context).onDanger
                          : Theme.of(context).colorScheme.onSurface),
                  overlayColor:
                      MaterialStateProperty.resolveWith((states) => close
                          ? states.contains(MaterialState.pressed)
                              ? const Color(0xffb12419)
                              : FluentPalette.of(context).danger
                          : states.contains(MaterialState.pressed)
                              ? FluentPalette.of(context).pressed
                              : FluentPalette.of(context).hover)),
              child: Builder(
                  builder: (context) => CustomPaint(
                      size: const Size(12, 12),
                      painter: _CaptionGlyph(
                          glyph,
                          DefaultTextStyle.of(context).style.color ??
                              Colors.black))))));
}

class _CaptionGlyph extends CustomPainter {
  const _CaptionGlyph(this.glyph, this.color);
  final String glyph;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    if (glyph == '−') {
      canvas.drawLine(const Offset(1, 6.5), const Offset(11, 6.5), pen);
    } else if (glyph == '×') {
      canvas.drawLine(const Offset(1, 1), const Offset(11, 11), pen);
      canvas.drawLine(const Offset(11, 1), const Offset(1, 11), pen);
    } else if (glyph == '❐') {
      canvas.drawRect(const Rect.fromLTWH(1.5, 3.5, 7, 7), pen);
      canvas.drawPath(
          Path()
            ..moveTo(3.5, 3.5)
            ..lineTo(3.5, 1.5)
            ..lineTo(10.5, 1.5)
            ..lineTo(10.5, 8.5)
            ..lineTo(8.5, 8.5),
          pen);
    } else {
      canvas.drawRect(const Rect.fromLTWH(1.5, 1.5, 9, 9), pen);
    }
  }

  @override
  bool shouldRepaint(_CaptionGlyph oldDelegate) =>
      glyph != oldDelegate.glyph || color != oldDelegate.color;
}
