import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/connection_display.dart';

void main() {
  test(
      'Desktop initiator waits for health confirmation after the WireGuard handshake',
      () {
    final session = {
      'is_active': true,
      'approval_pending': false,
      'health_state': 'connected'
    };
    expect(desktopSessionReady(session), isFalse);
    expect(desktopSessionReady({...session, 'latency_ms': 0}), isTrue);
    expect(
        desktopSessionReady(
            {...session, 'latency_ms': 2, 'approval_pending': true}),
        isFalse);
    expect(
        desktopSessionReady(
            {...session, 'latency_ms': 2, 'health_state': 'degraded'}),
        isFalse);
  });
}
