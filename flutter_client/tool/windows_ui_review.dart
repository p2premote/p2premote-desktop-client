import 'package:flutter/widgets.dart';
import 'package:p2premote_client/client_bridge.dart';
import 'package:p2premote_client/main.dart';

void main() => runApp(ClientApp(bridge: ReviewBackend()));

class ReviewBackend extends ClientBridge {
  @override
  Stream<Map<String, dynamic>> watchChanges() async* {
    yield {
      'kind': 'connection',
      'data': {'connected': true}
    };
    yield {'kind': 'status', 'data': await value('Status'), 'initial': true};
    await for (final _ in Stream.periodic(const Duration(seconds: 1))) {
      yield {'kind': 'status', 'data': await value('Status')};
    }
  }

  bool loggedIn = true, autoStart = false;
  String locale = 'zh-CN';
  Map<String, dynamic> connection = {'prefer_ipv6': true, 'prefer_tcp': false};
  Map<String, dynamic> lan = {'enabled': false, 'cidrs': <String>[]};
  Map<String, dynamic> policy = {
    'mode': 'all',
    'tcp': [],
    'udp': [],
    'allow_ping': false
  };
  bool keep = false;
  final devices = <Map<String, dynamic>>[
    {
      'device_id': 1,
      'device_uuid': 'review-local',
      'device_name': '我的电脑',
      'device_type': 'win10',
      'status': 'online',
      'system_version': 'Windows 10 企业版 LTSC (Build 17763)',
      'client_version': '1.14.1',
      'lan_ip': '192.168.10.10',
      'public_ip': '203.0.113.10',
      'connect_code': '709621823',
      'service_port': 3389,
      'capabilities': ['rustdesk_tiny'],
      'remote_access': {'enabled': true, 'protocol': 'rdp', 'port': 3389}
    },
    {
      'device_id': 2,
      'device_uuid': 'review-office',
      'device_name': 'OFFICE-PC',
      'device_alias': '办公室电脑',
      'device_type': 'win11',
      'status': 'online',
      'system_version': 'Windows 11 专业版 (Build 26100)',
      'client_version': '1.14.1',
      'lan_ip': '192.168.20.15',
      'public_ip': '203.0.113.20',
      'service_port': 3389,
      'capabilities': ['rustdesk_tiny', 'structured_tunnel_stop_reason'],
      'remote_access': {'enabled': true, 'protocol': 'rdp', 'port': 3389}
    },
    {
      'device_id': 3,
      'device_uuid': 'review-linux',
      'device_name': 'Ubuntu',
      'device_alias': '家庭服务器',
      'device_type': 'linux-gui',
      'status': 'online',
      'system_version': 'Ubuntu 22.04',
      'client_version': '1.13.7',
      'lan_ip': '192.168.30.2',
      'public_ip': '203.0.113.30',
      'capabilities': ['rustdesk_tiny'],
      'remote_access': {'enabled': false, 'protocol': 'vnc', 'port': 5900}
    },
    {
      'device_id': 4,
      'device_uuid': 'review-win7',
      'device_name': 'WIN7-PC',
      'device_type': 'win7',
      'status': 'offline',
      'system_version': 'Windows 7 专业版 SP1 (Build 7601)',
      'client_version': '1.13.7',
      'lan_ip': '192.168.40.2',
      'public_ip': '203.0.113.40',
      'wake_available': true
    },
  ];
  final sessions = <Map<String, dynamic>>[
    {
      'peer_device_id': 2,
      'is_active': true,
      'network': 'udp',
      'virtual_ip': '100.64.1.1',
      'peer_virtual_ip': '100.64.1.2',
      'health_state': 'healthy',
      'latency_ms': 12,
      'received_bytes': 98304000,
      'transmitted_bytes': 8388608
    },
    {
      'peer_device_id': 3,
      'is_active': false,
      'network': 'tcp',
      'virtual_ip': '100.64.2.1',
      'peer_virtual_ip': '100.64.2.2',
      'health_state': 'healthy',
      'latency_ms': 30,
      'received_bytes': 524288,
      'transmitted_bytes': 1048576
    },
  ];
  @override
  Future<dynamic> value(String type, [Map<String, dynamic>? content]) async {
    switch (type) {
      case 'Status':
        return {
          'logged_in': loggedIn,
          'device_id': loggedIn ? 1 : null,
          'locale': locale,
          'invite_temporary_password': '123456',
          'wgvpn_sessions': loggedIn ? sessions : [],
          'active_tunnel_jobs': [],
          'auto_keep_statuses': [
            {
              'target_device_id': 2,
              'enabled': keep,
              'state': keep ? 'active' : 'stopped'
            }
          ],
          'tunnel_lifecycles': [
            for (final session in sessions)
              {
                'peer_device_id': session['peer_device_id'],
                'role': session['is_active'] == true ? 'active' : 'passive',
                'state': 'connected',
                'connected_at':
                    DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3660,
                'source_username': '家庭账号'
              }
          ]
        };
      case 'GetDeviceList':
        return devices;
      case 'GetUserProfile':
        return {
          'username': '界面对照',
          'email': 'review@example.com',
          'member_level': 'pro',
          'is_pro': true
        };
      case 'GetLoginPreferences':
        return {
          'remember_me': false,
          'auto_login': false,
          'auto_start': autoStart
        };
      case 'GetSavedLogin':
        return null;
      case 'GetConnectionPreferences':
        return connection;
      case 'GetWgvpnLanAccessConfig':
        return lan;
      case 'GetBackgroundService':
        return {'running': true};
      case 'GetServiceAccessPolicy':
        return {'policy': policy, 'applied': true};
      case 'SaveServiceAccessPolicy':
        policy = Map<String, dynamic>.from(content!['policy'] as Map);
        return {'policy': policy, 'applied': true};
      case 'SaveWgvpnLanAccessConfig':
        lan = {...content!};
        return lan;
      case 'GetAutoKeepStatuses':
        return [
          {
            'target_device_id': 2,
            'enabled': keep,
            'state': keep ? 'active' : 'stopped'
          }
        ];
      case 'GetInviteInfo':
        return {
          'invite_code': 'REVIEW123',
          'invite_link': 'https://www.p2premote.top/?invite=REVIEW123'
        };
      case 'CheckUpdate':
        return {'has_update': false, 'latest': '1.14.1'};
      case 'ParseInviteInfo':
        return {'deviceCode': '709621823', 'temporaryPassword': '123456'};
      default:
        throw StateError(type);
    }
  }

