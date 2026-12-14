import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'localization.dart';
import 'ui_preferences.dart';
import 'client_motion.dart';
import 'fluent_palette.dart';
export 'client_motion.dart';
export 'fluent_palette.dart';

const desktopAccent = Color(0xff0067c0);
const mobileAccent = Color(0xff2563eb);

TextStyle desktopHeadingStyle(BuildContext context, double size) =>
    Theme.of(context).textTheme.titleLarge!.copyWith(
        fontSize: size,
        letterSpacing:
            clientLocale.value.languageCode == 'en' ? -size * .01 : 0);

ThemeData clientTheme(Brightness brightness, {required bool mobile}) {
  final dark = brightness == Brightness.dark;
  final fluent = FluentPalette(brightness);
  final accent = mobile ? mobileAccent : fluent.accent;
  final surface = dark
      ? const Color(0xff2b2b2b)
      : mobile
          ? Colors.white
          : const Color(0xfffcfcfc);
  final border = dark
      ? mobile
          ? const Color(0xff414141)
          : fluent.stroke
      : mobile
          ? const Color(0xffe2e8f0)
          : fluent.stroke;
  final radius = BorderRadius.circular(mobile ? 16 : 8);
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: mobile ? null : desktopFontFamily,
    fontFamilyFallback: mobile ? null : desktopFontFallback,
    colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: brightness)
        .copyWith(
            primary: mobile && dark ? const Color(0xff60a5fa) : accent,
            onPrimary: mobile ? null : fluent.onAccent,
            primaryContainer: mobile ? null : fluent.accentLight,
            onPrimaryContainer: mobile ? null : fluent.accent,
            secondary: mobile ? null : fluent.accent,
            onSecondary: mobile ? null : fluent.onAccent,
            secondaryContainer: mobile ? null : fluent.accentLight,
            onSecondaryContainer: mobile ? null : fluent.accent,
            onSurface: mobile
                ? dark
                    ? const Color(0xfff2f2f2)
                    : const Color(0xff1a1a1a)
                : fluent.text,
            onSurfaceVariant: mobile
                ? dark
                    ? const Color(0xffc5c5c5)
                    : const Color(0xff5b5b5b)
                : fluent.secondary,
            surfaceVariant: mobile ? null : fluent.subtle,
            outline: mobile ? null : fluent.strokeStrong,
            outlineVariant: mobile ? null : fluent.stroke,
            error: mobile ? null : fluent.danger,
            onError: mobile ? null : fluent.onDanger,
            errorContainer:
                mobile ? null : fluent.statusBackground(fluent.danger),
            onErrorContainer: mobile ? null : fluent.danger,
            background: mobile ? null : fluent.canvas,
            onBackground: mobile ? null : fluent.text,
            surface: surface,
            surfaceTint: Colors.transparent),
    scaffoldBackgroundColor: dark
        ? const Color(0xff202020)
        : mobile
            ? const Color(0xfff4f7fb)
            : const Color(0xfff3f3f3),
    visualDensity: mobile ? VisualDensity.standard : VisualDensity.compact,
  );
  return base.copyWith(
    splashFactory: mobile ? base.splashFactory : NoSplash.splashFactory,
    hoverColor: mobile ? base.hoverColor : fluent.hover,
    highlightColor: mobile ? base.highlightColor : fluent.pressed,
    disabledColor: mobile ? base.disabledColor : fluent.disabled,
    focusColor: mobile ? base.focusColor : fluent.accentLight,
    checkboxTheme: mobile
        ? base.checkboxTheme
        : CheckboxThemeData(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
            side: BorderSide(color: fluent.controlBorder),
            checkColor: const MaterialStatePropertyAll(Colors.white),
            fillColor: MaterialStateProperty.resolveWith(
                (states) => states.contains(MaterialState.disabled)
                    ? fluent.disabledSurface
                    : states.contains(MaterialState.selected)
                        ? fluent.accent
                        : surface),
            overlayColor: MaterialStatePropertyAll(fluent.hover)),
    radioTheme: mobile
        ? base.radioTheme
        : RadioThemeData(
            fillColor: MaterialStateProperty.resolveWith(
                (states) => states.contains(MaterialState.disabled)
                    ? fluent.disabled
                    : states.contains(MaterialState.selected)
                        ? fluent.accent
                        : fluent.controlBorder)),
    progressIndicatorTheme: mobile
        ? base.progressIndicatorTheme
        : ProgressIndicatorThemeData(
            color: fluent.accent,
            linearTrackColor: fluent.stroke,
            circularTrackColor: fluent.stroke),
    snackBarTheme: mobile
        ? base.snackBarTheme
        : SnackBarThemeData(
            backgroundColor: surface,
            contentTextStyle: desktopTextTheme(fluent).bodyMedium,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: fluent.stroke))),
    scrollbarTheme: mobile
        ? base.scrollbarTheme
        : ScrollbarThemeData(
            thickness: const MaterialStatePropertyAll(4),
            radius: const Radius.circular(999),
            thumbColor: MaterialStateProperty.resolveWith((states) =>
                Colors.black.withOpacity(
                    states.contains(MaterialState.hovered) ? .4 : .22))),
    iconTheme: mobile
        ? base.iconTheme
        : IconThemeData(color: fluent.secondary, size: 20),
    textSelectionTheme: mobile
        ? base.textSelectionTheme
        : TextSelectionThemeData(
            cursorColor: fluent.accent,
            selectionColor: fluent.accentLight,
            selectionHandleColor: fluent.accent),
    popupMenuTheme: PopupMenuThemeData(
        elevation: mobile ? null : 8,
        shadowColor: mobile ? null : Colors.black.withOpacity(dark ? .42 : .14),
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(mobile ? 6 : 8),
            side: mobile ? BorderSide.none : BorderSide(color: border)),
        textStyle: TextStyle(
            fontFamily: mobile ? null : desktopFontFamily,
            fontFamilyFallback: mobile ? null : desktopFontFallback,
            fontSize: 14,
            letterSpacing: 0,
            fontWeight: FontWeight.w400,
            color: base.colorScheme.onSurface)),
    tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        textStyle: TextStyle(
            fontFamily: mobile ? null : desktopFontFamily,
            fontFamilyFallback: mobile ? null : desktopFontFallback,
            fontSize: 12,
            letterSpacing: 0,
            color: mobile ? Colors.white : base.colorScheme.onSurfaceVariant),
        decoration: mobile
            ? null
            : BoxDecoration(
                color: surface,
                border: Border.all(color: border),
                borderRadius: BorderRadius.circular(4),
                boxShadow: clientFlyoutShadow(brightness))),
    dividerColor: mobile ? base.dividerColor : fluent.divider,
    textTheme: mobile ? base.textTheme : desktopTextTheme(fluent),
    appBarTheme: AppBarTheme(
        backgroundColor: base.scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        toolbarHeight: mobile ? 64 : 52,
        titleTextStyle:
            (mobile ? base.textTheme : desktopTextTheme(fluent)).titleMedium),
    cardTheme: CardTheme(
        color: surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        margin: const EdgeInsets.only(bottom: 12),
        shape: RoundedRectangleBorder(
            borderRadius: radius, side: BorderSide(color: border))),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: mobile
            ? surface
            : MaterialStateColor.resolveWith((states) =>
                states.contains(MaterialState.disabled)
                    ? fluent.disabledSurface
                    : surface),
        hintStyle: mobile
            ? null
            : TextStyle(color: fluent.tertiary, fontSize: 14, letterSpacing: 0),
        labelStyle: mobile
            ? null
            : TextStyle(color: fluent.regular, fontSize: 14, letterSpacing: 0),
        errorStyle: mobile
            ? null
            : TextStyle(color: fluent.danger, fontSize: 12, letterSpacing: 0),
        isDense: !mobile,
        contentPadding:
            EdgeInsets.symmetric(horizontal: 14, vertical: mobile ? 17 : 10),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(mobile ? 12 : 6),
            borderSide:
                BorderSide(color: mobile ? border : fluent.strokeStrong)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(mobile ? 12 : 6),
            borderSide:
                BorderSide(color: mobile ? border : fluent.strokeStrong)),
        disabledBorder: mobile
            ? null
            : OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(color: fluent.strokeStrong)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(mobile ? 12 : 6),
            borderSide: BorderSide(color: accent, width: 2))),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
                animationDuration: Duration(milliseconds: mobile ? 200 : 120),
                minimumSize: Size(64, mobile ? 48 : 32),
                textStyle: mobile
                    ? null
                    : desktopTextTheme(fluent)
                        .labelLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(mobile ? 12 : 6)))
            .copyWith(
                foregroundColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith((states) =>
                        states.contains(MaterialState.disabled)
                            ? fluent.disabled
                            : fluent.onAccent),
                backgroundColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith(
                        (states) => states.contains(MaterialState.disabled)
                            ? fluent.disabledSurface
                            : states.contains(MaterialState.pressed)
                                ? fluent.accentPressed
                                : states.contains(MaterialState.hovered)
                                    ? fluent.accentHover
                                    : fluent.accent),
                overlayColor: mobile
                    ? null
                    : const MaterialStatePropertyAll(Colors.transparent))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
                animationDuration: Duration(milliseconds: mobile ? 200 : 120),
                minimumSize: Size(64, mobile ? 44 : 32),
                foregroundColor: mobile ? null : fluent.text,
                textStyle: mobile ? null : desktopTextTheme(fluent).labelLarge,
                side: BorderSide(color: mobile ? border : fluent.strokeStrong),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(mobile ? 12 : 6)))
            .copyWith(
                foregroundColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith((states) =>
                        states.contains(MaterialState.disabled)
                            ? fluent.disabled
                            : fluent.text),
                backgroundColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith(
                        (states) => states.contains(MaterialState.disabled)
                            ? fluent.disabledSurface
                            : states.contains(MaterialState.pressed)
                                ? fluent.pressed
                                : states.contains(MaterialState.hovered)
                                    ? fluent.hover
                                    : surface),
                side: mobile
                    ? null
                    : MaterialStatePropertyAll(
                        BorderSide(color: fluent.strokeStrong)),
                overlayColor: mobile
                    ? null
                    : const MaterialStatePropertyAll(Colors.transparent))),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
                animationDuration: Duration(milliseconds: mobile ? 200 : 120),
                textStyle: mobile ? null : desktopTextTheme(fluent).labelLarge,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6)))
            .copyWith(
                foregroundColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith((states) =>
                        states.contains(MaterialState.disabled)
                            ? fluent.disabled
                            : fluent.accent),
                overlayColor: mobile
                    ? null
                    : MaterialStateProperty.resolveWith((states) =>
                        states.contains(MaterialState.pressed)
                            ? fluent.pressed
                            : fluent.hover))),
    dialogTheme: DialogTheme(
        elevation: mobile ? null : 24,
        shadowColor: mobile ? null : Colors.black.withOpacity(dark ? .52 : .18),
        titleTextStyle: mobile
            ? null
            : TextStyle(
                fontFamily: desktopFontFamily,
                fontFamilyFallback: desktopFontFallback,
                letterSpacing: 0,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: base.colorScheme.onSurface),
        contentTextStyle: mobile ? null : desktopTextTheme(fluent).bodyMedium,
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(mobile ? 20 : 8),
            side: mobile ? BorderSide.none : BorderSide(color: border))),
    dividerTheme: DividerThemeData(
        color: mobile ? base.dividerColor : fluent.divider,
        thickness: 1,
        space: 1),
    listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: radius),
        selectedTileColor:
            mobile ? accent.withOpacity(.08) : fluent.accentLight,
        selectedColor: accent),
    navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 70,
        indicatorColor: accent.withOpacity(.10)),
  );
}

