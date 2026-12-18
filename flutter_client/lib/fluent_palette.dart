import 'package:flutter/material.dart';

class FluentPalette {
  const FluentPalette(this.brightness);
  final Brightness brightness;
  bool get dark => brightness == Brightness.dark;
  static FluentPalette of(BuildContext context) =>
      FluentPalette(Theme.of(context).brightness);

  Color get canvas => dark ? const Color(0xff202020) : const Color(0xfff3f3f3);
  Color get sidebar => dark ? const Color(0xff272727) : const Color(0xfff8f8f8);
  Color get surface => dark ? const Color(0xff2b2b2b) : const Color(0xfffcfcfc);
  Color get elevated => dark ? const Color(0xff323232) : Colors.white;
  Color get text => dark ? const Color(0xfff5f5f5) : const Color(0xff1a1a1a);
  Color get regular => dark ? const Color(0xffe6e6e6) : const Color(0xff333333);
  Color get secondary =>
      dark ? const Color(0xffc7c7c7) : const Color(0xff292929);
  Color get tertiary =>
      dark ? const Color(0xffa0a0a0) : const Color(0xff484848);
  Color get disabled => const Color(0xffa6a6a6);
  Color get disabledSurface =>
      dark ? const Color(0xff383838) : const Color(0xfff0f0f0);
  Color get subtle => disabledSurface;
  Color get actionSurface =>
      dark ? const Color(0xff383a3d) : const Color(0xfff0f2f5);
  Color get accent => dark ? const Color(0xff60cdff) : const Color(0xff0067c0);
  Color get accentHover =>
      dark ? const Color(0xff7bd7ff) : const Color(0xff1975c5);
  Color get accentPressed =>
      dark ? const Color(0xff4cc2f1) : const Color(0xff005ba1);
  Color get onAccent => dark ? const Color(0xff0b1f2a) : Colors.white;
  Color get accentLight => accent.withOpacity(dark ? .12 : .08);
  Color get hover =>
      (dark ? Colors.white : Colors.black).withOpacity(dark ? .06 : .0373);
  Color get pressed =>
      (dark ? Colors.white : Colors.black).withOpacity(dark ? .09 : .0578);
  Color get stroke =>
      (dark ? Colors.white : Colors.black).withOpacity(dark ? .09 : .0578);
  Color get strokeStrong =>
      (dark ? Colors.white : Colors.black).withOpacity(dark ? .16 : .106);
  Color get divider =>
      dark ? Colors.white.withOpacity(.1) : const Color(0xffe5e5e5);
  Color get controlBorder => dark ? strokeStrong : const Color(0xffd1d1d1);
  Color get success => dark ? const Color(0xff6ccb6c) : const Color(0xff0f7b0f);
  Color get warning => dark ? const Color(0xfff2b544) : const Color(0xff9d5d00);
  Color get danger => dark ? const Color(0xffff8a80) : const Color(0xffc42b1c);
  Color get onDanger => dark ? const Color(0xff3b0a06) : Colors.white;
  Color get online => dark ? const Color(0xff5eead4) : const Color(0xff0f766e);
  Color get onlineBackground => online.withOpacity(dark ? .12 : .1);
  Color statusBackground(Color color) => color.withOpacity(dark ? .14 : .08);
}

const desktopFontFamily = 'Segoe UI Variable';
const desktopFontFallback = [
  'Segoe UI',
  'Microsoft YaHei',
  'Noto Sans CJK SC',
  'sans-serif',
];
const desktopMonospace = 'Cascadia Code';
const desktopMonospaceFallback = ['Consolas', 'Courier New', 'monospace'];

TextTheme desktopTextTheme(FluentPalette palette) {
  TextStyle style(double size,
          {FontWeight weight = FontWeight.w400, Color? color}) =>
      TextStyle(
          fontFamily: desktopFontFamily,
          fontFamilyFallback: desktopFontFallback,
          fontSize: size,
          fontWeight: weight,
          letterSpacing: 0,
          height: 1.5,
          color: color ?? palette.text);
  return TextTheme(
    displayLarge: style(32, weight: FontWeight.w600),
    displayMedium: style(28, weight: FontWeight.w600),
    displaySmall: style(24, weight: FontWeight.w600),
    headlineLarge: style(28, weight: FontWeight.w600),
    headlineMedium: style(24, weight: FontWeight.w600),
    headlineSmall: style(24, weight: FontWeight.w600),
    titleLarge: style(22, weight: FontWeight.w600).copyWith(height: 1.4),
    titleMedium: style(16, weight: FontWeight.w600).copyWith(height: 1.4),
    titleSmall: style(16, weight: FontWeight.w600).copyWith(height: 1.4),
    bodyLarge: style(14, color: palette.regular),
    bodyMedium: style(14),
    bodySmall: style(13, color: palette.secondary),
    labelLarge: style(14),
    labelMedium: style(12),
    labelSmall: style(11),
  );
}
