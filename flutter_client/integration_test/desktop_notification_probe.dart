import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const MaterialApp(home: NotificationProbe()));

class NotificationProbe extends StatefulWidget {
  const NotificationProbe({super.key});

  @override
  State<NotificationProbe> createState() => _NotificationProbeState();
}

class _NotificationProbeState extends State<NotificationProbe> {
  static const channel = MethodChannel('top.p2premote/window');
  String state = 'Ready';

  @override
  void initState() {
    super.initState();
    channel.setMethodCallHandler((call) async {
      if (call.method == 'OpenApprovals' && mounted) {
        setState(() => state = 'Approvals opened');
      }
    });
  }

  @override
  void dispose() {
    channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> notify() async {
    final accepted = await channel.invokeMethod<bool>(
        'NotifyApproval', '连接请求通知测试 / p2pRemote');
    if (mounted) {
      setState(
          () => state = accepted == true ? 'Notification sent' : 'Declined');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Desktop notification probe')),
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(state),
            FilledButton(onPressed: notify, child: const Text('Notify')),
          ]),
        ),
      );
}
