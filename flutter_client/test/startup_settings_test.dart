import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'widget_backend.dart';
import 'package:p2premote_client/client_style.dart';
import 'package:p2premote_client/settings_form.dart';

class StartupBackend extends WidgetBackend {
  bool enabled = false;
  bool fail = false;
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'GetConnectionPreferences':
        return {'prefer_ipv6': false, 'prefer_tcp': false};
      case 'GetWgvpnLanAccessConfig':
        return {'enabled': false, 'cidrs': []};
      case 'GetBackgroundService':
        return {'running': true};
      case 'GetLoginPreferences':
        return {'auto_start': enabled};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> handleCommand(String type,
      [Map<String, dynamic>? content]) async {
    expect(type, 'SetAutoStart');
    if (fail) throw ClientException('startup denied');
    enabled = content!['enabled'] as bool;
    return {};
  }
}

void main() {
  for (final failure in [false, true]) {
    testWidgets(
        failure
            ? 'Failed startup change retains the previous state and shows its error'
            : 'Startup setting follows the successful native result',
        (tester) async {
      final backend = StartupBackend()..fail = failure;
      await tester.pumpWidget(MaterialApp(home: SettingsForm(bridge: backend)));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      final startup = find.widgetWithText(
          DesktopToggleRow, 'Launch p2pRemote when you sign in');
      await tester.ensureVisible(startup);
      await tester.tap(startup);
      await tester.pumpAndSettle();
      expect(tester.widget<DesktopToggleRow>(startup).value, !failure);
      expect(backend.enabled, !failure);
      if (failure) expect(find.text('startup denied'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
