import 'dart:async';
import 'dart:convert';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:p2premote_client/fluent_palette.dart';

void main() => runApp(const CompatibilityProbe());

class CompatibilityProbe extends StatefulWidget {
  const CompatibilityProbe({super.key});
  @override
  State<CompatibilityProbe> createState() => _CompatibilityProbeState();
}

class _CompatibilityProbeState extends State<CompatibilityProbe> {
  bool dark = false;
  int clicks = 0;
  String input = '';
  String network = '检查中 / Checking';
  final checks = <String, Object?>{};
  html.WebSocket? socket;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => checkNetwork());
  }

  Future<void> report() async {
    await html.HttpRequest.request('/report',
        method: 'POST',
        sendData: jsonEncode({
          'renderer': Uri.base.pathSegments.first,
          'userAgent': html.window.navigator.userAgent,
          'checks': checks,
          'clicks': clicks,
          'input': input,
          'dark': dark,
        }));
  }

  Future<void> checkNetwork() async {
    try {
      final health = await html.HttpRequest.getString('/api/health');
      checks['http'] = jsonDecode(health)['ok'] == true;
      checks['webgl'] = html.CanvasElement().getContext('webgl') != null;
      socket = html.WebSocket('ws://${Uri.base.authority}/api/events');
      final done = Completer<void>();
      socket!.onOpen.first.then((_) => socket!.send('flutter-win7'));
      socket!.onMessage.first.then((event) {
        checks['websocket'] = event.data == 'flutter-win7';
        done.complete();
      });
      await done.future.timeout(const Duration(seconds: 10));
      if (mounted) setState(() => network = 'HTTP / WebSocket 正常');
    } catch (error) {
      checks['networkError'] = error.toString();
      if (mounted) setState(() => network = error.toString());
    }
    await report();
  }

  @override
  void dispose() {
    socket?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
      theme: ThemeData(
          useMaterial3: true,
          brightness: dark ? Brightness.dark : Brightness.light,
          colorSchemeSeed: const Color(0xff0067c0),
          fontFamily: desktopFontFamily,
          fontFamilyFallback: desktopFontFallback),
      home: Builder(
          builder: (context) => Scaffold(
                appBar: AppBar(
                    title: const Text('p2pRemote · Win7 Flutter Web 兼容性')),
                body: ListView(padding: const EdgeInsets.all(24), children: [
                  Row(children: [
                    SvgPicture.asset('assets/icons/Monitor.svg',
                        width: 40, height: 40),
                    const SizedBox(width: 12),
                    const Expanded(
                        child: Text(
                            '远程协助 / Remote Assistance\n中文字体、SVG 图标与交互检查',
                            style: TextStyle(fontSize: 22))),
                  ]),
                  const SizedBox(height: 20),
                  Text('Flutter 3.19.6 · ${Uri.base.pathSegments.first}'),
                  const SizedBox(height: 12),
                  Text(network, key: const ValueKey('network')),
                  const SizedBox(height: 20),
                  TextField(
                      decoration: const InputDecoration(
                          labelText: '邀请信息 / Invitation',
                          border: OutlineInputBorder()),
                      onChanged: (value) {
                        input = value;
                        checks['input'] = value.isNotEmpty;
                        report();
                      }),
                  const SizedBox(height: 20),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    FilledButton(
                        onPressed: () {
                          setState(() => clicks++);
                          checks['button'] = true;
                          report();
                        },
                        child: Text('建立远程连接 / Connect ($clicks)')),
                    OutlinedButton(
                        onPressed: () {
                          setState(() => dark = !dark);
                          checks['theme'] = true;
                          report();
                        },
                        child: const Text('切换明暗 / Theme')),
                    OutlinedButton(
                        onPressed: () async {
                          await showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                      title: const Text(
                                          '远程协助 / Remote Assistance'),
                                      content: const Text(
                                          '中文弹窗显示正常。Dialog renders correctly.'),
                                      actions: [
                                        TextButton(
                                            onPressed: () =>
                                                Navigator.pop(context),
                                            child: const Text('关闭 / Close'))
                                      ]));
                          checks['dialog'] = true;
                          report();
                        },
                        child: const Text('打开弹窗 / Dialog')),
                    OutlinedButton(
                        onPressed: () async {
                          try {
                            checks['clipboardApi'] =
                                html.window.navigator.clipboard != null;
                            await Clipboard.setData(
                                const ClipboardData(text: 'p2pRemote Win7'));
                            checks['clipboard'] = true;
                          } catch (error) {
                            checks['clipboard'] = error.toString();
                          }
                          report();
                        },
                        child: const Text('复制 / Clipboard')),
                  ]),
                  const SizedBox(height: 20),
                  DropdownButtonFormField<String>(
                      value: 'RDP',
                      items: const ['RDP', 'VNC']
                          .map((value) => DropdownMenuItem(
                              value: value, child: Text(value)))
                          .toList(),
                      onChanged: (value) {
                        checks['dropdown'] = value;
                        report();
                      }),
                  const SizedBox(height: 20),
                  const SelectableText('连接地址 / Address: 10.42.0.2:3389'),
                  for (var index = 1; index <= 12; index++)
                    Card(
                        child: ListTile(
                            leading: const Icon(Icons.computer),
                            title: Text('测试设备 $index / Device $index'),
                            subtitle: const Text('在线 · 已准备好接受远程协助 / Online'))),
                ]),
              )));
}
