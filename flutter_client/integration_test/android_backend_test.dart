import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/main.dart';
import 'package:flutter/material.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android authenticates and reads registered devices',
      (tester) async {
    const identifier = String.fromEnvironment('P2P_TEST_IDENTIFIER');
    const password = String.fromEnvironment('P2P_TEST_PASSWORD');
    expect(identifier, isNotEmpty,
        reason: 'Supply the test account through dart-define-from-file');
    expect(password, isNotEmpty);
    final bridge = ClientBridge();
    await tester.pumpWidget(const ClientApp());
    try {
      await bridge
          .command('Login', {'identifier': identifier, 'password': password});
      final status = await bridge.value('Status') as Map;
      expect(status['logged_in'], isTrue);
      expect(status['device_id'], greaterThan(0));
      final devices = await bridge.value('GetDeviceList') as List;
      expect(
          devices.any((device) => device['device_id'] == status['device_id']),
          isTrue);
      final preferences = await bridge.value('GetConnectionPreferences') as Map;
      expect(preferences['prefer_ipv6'], isA<bool>());
      expect(preferences['prefer_tcp'], isA<bool>());
      await tester.pump(const Duration(seconds: 3));
      for (var attempt = 0;
          attempt < 20 && find.byType(ListTile).evaluate().isEmpty;
          attempt++) {
        await tester.pump(const Duration(milliseconds: 500));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      expect(find.byType(ListTile), findsWidgets);
      await tester.tap(find.byType(ListTile).first);
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.text('修改备注'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsNothing);
      expect(find.byType(ListTile), findsWidgets);
      expect(tester.takeException(), isNull);
    } finally {
      await bridge.command('Logout');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
