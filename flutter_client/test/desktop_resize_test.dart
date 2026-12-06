import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/desktop_titlebar.dart';
import 'package:p2premote_client/client_platform.dart';

void main() {
  testWidgets('Resize edge keeps pointer updates outside the window',
      (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopWindow, (call) async {
      calls.add(call);
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: DesktopResizeFrame(
            maximized: false, child: ColoredBox(color: Colors.white))));
    final gesture = await tester.startGesture(const Offset(999, 300),
        kind: PointerDeviceKind.mouse);
    await tester.pump();
    await gesture.moveTo(const Offset(1100, 300));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(calls.map((call) => call.method),
        ['BeginResize', 'UpdateResize', 'EndResize']);
    expect(calls.first.arguments, {'direction': 2, 'x': 999.0, 'y': 300.0});
    await tester.pumpWidget(const SizedBox());
  }, skip: !ClientPlatform.isWindows);

  testWidgets('Maximized window does not expose resize hit areas',
      (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopWindow, (call) async {
      calls.add(call);
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: DesktopResizeFrame(
            maximized: true, child: ColoredBox(color: Colors.white))));
    await tester.tapAt(const Offset(999, 300));
    expect(calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