  @override
  Future<Map<String, dynamic>> command(String type,
      [Map<String, dynamic>? content]) async {
    dynamic data;
    switch (type) {
      case 'Login':
      case 'ResumeSavedSession':
        loggedIn = true;
        break;
      case 'Logout':
        loggedIn = false;
        break;
      case 'RegisterDevice':
      case 'SaveLoginSettings':
      case 'SendVerificationCode':
      case 'RegisterByEmailCode':
      case 'ResetPasswordByEmailCode':
      case 'WakeDevice':
        break;
      case 'SetLocale':
        locale = content!['locale'] as String;
        break;
      case 'SetAutoStart':
        autoStart = content!['enabled'] == true;
        break;
      case 'SetAutoKeep':
        keep = content!['enabled'] == true;
        break;
      case 'SaveConnectionPreferences':
        connection = {...content!};
        break;
      case 'UpdateDeviceAlias':
        devices.firstWhere((d) => d['device_id'] == content!['device_id'])[
            'device_alias'] = content!['alias'];
        break;
      case 'DisconnectActiveTunnel':
      case 'StopActiveTunnel':
      case 'StopTunnel':
        sessions.removeWhere((s) =>
            s['peer_device_id'] ==
            (content!['peer_device_id'] ?? content['source_device_id']));
        break;
      case 'StartAnonymousActiveTunnelJob':
        data = {'device': devices[1]};
        break;
      case 'StopActiveTunnelJob':
      case 'StartActiveTunnelJob':
        break;
      case 'TestTunnelSpeed':
        data = {'latency_ms': 12, 'download_mbps': 500.0, 'upload_mbps': 450.0};
        break;
      default:
        throw StateError(type);
    }
    return {
      't': 'CommandResponse',
      'c': {'ok': true, if (data != null) 'data': data}
    };
  }
}
