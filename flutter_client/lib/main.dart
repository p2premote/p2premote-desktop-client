import 'dart:async';
import 'package:flutter/foundation.dart';
import 'web_host.dart';
import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'account_form.dart';
import 'settings_form.dart';
import 'assistance_form.dart';
import 'auto_keep_form.dart';
import 'device_display.dart';
import 'connection_display.dart';
import 'localization.dart';
import 'client_style.dart';
import 'desktop_titlebar.dart';
import 'desktop_device_panel.dart';
import 'desktop_tunnel_panel.dart';
import 'ui_preferences.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    if (ClientPlatform.isBrowserWeb) {
      WidgetsBinding.instance.ensureSemantics();
    }
    await restoreUiPreferences();
  }
  runApp(const ClientApp());
}

class ClientApp extends StatelessWidget {
  const ClientApp({super.key, this.bridge});
  final ClientBridge? bridge;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Locale>(
      valueListenable: clientLocale,
      builder: (context, locale, _) => ValueListenableBuilder<ThemeMode>(
          valueListenable: clientThemeMode,
          builder: (context, themeMode, _) => MaterialApp(
                themeMode: themeMode,
                themeAnimationDuration:
                    ClientPlatform.isAndroid || ClientPlatform.isIOS
                        ? kThemeAnimationDuration
                        : WidgetsBinding.instance.platformDispatcher
                                .accessibilityFeatures.disableAnimations
                            ? Duration.zero
                            : const Duration(milliseconds: 150),
                themeAnimationCurve:
                    ClientPlatform.isAndroid || ClientPlatform.isIOS
                        ? Curves.linear
                        : fluentEaseOut,
                locale: locale,
                supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                title: 'p2pRemote',
                debugShowCheckedModeBanner: false,
                theme: clientTheme(Brightness.light,
                    mobile: ClientPlatform.isAndroid || ClientPlatform.isIOS),
                darkTheme: clientTheme(Brightness.dark,
                    mobile: ClientPlatform.isAndroid || ClientPlatform.isIOS),
                home: WebHost(child: ClientHome(bridge: bridge)),
              )));
}

class ClientHome extends StatefulWidget {
  const ClientHome({super.key, this.bridge});
  final ClientBridge? bridge;
  @override
  State<ClientHome> createState() => _ClientHomeState();
}

class _AliasDialog extends StatefulWidget {
  const _AliasDialog(
      {required this.initial, required this.desktop, required this.save});
  final String initial;
  final bool desktop;
  final Future<String?> Function(String) save;
  @override
  State<_AliasDialog> createState() => _AliasDialogState();
}

class _AliasDialogState extends State<_AliasDialog> {
  late final alias = TextEditingController(text: widget.initial);
  bool submitting = false;
  String? error;
  @override
  void dispose() {
    alias.dispose();
    super.dispose();
  }

  Future<void> save() async {
    setState(() {
      submitting = true;
      error = null;
    });
    final failure = await widget.save(alias.text.trim());
    if (!mounted) return;
    if (failure == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        submitting = false;
        error = failure;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(context.tr(widget.desktop ? '设置设备别名' : '修改设备备注')),
          content: SizedBox(
              width: 352,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                    controller: alias,
                    autofocus: true,
                    enabled: !submitting,
                    maxLength: 20,
                    decoration: InputDecoration(
                        labelText: context.tr(widget.desktop ? '设备别名' : '设备备注'),
                        hintText: context.tr('请输入设备别名'))),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ])),
          actions: [
            TextButton(
                onPressed: submitting ? null : () => Navigator.pop(context),
                child: Text(context.tr('取消'))),
            FilledButton(
                onPressed: submitting ? null : save,
                child: Text(context.tr(widget.desktop ? '确定' : '保存'))),
          ]);
}

class _ClientHomeState extends State<ClientHome> with WidgetsBindingObserver {
  late final bridge = widget.bridge ?? ClientBridge();
  final identifier = TextEditingController();
  final password = TextEditingController();
  Map<String, dynamic> status = {};
  List<Map<String, dynamic>> devices = [];
  List<Map<String, dynamic>> get orderedDevices {
    int rank(Map device) => device['device_id'] == status['device_id']
        ? 0
        : device['status'] == 'online'
            ? 1
            : 2;
    return [...devices]..sort((a, b) {
        final group = rank(a).compareTo(rank(b));
        return group != 0
            ? group
            : deviceDisplayName(a).compareTo(deviceDisplayName(b));
      });
  }

  String? error;
  String? refreshError;
  bool busy = false;
  bool refreshing = false;
  bool mobileSpeedTesting = false;
  Timer? timer;
  StreamSubscription<dynamic>? tunnelEvents;
  int? selectedDeviceId;
  bool showMobileConnection = false;
  bool mobileDeviceDetails = false;
  int workspace = 0;
  bool workspaceMotion = true;
  int mobileTab = 1;
  bool localeRestored = false;
  bool maximized = false;
  bool profileLoaded = false;
  Map? userProfile;
  bool loginAttempted = false;
  bool startupReady = false;
  bool serviceConnected = false;
  String startupStep = 'verifying_files';
  double startupProgress = 0;
  String? startupError;
  Future<void>? startupSettings;
  Future<void> windowsEventsQueue = Future<void>.value();
  int statusGeneration = 0;
  bool showPassword = false;
  bool? accountReset;
  bool loginPreferencesLoaded = false;
  bool desktopRegistrationChecked = false;
  bool loginPreferencesEdited = false;
  bool rememberMe = false;
  bool autoLogin = false;
  String? savedIdentifier;
  bool get desktop =>
      kIsWeb ||
      ClientPlatform.isWindows ||
      ClientPlatform.isMacOS ||
      ClientPlatform.isLinux;
  bool get backendUnavailable => ClientPlatform.isWindows && !serviceConnected;
  final workspaceScrollController = ScrollController();
  Set<String> knownApprovals = {};
  static const windowChannel = MethodChannel('top.p2premote/window');
  void Function()? openApprovalsDisposer;

