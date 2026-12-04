import 'client_platform.dart';
import 'package:flutter/material.dart';

const fluentEaseOut = Cubic(.23, 1, .32, 1);
const fluentStandard = Cubic(.2, 0, 0, 1);
const fluentColorCurve = Cubic(.33, 0, .67, 1);

Duration clientMotionDuration(BuildContext context, int milliseconds) =>
    MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Duration(milliseconds: milliseconds);

List<BoxShadow> clientCardShadow(Brightness brightness) => brightness ==
        Brightness.dark
    ? const [
        BoxShadow(color: Color(0x47000000), offset: Offset(0, 2), blurRadius: 8)
      ]
    : const [
        BoxShadow(color: Color(0x0b000000), offset: Offset(0, 1), blurRadius: 2)
      ];

List<BoxShadow> clientFlyoutShadow(Brightness brightness) =>
    brightness == Brightness.dark
        ? const [
            BoxShadow(
                color: Color(0x6b000000), offset: Offset(0, 8), blurRadius: 24)
          ]
        : const [
            BoxShadow(
                color: Color(0x24000000), offset: Offset(0, 8), blurRadius: 16)
          ];

Future<T?> showClientDialog<T>(
    {required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
    int transitionMilliseconds = 200}) {
  if (ClientPlatform.isAndroid || ClientPlatform.isIOS) {
    return showDialog<T>(
        context: context,
        builder: builder,
        barrierDismissible: barrierDismissible);
  }
  return showGeneralDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withOpacity(.5),
      transitionDuration: clientMotionDuration(context, transitionMilliseconds),
      pageBuilder: (context, _, __) => builder(context),
      transitionBuilder: (context, animation, _, child) {
        final curved = animation.drive(CurveTween(
            curve: animation.status == AnimationStatus.reverse
                ? Curves.ease.flipped
                : Curves.ease));
        return FadeTransition(
            opacity: curved,
            child: AnimatedBuilder(
                animation: curved,
                child: child,
                builder: (_, child) => Transform.translate(
                    offset: Offset(0, -20 * (1 - curved.value)),
                    child: child)));
      });
}

AnimationStyle clientMenuMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            duration: const Duration(milliseconds: 300), curve: Curves.ease);

class FluentInteractiveSurface extends StatelessWidget {
  const FluentInteractiveSurface(
      {super.key,
      required this.color,
      required this.child,
      required this.borderRadius});
  final Color color;
  final Widget child;
  final BorderRadius borderRadius;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: color),
      duration: clientMotionDuration(context, 120),
      curve: fluentColorCurve,
      child: child,
      builder: (_, value, child) =>
          Material(color: value, borderRadius: borderRadius, child: child));
}

class FluentPressFeedback extends StatefulWidget {
  const FluentPressFeedback(
      {super.key, required this.child, required this.enabled});
  final Widget child;
  final bool enabled;
  @override
  State<FluentPressFeedback> createState() => _FluentPressFeedbackState();
}

class _FluentPressFeedbackState extends State<FluentPressFeedback> {
  bool pressed = false;
  @override
  Widget build(BuildContext context) => Listener(
      onPointerDown:
          widget.enabled ? (_) => setState(() => pressed = true) : null,
      onPointerUp: (_) => setState(() => pressed = false),
      onPointerCancel: (_) => setState(() => pressed = false),
      child: AnimatedScale(
          scale: pressed &&
                  widget.enabled &&
                  !MediaQuery.disableAnimationsOf(context)
              ? .97
              : 1,
          duration: clientMotionDuration(context, 100),
          curve: Curves.easeOut,
          child: widget.child));
}

class FluentConnectingPulse extends StatefulWidget {
  const FluentConnectingPulse(
      {super.key, required this.child, required this.enabled});
  final Widget child;
  final bool enabled;
  @override
  State<FluentConnectingPulse> createState() => _FluentConnectingPulseState();
}

class _FluentConnectingPulseState extends State<FluentConnectingPulse>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 750));
  late final opacity = Tween<double>(begin: 1, end: .52)
      .animate(CurvedAnimation(parent: controller, curve: fluentColorCurve));
  void updateAnimation() {
    if (widget.enabled && !MediaQuery.disableAnimationsOf(context)) {
      if (!controller.isAnimating) controller.repeat(reverse: true);
    } else {
      controller.stop();
      controller.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    updateAnimation();
  }

  @override
  void didUpdateWidget(covariant FluentConnectingPulse oldWidget) {
    super.didUpdateWidget(oldWidget);
    updateAnimation();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: opacity, child: widget.child);
}
