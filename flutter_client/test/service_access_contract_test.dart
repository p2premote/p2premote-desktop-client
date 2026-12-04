import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/service_access_form.dart';

class ServicePolicyBackend extends WidgetBackend {
  Map<String, dynamic> policy = {
    'mode': 'allowlist',
    'tcp': [
      {'start': 22, 'end': 22}
    ],
    'udp': [],
    'allow_ping': true
  };
  int saves = 0;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    if (type == 'SaveServiceAccessPolicy') {
      saves++;
      policy = Map<String, dynamic>.from(content!['policy'] as Map);
    } else if (type != 'GetServiceAccessPolicy') {
      throw StateError(type);
    }
    return {'policy': policy, 'applied': true};
  }
}

void main() {
  testWidgets(
      'Service rules load the native policy envelope and retain invalid drafts',
      (tester) async {
    final backend = ServicePolicyBackend();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServiceAccessForm(bridge: backend, embedded: true))));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<DropdownButtonFormField<String>>(
                find.byType(DropdownButtonFormField<String>))
            .initialValue,
        'allowlist');
    expect(find.text('22'), findsOneWidget);
    final tcp = find.widgetWithText(TextField, 'TCP ports');
    await tester.enterText(tcp, '65536');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(backend.saves, 0);
    expect(find.textContaining('FormatException:'), findsOneWidget);
    expect(tester.widget<TextField>(tcp).controller!.text, '65536');
    await tester.enterText(tcp, '443, 8000 - 8080');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(backend.saves, 1);
    expect(backend.policy['tcp'], [
      {'start': 443, 'end': 443},
      {'start': 8000, 'end': 8080}
    ]);
    expect(find.byType(ServiceAccessForm), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Closing unsaved service rules can keep editing', (tester) async {
    final key = GlobalKey<ServiceAccessFormState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServiceAccessForm(
                key: key, bridge: ServicePolicyBackend(), embedded: true))));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'TCP ports'), '443');
    final decision = key.currentState!.confirmClose();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(await decision, isFalse);
    expect(key.currentState!.dirty, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
