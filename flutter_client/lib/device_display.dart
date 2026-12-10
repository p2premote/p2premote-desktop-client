const rustdeskTinyDefaultPort = 21121;

String deviceDisplayName(Map<String, dynamic> device) {
  final alias = device['device_alias']?.toString().trim() ?? '';
  if (alias.isNotEmpty) return alias;
  final name = device['device_name']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  return '设备 ${device['device_id']}';
}

bool isAndroidDevice(Map<String, dynamic> device) {
  final text =
      '${device['device_type'] ?? ''} ${device['system_version'] ?? ''}'
          .toLowerCase();
  return text.contains('android');
}

bool isWindowsDevice(Map<String, dynamic> device) {
  final text =
      '${device['device_type'] ?? ''} ${device['system_version'] ?? ''}'
          .toLowerCase();
  return text.contains('windows') ||
      RegExp(r'(^|\s)win(?:32|64|dows)?(?:\s|$)').hasMatch(text);
}

bool isWindowsHomeEdition(Map<String, dynamic> device) {
  final version = (device['system_version']?.toString() ?? '').toLowerCase();
  return RegExp(r'(?:^|\s)home(?:\s|$)').hasMatch(version) ||
      version.contains('家庭版');
}

bool isRdpDisabled(Map<String, dynamic> device) {
  final remote = device['remote_access'] as Map?;
  if (remote != null && remote['enabled'] is bool) {
    return remote['enabled'] == false;
  }
  return device['rdp_enabled'] == false;
}

bool isHeadlessDevice(Map<String, dynamic> device) {
  final type = (device['device_type']?.toString() ?? '').toLowerCase();
  return type.contains('headless');
}

String remoteAccessProtocol(Map<String, dynamic> device) {
  final remote = device['remote_access'] as Map?;
  return (remote?['protocol']?.toString() ?? '').trim().toLowerCase();
}

int? remoteAccessPort(Map<String, dynamic> device) {
  final remote = device['remote_access'] as Map?;
  final raw = remote?['port'] ?? device['service_port'];
  final port = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
  if (port == null || port <= 0 || port > 65535) return null;
  return port;
}

String remoteDesktopAddress(Map<String, dynamic> device, String virtualIp) {
  final ip = virtualIp.trim();
  final port = remoteAccessPort(device);
  if (ip.isEmpty || port == null) return '';
  return '$ip:$port';
}

String rustdeskTinyAddress(String virtualIp) {
  final ip = virtualIp.trim();
  if (ip.isEmpty) return '';
  return '$ip:$rustdeskTinyDefaultPort';
}

bool canConnectDevice(Map<String, dynamic> device, dynamic localDeviceId) {
  return device['device_id'] != localDeviceId &&
      device['status'] == 'online' &&
      !isAndroidDevice(device);
}