class ClientLogo extends StatelessWidget {
  const ClientLogo({super.key, this.size = 28});
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset('assets/logo.png',
      width: size, height: size, excludeFromSemantics: true);
}

class FluentSwitch extends StatefulWidget {
  const FluentSwitch({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  State<FluentSwitch> createState() => _FluentSwitchState();
}

class _FluentSwitchState extends State<FluentSwitch> {
  bool focused = false;
  void toggle() => widget.onChanged?.call(!widget.value);
  @override
  Widget build(BuildContext context) => Semantics(
      toggled: widget.value,
      enabled: widget.onChanged != null,
      child: FocusableActionDetector(
          enabled: widget.onChanged != null,
          mouseCursor: widget.onChanged == null
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          onShowFocusHighlight: (value) => setState(() => focused = value),
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent()
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
              toggle();
              return null;
            })
          },
          child: GestureDetector(
              onTap: widget.onChanged == null ? null : toggle,
              child: Opacity(
                  opacity: widget.onChanged == null ? .45 : 1,
                  child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                              color: focused
                                  ? Theme.of(context).colorScheme.primary
                                  : Colors.transparent,
                              width: 2)),
                      child: AnimatedContainer(
                        duration: clientMotionDuration(context, 300),
                        curve: Curves.ease,
                        width: 40,
                        height: 20,
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                            color: widget.value
                                ? Theme.of(context).colorScheme.primary
                                : FluentPalette.of(context).controlBorder,
                            borderRadius: BorderRadius.circular(10)),
                        child: AnimatedAlign(
                            duration: clientMotionDuration(context, 300),
                            curve: Curves.ease,
                            alignment: widget.value
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                                width: 16,
                                height: 16,
                                decoration: const BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle))),
                      ))))));
}

