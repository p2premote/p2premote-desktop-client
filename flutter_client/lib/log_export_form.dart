import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'localization.dart';
import 'desktop_titlebar.dart';

/// 生成 YYYYMMDD-HHMMSS 时间戳，用于默认导出文件名，避免多次导出互相覆盖。
String logTimestamp() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}

/// 统一的导出成功提示：包含文件数与导出路径（对齐主线 logs_exported 文案）。
String exportSuccessMessage(
        BuildContext context, dynamic count, String path) =>
    context.tr('已将 {count} 个日志文件保存到 {path}')
        .replaceAll('{count}', '$count')
        .replaceAll('{path}', path);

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
          content:
              Text(exportSuccessMessage(context, count, destination))));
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
    // 默认文件名带导出时间戳，例如 p2premote-logs-20261210-153000.zip。
    if (home != null) destination.text = '$home/p2premote-logs-${logTimestamp()}.zip';
  }

  @override
  void dispose() {
    destination.dispose();
    super.dispose();
  }

  Future<void> export() async {
    final target = destination.text.trim();
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final count =
          await widget.bridge.value('ExportLogs', {'destination': target});
      if (mounted) {
        setState(() => message = exportSuccessMessage(context, count, target));
      }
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