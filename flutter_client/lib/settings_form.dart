import 'client_platform.dart';
import 'package:flutter/foundation.dart';
import 'web_host.dart';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';
import 'service_access_form.dart';
import 'log_export_form.dart';
import 'desktop_titlebar.dart';
import 'ui_preferences.dart';
import 'package:flutter/services.dart';

class SettingsForm extends StatefulWidget {
  const SettingsForm({super.key, required this.bridge, this.loggedIn = false});
  final ClientBridge bridge;
  final bool loggedIn;
  @override
  State<SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<SettingsForm> {
  bool ipv6 = false;
  bool tcp = false;
  bool lan = false;
  bool autoStart = false;
  bool loading = true;
  int section = 0;
  Map? backgroundService;
  String? error;
  final cidrs = TextEditingController();
  final serviceKey = GlobalKey<ServiceAccessFormState>();
  bool savedLan = false;
  String savedCidrs = '',
      version = ClientPlatform.hostVersion ??
          (kIsWeb
              ? const String.fromEnvironment('P2PREMOTE_CLIENT_VERSION',
                  defaultValue: '1.14.1')
              : '');
  String? saveMessage;
  bool get lanDirty => lan != savedLan || cidrs.text != savedCidrs;
  bool get desktop =>
      kIsWeb ||
      ClientPlatform.isWindows ||
      ClientPlatform.isMacOS ||
      ClientPlatform.isLinux;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    cidrs.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final preferences =
          await widget.bridge.value('GetConnectionPreferences') as Map;
      Map? access;
      if (desktop) {
        access = await widget.bridge.value('GetWgvpnLanAccessConfig') as Map;
        if (!ClientPlatform.isBrowserWeb) {
          backgroundService =
              await widget.bridge.value('GetBackgroundService') as Map;
        }
        final loginPreferences =
            await widget.bridge.value('GetLoginPreferences') as Map;
        autoStart = loginPreferences['auto_start'] == true;
      }
      if (!mounted) return;
      setState(() {
        ipv6 = preferences['prefer_ipv6'] == true;
        tcp = preferences['prefer_tcp'] == true;
        lan = access?['enabled'] == true;
        cidrs.text = (access?['cidrs'] as List? ?? []).join('\n');
        savedLan = lan;
        savedCidrs = cidrs.text;
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
    if (ClientPlatform.isWindows) {
      try {
        final current = await desktopWindow.invokeMethod<String>('GetVersion');
        if (mounted) setState(() => version = current?.split('+').first ?? '');
      } on MissingPluginException {/* Widget tests have no native runner. */}
    }
  }

  Future<void> save() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SaveConnectionPreferences',
          {'prefer_ipv6': ipv6, 'prefer_tcp': tcp});
      if (desktop) {
        await widget.bridge.command('SaveWgvpnLanAccessConfig', {
          'enabled': lan,
          'cidrs': cidrs.text
              .split(RegExp(r'[\s,]+'))
              .where((item) => item.isNotEmpty)
              .toList(),
        });
      }
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> setBackgroundService(bool enabled) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SetBackgroundService', {'enabled': enabled});
      final value = await widget.bridge.value('GetBackgroundService') as Map;
      if (mounted) setState(() => backgroundService = value);
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> setAutoStart(bool enabled) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SetAutoStart', {'enabled': enabled});
      if (mounted) setState(() => autoStart = enabled);
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> requestNotifications() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final granted =
          await widget.bridge.value('RequestNotificationPermission');
      if (mounted && granted != true) {
        setState(() => error = context.tr('通知权限未开启'));
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (desktop) return desktopSettings();
    return AlertDialog(
      title: Text(context.tr(desktop ? '设置' : '连接设置')),
      content: SizedBox(
          width: desktop ? 720 : 480,
          height: desktop ? 420 : null,
          child: settingsLayout(SingleChildScrollView(
              child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading) const LinearProgressIndicator(),
              if (error != null)
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              if (ClientPlatform.isAndroid)
                TextButton(
                    onPressed: loading ? null : requestNotifications,
                    child: Text(context.tr('启用连接通知'))),
              if (!desktop || section == 1)
                SwitchListTile(
                    title: Text(context.tr('优先使用 IPv6')),
                    value: ipv6,
                    onChanged: loading
                        ? null
                        : (value) => setState(() => ipv6 = value)),
              if (!desktop || section == 1)
                SwitchListTile(
                    title: Text(context.tr('优先使用 TCP')),
                    value: tcp,
                    onChanged: loading
                        ? null
                        : (value) => setState(() => tcp = value)),
              if (desktop) ...[
                if (section == 0)
                  SwitchListTile(
                    title: Text(context.tr('开机自启动')),
                    value: autoStart,
                    onChanged: loading ? null : setAutoStart,
                  ),
                if (section == 0)
                  TextButton(
                      onPressed: loading
                          ? null
                          : () => showClientDialog<void>(
                              context: context,
                              builder: (_) =>
                                  LogExportForm(bridge: widget.bridge)),
                      child: Text(context.tr('导出日志'))),
                if (section == 0)
                  ListTile(
                    title: Text(context.tr('后台服务')),
                    subtitle: Text(context.tr(
                        backgroundService?['running'] == true ? '运行中' : '已停止')),
                    trailing: OutlinedButton(
                        onPressed: loading
                            ? null
                            : () => setBackgroundService(
                                backgroundService?['running'] != true),
                        child: Text(context.tr(
                            backgroundService?['running'] == true
                                ? '停止并禁用'
                                : '启用'))),
                  ),
                if (section == 2)
                  TextButton(
                      onPressed: loading
                          ? null
                          : () => showClientDialog<void>(
                              context: context,
                              builder: (_) =>
                                  ServiceAccessForm(bridge: widget.bridge)),
                      child: Text(context.tr('本机服务访问规则'))),
                if (section == 1)
                  SwitchListTile(
                      title: Text(context.tr('开放本机局域网')),
                      value: lan,
                      onChanged: loading
                          ? null
                          : (value) => setState(() => lan = value)),
                if (section == 1)
                  TextField(
                      controller: cidrs,
                      minLines: 2,
                      maxLines: 5,
                      enabled: !loading,
                      decoration: InputDecoration(
                          labelText: context.tr('允许访问的网段'),
                          hintText: '192.168.1.0/24')),
              ],
            ],
          )))),
      actions: [
        TextButton(
            onPressed: loading ? null : () => Navigator.pop(context),
            child: Text(context.tr('关闭'))),
        FilledButton(
            onPressed: loading ? null : save, child: Text(context.tr('保存'))),
      ],
    );
  }

  Future<void> close() async {
    if (loading) return;
    if (lanDirty) {
      final discard = await showClientDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text(context.tr('放弃未保存的修改？')),
                  content: Text(context.tr('LAN 访问配置尚未保存，关闭并放弃修改？')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(context.tr('继续编辑'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(context.tr('放弃修改')))
                  ]));
      if (discard != true) return;
    }
    if (await serviceKey.currentState?.confirmClose() == false) return;
    if (mounted) Navigator.pop(context);
  }

  Future<void> saveConnection(bool nextIpv6, bool nextTcp) async {
    final previous = [ipv6, tcp];
    setState(() {
      ipv6 = nextIpv6;
      tcp = nextTcp;
      loading = true;
      error = null;
      saveMessage = null;
    });
    try {
      await widget.bridge.command('SaveConnectionPreferences',
          {'prefer_ipv6': ipv6, 'prefer_tcp': tcp});
      if (mounted) setState(() => saveMessage = context.tr('已保存'));
    } catch (failure) {
      if (mounted) {
        setState(() {
          ipv6 = previous[0];
          tcp = previous[1];
          error = failure.toString();
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> saveLanSettings() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final value = await widget.bridge.value('SaveWgvpnLanAccessConfig', {
        'enabled': lan,
        'cidrs': cidrs.text
            .split(RegExp(r'[\s,]+'))
            .where((item) => item.isNotEmpty)
            .toSet()
            .toList()
      }) as Map;
      if (mounted) {
        setState(() {
          lan = savedLan = value['enabled'] == true;
          cidrs.text = savedCidrs = (value['cidrs'] as List).join('\n');
        });
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> changeLocale(String value) async {
    final previous = clientLocale.value;
    clientLocale.value =
        value == 'en' ? const Locale('en') : const Locale('zh', 'CN');
    try {
      await widget.bridge.command('SetLocale', {'locale': value});
      if (kIsWeb) await saveUiPreferences();
    } catch (failure) {
      clientLocale.value = previous;
      if (mounted) setState(() => error = failure.toString());
    }
  }

  Future<void> changeTheme(ThemeMode value) async {
    final previous = clientThemeMode.value;
    clientThemeMode.value = value;
    try {
      await saveUiPreferences();
    } catch (failure) {
      clientThemeMode.value = previous;
      if (mounted) setState(() => error = failure.toString());
    }
  }

  Future<void> external(String url) async {
    try {
      if (ClientPlatform.isWindows) {
        await desktopWindow.invokeMethod<void>('OpenExternal', url);
      } else {
        await openClientUrl(url);
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    }
  }

  Future<void> checkUpdate() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final value = await widget.bridge
          .value('CheckUpdate', {'current_version': version}) as Map;
      if (!mounted) return;
      await showClientDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text(context.tr('检查更新')),
                  content: SizedBox(
                      width: 420,
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(value['has_update'] == true
                                ? '${context.tr('发现新版本')} ${value['latest']}'
                                : context.tr('当前已是最新版本')),
                            if (value['release_notes'] != null)
                              Text('${value['release_notes']}'),
                          ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.tr('关闭'))),
                    if (value['has_update'] == true)
                      FilledButton(
                          onPressed: () =>
                              external('https://www.p2premote.top/#download'),
                          child: Text(context.tr('下载新版本')))
                  ]));
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> showInvite() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final invite = await widget.bridge.value('GetInviteInfo') as Map;
      if (!mounted) return;
      await showClientDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text(context.tr('邀请好友')),
                  content: SizedBox(
                      width: 472,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        TextFormField(
                            initialValue: '${invite['invite_code'] ?? ''}',
                            readOnly: true,
                            decoration:
                                InputDecoration(labelText: context.tr('邀请码'))),
                        const SizedBox(height: 16),
                        TextFormField(
                            initialValue: '${invite['invite_link'] ?? ''}',
                            readOnly: true,
                            decoration:
                                InputDecoration(labelText: context.tr('邀请链接'))),
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.tr('关闭'))),
                    for (final entry in {
                      'invite_code': '复制邀请码',
                      'invite_link': '复制邀请链接'
                    }.entries)
                      TextButton(
                          onPressed: () => Clipboard.setData(ClipboardData(
                              text: '${invite[entry.key] ?? ''}')),
                          child: Text(context.tr(entry.value)))
                  ]));
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget heading(String title, [String? description]) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(context.tr(title), style: desktopHeadingStyle(context, 16)),
        if (description != null)
          Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(context.tr(description),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontSize: 13))),
      ]));
  Widget settingRow(String label, Widget control, {String? hint}) => Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
          border: Border(
              bottom: BorderSide(color: Theme.of(context).dividerColor))),
      child: Row(children: [
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.tr(label)),
          if (hint != null)
            Text(context.tr(hint), style: Theme.of(context).textTheme.bodySmall)
        ])),
        const SizedBox(width: 24),
        control
      ]));
  Widget actionRow(String label, VoidCallback action, {String? trailing}) =>
      InkWell(
          onTap: loading ? null : action,
          child: settingRow(
              label,
              trailing == null
                  ? const Icon(Icons.open_in_new, size: 16)
                  : Text(trailing,
                      style: Theme.of(context).textTheme.bodySmall)));
  Widget scrollSection(List<Widget> children) => SingleChildScrollView(
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children));
  Widget desktopSettings() {
    final groups = {
      0: '常规',
      1: '隧道选项',
      2: '局域网访问',
      3: '安全',
      if (widget.loggedIn) 4: '账户与产品',
      5: '关于与支持',
      if (ClientPlatform.isBrowserWeb) 6: 'Web 管理',
    };
    return PopScope(
        canPop: false,
        onPopInvoked: (didPop) {
          if (!didPop) close();
        },
        child: AlertDialog(
          title: Row(children: [
            Expanded(child: Text(context.tr('设置'))),
            IconButton(
                tooltip: context.tr('关闭'),
                onPressed: close,
                icon: const Icon(Icons.close, size: 18))
          ]),
          content: SizedBox(
              width: 672,
              height: 440,
              child: Column(children: [
                if (loading) const LinearProgressIndicator(),
                if (error != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
                Expanded(
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                      SizedBox(
                          width: 144,
                          child: Column(children: [
                            for (final entry in groups.entries)
                              SizedBox(
                                  width: double.infinity,
                                  child: TextButton(
                                      style: TextButton.styleFrom(
                                          textStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                              fontWeight: FontWeight.w500),
                                          alignment: Alignment.centerLeft,
                                          foregroundColor: section == entry.key
                                              ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                              : Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                          backgroundColor: section == entry.key
                                              ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                                  .withOpacity(Theme.of(context).brightness == Brightness.dark
                                                      ? .12
                                                      : .08)
                                              : null),
                                      onPressed: () =>
                                          setState(() => section = entry.key),
                                      child: Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 8),
                                          child: Text(context.tr(entry.value)))))
                          ])),
                      const SizedBox(width: 16),
                      const VerticalDivider(),
                      const SizedBox(width: 24),
                      Expanded(
                          child: IndexedStack(index: section, children: [
                        scrollSection([
                          heading('常规'),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('登录系统时启动 p2pRemote')),
                              value: autoStart,
                              onChanged: loading ? null : setAutoStart),
                          if (ClientPlatform.isMacOS)
                            settingRow(
                                '允许后台网络服务运行',
                                Switch(
                                    value:
                                        backgroundService?['running'] == true,
                                    onChanged:
                                        loading ? null : setBackgroundService)),
                          settingRow(
                              '语言',
                              SizedBox(
                                  width: 150,
                                  child: DropdownButtonFormField<String>(
                                      dropdownColor:
                                          Theme.of(context).cardColor,
                                      style:
                                          Theme.of(context).textTheme.bodyLarge,
                                      value: clientLocale.value.languageCode ==
                                              'en'
                                          ? 'en'
                                          : 'zh-CN',
                                      isExpanded: true,
                                      items: const [
                                        DropdownMenuItem(
                                            value: 'zh-CN',
                                            child: Text('简体中文')),
                                        DropdownMenuItem(
                                            value: 'en', child: Text('English'))
                                      ],
                                      onChanged: loading
                                          ? null
                                          : (value) => changeLocale(value!)))),
                          settingRow(
                              '外观',
                              SizedBox(
                                  width: 150,
                                  child: DropdownButtonFormField<ThemeMode>(
                                      dropdownColor:
                                          Theme.of(context).cardColor,
                                      style:
                                          Theme.of(context).textTheme.bodyLarge,
                                      value: clientThemeMode.value,
                                      isExpanded: true,
                                      items: [
                                        for (final entry in {
                                          ThemeMode.system: '跟随系统',
                                          ThemeMode.light: '浅色',
                                          ThemeMode.dark: '深色'
                                        }.entries)
                                          DropdownMenuItem(
                                              value: entry.key,
                                              child:
                                                  Text(context.tr(entry.value)))
                                      ],
                                      onChanged: loading
                                          ? null
                                          : (value) => changeTheme(value!)))),
                        ]),
                        scrollSection([
                          heading('隧道选项', '选择建立隧道时优先尝试的连接方式。'),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('优先使用 IPv6')),
                              subtitle: Text(context
                                  .tr('优先尝试 IPv6，失败后尝试 IPv4。连接较慢时可尝试关闭。')),
                              value: ipv6,
                              onChanged: loading
                                  ? null
                                  : (value) => saveConnection(value, tcp)),
                          const Divider(),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('优先使用 TCP')),
                              subtitle:
                                  Text(context.tr('UDP 速度受限时可尝试开启，失败后尝试 UDP。')),
                              value: tcp,
                              onChanged: loading
                                  ? null
                                  : (value) => saveConnection(ipv6, value)),
                          if (saveMessage != null)
                            Text(saveMessage!,
                                style: TextStyle(
                                    color: FluentPalette.of(context).success)),
                          const SizedBox(height: 12),
                          Text(context.tr('自动保存，下次由本机建立隧道时生效。'),
                              style: Theme.of(context).textTheme.bodySmall),
                          TextButton(
                              onPressed: () => external(
                                  'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs/advanced-usage#tunnel-options'),
                              child: Text(context.tr('了解隧道选项'))),
                        ]),
                        scrollSection([
                          heading('局域网访问', '允许远程设备通过隧道访问这台电脑所在的局域网。'),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('允许访问局域网')),
                              subtitle:
                                  Text(context.tr('仅向通过隧道连接的远程设备开放下方地址。')),
                              value: lan,
                              onChanged: loading
                                  ? null
                                  : (value) => setState(() => lan = value)),
                          if (lan) ...[
                            const SizedBox(height: 16),
                            Text(context.tr('允许访问的 LAN 网段或主机')),
                            const SizedBox(height: 6),
                            Text(context.tr('每行填写一个地址。保存后需重新建立隧道才会生效。'),
                                style: Theme.of(context).textTheme.bodySmall),
                            const SizedBox(height: 8),
                            TextField(
                                controller: cidrs,
                                enabled: !loading,
                                minLines: 5,
                                maxLines: 5,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(
                                    hintText: '192.168.1.0/24')),
                            ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              title: Text(context.tr('查看填写说明和安全提示'),
                                  style: Theme.of(context).textTheme.bodySmall),
                              children: [
                                Text(
                                    context.tr(
                                        '填写示例：\n192.168.1.0/24（整个网段）\n192.168.1.100/32（单台设备）\n\n两端网段重合可能导致路由冲突。所填范围内的设备将暴露给远程设备，请只开放确有需要的最小范围。'),
                                    style:
                                        Theme.of(context).textTheme.bodySmall)
                              ],
                            ),
                          ],
                          if (lanDirty) ...[
                            const SizedBox(height: 16),
                            const Divider(),
                            const SizedBox(height: 12),
                            Text(context.tr('有未保存的修改')),
                            FilledButton(
                                onPressed: loading ? null : saveLanSettings,
                                child: Text(context.tr('保存局域网访问设置')))
                          ],
                        ]),
                        ServiceAccessForm(
                            key: serviceKey,
                            bridge: widget.bridge,
                            embedded: true),
                        scrollSection([
                          heading('账户与产品'),
                          actionRow('邀请好友', showInvite),
                          actionRow(
                              '会员',
                              () => external(
                                  'https://www.p2premote.top/console/recharge'))
                        ]),
                        scrollSection([
                          heading('关于与支持'),
                          actionRow('检查更新', checkUpdate,
                              trailing: version.isEmpty ? '—' : 'v$version'),
                          actionRow('访问官网',
                              () => external('https://www.p2premote.top')),
                          actionRow(
                              '在 GitHub 上查看',
                              () => external(
                                  'https://github.com/p2premote/p2premote-desktop-client')),
                          actionRow(
                              '打包并导出日志',
                              ClientPlatform.isBrowserWeb
                                  ? () => widget.bridge.command('ExportLogs')
                                  : ClientPlatform.isWindows
                                      ? () => exportWindowsLogs(
                                          context, widget.bridge)
                                      : () => showClientDialog<void>(
                                          context: context,
                                          builder: (_) => LogExportForm(
                                              bridge: widget.bridge))),
                        ]),
                        if (ClientPlatform.isBrowserWeb)
                          scrollSection([const WebAdminSettings()]),
                      ])),
                    ])),
              ])),
        ));
  }

  Widget settingsLayout(Widget child) {
    if (!desktop) return child;
    final labels = ['偏好设置', '连接设置', '本机服务访问规则'];
    final icons = [Icons.tune, Icons.lan_outlined, Icons.rule_outlined];
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
          width: 150,
          child: Column(children: [
            for (var index = 0; index < labels.length; index++)
              Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: ListTile(
                      dense: true,
                      selected: section == index,
                      leading: Icon(icons[index], size: 18),
                      title: Text(context.tr(labels[index]),
                          style: const TextStyle(fontSize: 12)),
                      onTap: () => setState(() => section = index))),
          ])),
      const SizedBox(width: 16),
      const VerticalDivider(),
      const SizedBox(width: 16),
      Expanded(child: child),
    ]);
  }
}