class DesktopToggleRow extends StatelessWidget {
  const DesktopToggleRow(
      {super.key,
      required this.title,
      this.subtitle,
      required this.value,
      required this.onChanged,
      this.contentPadding = EdgeInsets.zero});
  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry contentPadding;
  @override
  Widget build(BuildContext context) => Padding(
      padding: contentPadding,
      child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Expanded(
                child: GestureDetector(
                    onTap: onChanged == null ? null : () => onChanged!(!value),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DefaultTextStyle.merge(
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w500),
                              child: title),
                          if (subtitle != null)
                            Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: DefaultTextStyle.merge(
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant),
                                    child: subtitle!))
                        ]))),
            const SizedBox(width: 24),
            FluentSwitch(value: value, onChanged: onChanged),
          ])));
}

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.label,
      {super.key,
      this.online = false,
      this.accent = false,
      this.color,
      this.backgroundColor,
      this.borderColor,
      this.fontWeight = FontWeight.w400});
  final Color? color, backgroundColor, borderColor;
  final FontWeight fontWeight;
  final String label;
  final bool online;
  final bool accent;
  @override
  Widget build(BuildContext context) {
    final palette = FluentPalette.of(context);
    final color = this.color ??
        (accent
            ? Theme.of(context).colorScheme.primary
            : online
                ? palette.online
                : Theme.of(context).colorScheme.onSurfaceVariant);
    return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
            color: backgroundColor ??
                (online
                    ? palette.onlineBackground
                    : accent
                        ? palette.accentLight
                        : color.withOpacity(.08)),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
                color: borderColor ?? color.withOpacity(online ? .35 : .25))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style: TextStyle(
                  color: color,
                  fontSize: 12,
                  height: 1.5,
                  fontWeight: fontWeight)),
        ]));
  }
}

