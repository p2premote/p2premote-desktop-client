import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/main.dart';

class RegisteredBackend extends WidgetBackend {
  String deviceType = 'Windows';
  String deviceName = 'This computer';
  String? registrationError;
  bool refuseRegistration = false;
  int registrations = 0;

  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': true,
          'device_id': 1,
          'locale': 'en',
          'device_registration_error': registrationError,
        };
      case 'GetDeviceList':
        return [
          {
            'device_id': 1,
            'device_name': deviceName,
            'device_type': deviceType,
            'status': 'online',
          }
        ];
      case 'GetLoginPreferences':
        return {'remember_me': true, 'auto_login': true};
      case 'GetSavedLogin':
        return {'identifier': 'owner@example.com', 'auto_login': true};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    expect(type, 'RegisterDevice');
    registrations++;
    if (refuseRegistration) {
      registrationError = 'Registration rejected';
      throw ClientException(registrationError!);
    }
    registrationError = null;
    deviceType = 'win10';
    return {
      't': 'CommandResponse',
      'c': {'ok': true}
    };
  }
}

void main() {
  testWidgets('Desktop device details fit a 1024 screen at 125 percent scaling',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = RegisteredBackend()..deviceName = 'DESKTOP-UR6PGB6';
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    final heading = find.byWidgetPredicate((widget) =>
        widget is Text &&
        widget.data == backend.deviceName &&
        widget.style?.fontSize == 22);
    expect(tester.getSize(heading).height, lessThan(40));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Existing backend registration refusal waits for manual retry',
      (tester) async {
    final backend = RegisteredBackend()
      ..registrationError = 'Admission refused';
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(backend.registrations, 0);
    expect(find.text('Admission refused'), findsOneWidget);
    await tester.tap(find.text('Register this device'));
    await tester.pumpAndSettle();
    expect(backend.registrations, 1);
    expect(find.text('Admission refused'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Restored desktop account refreshes its existing device once',
      (tester) async {
    final backend = RegisteredBackend();
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(backend.registrations, 1);
    expect(find.textContaining('win10'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(backend.registrations, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Registration refusal remains visible and can be retried',
      (tester) async {
    final backend = RegisteredBackend()..refuseRegistration = true;
    await tester.pumpWidget(ClientApp(bridge: backend));
    await tester.pumpAndSettle();
    expect(find.text('Registration rejected'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(backend.registrations, 1);
    backend.refuseRegistration = false;
    await tester.tap(find.text('Register this device'));
    await tester.pumpAndSettle();
    expect(backend.registrations, 2);
    expect(find.text('Registration rejected'), findsNothing);
    expect(find.textContaining('win10'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}
