String deviceDisplayName(Map<String, dynamic> device) {
  final alias = device['device_alias']?.toString().trim() ?? '';
  if (alias.isNotEmpty) return alias;
  final name = device['device_name']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  return '设备 ${device['device_id']}';
}

bool canConnectDevice(Map<String, dynamic> device, dynamic localDeviceId) {
  final platform = device['device_type']?.toString().toLowerCase();
  return device['device_id'] != localDeviceId &&
      device['status'] == 'online' &&
      platform != 'android';
}