IconData platformIcon(Map device) {
  final type = '${device['device_type'] ?? ''}'.toLowerCase();
  if (type.contains('android')) return Icons.android;
  if (type.contains('ios') || type.contains('iphone')) {
    return Icons.phone_iphone;
  }
  if (type.contains('mac')) return Icons.laptop_mac;
  if (type.contains('linux')) return Icons.desktop_windows_outlined;
  return Icons.computer_outlined;
}

class DeviceAvatar extends StatelessWidget {
  const DeviceAvatar(this.device,
      {super.key,
      this.size = 42,
      this.plain = false,
      this.connecting = false,
      this.connected = false});
  final Map device;
  final double size;
  final bool plain, connecting, connected;
  @override
  Widget build(BuildContext context) {
    final online = device['status'] == 'online';
    final palette = FluentPalette.of(context);
    final color = connecting
        ? palette.warning
        : connected
            ? palette.success
            : online
                ? palette.online
                : palette.tertiary;
    return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
            color: plain || connected
                ? Colors.transparent
                : connecting
                    ? palette.statusBackground(palette.warning)
                    : online
                        ? palette.onlineBackground
                        : palette.hover,
            borderRadius: BorderRadius.circular(8)),
        child: Center(
            child: FluentConnectingPulse(
                enabled: connecting,
                child: SourceIcon(devicePlatform(device),
                    size: plain ? size * .875 : size * .5, color: color))));
  }
}

