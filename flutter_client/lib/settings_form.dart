import 'client_platform.dart';
import 'package:flutter/foundation.dart';
import 'web_host.dart';
import 'package:flutter/material.dart';
import 'client_bridge.dart';
import 'client_style.dart';
import 'localization.dart';
import 'service_access_form.dart';
import 'log_export_form.dart';
import 'remote_tools_form.dart';
import 'desktop_titlebar.dart';
import 'ui_preferences.dart';
import 'package:flutter/services.dart';

class SettingsForm extends StatefulWidget {
  const SettingsForm({
    super.key,
    required this.bridge,
    this.loggedIn = false,
    this.initialSection = 0,
    this.onToolsChanged,
  });
  final ClientBridge bridge;
  final bool loggedIn;
  final int initialSection;
  final VoidCallback? onToolsChanged;
  @override
  State<SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<SettingsForm> {
  bool ipv6 = false;
  bool tcp = false;
  // 绕过虚拟网卡偏好（bypass_virtual_nic），与主线 NetworkSettings 第三个开关对齐。
  bool bypassNic = false;
  bool connectionPrefsLoaded = false;
  bool lan = false;
  bool autoStart = false;
  bool loading = true;
  // 标记错误是否来自偏好/网络设置读取失败，读取失败时展示显式"重试"入口。
  bool loadFailed = false;
  int section = 0;
  Map? backgroundService;
  String? error;
  final cidrs = TextEditingController();
  final serviceKey = GlobalKey<ServiceAccessFormState>();
  bool savedLan = false;
  String savedCidrs = '',
      // 原生 macOS/Linux 没有 hostVersion，统一回退到编译常量
      // （P2PREMOTE_CLIENT_VERSION，默认 1.14.1），避免版本号空串显示为 "—"。
      version = ClientPlatform.hostVersion ??
          const String.fromEnvironment('P2PREMOTE_CLIENT_VERSION',
              defaultValue: '1.14.1');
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
    section = ClientPlatform.isBrowserWeb && widget.initialSection == 6
        ? 0
        : widget.initialSection;
    load();
  }

