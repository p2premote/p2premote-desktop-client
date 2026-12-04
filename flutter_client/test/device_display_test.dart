import 'package:flutter_test/flutter_test.dart';
import 'package:p2premote_client/device_display.dart';

void main() {
  test('Empty backend alias falls back to the device name', () {
    expect(
        deviceDisplayName({
          'device_id': 49,
          'device_alias': '',
          'device_name': 'HP-OMEN',
        }),
        'HP-OMEN');
  });
  test('Only an online remote receiving device enables connection', () {
    final device = <String, dynamic>{
      'device_id': 198,
      'device_type': 'win10',
      'status': 'online',
    };
    expect(canConnectDevice(device, 49), isTrue);
    expect(canConnectDevice(device, 198), isFalse);
    device['status'] = 'offline';
    expect(canConnectDevice(device, 49), isFalse);
    device['status'] = 'online';
    device['device_type'] = 'android';
    expect(canConnectDevice(device, 49), isFalse);
  });
}
