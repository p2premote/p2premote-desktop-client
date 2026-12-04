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
  test('WireGuard handshake alone does not display a ready connection', () {
    expect(
        mobileTunnelStateLabel({'state': 'connected', 'health_ready': false}),
        '正在确认连接');
    expect(mobileTunnelStateLabel({'state': 'connected', 'health_ready': true}),
        '已连接');
  });
  test('Approval and recovery states remain distinct', () {
    expect(mobileTunnelStateLabel({'state': 'waiting_approval'}), '等待允许');
    expect(mobileTunnelStateLabel({'state': 'degraded'}), '网络异常，正在恢复');
    expect(mobileTunnelStateLabel({'state': 'failed'}), '连接失败');
  });
}
