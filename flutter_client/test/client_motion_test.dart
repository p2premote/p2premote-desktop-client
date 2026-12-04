import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/ui_preferences.dart';

void main() {
  testWidgets('Connecting icon completes the original opacity pulse cycle',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: FluentConnectingPulse(enabled: true, child: Text('Connecting'))));
    final transition = find.byType(FadeTransition);
    await tester.pump(const Duration(milliseconds: 750));
    expect(tester.widget<FadeTransition>(transition).opacity.value,
        closeTo(.52, .01));
    await tester.pump(const Duration(milliseconds: 750));
    expect(tester.widget<FadeTransition>(transition).opacity.value,
        closeTo(1, .01));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Sidebar animates its width without overflowing and can reverse',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Row(children: [
      WorkspaceNavigation(selected: 0, onSelect: (_) {}),
      const Expanded(child: SizedBox()),
    ]))));
    final sidebar = find.byType(WorkspaceNavigation);
    expect(tester.getSize(sidebar).width, 152);
    sidebarCollapsed.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(tester.getSize(sidebar).width, inExclusiveRange(64, 152));
    sidebarCollapsed.value = false;
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, 152);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Reduced motion stops the connecting pulse and sidebar motion',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
                body: Row(children: [
              WorkspaceNavigation(selected: 0, onSelect: (_) {}),
              const FluentConnectingPulse(
                  enabled: true, child: Text('Connecting')),
              const FluentPressFeedback(enabled: true, child: Text('Action')),
            ])))));
    await tester.pumpAndSettle();
    sidebarCollapsed.value = true;
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(WorkspaceNavigation)).width, 64);
    final pulse = tester.widget<FadeTransition>(find.descendant(
        of: find.byType(FluentConnectingPulse),
        matching: find.byType(FadeTransition)));
    expect(pulse.opacity.value, 1);
    final press =
        await tester.startGesture(tester.getCenter(find.text('Action')));
    await tester.pump();
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
    await press.up();
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
