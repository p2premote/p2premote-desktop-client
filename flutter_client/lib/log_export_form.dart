import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'localization.dart';
import 'desktop_titlebar.dart';

Future<void> exportWindowsLogs(
    BuildContext context, ClientBridge bridge) async {
  try {
    final destination =
        await desktopWindow.invokeMethod<String>('PickLogExportPath');
    if (destination == null) return;
    final count =
        await bridge.value('ExportLogs', {'destination': destination});
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context
              .tr('已导出 {count} 个日志文件')
              .replaceAll('{count}', '$count'))));
    }
  } catch (failure) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(failure.toString())));
    }
  }
}

class LogExportForm extends StatefulWidget {
  const LogExportForm({super.key, required this.bridge});
  final ClientBridge bridge;
  @override
  State<LogExportForm> createState() => _LogExportFormState();
}

class _LogExportFormState extends State<LogExportForm> {
  final destination = TextEditingController();
  bool busy = false;
  String? message;

  @override
  void initState() {
    super.initState();
    final home = ClientPlatform.environment['USERPROFILE'] ??
        ClientPlatform.environment['HOME'];
    if (home != null) destination.text = '$home/p2premote-logs.zip';
  }

  @override
  void dispose() {
    destination.dispose();
    super.dispose();
  }

  Future<void> export() async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final count = await widget.bridge
          .value('ExportLogs', {'destination': destination.text.trim()});
      if (mounted) setState(() => message = '已导出 $count 个日志文件');
    } catch (error) {
      if (mounted) setState(() => message = error.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(context.tr('导出日志')),
        content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                    controller: destination,
                    enabled: !busy,
                    decoration:
                        InputDecoration(labelText: context.tr('ZIP 文件路径'))),
                if (message != null)
                  Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(message!)),
                if (busy) const LinearProgressIndicator(),
              ],
            )),
        actions: [
          TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: Text(context.tr('关闭'))),
          FilledButton(
              onPressed: busy ? null : export, child: Text(context.tr('导出'))),
        ],
      );
}