  Future<void> _openApprovalsFromHost() async {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() => workspace = 0);
    await refresh();
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && workspaceScrollController.hasClients) {
        workspaceScrollController.animateTo(0,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (desktop) {
      clientLocale.addListener(syncWindowLocale);
      syncWindowLocale();
      restoreUiPreferences().catchError((Object failure) {
        if (failure is! MissingPluginException && mounted) {
          setState(() => error = failure.toString());
        }
      });
      if (!kIsWeb) {
        windowChannel.setMethodCallHandler((call) async {
          if (call.method == 'WindowStateChanged' && mounted) {
            setState(() => maximized = call.arguments == true);
          }
          if (call.method == 'OpenApprovals') {
            await _openApprovalsFromHost();
          }
        });
      }
      openApprovalsDisposer =
          registerClientOpenApprovalsHandler(_openApprovalsFromHost);
    }
    if (ClientPlatform.isBrowserWeb) {
      tunnelEvents = bridge.watchChanges().listen((event) {
        if (!mounted) return;
        if (event['kind'] == 'status') {
          final next = Map<String, dynamic>.from(event['data'] as Map);
          final accountChanged = status['logged_in'] != next['logged_in'] ||
              status['device_id'] != next['device_id'] ||
              status['service_session_id'] != next['service_session_id'];
          final approvals = (next['pending_inbound_approvals'] as List? ?? [])
              .map((request) => request['attempt_id'].toString())
              .toSet();
          if (approvals.difference(knownApprovals).isNotEmpty) {
            flashClientTitle();
          }
          knownApprovals = approvals;
          setState(() {
            status = next;
            refreshError = null;
          });
          if (accountChanged) unawaited(refresh());
        } else if (event['kind'] == 'disconnected') {
          setState(() => refreshError = context.tr('后台服务连接已断开，正在重连'));
        }
      });
    }
    if (ClientPlatform.isAndroid) {
      tunnelEvents = bridge.watchChanges().listen((event) {
        if (mounted) {
          final key =
              event['kind'] == 'speed_test' ? 'speed_test' : 'mobile_tunnel';
          setState(() {
            status = {...status, key: event['data']};
            if (event['kind'] == 'speed_test' &&
                (event['data'] as Map).isNotEmpty) {
              mobileSpeedTesting = false;
            }
            if (event['kind'] == 'tunnel' &&
                (event['data'] as Map)['state'] != 'connected') {
              mobileSpeedTesting = false;
            }
          });
        }
      }, onError: (Object failure) {
        if (mounted) setState(() => refreshError = failure.toString());
      });
    }
    if (ClientPlatform.isWindows) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          await windowChannel.invokeMethod<void>('WaitForFirstFrame');
        } on MissingPluginException {
          // Widget tests do not host a native window.
        }
        if (mounted) unawaited(startWindowsEvents());
      });
      timer = Timer.periodic(const Duration(seconds: 60), (_) => refresh());
    } else {
      refresh();
      timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    }
  }

  Future<void> startWindowsEvents() async {
    await tunnelEvents?.cancel();
    if (!mounted) return;
    setState(() {
      startupError = null;
      startupStep = 'verifying_files';
      startupProgress = 0;
      if (!startupReady) startupSettings = null;
    });
    late StreamSubscription<dynamic> subscription;
    subscription = bridge.watchChanges().listen((event) {
      windowsEventsQueue = windowsEventsQueue
          .then((_) => handleWindowsEvent(event))
          .catchError((Object failure) {
        if (mounted) setState(() => startupError = failure.toString());
      });
    }, onError: (Object failure) {
      if (mounted) {
        setState(() {
          serviceConnected = false;
          startupError = failure.toString();
        });
      }
    }, onDone: () {
      if (identical(tunnelEvents, subscription)) tunnelEvents = null;
    });
    tunnelEvents = subscription;
  }

  Future<void> handleWindowsEvent(Map<String, dynamic> event) async {
    if (!mounted) return;
    final data = event['data'] as Map? ?? {};
    switch (event['kind']) {
      case 'startup':
        setState(() {
          startupStep = data['step'] as String;
          startupProgress = (data['progress'] as num).toDouble() / 100;
        });
        if (!startupReady) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
        break;
      case 'startup_error':
        setState(() {
          serviceConnected = false;
          startupError = '${data['message']}';
        });
        break;
      case 'connection':
        setState(() => serviceConnected = data['connected'] == true);
        break;
      case 'status':
        final next = Map<String, dynamic>.from(data);
        final accountChanged = status['logged_in'] != next['logged_in'] ||
            status['device_id'] != next['device_id'] ||
            status['service_session_id'] != next['service_session_id'];
        if (accountChanged) statusGeneration++;
        if (next['logged_in'] != true) {
          desktopRegistrationChecked = false;
          profileLoaded = false;
          userProfile = null;
          devices = [];
        }
        setState(() => status = next);
        if (!localeRestored && next['locale'] is String) {
          clientLocale.value = next['locale'] == 'en'
              ? const Locale('en')
              : const Locale('zh', 'CN');
          localeRestored = true;
        }
        final ids = (next['pending_inbound_approvals'] as List? ?? [])
            .map((request) => request['attempt_id'].toString())
            .toSet();
        final added = ids.difference(knownApprovals);
        knownApprovals = ids;
        if (added.isNotEmpty) {
          await windowChannel.invokeMethod<bool>(
              'NotifyApproval', context.tr('收到连接请求，点击打开审批'));
        }
        if (!startupReady) {
          setState(() {
            startupStep = 'loading_settings';
            startupProgress = .92;
          });
          try {
            await (startupSettings ??= loadLoginPreferences());
            if (!mounted) return;
            setState(() {
              startupStep = 'complete';
              startupProgress = 1;
            });
            await Future<void>.delayed(const Duration(milliseconds: 240));
            if (!mounted) return;
            setState(() {
              startupReady = true;
            });
          } catch (failure) {
            if (mounted) setState(() => startupError = failure.toString());
            return;
          }
        }
        if (accountChanged || event['initial'] == true) unawaited(refresh());
        break;
    }
  }

  Future<void> loadLoginPreferences() async {
    final preferences = await bridge.value('GetLoginPreferences') as Map;
    final saved = await bridge.value('GetSavedLogin') as Map?;
    if (!mounted) return;
    if (!loginPreferencesEdited && !busy) {
      rememberMe = preferences['remember_me'] == true;
      autoLogin = rememberMe && preferences['auto_login'] == true;
    }
    savedIdentifier = saved?['identifier'] as String?;
    if (identifier.text.isEmpty && savedIdentifier != null) {
      identifier.text = savedIdentifier!;
    }
    loginPreferencesLoaded = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    tunnelEvents?.cancel();
    timer?.cancel();
    if (desktop) {
      clientLocale.removeListener(syncWindowLocale);
      openApprovalsDisposer?.call();
      windowChannel.setMethodCallHandler(null);
    }
    workspaceScrollController.dispose();
    identifier.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (ClientPlatform.isWindows && state == AppLifecycleState.resumed) {
      refresh();
      return;
    }
    if (!ClientPlatform.isAndroid) return;
    timer?.cancel();
    if (state == AppLifecycleState.resumed) {
      timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
      restoreTunnel();
    }
  }

  Future<void> restoreTunnel() async {
    try {
      await bridge.command('RefreshTunnelStatus');
    } catch (failure) {
      if (mounted) setState(() => refreshError = failure.toString());
    }
    await refresh();
  }

  Future<void> refresh() async {
    if (refreshing || busy) return;
    if (ClientPlatform.isWindows && (!startupReady || !serviceConnected)) {
      return;
    }
    final generation = statusGeneration;
    refreshing = true;
    try {
      var next = ClientPlatform.isWindows
          ? status
          : Map<String, dynamic>.from(await bridge.value('Status') as Map);
      String? registrationFailure;
      if (desktop && next['logged_in'] != true) {
        desktopRegistrationChecked = false;
        profileLoaded = false;
        userProfile = null;
      }
      if (desktop && status['logged_in'] == true && next['logged_in'] != true) {
        loginPreferencesLoaded = false;
        savedIdentifier = null;
        identifier.clear();
        password.clear();
      }
      if (desktop && !loginPreferencesLoaded) await loadLoginPreferences();
      if (desktop &&
          next['logged_in'] == true &&
          next['device_registration_error'] == null &&
          !desktopRegistrationChecked) {
        desktopRegistrationChecked = true;
        try {
          await bridge.command('RegisterDevice');
        } catch (failure) {
          registrationFailure = failure.toString();
        }
        next = ClientPlatform.isWindows
            ? status
            : Map<String, dynamic>.from(await bridge.value('Status') as Map);
      }
      if (!localeRestored && next['locale'] is String) {
        clientLocale.value = next['locale'] == 'en'
            ? const Locale('en')
            : const Locale('zh', 'CN');
        localeRestored = true;
      }
      List<Map<String, dynamic>> nextDevices = [];
      if (next['logged_in'] == true) {
        if (desktop && !profileLoaded) {
          try {
            userProfile = await bridge.value('GetUserProfile') as Map?;
            profileLoaded = true;
          } catch (_) {
            userProfile = null;
          }
        }
        dynamic result = await bridge.value('GetDeviceList');
        if (result is Map) result = result['data'];
        nextDevices = (result as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
      if (mounted &&
          (!ClientPlatform.isWindows || generation == statusGeneration)) {
        setState(() {
          if (!ClientPlatform.isWindows) status = next;
          devices = nextDevices;
          refreshError = (ClientPlatform.isWindows
                      ? status
                      : next)['device_registration_error'] ==
                  null
              ? registrationFailure
              : null;
        });
        if (desktop &&
            !ClientPlatform.isWindows &&
            !ClientPlatform.isBrowserWeb) {
          final ids = (next['pending_inbound_approvals'] as List? ?? [])
              .map((request) => request['attempt_id'].toString())
              .toSet();
          final newRequests = ids.difference(knownApprovals);
          knownApprovals = ids;
          if (newRequests.isNotEmpty) {
            await notifyClientApproval(context.tr('收到连接请求，点击打开审批'));
          }
        }
      }
    } catch (failure) {
      if (mounted) setState(() => refreshError = failure.toString());
    } finally {
      refreshing = false;
      if (mounted &&
          ClientPlatform.isWindows &&
          generation != statusGeneration) {
        unawaited(refresh());
      }
    }
  }

  Future<void> openExternal(String url) async {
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

  Future<void> syncWindowLocale() async {
    if (ClientPlatform.isWindows) {
      await windowChannel.invokeMethod<void>(
          'SetWindowLocale', clientLocale.value.languageCode);
    }
  }

  Map? sessionFor(dynamic peer) => (status['wgvpn_sessions'] as List? ?? [])
      .cast<Map>()
      .where((s) => s['peer_device_id'] == peer)
      .firstOrNull;
  Map? jobFor(dynamic peer) => (status['active_tunnel_jobs'] as List? ?? [])
      .cast<Map>()
      .where((s) => s['peer_device_id'] == peer && s['state'] != 'succeeded')
      .firstOrNull;

  bool peerReady(dynamic peer) {
    final session = sessionFor(peer);
    return session != null && desktopSessionReady(session);
  }

  Future<void> retryWithoutTcp(Map<String, dynamic> device) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final preferences = await bridge.value('GetConnectionPreferences') as Map;
      await bridge.command('SaveConnectionPreferences', {
        'prefer_ipv6': preferences['prefer_ipv6'] == true,
        'prefer_tcp': false
      });
      await bridge
          .command('StopActiveTunnel', {'peer_device_id': device['device_id']});
      await bridge.command('StartActiveTunnelJob', {
        'peer_device_id': device['device_id'],
        'peer_device_uuid': device['device_uuid'] ?? device['uuid'] ?? ''
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
    await refresh();
  }

  Future<void> deleteDevice(Map device) async {
    final confirmed = await showClientDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
                title: Text(context.tr('删除设备')),
                content: Text(context
                    .tr('确定要删除设备"{name}"吗？删除后无法恢复。')
                    .replaceAll('{name}',
                        '${device['device_alias'] ?? device['device_name']}')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(context.tr('取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(context.tr('删除设备')))
                ]));
    if (confirmed == true) {
      await perform('DeleteDevice', {'device_id': device['device_id']});
    }
  }

  Future<void> disconnectSession(Map session) async {
    final active = session['is_active'] == true;
    final peer = devices
        .where((d) => d['device_id'] == session['peer_device_id'])
        .firstOrNull;
    var keep = (status['auto_keep_statuses'] as List? ?? []).cast<Map>().any(
        (entry) =>
            entry['target_device_id'] == session['peer_device_id'] &&
            entry['enabled'] == true);
    var submitting = false;
    String? dialogError;
    await showClientDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: Text(context.tr('断开隧道？')),
                  content: SizedBox(
                      width: 392,
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(context
                                .tr('确定要断开与“{name}”的隧道吗？当前通过该隧道的连接会立即中断。')
                                .replaceAll(
                                    '{name}',
                                    peer == null
                                        ? '${session['peer_device_id']}'
                                        : deviceDisplayName(peer))),
                            const SizedBox(height: 18),
                            if (active) ...[
                              CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  value: keep,
                                  title: Text(context.tr('自动保持隧道')),
                                  onChanged: submitting ||
                                          (!keep &&
                                              userProfile?['is_pro'] != true)
                                      ? null
                                      : (value) =>
                                          update(() => keep = value == true)),
                              Text(
                                  context.tr(keep
                                      ? '断开后，系统将自动重新建立隧道。'
                                      : '断开后，系统不会自动重新建立隧道。'),
                                  style: Theme.of(context).textTheme.bodySmall),
                            ] else
                              Text(context.tr('断开后，对方不会自动重新连接。对方需要手动重新建立隧道。'),
                                  style: Theme.of(context).textTheme.bodySmall),
                            if (dialogError != null)
                              Text(dialogError!,
                                  style: TextStyle(
                                      color:
                                          Theme.of(context).colorScheme.error)),
                          ])),
                  actions: [
                    TextButton(
                        onPressed: submitting
                            ? null
                            : () => Navigator.pop(dialogContext),
                        child: Text(context.tr('取消'))),
                    FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).colorScheme.error,
                            foregroundColor:
                                Theme.of(context).colorScheme.onError),
                        onPressed: submitting
                            ? null
                            : () async {
                                update(() {
                                  submitting = true;
                                  dialogError = null;
                                });
                                await perform(
                                    active
                                        ? 'DisconnectActiveTunnel'
                                        : 'StopTunnel',
                                    active
                                        ? {
                                            'peer_device_id':
                                                session['peer_device_id'],
                                            'auto_keep_enabled': keep
                                          }
                                        : {
                                            'source_device_id':
                                                session['peer_device_id']
                                          });
                                if (!dialogContext.mounted) return;
                                if (error == null) {
                                  Navigator.pop(dialogContext);
                                } else {
                                  update(() {
                                    submitting = false;
                                    dialogError = error;
                                  });
                                }
                              },
                        child: Text(
                            context.tr(keep && active ? '断开并重新建立' : '断开隧道')))
                  ],
                )));
  }

  Future<void> perform(String command, [Map<String, dynamic>? content]) async {
    if (ClientPlatform.isWindows && !serviceConnected) {
      setState(() => error = context.tr('后台服务连接已断开，正在重连…'));
      return;
    }
    final remember = rememberMe;
    final automatic = remember && autoLogin;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (command == 'TestTunnelSpeed' && ClientPlatform.isAndroid) {
        setState(() => mobileSpeedTesting = true);
      }
      final response = await bridge.command(command, content);
      if (desktop &&
          (command == 'RegisterDevice' || command == 'ResumeSavedSession')) {
        desktopRegistrationChecked = true;
      }
      if (command == 'Logout' && mounted) {
        identifier.clear();
        password.clear();
        setState(() {
          selectedDeviceId = null;
          showMobileConnection = false;
          mobileDeviceDetails = false;
          mobileTab = 1;
          workspace = 0;
          savedIdentifier = null;
          desktopRegistrationChecked = false;
          loginPreferencesLoaded = false;
          loginPreferencesEdited = false;
        });
      }
      if (command == 'TestTunnelSpeed' &&
          !ClientPlatform.isAndroid &&
          mounted) {
        final values = (response['c'] as Map)['data'] as Map;
        showClientDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
                  title: Text(context.tr('测速结果')),
                  content: speedSummary(values),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.tr('关闭')))
                  ],
                ));
      }
      if (command == 'Login') {
        password.clear();
        if (desktop) {
          await bridge.command('SaveLoginSettings', {
            'identifier': content!['identifier'],
            'remember_me': remember,
            'auto_login': automatic,
          });
          desktopRegistrationChecked = true;
          await bridge.command('RegisterDevice');
        }
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          error = failure.toString();
          mobileSpeedTesting = false;
          if (command == 'ResumeSavedSession') {
            loginPreferencesLoaded = false;
            savedIdentifier = null;
          }
          if (command == 'StartActiveTunnelJob' && ClientPlatform.isAndroid) {
            showMobileConnection = false;
          }
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
    await refresh();
  }

  void login() {
    if (desktop &&
        password.text.isEmpty &&
        rememberMe &&
        savedIdentifier != null &&
        identifier.text.trim() == savedIdentifier) {
      perform('ResumeSavedSession', {'auto_login': autoLogin});
      return;
    }
    if (identifier.text.trim().isEmpty || password.text.isEmpty) {
      setState(() => loginAttempted = true);
      return;
    }
    perform('Login',
        {'identifier': identifier.text.trim(), 'password': password.text});
  }

  Widget startupPanel() {
    final steps = {
      'verifying_files': '正在校验必要文件...',
      'checking_service': '正在检查后台服务...',
      'connecting_events': '正在连接后台事件...',
      'ready': '运行环境已就绪',
      'loading_settings': '正在加载客户端设置...',
      'complete': '启动完成',
    };
    return Center(
        child: SizedBox(
            width: 560,
            child: FluentCard(
                child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 38, vertical: 34),
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const ClientLogo(size: 42),
                          const SizedBox(height: 16),
                          Text(context.tr('正在准备运行环境'),
                              style: desktopHeadingStyle(context, 24)),
                          const SizedBox(height: 8),
                          Text(
                              context.tr(startupError != null
                                  ? '初始化检测失败'
                                  : steps[startupStep] ?? '正在准备运行环境'),
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          const SizedBox(height: 28),
                          TweenAnimationBuilder<double>(
                              tween:
                                  Tween<double>(begin: 0, end: startupProgress),
                              duration: clientMotionDuration(
                                  context, startupProgress == 1 ? 240 : 120),
                              curve: Curves.ease,
                              builder: (context, value, _) => Row(children: [
                                    Expanded(
                                        child: ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(100),
                                            child: LinearProgressIndicator(
                                                value: value,
                                                minHeight: 10,
                                                color: startupError != null
                                                    ? Theme.of(context)
                                                        .colorScheme
                                                        .error
                                                    : value == 1
                                                        ? FluentPalette.of(
                                                                context)
                                                            .success
                                                        : Theme.of(context)
                                                            .colorScheme
                                                            .primary,
                                                backgroundColor:
                                                    FluentPalette.of(context)
                                                        .stroke))),
                                    const SizedBox(width: 8),
                                    SizedBox(
                                        width: 38,
                                        child: startupError != null ||
                                                value == 1
                                            ? Icon(
                                                startupError != null
                                                    ? Icons.cancel
                                                    : Icons.check_circle,
                                                size: 16,
                                                color: startupError != null
                                                    ? FluentPalette.of(context)
                                                        .danger
                                                    : FluentPalette.of(context)
                                                        .success)
                                            : Text('${(value * 100).round()}%',
                                                style: TextStyle(
                                                    fontSize: 16,
                                                    color: FluentPalette.of(
                                                            context)
                                                        .regular))),
                                  ])),
                          const SizedBox(height: 18),
                          if (startupError != null) ...[
                            const SizedBox(height: 12),
                            SelectableText(startupError!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.error)),
                            const SizedBox(height: 16),
                            FilledButton(
                                onPressed: startWindowsEvents,
                                child: Text(context.tr('重新检查'))),
                          ],
                        ])))));
  }

  Widget connectionBanner() => Material(
      color: Color.alphaBlend(
          FluentPalette.of(context).warning.withOpacity(.12),
          FluentPalette.of(context).surface),
      child: Container(
          decoration: BoxDecoration(
              border: Border(
                  bottom: BorderSide(
                      color:
                          FluentPalette.of(context).warning.withOpacity(.32)))),
          padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
          child: DefaultTextStyle.merge(
              style: const TextStyle(fontSize: 13),
              child: Row(children: [
                const Icon(Icons.info_outline, size: 16),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(context.tr(!serviceConnected
                        ? '后台服务连接已断开，正在重连…'
                        : '网络连接已断开，正在恢复连接…'))),
                if (!serviceConnected)
                  TextButton(
                      style: TextButton.styleFrom(
                          foregroundColor: FluentPalette.of(context).warning,
                          textStyle: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                      onPressed: startWindowsEvents,
                      child: Text(context.tr('重新检查'))),
              ]))));

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !ClientPlatform.isAndroid ||
          (!mobileDeviceDetails && !showMobileConnection),
      onPopInvoked: (didPop) {
        if (!didPop) mobileBack();
      },
      child: DesktopResizeFrame(
          maximized: maximized,
          child: Scaffold(
            appBar: desktop
                ? DesktopTitlebar(
                    maximized: maximized,
                    user: status['logged_in'] == true
                        ? userProfile ??
                            {
                              'username': savedIdentifier ?? identifier.text,
                              'member_level': '—'
                            }
                        : null,
                    onHelp: () => openExternal(
                        'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs'),
                    onSettings: () => showClientDialog<void>(
                        transitionMilliseconds: 300,
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => SettingsForm(
                            bridge: bridge,
                            loggedIn: status['logged_in'] == true)),
                    onLogout: () => perform('Logout'),
                    onError: (message) => setState(() => error = message))
                : ClientPlatform.isAndroid &&
                        status['logged_in'] == true &&
                        !mobileDeviceDetails
                    ? null
                    : AppBar(
                        leading: ClientPlatform.isAndroid &&
                                (mobileDeviceDetails || showMobileConnection)
                            ? BackButton(onPressed: mobileBack)
                            : null,
                        title: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClientLogo(size: 25),
                              SizedBox(width: 9),
                              Text('p2pRemote')
                            ]),
                        actions: [
                            IconButton(
                                icon: const Icon(Icons.translate),
                                tooltip: '中文 / English',
                                onPressed: () {
                                  localeRestored = true;
                                  final locale =
                                      clientLocale.value.languageCode == 'zh'
                                          ? 'en'
                                          : 'zh-CN';
                                  clientLocale.value = locale == 'en'
                                      ? const Locale('en')
                                      : const Locale('zh', 'CN');
                                  perform('SetLocale', {'locale': locale});
                                }),
                            if (desktop && status['logged_in'] != true)
                              TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => showClientDialog<void>(
                                          context: context,
                                          builder: (_) =>
                                              AssistanceForm(bridge: bridge)),
                                  child: Text(context.tr('远程协助'))),
                            IconButton(
                                onPressed: busy
                                    ? null
                                    : () => showClientDialog<void>(
                                        context: context,
                                        builder: (_) =>
                                            SettingsForm(bridge: bridge)),
                                icon: const Icon(Icons.settings_outlined),
                                tooltip: context.tr('设置')),
                            if (!ClientPlatform.isAndroid)
                              IconButton(
                                  onPressed: busy ? null : refresh,
                                  icon: const Icon(Icons.refresh),
                                  tooltip: context.tr('刷新')),
                            if (status['logged_in'] == true &&
                                !ClientPlatform.isAndroid)
                              TextButton(
                                  onPressed:
                                      busy ? null : () => perform('Logout'),
                                  child: Text(context.tr('退出账号'))),
                            if (ClientPlatform.isAndroid)
                              PopupMenuButton<String>(
                                enabled: !busy,
                                onSelected: (action) {
                                  if (action == 'refresh') refresh();
                                  if (action == 'logout') perform('Logout');
                                },
                                itemBuilder: (context) => [
                                  PopupMenuItem(
                                      value: 'refresh',
                                      child: Text(context.tr('刷新'))),
                                  if (status['logged_in'] == true)
                                    PopupMenuItem(
                                        value: 'logout',
                                        child: Text(context.tr('退出账号'))),
                                ],
                              ),
                          ]),
            bottomNavigationBar:
                ClientPlatform.isAndroid && status['logged_in'] == true
                    ? NavigationBar(
                        selectedIndex: mobileTab,
                        onDestinationSelected: (index) => setState(() {
                              mobileTab = index;
                              showMobileConnection = index == 0;
                              mobileDeviceDetails = false;
                            }),
                        destinations: [
                            NavigationDestination(
                                icon: const Icon(Icons.link),
                                label: context.tr('连接')),
                            NavigationDestination(
                                icon: const Icon(Icons.devices_outlined),
                                label: context.tr('设备')),
                            NavigationDestination(
                                icon: const Icon(Icons.person_outline),
                                label: context.tr('我的')),
                          ])
                    : null,
            body: SafeArea(
                child: Column(children: [
              if (ClientPlatform.isWindows &&
                  startupReady &&
                  (!serviceConnected ||
                      (status['logged_in'] == true &&
                          status['ws_connected'] == false)))
                connectionBanner(),
              Expanded(
                  child: Center(
                      child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: double.infinity),
                child: LayoutBuilder(builder: (context, constraints) {
                  if (ClientPlatform.isWindows && !startupReady) {
                    return startupPanel();
                  }
                  if (status['logged_in'] == true && ClientPlatform.isAndroid) {
                    return mobileWorkspace();
                  }
                  if (status['logged_in'] == true && desktop) {
                    return Row(children: [
                      WorkspaceNavigation(
                          selected: workspace,
                          onSelect: (index) => setState(() {
                                workspaceMotion = true;
                                workspace = index;
                              }),
                          onKeyboardSelect: (index) => setState(() {
                                workspaceMotion = false;
                                workspace = index;
                              })),
                      Expanded(
                          child: AnimatedSwitcher(
                              duration: clientMotionDuration(
                                  context, workspaceMotion ? 120 : 0),
                              switchInCurve: fluentEaseOut,
                              switchOutCurve: fluentEaseOut.flipped,
                              child: KeyedSubtree(
                                  key: ValueKey(workspace),
                                  child: workspace == 1
                                      ? AssistanceForm(
                                          bridge: bridge,
                                          available: !backendUnavailable,
                                          embedded: true,
                                          status: status,
                                          devices: devices,
                                          onNetworkHelp: () => openExternal(
                                              'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs/improve-p2p-success#reduce-nat'))
                                      : workspace == 2
                                          ? DesktopTunnelPanel(
                                              status: status,
                                              devices: devices,
                                              busy: busy || backendUnavailable,
                                              onRefresh: refresh,
                                              onDisconnect: disconnectSession,
                                              onRetry: (session) async {
                                                final peer = devices
                                                    .where((d) =>
                                                        d['device_id'] ==
                                                        session[
                                                            'peer_device_id'])
                                                    .firstOrNull;
                                                await perform(
                                                    'StopActiveTunnel', {
                                                  'peer_device_id':
                                                      session['peer_device_id'],
                                                });
                                                if (error == null) {
                                                  await perform(
                                                      'StartActiveTunnelJob', {
                                                    'peer_device_id': session[
                                                        'peer_device_id'],
                                                    'peer_device_uuid':
                                                        peer?['device_uuid'] ??
                                                            peer?['uuid'] ??
                                                            ''
                                                  });
                                                }
                                              },
                                              onCopy: copyAddress)
                                          : desktopWorkspace()))),
                    ]);
                  }
                  if (desktop && accountReset != null) {
                    return AccountForm(
                        reset: accountReset!,
                        bridge: bridge,
                        embedded: true,
                        onBack: () => setState(() => accountReset = null));
                  }
                  return LoginFrame(
                      child: ListView(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          controller: workspaceScrollController,
                          padding: EdgeInsets.fromLTRB(
                              desktop ? 42 : 24, 26, desktop ? 42 : 24, 34),
                          children: [
                        if (busy) const LinearProgressIndicator(),
                        if (error != null || refreshError != null)
                          FluentCard(
                              child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: SelectableText(error ?? refreshError!,
                                      style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .error)))),
                        if (status['logged_in'] != true) ...[
                          Column(children: [
                            const ClientLogo(size: 36),
                            const SizedBox(height: 10),
                            Column(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Text('p2pRemote',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall
                                          ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: desktop &&
                                                      clientLocale.value
                                                              .languageCode ==
                                                          'en'
                                                  ? -.24
                                                  : null)),
                                  const SizedBox(height: 4),
                                  Text(
                                      context.tr(desktop
                                          ? '远程桌面连接客户端'
                                          : '手机端 P2P 连接客户端'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                              fontSize: desktop ? 14 : null)),
                                ])
                          ]),
                          const SizedBox(height: 28),
                          TextField(
                              controller: identifier,
                              onChanged: (_) => setState(() {}),
                              decoration: InputDecoration(
                                  prefixIconConstraints: desktop
                                      ? const BoxConstraints.tightFor(
                                          width: 36, height: 42)
                                      : null,
                                  hintText:
                                      context.tr(desktop ? '邮箱或用户名' : '用户名或邮箱'),
                                  errorText: loginAttempted &&
                                          identifier.text.trim().isEmpty
                                      ? context.tr('请输入邮箱或用户名')
                                      : null,
                                  prefixIcon: const SizedBox(
                                      width: 36,
                                      child: Center(
                                          child:
                                              SourceIcon('User', size: 16))))),
                          const SizedBox(height: 18),
                          TextField(
                              controller: password,
                              onChanged: (_) {
                                if (loginAttempted) setState(() {});
                              },
                              obscureText: !showPassword,
                              decoration: InputDecoration(
                                  prefixIconConstraints: desktop
                                      ? const BoxConstraints.tightFor(
                                          width: 36, height: 42)
                                      : null,
                                  suffixIconConstraints: desktop
                                      ? const BoxConstraints.tightFor(
                                          width: 36, height: 42)
                                      : null,
                                  hintText: desktop &&
                                          rememberMe &&
                                          savedIdentifier != null &&
                                          identifier.text.trim() ==
                                              savedIdentifier
                                      ? '●●●●●●●●●●●●'
                                      : context.tr('密码'),
                                  errorText: loginAttempted && password.text.isEmpty
                                      ? context.tr('请输入密码')
                                      : null,
                                  suffixIcon: IconButton(
                                      tooltip: context
                                          .tr(showPassword ? '隐藏密码' : '显示密码'),
                                      icon: SourceIcon(
                                          showPassword ? 'Hide' : 'View',
                                          size: 16),
                                      onPressed: () => setState(
                                          () => showPassword = !showPassword)),
                                  prefixIcon:
                                      const SizedBox(width: 36, child: Center(child: SourceIcon('Lock', size: 16)))),
                              onSubmitted: (_) => login()),
                          if (desktop) ...[
                            Row(children: [
                              Expanded(
                                  child: CheckboxListTile(
                                dense: true,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                contentPadding: EdgeInsets.zero,
                                title: Text(context.tr('记住密码')),
                                value: rememberMe,
                                onChanged: busy
                                    ? null
                                    : (value) => setState(() {
                                          loginPreferencesEdited = true;
                                          rememberMe = value == true;
                                          if (!rememberMe) autoLogin = false;
                                        }),
                              )),
                              Expanded(
                                  child: CheckboxListTile(
                                dense: true,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                contentPadding: EdgeInsets.zero,
                                title: Text(context.tr('自动登录')),
                                value: autoLogin,
                                onChanged: busy || !rememberMe
                                    ? null
                                    : (value) => setState(() {
                                          loginPreferencesEdited = true;
                                          autoLogin = value == true;
                                        }),
                              )),
                            ]),
                          ],
                          const SizedBox(height: 24),
                          SizedBox(
                              height: desktop ? 42 : null,
                              child: FilledButton(
                                  onPressed:
                                      busy || backendUnavailable ? null : login,
                                  child: Text(context.tr('登录')))),
                          Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Expanded(
                                    child: TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => openAccount(false),
                                        child: Text(context.tr('注册账号'),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis))),
                                const Text('|'),
                                Expanded(
                                    child: TextButton(
                                        onPressed: busy
                                            ? null
                                            : () => openAccount(true),
                                        child: Text(
                                            context
                                                .tr(desktop ? '忘记密码' : '找回密码'),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis))),
                              ]),
                        ] else ...[
                          ...approvalCards(),
                          if (needsRegistration) registrationCard(),
                          Text(context.tr('我的设备'),
                              style:
                                  Theme.of(context).textTheme.headlineMedium),
                          if (devices.isEmpty) Text(context.tr('账号下暂无设备')),
                          ...devices.map(deviceCard),
                        ],
                        ...connectionCards(),
                      ]));
                }),
              )))
            ])),
          )));

  void mobileBack() => setState(() {
        if (showMobileConnection) {
          showMobileConnection = false;
        } else {
          mobileDeviceDetails = false;
        }
        if (mobileTab == 0) mobileTab = 1;
      });

  Widget tunnelWorkspace() => ListView(
          controller: workspaceScrollController,
          padding: const EdgeInsets.all(24),
          children: [
            SectionHeading(context.tr('隧道状态'),
                subtitle: context.tr('查看当前连接与连接任务')),
            ...approvalCards(),
            ...connectionCards(),
            if ((status['active_tunnel_jobs'] as List? ?? []).isEmpty &&
                (status['wgvpn_sessions'] as List? ?? []).isEmpty)
              ClientPanel(
                  child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 60),
                      child: Column(children: [
                        Icon(Icons.link_off,
                            size: 44,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant),
                        const SizedBox(height: 16),
                        Text(context.tr('暂无活动连接'))
                      ]))),
          ]);

  Widget mobileProfile() {
    final local =
        devices.where((d) => d['device_id'] == status['device_id']).firstOrNull;
    return ListView(padding: const EdgeInsets.all(18), children: [
      SectionHeading(context.tr('我的'), subtitle: context.tr('账号与本机设置')),
      ClientPanel(
          child: Row(children: [
        const ClientLogo(size: 46),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${status['username'] ?? savedIdentifier ?? 'p2pRemote'}',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(local == null ? context.tr('本机') : deviceDisplayName(local)),
        ]))
      ])),
      if (local != null)
        ClientPanel(
            title: context.tr('设备信息'),
            child: Column(children: [
              InformationGrid({
                context.tr('设备名称'): '${local['device_name'] ?? ''}',
                context.tr('系统版本'): '${local['system_version'] ?? ''}',
                'UUID': '${local['device_uuid'] ?? local['uuid'] ?? ''}'
              }),
              Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                      onPressed: busy ? null : () => renameDevice(local),
                      child: Text(context.tr('修改备注')))),
            ])),
      FluentCard(
          child: ListTile(
              leading: const Icon(Icons.tune),
              title: Text(context.tr('连接设置')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showClientDialog<void>(
                  context: context,
                  builder: (_) => SettingsForm(bridge: bridge)))),
      FluentCard(
          child: ListTile(
              leading: const Icon(Icons.translate),
              title: const Text('中文 / English'),
              trailing: Text(
                  clientLocale.value.languageCode == 'zh' ? '简体中文' : 'English'),
              onTap: () {
                localeRestored = true;
                final locale =
                    clientLocale.value.languageCode == 'zh' ? 'en' : 'zh-CN';
                clientLocale.value = locale == 'en'
                    ? const Locale('en')
                    : const Locale('zh', 'CN');
                perform('SetLocale', {'locale': locale});
              })),
      const SizedBox(height: 12),
      OutlinedButton.icon(
          onPressed: busy ? null : () => perform('Logout'),
          icon: const Icon(Icons.logout),
          label: Text(context.tr('退出账号'))),
    ]);
  }

  Widget mobileConnectPage() {
    final mobile = status['mobile_tunnel'] as Map?;
    final peerId = mobileTunnelActive(mobile ?? {})
        ? (mobile?['peer_device_id'])
        : selectedDeviceId;
    final target = devices
        .where((d) =>
            d['device_id'] == peerId && d['device_id'] != status['device_id'])
        .firstOrNull;
    return ListView(padding: const EdgeInsets.all(18), children: [
      SectionHeading(context.tr('连接'), subtitle: context.tr('手机端主动连接')),
      if (error != null || refreshError != null)
        ClientPanel(
            child: SelectableText(error ?? refreshError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ClientPanel(
          title: context.tr('目标设备'),
          child: InkWell(
              hoverDuration: clientMotionDuration(context, 120),
              onTap: () => setState(() {
                    mobileTab = 1;
                    showMobileConnection = false;
                    mobileDeviceDetails = false;
                  }),
              child: Row(children: [
                if (target != null)
                  DeviceAvatar(target, size: 48)
                else
                  const Icon(Icons.devices_outlined, size: 38),
                const SizedBox(width: 14),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(
                          target == null
                              ? context.tr('请选择连接设备')
                              : deviceDisplayName(target),
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 17)),
                      const SizedBox(height: 6),
                      Text(
                          target == null
                              ? context.tr('从设备列表选择连接目标')
                              : '${target['device_type'] ?? ''} · ${context.tr(target['status'] == 'online' ? '在线' : '离线')}',
                          style: Theme.of(context).textTheme.bodySmall),
                    ])),
                const Icon(Icons.chevron_right),
              ]))),
      if (mobile != null &&
          mobile['state'] != null &&
          mobile['state'] != 'idle')
        ...connectionCards()
      else ...[
        FilledButton.icon(
            onPressed: busy ||
                    target == null ||
                    !canConnectDevice(target, status['device_id'])
                ? null
                : () => perform('StartActiveTunnelJob', {
                      'peer_device_id': target['device_id'],
                      'peer_device_name': deviceDisplayName(target),
                      'peer_device_uuid':
                          target['device_uuid'] ?? target['uuid'] ?? '',
                    }),
            icon: const Icon(Icons.link),
            label: Text(context.tr('连接'))),
        const SizedBox(height: 20),
        ClientPanel(
            title: context.tr('流量与延迟'),
            child: InformationGrid({
              context.tr('下载'): '—',
              context.tr('上传'): '—',
              context.tr('延迟'): '—'
            })),
      ],
    ]);
  }

  Widget mobileWorkspace() {
    if (mobileTab == 2) return mobileProfile();
    if (mobileTab == 0) return mobileConnectPage();
    final selected = devices
        .where((device) => device['device_id'] == selectedDeviceId)
        .firstOrNull;
    final tunnel = status['mobile_tunnel'] as Map?;
    return ListView(padding: const EdgeInsets.all(16), children: [
      if (busy) const LinearProgressIndicator(),
      if (error != null || refreshError != null)
        FluentCard(
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: SelectableText(error ?? refreshError!,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error)))),
      if ((selected != null && mobileDeviceDetails) ||
          showMobileConnection) ...[
        Text(
            selected != null ? deviceDisplayName(selected) : context.tr('当前连接'),
            style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 16),
        if (!showMobileConnection && selected != null) ...[
          deviceCard(selected),
          Text(
              '${selected['device_type'] ?? ''}  ${selected['system_version'] ?? ''}'),
          if (selected['lan_ip'] != null)
            SelectableText('${context.tr('局域网地址')} ${selected['lan_ip']}'),
          if (selected['public_ip'] != null)
            SelectableText('${context.tr('公网地址')} ${selected['public_ip']}'),
          if (tunnel?['peer_device_id'] == selectedDeviceId)
            TextButton(
                onPressed: () => setState(() => showMobileConnection = true),
                child: Text(context.tr('查看连接'))),
        ] else
          ...connectionCards(),
      ] else ...[
        if (needsRegistration) registrationCard(),
        if (tunnel != null &&
            mobileTunnelActive(tunnel) &&
            tunnel['peer_device_id'] != null)
          FluentCard(
              child: ListTile(
            title: Text(context.tr('当前连接')),
            subtitle: Text(context.tr(mobileTunnelStateLabel(tunnel))),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() {
              selectedDeviceId = tunnel['peer_device_id'] as int;
              showMobileConnection = true;
              mobileTab = 0;
            }),
          )),
        SectionHeading(context.tr('设备'),
            subtitle: '${devices.length} · ${context.tr('我的设备')}',
            trailing: IconButton(
                onPressed: busy ? null : refresh,
                icon: const Icon(Icons.refresh),
                tooltip: context.tr('刷新'))),
        if (devices.isEmpty) Text(context.tr('账号下暂无设备')),
        for (final device in orderedDevices)
          Card(
              color: device['device_id'] == status['device_id']
                  ? Theme.of(context).colorScheme.primary.withOpacity(.07)
                  : null,
              shape: device['device_id'] == status['device_id']
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(.5)))
                  : null,
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                leading: DeviceAvatar(device),
                title: Text(deviceDisplayName(device)),
                subtitle:
                    Text(context.tr(device['device_id'] == status['device_id']
                        ? '本机'
                        : device['status'] == 'online'
                            ? '在线'
                            : '离线')),
                trailing: StatusBadge(
                    context.tr(device['device_id'] == status['device_id']
                        ? '本机'
                        : device['status'] == 'online'
                            ? '在线'
                            : '离线'),
                    online: device['status'] == 'online',
                    accent: device['device_id'] == status['device_id']),
                onTap: () => setState(() {
                  selectedDeviceId = device['device_id'] as int;
                  showMobileConnection = false;
                  mobileDeviceDetails = true;
                }),
              )),
      ],
    ]);
  }

  Widget deviceListTitle(Map<String, dynamic> item) {
    final palette = FluentPalette.of(context);
    final session = sessionFor(item['device_id']);
    final connected = peerReady(item['device_id']);
    final latency = session?['latency_ms'] as num?;
    return Row(children: [
      Flexible(
          flex: 2,
          child: Text(deviceDisplayName(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
      if (connected) ...[
        const SizedBox(width: 8),
        Flexible(
            flex: 3,
            child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                    color: palette.success.withOpacity(.12),
                    border: Border.all(color: palette.success.withOpacity(.34)),
                    borderRadius: BorderRadius.circular(999)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  SourceIcon('Link',
                      size: 12,
                      color: Color.lerp(palette.text, palette.success, .88)),
                  const SizedBox(width: 3),
                  Flexible(
                      child: Text(
                          context.tr(session?['is_active'] == true
                              ? '主动隧道已连接'
                              : '被动隧道已连接'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Color.lerp(
                                  palette.text, palette.success, .88)))),
                ]))),
        const SizedBox(width: 8),
        StatusBadge(latency == null ? '—' : '${latency.round()} ms',
            fontWeight: FontWeight.w600,
            color: Color.lerp(
                palette.text,
                latency != null && latency > 300
                    ? palette.danger
                    : latency != null && latency > 100
                        ? palette.warning
                        : palette.success,
                latency != null && latency > 100 && latency <= 300 ? .82 : .88),
            backgroundColor: (latency != null && latency > 300
                    ? palette.danger
                    : latency != null && latency > 100
                        ? palette.warning
                        : palette.success)
                .withOpacity(latency != null && latency > 300
                    ? .13
                    : latency != null && latency > 100
                        ? .15
                        : .12),
            borderColor: (latency != null && latency > 300
                    ? palette.danger
                    : latency != null && latency > 100
                        ? palette.warning
                        : palette.success)
                .withOpacity(latency != null && latency > 300
                    ? .42
                    : latency != null && latency > 100
                        ? .45
                        : .34)),
      ],
      if (item['device_id'] == status['device_id']) ...[
        const SizedBox(width: 8),
        StatusBadge(context.tr('本机'), accent: true),
      ],
    ]);
  }

  Widget desktopWorkspace() {
    final selected =
        devices.where((device) => device['device_id'] == selectedDeviceId);
    final device =
        selected.isNotEmpty ? selected.first : orderedDevices.firstOrNull;
    return LayoutBuilder(builder: (context, constraints) {
      final listWidth = (constraints.maxWidth * .4).clamp(240.0, 360.0);
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
            width: listWidth,
            child: Container(
                margin: const EdgeInsets.fromLTRB(20, 16, 0, 20),
                decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    boxShadow: clientCardShadow(Theme.of(context).brightness),
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: FluentPalette.of(context).stroke)),
                child: Column(children: [
                  Padding(
                      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
                      child: Row(children: [
                        Expanded(
                            child: Text.rich(TextSpan(children: [
                          TextSpan(
                              text: context.tr('我的设备'),
                              style: desktopHeadingStyle(context, 22)),
                          TextSpan(
                              text:
                                  ' (${devices.where((d) => d['status'] == 'online').length}/${devices.length})',
                              style: TextStyle(
                                  fontSize: 14,
                                  color:
                                      Theme.of(context).colorScheme.primary)),
                        ]))),
                        OutlinedButton.icon(
                            onPressed: busy ? null : refresh,
                            icon: const SourceIcon('Refresh', size: 14),
                            label: Text(context.tr('刷新'))),
                      ])),
                  const Divider(),
                  Expanded(
                      child: ListView(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
                          children: [
                        for (final item in orderedDevices)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: FluentInteractiveSurface(
                                  color:
                                      item['device_id'] == device?['device_id']
                                          ? Theme.of(context)
                                              .colorScheme
                                              .primary
                                              .withOpacity(
                                                  Theme.of(context).brightness ==
                                                          Brightness.dark
                                                      ? .12
                                                      : .08)
                                          : Colors.transparent,
                                  borderRadius: BorderRadius.circular(6),
                                  child: InkWell(
                                      hoverDuration:
                                          clientMotionDuration(context, 120),
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => setState(() =>
                                          selectedDeviceId =
                                              item['device_id'] as int),
                                      child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              12, 12, 12, 11),
                                          child:
                                              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                            DeviceAvatar(item,
                                                size: 24,
                                                plain: true,
                                                connected: peerReady(
                                                    item['device_id']),
                                                connecting:
                                                    jobFor(item['device_id'])?[
                                                            'state'] ==
                                                        'running'),
                                            const SizedBox(width: 10),
                                            Expanded(
                                                child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                  deviceListTitle(item),
                                                  const SizedBox(height: 4),
                                                  Row(children: [
                                                    Expanded(
                                                        child: Text(
                                                            '${item['system_version'] ?? item['device_type'] ?? ''}',
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: Theme.of(
                                                                    context)
                                                                .textTheme
                                                                .bodySmall)),
                                                    const SizedBox(width: 8),
                                                    Text(
                                                        '${item['lan_ip'] ?? '0.0.0.0'}',
                                                        style: Theme.of(context)
                                                            .textTheme
                                                            .bodySmall)
                                                  ]),
                                                ])),
                                          ]))))),
                        if (devices.isEmpty)
                          Padding(
                              padding: const EdgeInsets.all(20),
                              child: Text(context.tr('账号下暂无设备'))),
                      ])),
                ]))),
        Expanded(
            child: Container(
                margin: const EdgeInsets.fromLTRB(16, 16, 20, 20),
                decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    boxShadow: clientCardShadow(Theme.of(context).brightness),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Theme.of(context).dividerColor)),
                child: ListView(
                    controller: workspaceScrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    children: [
                      if (busy) const LinearProgressIndicator(),
                      if (error != null || refreshError != null)
                        FluentCard(
                            child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: SelectableText(error ?? refreshError!,
                                    style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .error)))),
                      ...approvalCards(),
                      if (needsRegistration) registrationCard(),
                      if (device != null) ...[
                        DesktopDevicePanel(
                            device: device,
                            local: device['device_id'] == status['device_id'],
                            busy: busy || backendUnavailable,
                            session: sessionFor(device['device_id']),
                            job: jobFor(device['device_id']),
                            onConnect: () => perform('StartActiveTunnelJob', {
                                  'peer_device_id': device['device_id'],
                                  'peer_device_name': deviceDisplayName(device),
                                  'peer_device_uuid': device['device_uuid'] ??
                                      device['uuid'] ??
                                      ''
                                }),
                            onDisconnect: () => disconnectSession(
                                sessionFor(device['device_id'])!),
                            onCancel: () => perform('StopActiveTunnelJob',
                                {'peer_device_id': device['device_id']}),
                            onRename: () => renameDevice(device),
                            onDelete: () => deleteDevice(device),
                            onRemote: () => perform('StartDesktopSession',
                                {'peer_device_id': device['device_id']}),
                            onRdp: () => perform('LaunchWindowsRdp', {
                                  'address':
                                      '${sessionFor(device['device_id'])?['peer_virtual_ip']}:${(device['remote_access'] as Map?)?['port'] ?? device['service_port'] ?? 3389}'
                                }),
                            onCopy: copyAddress,
                            onDisableTcpRetry: () => retryWithoutTcp(device),
                            onNetworkHelp: () => openExternal(
                                'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs/improve-p2p-success#reduce-nat'),
                            onSpeed: () => perform('TestTunnelSpeed',
                                {'peer_device_id': device['device_id']}),
                            onWake: () => perform('WakeDevice',
                                {'device_id': device['device_id']}),
                            pro: userProfile?['is_pro'] == true,
                            autoKeep: (status['auto_keep_statuses'] as List? ?? [])
                                .cast<Map>()
                                .where((entry) =>
                                    entry['target_device_id'] ==
                                    device['device_id'])
                                .firstOrNull,
                            onMembership: () => openExternal(
                                'https://www.p2premote.top/console/recharge'),
                            onKeep: (enabled) => perform('SetAutoKeep',
                                {'target_device_id': device['device_id'], 'enabled': enabled})),
                      ] else
                        Text(context.tr('账号下暂无设备')),
                      if (device == null) ...connectionCards(),
                    ]))),
      ]);
    });
  }

  Widget deviceCard(Map<String, dynamic> device) {
    final local = device['device_id'] == status['device_id'];
    final name = deviceDisplayName(device);
    return FluentCard(
        child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  DeviceAvatar(device, size: 48),
                  const SizedBox(width: 14),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(name.toString(),
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 5),
                        Text(
                            '${device['device_name'] ?? ''} · ${device['device_type'] ?? ''}',
                            style: Theme.of(context).textTheme.bodySmall),
                      ])),
                  StatusBadge(
                      context.tr(local
                          ? '本机'
                          : device['status'] == 'online'
                              ? '在线'
                              : '离线'),
                      online: device['status'] == 'online',
                      accent: local),
                ]),
                const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Divider()),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (!local)
                    FilledButton(
                        onPressed: busy ||
                                !canConnectDevice(device, status['device_id'])
                            ? null
                            : () {
                                if (ClientPlatform.isAndroid) {
                                  setState(() {
                                    showMobileConnection = true;
                                    mobileTab = 0;
                                  });
                                }
                                perform('StartActiveTunnelJob', {
                                  'peer_device_id': device['device_id'],
                                  'peer_device_name': deviceDisplayName(device),
                                  'peer_device_uuid': device['device_uuid'] ??
                                      device['uuid'] ??
                                      '',
                                });
                              },
                        child: Text(context.tr('连接'))),
                  if (!local && device['wake_available'] == true)
                    OutlinedButton(
                        onPressed:
                            busy || local || device['wake_available'] != true
                                ? null
                                : () => perform('WakeDevice', {
                                      'device_id': device['device_id'],
                                    }),
                        child: Text(context.tr('网络唤醒'))),
                  TextButton(
                      onPressed: busy ? null : () => renameDevice(device),
                      child: Text(context.tr('修改备注'))),
                  if (!ClientPlatform.isAndroid &&
                      !ClientPlatform.isIOS &&
                      !local &&
                      (device['capabilities'] as List? ?? [])
                          .contains('structured_tunnel_stop_reason'))
                    TextButton(
                      onPressed: busy
                          ? null
                          : () async {
                              await showClientDialog<void>(
                                  context: context,
                                  builder: (_) => AutoKeepForm(
                                      bridge: bridge,
                                      deviceId: device['device_id'] as int));
                              await refresh();
                            },
                      child: Text(context.tr('持续连接')),
                    ),
                ]),
              ],
            )));
  }

  bool get needsRegistration =>
      status['logged_in'] == true &&
      (status['device_id'] == null ||
          status['device_id'] == 0 ||
          status['device_registration_error'] != null);

  Widget registrationCard() => ListTile(
        title: Text(status['device_registration_error']?.toString() ??
            context.tr('本机尚未注册')),
        trailing: TextButton(
            onPressed: busy ? null : () => perform('RegisterDevice'),
            child: Text(context.tr('注册本机'))),
      );

  void openAccount(bool reset) {
    if (desktop) {
      setState(() => accountReset = reset);
      return;
    }
    showClientDialog<void>(
        context: context,
        builder: (_) => AccountForm(reset: reset, bridge: bridge));
  }

  Future<void> renameDevice(Map<String, dynamic> device) async {
    await showClientDialog<void>(
        context: context,
        builder: (_) => _AliasDialog(
            initial: device['device_alias']?.toString() ?? '',
            desktop: desktop,
            save: (alias) async {
              await perform('UpdateDeviceAlias',
                  {'device_id': device['device_id'], 'alias': alias});
              return error;
            }));
  }

  Iterable<Widget> approvalCards() sync* {
    for (final request in status['pending_inbound_approvals'] as List? ?? []) {
      yield FluentCard(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.tr('收到连接请求')),
          Text(
              '${request['source_username']}  ${request['source_device_alias'] ?? request['source_device_name']}'),
          Wrap(spacing: 8, children: [
            FilledButton(
                onPressed: busy
                    ? null
                    : () => perform('ApproveInboundTunnel',
                        {'attempt_id': request['attempt_id']}),
                child: Text(context.tr('允许'))),
            OutlinedButton(
                onPressed: busy
                    ? null
                    : () => perform('RejectInboundTunnel',
                        {'attempt_id': request['attempt_id']}),
                child: Text(context.tr('拒绝'))),
          ]),
        ]),
      ));
    }
  }

  Iterable<Widget> connectionCards({int? peerId}) sync* {
    for (final job in status['active_tunnel_jobs'] as List? ?? []) {
      if (peerId != null && job['peer_device_id'] != peerId) continue;
      if (job['state'] == 'succeeded') continue;
      final running = job['state'] == 'running' || job['state'] == 'waiting';
      yield ListTile(
        title: Text('${context.tr('连接设备')} ${job['peer_device_id']}'),
        subtitle: Text(
            '${context.tr(desktopJobStateLabel(job))}\n${job['message'] ?? ''}'),
        trailing: TextButton(
          onPressed: busy
              ? null
              : () => running
                  ? perform('StopActiveTunnelJob',
                      {'peer_device_id': job['peer_device_id']})
                  : perform('StartActiveTunnelJob', {
                      'peer_device_id': job['peer_device_id'],
                      'peer_device_uuid': job['peer_device_uuid'],
                    }),
          child: Text(context.tr(running ? '取消' : '重试')),
        ),
      );
    }
    for (final session in status['wgvpn_sessions'] as List? ?? []) {
      if (peerId != null && session['peer_device_id'] != peerId) continue;
      final ready = desktopSessionReady(session);
      final peer = devices
          .where((device) => device['device_id'] == session['peer_device_id'])
          .firstOrNull;
      final access = peer?['remote_access'] as Map?;
      final address = session['peer_virtual_ip']?.toString() ?? '';
      yield FluentCard(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${context.tr('设备')} ${session['peer_device_id']}'),
          SelectableText('${context.tr('对端地址')} ${session['peer_virtual_ip']}'),
          Text(context.tr(ready
              ? '已连接'
              : session['approval_pending'] == true
                  ? '等待允许'
                  : session['health_state'] == 'degraded'
                      ? '网络异常，正在恢复'
                      : '正在确认连接')),
          Wrap(spacing: 8, children: [
            OutlinedButton(
                onPressed: busy
                    ? null
                    : () => perform(
                        session['is_active'] == true
                            ? 'DisconnectActiveTunnel'
                            : 'StopTunnel',
                        session['is_active'] == true
                            ? {
                                'peer_device_id': session['peer_device_id'],
                                'auto_keep_enabled': false
                              }
                            : {'source_device_id': session['peer_device_id']}),
                child: Text(context.tr('断开'))),
            if (session['is_active'] == true &&
                (peer?['capabilities'] as List? ?? [])
                    .contains('rustdesk_tiny'))
              OutlinedButton(
                  onPressed: busy || !ready
                      ? null
                      : () => perform('StartDesktopSession',
                          {'peer_device_id': session['peer_device_id']}),
                  child: Text(context.tr('远程桌面'))),
            if (ClientPlatform.isWindows &&
                access?['enabled'] == true &&
                access?['protocol'] == 'rdp')
              OutlinedButton(
                  onPressed: busy || !ready || address.isEmpty
                      ? null
                      : () => perform('LaunchWindowsRdp', {
                            'address':
                                '$address:${access?['port'] ?? peer?['service_port'] ?? 3389}',
                          }),
                  child: Text(context.tr('Windows 远程桌面'))),
            OutlinedButton(
                onPressed: busy || !ready
                    ? null
                    : () => perform('TestTunnelSpeed',
                        {'peer_device_id': session['peer_device_id']}),
                child: Text(context.tr('测速'))),
          ]),
        ]),
      ));
    }
    final mobile = status['mobile_tunnel'];
    if (status['logged_in'] == true &&
        mobile is Map &&
        mobile.isNotEmpty &&
        mobile['state'] != 'idle') {
      final peer = devices
          .where((device) => device['device_id'] == mobile['peer_device_id'])
          .firstOrNull;
      final address = mobile['peer_virtual_ip']?.toString() ?? '';
      final access = peer?['remote_access'] as Map?;
      final speed = status['speed_test'] as Map?;
      yield FluentCard(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (peer != null) Text(deviceDisplayName(peer)),
                  Text(context.tr(mobileTunnelStateLabel(mobile))),
                  Text('${mobile['message'] ?? ''}'),
                  Row(children: [
                    Expanded(child: SelectableText(address)),
                    IconButton(
                        onPressed:
                            address.isEmpty ? null : () => copyAddress(address),
                        icon: const Icon(Icons.copy),
                        tooltip: context.tr('复制地址')),
                  ]),
                  if (mobile['state'] == 'connected' &&
                      mobile['health_ready'] == true &&
                      access?['enabled'] == true)
                    SelectableText(
                        '${access!['protocol'].toString().toUpperCase()}  $address:${access['port']}'),
                  if (speed != null && speed.isNotEmpty)
                    if (speed['speed_success'] == true)
                      speedSummary({
                        'latency_ms': speed['speed_latency_ms'],
                        'download_mbps': speed['speed_download_mbps'],
                        'upload_mbps': speed['speed_upload_mbps'],
                      })
                    else
                      Text(speed['message']?.toString() ?? ''),
                  OutlinedButton(
                      onPressed: busy ||
                              mobileSpeedTesting ||
                              mobile['state'] != 'connected' ||
                              mobile['health_ready'] != true
                          ? null
                          : () => perform('TestTunnelSpeed'),
                      child:
                          Text(context.tr(mobileSpeedTesting ? '测速中' : '测速'))),
                  OutlinedButton(
                      onPressed: busy || !mobileTunnelActive(mobile)
                          ? null
                          : () => perform('DisconnectActiveTunnel'),
                      child: Text(context.tr('断开'))),
                ],
              )));
    }
  }

  Widget speedSummary(Map values) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                '${context.tr('延迟')} ${(values['latency_ms'] as num).toStringAsFixed(1)} ms'),
            Text(
                '${context.tr('下载')} ${(values['download_mbps'] as num).toStringAsFixed(1)} Mbps'),
            Text(
                '${context.tr('上传')} ${(values['upload_mbps'] as num).toStringAsFixed(1)} Mbps'),
          ]);

  Future<void> copyAddress(String address) async {
    await Clipboard.setData(ClipboardData(text: address));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr('已复制'))));
    }
  }
}