String devicePlatform(Map device) {
  final value =
      '${device['device_type'] ?? ''} ${device['system_version'] ?? ''}'
          .toLowerCase();
  for (final entry in {
    'android|安卓': 'android',
    r'mac\s*os|os\s*x|darwin': 'macos',
    'kylin|麒麟': 'kylin',
    'deepin|深度': 'deepin',
    r'\buos\b|统信': 'uos',
    'ubuntu': 'ubuntu'
  }.entries) {
    if (RegExp(entry.key).hasMatch(value)) return entry.value;
  }
  if (RegExp(r'windows|\bwin(?:dows)?(?:7|10|11)?\b').hasMatch(value)) {
    for (final version in ['11', '10', '7']) {
      if (RegExp('windows\\s*$version|\\bwin\\s*$version\\b').hasMatch(value)) {
        return 'windows-$version';
      }
    }
    return 'windows';
  }
  if (RegExp(r'linux|debian|fedora|centos|red\s*hat|arch\b|opensuse')
      .hasMatch(value)) return 'linux';
  return 'Monitor';
}

class SourceIcon extends StatelessWidget {
  const SourceIcon(this.name, {super.key, this.size = 20, this.color});
  final String name;
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/icons/$name.svg',
          excludeFromSemantics: true,
          width: size,
          height: size,
          colorFilter: ColorFilter.mode(
              color ??
                  IconTheme.of(context).color ??
                  Theme.of(context).colorScheme.onSurface,
              BlendMode.srcIn));
}

class SectionHeading extends StatelessWidget {
  const SectionHeading(this.title, {super.key, this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(children: [
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w600)),
          if (subtitle != null) ...[
            const SizedBox(height: 5),
            Text(subtitle!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant))
          ],
        ])),
        if (trailing != null) trailing!
      ]));
}

class FluentCard extends StatelessWidget {
  const FluentCard({super.key, required this.child, this.margin});
  final Widget child;
  final EdgeInsetsGeometry? margin;
  @override
  Widget build(BuildContext context) {
    if (ClientPlatform.isAndroid || ClientPlatform.isIOS) {
      return Card(margin: margin, child: child);
    }
    return Container(
        margin: margin ?? Theme.of(context).cardTheme.margin,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            boxShadow: clientCardShadow(Theme.of(context).brightness)),
        child: Card(margin: EdgeInsets.zero, child: child));
  }
}

class ClientPanel extends StatelessWidget {
  const ClientPanel(
      {super.key,
      required this.child,
      this.title,
      this.titleStyle,
      this.padding = 20});
  final Widget child;
  final String? title;
  final TextStyle? titleStyle;
  final double padding;
  @override
  Widget build(BuildContext context) => FluentCard(
      child: Padding(
          padding: EdgeInsets.all(padding),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title != null) ...[
                  Text(title!,
                      style: titleStyle ??
                          Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 16)
                ],
                child,
              ])));
}

class InformationGrid extends StatelessWidget {
  const InformationGrid(this.values, {super.key});
  final Map<String, String> values;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) => Wrap(
          spacing: 20,
          runSpacing: 18,
          children: values.entries
              .map((item) => SizedBox(
                  width: constraints.maxWidth >= 460
                      ? (constraints.maxWidth - 20) / 2
                      : constraints.maxWidth,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.key,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant)),
                        const SizedBox(height: 5),
                        SelectableText(item.value.isEmpty ? '—' : item.value),
                      ])))
              .toList()));
}

class WorkspaceNavigation extends StatefulWidget {
  const WorkspaceNavigation(
      {super.key,
      required this.selected,
      required this.onSelect,
      this.onKeyboardSelect});
  final int selected;
  final ValueChanged<int> onSelect;
  final ValueChanged<int>? onKeyboardSelect;
  @override
  State<WorkspaceNavigation> createState() => _WorkspaceNavigationState();
}

class _WorkspaceNavigationState extends State<WorkspaceNavigation> {
  bool pointerSelection = false;
  bool get collapsed => sidebarCollapsed.value;
  void preferenceChanged() => setState(() {});

  /// 收起状态（仅剩图标）才为导航项包裹 Tooltip；
  /// 展开状态导航项已显示文字标签，不再冗余包裹/触发 Tooltip。
  Widget navTooltip(
          {required bool collapsed,
          required String message,
          required Widget child}) =>
      collapsed ? Tooltip(message: message, child: child) : child;
  @override
  void initState() {
    super.initState();
    sidebarCollapsed.addListener(preferenceChanged);
  }