  @override
  void dispose() {
    cidrs.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (mounted) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    try {
      final preferences =
          await widget.bridge.value('GetConnectionPreferences') as Map;
      if (mounted) {
        setState(() {
          ipv6 = preferences['prefer_ipv6'] == true;
          tcp = preferences['prefer_tcp'] == true;
          bypassNic = preferences['bypass_virtual_nic'] == true;
          connectionPrefsLoaded = true;
        });
      }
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
        lan = access?['enabled'] == true;
        cidrs.text = (access?['cidrs'] as List? ?? []).join('\n');
        savedLan = lan;
        savedCidrs = cidrs.text;
        // 读取成功后清除旧错误与重试标记。
        error = null;
        loadFailed = false;
      });
    } catch (failure) {
      if (mounted) {
        setState(() {
          error = failure.toString();
          loadFailed = true;
        });
      }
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
    if (!connectionPrefsLoaded) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SaveConnectionPreferences',
          {'prefer_ipv6': ipv6, 'prefer_tcp': tcp, 'bypass_virtual_nic': bypassNic});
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
    if (enabled) {
      // 与主线 App.vue 对齐：开机自启的无人值守依赖"记住密码 + 自动登录"，
      // 缺任一项时先弹窗说明风险，用户确认后才调用 SetAutoStart。
      bool rememberMe = false, autoLogin = false;
      try {
        final loginPreferences =
            await widget.bridge.value('GetLoginPreferences') as Map;
        rememberMe = loginPreferences['remember_me'] == true;
        autoLogin = loginPreferences['auto_login'] == true;
      } catch (failure) {
        if (mounted) {
          setState(() => error = context
              .tr('读取登录设置失败，未修改开机自启动：{error}')
              .replaceAll('{error}', failure.toString()));
        }
        return;
      }
      if (!mounted) return;
      if (!rememberMe || !autoLogin) {
        final confirmed = await showClientDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                    title: Text(context.tr('提示')),
                    content: Text(context.tr(
                        '当前未同时启用"记住密码"和"自动登录"，启动后需要输入账号密码登录。\n如果您希望无人值守，请启用"记住密码"和"自动登录"')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: Text(context.tr('取消'))),
                      FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: Text(context.tr('仍然开启'))),
                    ]));
        if (!mounted || confirmed != true) return;
      }
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await widget.bridge.command('SetAutoStart', {'enabled': enabled});
      if (mounted) {
        setState(() {
          autoStart = enabled;
          loading = false;
        });
      }
      // macOS 通过系统"登录项"实现自启且可能需要手动批准，
      // 修改成功后提示用户到系统设置核对。
      if (ClientPlatform.isMacOS && mounted) {
        await showClientDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
                    title: Text(context.tr('提示')),
                    content: Text(context.tr(
                        '程序已尝试修改 macOS 登录项。请到“系统设置 > 通用 > 登录项”核对 p2pRemote 的启动状态；macOS 可能需要您手动批准。后台服务请使用本程序中单独的开关管理。')),
                    actions: [
                      FilledButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(context.tr('知道了'))),
                    ]));
      }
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
                Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                  // 偏好读取失败时提供显式重试按钮，与主线 NetworkSettings 对齐。
                  if (loadFailed)
                    TextButton(
                        onPressed: loading ? null : load,
                        child: Text(context.tr('重试'))),
                ]),
              if (ClientPlatform.isAndroid)
                TextButton(
                    onPressed: loading ? null : requestNotifications,
                    child: Text(context.tr('启用连接通知'))),
              if (!desktop || section == 1)
                SwitchListTile(
                    title: Text(context.tr('优先使用 IPv6')),
                    subtitle: Text(context.tr(
                        '优先尝试 IPv6，失败后自动回退 IPv4；连接较慢时可尝试关闭。仅由本机发起连接时生效。')),
                    value: ipv6,
                    onChanged: loading || !connectionPrefsLoaded
                        ? null
                        : (value) => setState(() => ipv6 = value)),
              if (!desktop || section == 1)
                SwitchListTile(
                    title: Text(context.tr('优先使用 TCP')),
                    subtitle: Text(context.tr(
                        'UDP 受限或不稳定时可尝试开启，失败后自动回退 UDP。仅由本机发起连接时生效。')),
                    value: tcp,
                    onChanged: loading || !connectionPrefsLoaded
                        ? null
                        : (value) => setState(() => tcp = value)),
              if (!desktop || section == 1)
                SwitchListTile(
                    title: Text(context.tr('绕过虚拟网卡')),
                    subtitle: Text(context.tr(
                        '忽略 Clash 等代理软件的 TUN 虚拟网卡，强制直连与打洞流量从物理网卡发出。仅对当前设备生效，主动端与被动端哪台开启了代理，就需在哪台设备上开启。')),
                    value: bypassNic,
                    onChanged: loading || !connectionPrefsLoaded
                        ? null
                        : (value) => setState(() => bypassNic = value)),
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

  Future<void> saveConnection(
      bool nextIpv6, bool nextTcp, bool nextBypass) async {
    if (!connectionPrefsLoaded) return;
    final previous = [ipv6, tcp, bypassNic];
    setState(() {
      ipv6 = nextIpv6;
      tcp = nextTcp;
      bypassNic = nextBypass;
      loading = true;
      error = null;
      saveMessage = null;
    });
    try {
      await widget.bridge.command('SaveConnectionPreferences',
          {
        'prefer_ipv6': ipv6,
        'prefer_tcp': tcp,
        'bypass_virtual_nic': bypassNic
      });
      if (mounted) setState(() => saveMessage = context.tr('已保存'));
    } catch (failure) {
      if (mounted) {
        setState(() {
          ipv6 = previous[0];
          tcp = previous[1];
          bypassNic = previous[2];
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
      setState(() => loading = false);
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
      setState(() => loading = false);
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
                        // 与主线邀请弹窗的奖励说明对齐：双方各得 1 个月 Pro、最多 20 次。
                        Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(
                                context.tr(
                                    '好友使用你的邀请码注册并首次登录客户端后，你们各获得 1 个月 Pro 会员；你最多可获得 20 次邀请奖励。'),
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall)),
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
                          onPressed: () => copyInvite(context,
                              '${invite[entry.key] ?? ''}', entry.value),
                          child: Text(context.tr(entry.value)))
                  ]));
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  /// 复制邀请码/邀请链接并给出明确反馈（对齐主线 App.vue 的 copyText）：
  /// 内容为空提示"暂无可复制内容"，成功与失败分别给出对应提示。
  Future<void> copyInvite(
      BuildContext context, String value, String label) async {
    final success = context.tr(
        label == '复制邀请码' ? '邀请码已复制' : '邀请链接已复制');
    final failed = context.tr(label == '复制邀请码'
        ? '复制邀请码失败: {error}'
        : '复制邀请链接失败: {error}');
    if (value.isEmpty) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(context.tr('暂无可复制内容'))));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(success)));
      }
    } catch (failure) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(
              content: Text(failed.replaceAll('{error}', failure.toString()))));
      }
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
      if (!ClientPlatform.isBrowserWeb) 6: '远程控制工具',
      if (ClientPlatform.isBrowserWeb) 7: 'Web 管理',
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
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(error!,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error)),
                        // 偏好/网络设置读取失败时提供显式"重试"入口。
                        if (loadFailed)
                          TextButton(
                              onPressed: loading ? null : load,
                              child: Text(context.tr('重试'))),
                      ])),
                Expanded(
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                      SizedBox(
                          width: 144,
                          child: SingleChildScrollView(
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
                          ]))),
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
                          heading('隧道选项', '配置本机的隧道连接偏好与直连网卡策略。'),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('优先使用 IPv6')),
                              subtitle: Text(context.tr(
                                  '优先尝试 IPv6，失败后自动回退 IPv4；连接较慢时可尝试关闭。仅由本机发起连接时生效。')),
                              value: ipv6,
                              onChanged: loading || !connectionPrefsLoaded
                                  ? null
                                  : (value) =>
                                      saveConnection(value, tcp, bypassNic)),
                          const Divider(),
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('优先使用 TCP')),
                              subtitle: Text(context.tr(
                                  'UDP 受限或不稳定时可尝试开启，失败后自动回退 UDP。仅由本机发起连接时生效。')),
                              value: tcp,
                              onChanged: loading || !connectionPrefsLoaded
                                  ? null
                                  : (value) =>
                                      saveConnection(ipv6, value, bypassNic)),
                          const Divider(),
                          // 绕过代理软件 TUN 虚拟网卡：仅作用于本机，哪台设备运行代理需在该设备开启。
                          DesktopToggleRow(
                              contentPadding: EdgeInsets.zero,
                              title: Text(context.tr('绕过虚拟网卡')),
                              subtitle: Text(context.tr(
                                  '忽略 Clash 等代理软件的 TUN 虚拟网卡，强制直连与打洞流量从物理网卡发出。仅对当前设备生效，主动端与被动端哪台开启了代理，就需在哪台设备上开启。')),
                              value: bypassNic,
                              onChanged: loading || !connectionPrefsLoaded
                                  ? null
                                  : (value) =>
                                      saveConnection(ipv6, tcp, value)),
                          if (saveMessage != null)
                            Text(saveMessage!,
                                style: TextStyle(
                                    color: FluentPalette.of(context).success)),
                          const SizedBox(height: 12),
                          Text(context.tr('修改后自动保存。已建立的隧道需断开重连后才会按新设置生效。'),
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
                            Text(context.tr('允许访问的局域网网段或主机')),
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
                        if (!ClientPlatform.isBrowserWeb && section == 6)
                          RemoteToolsForm(
                              bridge: widget.bridge,
                              onChanged: widget.onToolsChanged)
                        else
                          const SizedBox.shrink(),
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