  @override
  void dispose() {
    sidebarCollapsed.removeListener(preferenceChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = ['我的设备', '远程协助', '隧道状态'];
    final icons = ['Monitor', 'Connection', 'Link'];
    final theme = Theme.of(context);
    return AnimatedContainer(
        width: collapsed
            ? 64
            : Localizations.localeOf(context).languageCode == 'en'
                ? 188
                : 152,
        duration: clientMotionDuration(context, 220),
        curve: fluentStandard,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: FluentPalette.of(context).sidebar,
            border: Border(
                right: BorderSide(color: FluentPalette.of(context).stroke))),
        child: Column(children: [
          for (var index = 0; index < labels.length; index++)
            Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Semantics(
                    button: true,
                    selected: widget.selected == index,
                    label: context.tr(labels[index]),
                    excludeSemantics: true,
                    onTap: () =>
                        (widget.onKeyboardSelect ?? widget.onSelect)(index),
                    child: navTooltip(
                        collapsed: collapsed,
                        message: context.tr(labels[index]),
                        child: FluentInteractiveSurface(
                            color: widget.selected == index
                                ? FluentPalette.of(context).accentLight
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            child: InkWell(
                                hoverDuration:
                                    clientMotionDuration(context, 120),
                                borderRadius: BorderRadius.circular(6),
                                onTapDown: (_) => pointerSelection = true,
                                onTapCancel: () => pointerSelection = false,
                                onTap: () {
                                  final action = pointerSelection
                                      ? widget.onSelect
                                      : widget.onKeyboardSelect ??
                                          widget.onSelect;
                                  pointerSelection = false;
                                  action(index);
                                },
                                child: SizedBox(
                                    height: 40,
                                    child: Row(children: [
                                      Container(
                                          width: 3,
                                          height: 18,
                                          decoration: BoxDecoration(
                                              color: widget.selected == index
                                                  ? theme.colorScheme.primary
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(3))),
                                      const SizedBox(width: 11),
                                      SourceIcon(icons[index],
                                          size: 20,
                                          color: widget.selected == index
                                              ? theme.colorScheme.primary
                                              : theme.colorScheme
                                                  .onSurfaceVariant),
                                      AnimatedContainer(
                                          width: collapsed ? 0 : 12,
                                          duration: clientMotionDuration(
                                              context, 220),
                                          curve: fluentStandard),
                                      Flexible(
                                          child: AnimatedSwitcher(
                                              duration: clientMotionDuration(
                                                  context, 120),
                                              child: collapsed
                                                  ? const SizedBox.shrink()
                                                  : Text(
                                                      context.tr(labels[index]),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                          fontSize: 14,
                                                          color: widget
                                                                      .selected ==
                                                                  index
                                                              ? theme
                                                                  .colorScheme
                                                                  .primary
                                                              : theme
                                                                  .colorScheme
                                                                  .onSurfaceVariant,
                                                          fontWeight:
                                                              widget.selected ==
                                                                      index
                                                                  ? FontWeight
                                                                      .w600
                                                                  : null)))),
                                    ]))))))),
          const Spacer(),
          const Divider(),
          Tooltip(
              message: context.tr(collapsed ? '展开侧栏' : '收起侧栏'),
              child: TextButton(
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.all(8),
                      foregroundColor: theme.colorScheme.onSurfaceVariant),
                  onPressed: () async {
                    sidebarCollapsed.value = !collapsed;
                    try {
                      await saveUiPreferences();
                    } catch (failure) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(failure.toString())));
                      }
                    }
                  },
                  child: Row(children: [
                    SourceIcon(collapsed ? 'SidebarExpand' : 'SidebarCollapse',
                        size: 20),
                    AnimatedContainer(
                        width: collapsed ? 0 : 8,
                        duration: clientMotionDuration(context, 220),
                        curve: fluentStandard),
                    Expanded(
                        child: AnimatedSwitcher(
                            duration: clientMotionDuration(context, 120),
                            child: collapsed
                                ? const SizedBox.shrink()
                                : Text(context.tr('收起侧栏'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12))))
                  ]))),
        ]));
  }
}

class LoginFrame extends StatelessWidget {
  const LoginFrame({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
              constraints: BoxConstraints(
                  minHeight:
                      (constraints.maxHeight - 48).clamp(0, double.infinity)),
              child: Center(
                  child:
                      SizedBox(width: 500, child: FluentCard(child: child))))));
}
