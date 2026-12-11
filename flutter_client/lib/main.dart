import 'dart:async';
import 'package:flutter/foundation.dart';
import 'web_host.dart';
import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'account_form.dart';
import 'settings_form.dart';
import 'remote_tools_form.dart';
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

class ClientApp extends StatefulWidget {
  const ClientApp({super.key, this.bridge});
  final ClientBridge? bridge;
  @override
  State<ClientApp> createState() => _ClientAppState();
}

class _ClientAppState extends State<ClientApp> {
  final overlayHost = ValueNotifier<Widget? Function(BuildContext)?>(null);

  @override
  void dispose() {
    overlayHost.dispose();
    super.dispose();
  }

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
                builder: (context, child) =>
                    ValueListenableBuilder<Widget? Function(BuildContext)?>(
                        valueListenable: overlayHost,
                        builder: (context, buildOverlay, _) {
                          final overlay = buildOverlay?.call(context);
                          return Stack(fit: StackFit.expand, children: [
                            child ?? const SizedBox.shrink(),
                            if (overlay != null) overlay,
                          ]);
                        }),
                home: WebHost(
                    child: ClientHome(
                        bridge: widget.bridge, overlayHost: overlayHost)),
              )));
}

class ClientHome extends StatefulWidget {
  const ClientHome({super.key, this.bridge, this.overlayHost});
  final ClientBridge? bridge;
  final ValueNotifier<Widget? Function(BuildContext)?>? overlayHost;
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
  List<Map<String, dynamic>> externalTools = [];
  String? _lastSyncedRustDeskPath;
  bool? _lastSyncedComponentInstalled;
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
  bool networkRecoveryRunning = false;
  bool wasConnectionUnavailable = false;
  Map<String, dynamic>? forceUpdateInfo;
  bool optionalUpdatePrompted = false;
  bool startupUpdateChecked = false;
  bool skipHeadlessDesktopPrompt = false;
  final Set<dynamic> wakingDeviceIds = {};
  bool approvalSubmitting = false;
  Timer? approvalCountdownTimer;
  int approvalNowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  bool notificationsPrimed = false;
  final Set<String> handledTerminalJobKeys = {};
  final Set<dynamic> knownPassivePeers = {};
  bool identityRebuildNotified = false;
  bool sessionExpiredNotified = false;
  bool manualLoggingOut = false;
  final List<Map<String, String>> pendingJobAlerts = [];
  bool showingJobAlert = false;
  bool appForeground = true;
  String? resolvedRunnerVersion;
  Future<void> loginPrefSaveQueue = Future<void>.value();
  bool get desktop =>
      kIsWeb ||
      ClientPlatform.isWindows ||
      ClientPlatform.isMacOS ||
      ClientPlatform.isLinux;
  bool get backendUnavailable => ClientPlatform.isWindows && !serviceConnected;
  bool get wsOffline =>
      status['logged_in'] == true && status['ws_connected'] == false;
  bool get connectionUnavailable =>
      desktop &&
      (backendUnavailable ||
          wsOffline ||
          (!ClientPlatform.isWindows &&
              refreshError != null &&
              status['logged_in'] == true));
  String get currentAppVersion =>
      resolvedRunnerVersion ??
      ClientPlatform.hostVersion ??
      const String.fromEnvironment('P2PREMOTE_CLIENT_VERSION',
          defaultValue: '1.14.1');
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
      if (!ClientPlatform.isBrowserWeb) {
        unawaited(loadExternalTools());
      }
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
          final previous = status;
          setState(() {
            status = next;
            refreshError = null;
          });
          _handleStatusTransition(previous, next,
              initial: !notificationsPrimed);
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
        final connected = data['connected'] == true;
        final wasDown = wasConnectionUnavailable;
        setState(() => serviceConnected = connected);
        if (connected && wasDown && !connectionUnavailable && startupReady) {
          wasConnectionUnavailable = false;
          _showSnack(context.tr('网络连接已恢复'));
        } else if (!connected && startupReady) {
          wasConnectionUnavailable = true;
        }
        break;
      case 'status':
        final previous = status;
        final next = Map<String, dynamic>.from(data);
        final accountChanged = status['logged_in'] != next['logged_in'] ||
            status['device_id'] != next['device_id'] ||
            status['service_session_id'] != next['service_session_id'];
        if (accountChanged) statusGeneration++;
        if (next['logged_in'] != true) {
          if (!busy) desktopRegistrationChecked = false;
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
        _handleStatusTransition(previous, next,
            initial: event['initial'] == true || !notificationsPrimed);
        if (desktop && !startupUpdateChecked) {
          startupUpdateChecked = true;
          unawaited(checkForUpdates());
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
    widget.overlayHost?.value = null;
    WidgetsBinding.instance.removeObserver(this);
    approvalCountdownTimer?.cancel();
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
    appForeground = state == AppLifecycleState.resumed;
    if (appForeground) {
      unawaited(_flushPendingJobAlerts());
    }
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
    if (ClientPlatform.isWindows) await windowsEventsQueue;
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
        if (status['logged_in'] == true) desktopRegistrationChecked = false;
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
      Map? nextProfile = userProfile;
      bool nextProfileLoaded = profileLoaded;
      if (next['logged_in'] == true) {
        if (desktop && !nextProfileLoaded) {
          try {
            nextProfile = await bridge.value('GetUserProfile') as Map?;
            nextProfileLoaded = true;
          } catch (_) {
            nextProfile = null;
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
        final previous = status;
        setState(() {
          if (!ClientPlatform.isWindows) status = next;
          userProfile = nextProfile;
          profileLoaded = nextProfileLoaded;
          devices = nextDevices;
          refreshError = (ClientPlatform.isWindows
                      ? status
                      : next)['device_registration_error'] ==
                  null
              ? registrationFailure
              : null;
        });
        if (!ClientPlatform.isWindows) {
          _handleStatusTransition(previous, next,
              initial: !notificationsPrimed);
          if (desktop && !startupUpdateChecked) {
            startupUpdateChecked = true;
            unawaited(checkForUpdates());
          }
        }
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
  Map? lifecycleFor(dynamic peer) {
    final list = (status['tunnel_lifecycles'] as List? ?? [])
        .cast<Map>()
        .where((s) => s['peer_device_id'] == peer)
        .toList();
    if (list.isEmpty) return null;
    return list.where((s) => s['state'] != 'not_established').firstOrNull ??
        list.first;
  }

  Map? autoKeepFor(dynamic peer) =>
      (status['auto_keep_statuses'] as List? ?? [])
          .cast<Map>()
          .where((entry) => entry['target_device_id'] == peer)
          .firstOrNull;

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  void _syncGlobalOverlay() {
    final host = widget.overlayHost;
    if (host == null || !mounted) return;
    if (desktop && forceUpdateInfo != null) {
      host.value = (ctx) => forceUpdateOverlay(ctx);
      return;
    }
    final approvals = status['pending_inbound_approvals'] as List? ?? [];
    if (desktop && status['logged_in'] == true && approvals.isNotEmpty) {
      final first = approvals.first as Map;
      host.value = (ctx) => inboundApprovalOverlay(ctx, first);
      return;
    }
    if (host.value != null) host.value = null;
  }

  void _syncApprovalCountdownTimer(Map<String, dynamic> next) {
    final approvals = next['pending_inbound_approvals'] as List? ?? [];
    final needTicker = desktop && next['logged_in'] == true && approvals.isNotEmpty;
    if (needTicker && approvalCountdownTimer == null) {
      approvalNowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      approvalCountdownTimer =
          Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() => approvalNowSeconds =
              DateTime.now().millisecondsSinceEpoch ~/ 1000);
          _syncGlobalOverlay();
        }
      });
    } else if (!needTicker && approvalCountdownTimer != null) {
      approvalCountdownTimer?.cancel();
      approvalCountdownTimer = null;
    }
    _syncGlobalOverlay();
  }

  void _handleStatusTransition(
      Map<String, dynamic> previous, Map<String, dynamic> next,
      {bool initial = false}) {
    _syncApprovalCountdownTimer(next);
    final unavailableNow = connectionUnavailable;
    if (wasConnectionUnavailable && !unavailableNow) {
      wasConnectionUnavailable = false;
      if (!initial) _showSnack(context.tr('网络连接已恢复'));
    } else if (unavailableNow) {
      wasConnectionUnavailable = true;
    }
    if (!desktop) return;
    final comp = next['desktop_component'];
    if (!ClientPlatform.isBrowserWeb && comp is Map) {
      final installedNow = comp['installed'] == true;
      final pathNow = comp['executable_path']?.toString();
      if (_lastSyncedComponentInstalled != installedNow ||
          _lastSyncedRustDeskPath != pathNow) {
        _lastSyncedComponentInstalled = installedNow;
        _lastSyncedRustDeskPath = pathNow;
        unawaited(loadExternalTools(rustdeskPath: pathNow));
      }
    }

    // 设备身份重建标记在服务启动首帧即可能存在，不能在 initial 时跳过。
    if (next['device_identity_rebuilt'] == true && !identityRebuildNotified) {
      identityRebuildNotified = true;
      final detail = next['device_identity_message']?.toString() ??
          context.tr('检测到系统副本，已自动创建新的设备身份。');
      _showSnack('${context.tr('设备身份已更新')}：$detail');
      unawaited(bridge
          .command('AcknowledgeDeviceIdentityNotification')
          .catchError((_) => <String, dynamic>{}));
    }

    if (initial || !notificationsPrimed) {
      notificationsPrimed = true;
      handledTerminalJobKeys.clear();
      for (final job in (next['active_tunnel_jobs'] as List? ?? []).cast<Map>()) {
        final state = job['state']?.toString();
        if (state == 'succeeded' || state == 'failed' || state == 'cancelled') {
          handledTerminalJobKeys.add(
              '${job['peer_device_id']}:$state:${job['updated_at'] ?? job['message'] ?? ''}');
        }
      }
      knownPassivePeers
        ..clear()
        ..addAll((next['wgvpn_sessions'] as List? ?? [])
            .cast<Map>()
            .where((s) => s['is_active'] != true)
            .map((s) => s['peer_device_id']));
      return;
    }

    // 登录失效通知
    if (previous['logged_in'] == true &&
        next['logged_in'] != true &&
        !manualLoggingOut &&
        next['last_error'] != null &&
        !sessionExpiredNotified) {
      sessionExpiredNotified = true;
      _showSnack(
          '${context.tr('登录已失效')}：${context.tr('登录凭证已过期或失效，请重新登录。')}');
    } else if (next['logged_in'] == true) {
      sessionExpiredNotified = false;
    }

    // 被动连入通知
    final passiveSessions = (next['wgvpn_sessions'] as List? ?? [])
        .cast<Map>()
        .where((s) => s['is_active'] != true)
        .toList();
    final currentPassivePeers =
        passiveSessions.map((s) => s['peer_device_id']).toSet();
    final newlyConnectedPassive = passiveSessions.where((s) =>
        s['approval_pending'] != true &&
        !knownPassivePeers.contains(s['peer_device_id']));
    for (final session in newlyConnectedPassive) {
      final peerId = session['peer_device_id'];
      final peer =
          devices.where((d) => d['device_id'] == peerId).firstOrNull;
      final lifecycle = (next['tunnel_lifecycles'] as List? ?? [])
          .cast<Map>()
          .where((l) => l['peer_device_id'] == peerId && l['role'] == 'passive')
          .firstOrNull;
      final deviceName =
          lifecycle?['peer_device_alias']?.toString().trim().isNotEmpty == true
              ? lifecycle!['peer_device_alias'].toString().trim()
              : lifecycle?['peer_device_name']?.toString().trim().isNotEmpty ==
                      true
                  ? lifecycle!['peer_device_name'].toString().trim()
                  : peer != null
                      ? deviceDisplayName(peer)
                      : context
                          .tr('设备 #{deviceId}')
                          .replaceAll('{deviceId}', '$peerId');
      final username = lifecycle?['source_username']?.toString().trim() ?? '';
      final msg = username.isNotEmpty
          ? context
              .tr('用户 {username} 已使用设备 {deviceName} 连接到本机。')
              .replaceAll('{username}', username)
              .replaceAll('{deviceName}', deviceName)
          : context
              .tr('未知用户已使用设备 {deviceName} 连接到本机。')
              .replaceAll('{deviceName}', deviceName);
      _showSnack('${context.tr('远程设备已连接')}：$msg');
    }
    knownPassivePeers
      ..clear()
      ..addAll(currentPassivePeers);

    // 主动建链任务终态通知（成功/失败/取消）
    for (final job in (next['active_tunnel_jobs'] as List? ?? []).cast<Map>()) {
      final state = job['state']?.toString();
      if (state != 'succeeded' && state != 'failed' && state != 'cancelled') {
        continue;
      }
      final key =
          '${job['peer_device_id']}:$state:${job['updated_at'] ?? job['message'] ?? ''}';
      if (handledTerminalJobKeys.contains(key)) continue;
      handledTerminalJobKeys.add(key);
      if (handledTerminalJobKeys.length > 40) {
        handledTerminalJobKeys.clear();
        handledTerminalJobKeys.add(key);
      }
      if (state == 'cancelled') {
        _showSnack(context.tr('自动建立隧道已取消'));
      } else if (state == 'succeeded') {
        final result = job['result'] as Map?;
        final rawAddr =
            (result?['remote_address'] ?? result?['rdp_address'] ?? '')
                .toString()
                .replaceFirst(RegExp(r':\d+$'), '');
        final body = rawAddr.isNotEmpty
            ? context
                .tr('目标设备隧道已建立，连接地址：{address}')
                .replaceAll('{address}', rawAddr)
            : context.tr('目标设备隧道已建立。');
        _notifyJobAlert(context.tr('隧道已建立'), body);
      } else if (state == 'failed') {
        final reason = job['message']?.toString().trim() ?? '';
        final body = reason.isNotEmpty
            ? reason
            : context.tr('自动建立隧道已结束，仍未建立隧道。');
        _notifyJobAlert(context.tr('隧道建立失败'), body);
      }
    }
  }

  void _notifyJobAlert(String title, String message) {
    pendingJobAlerts.add({'title': title, 'message': message});
    if (!appForeground) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_flushPendingJobAlerts());
    });
  }

  Future<void> _flushPendingJobAlerts() async {
    if (!mounted || !appForeground || showingJobAlert || pendingJobAlerts.isEmpty) {
      return;
    }
    showingJobAlert = true;
    try {
      while (mounted && appForeground && pendingJobAlerts.isNotEmpty) {
        final item = pendingJobAlerts.removeAt(0);
        await showClientDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
                  title: Text(item['title']!),
                  content: SizedBox(width: 380, child: Text(item['message']!)),
                  actions: [
                    FilledButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: Text(context.tr('知道了')))
                  ],
                ));
      }
    } finally {
      showingJobAlert = false;
    }
  }

  Future<String> resolveCurrentAppVersion() async {
    if (ClientPlatform.isWindows && resolvedRunnerVersion == null) {
      try {
        final v = await windowChannel.invokeMethod<String>('GetVersion');
        if (v != null && v.trim().isNotEmpty) {
          resolvedRunnerVersion = v.trim().split('+').first;
        }
      } on MissingPluginException {
        // Widget tests may not mock GetVersion.
      }
    }
    return currentAppVersion;
  }

  Future<bool> checkForUpdates({bool beforeLogin = false}) async {
    try {
      final version = await resolveCurrentAppVersion();
      final result = await bridge.value(
          'CheckUpdate', {'current_version': version}) as Map;
      if (!mounted) return true;
      final mode = result['mode']?.toString() ?? 'none';
      if (mode == 'force') {
        setState(() => forceUpdateInfo = Map<String, dynamic>.from(result));
        _syncGlobalOverlay();
        if (beforeLogin) {
          _showSnack(context.tr('当前版本过低，无法登录，请升级客户端'));
          unawaited(openExternal('https://www.p2premote.top/#download'));
        }
        return false;
      }
      if (forceUpdateInfo != null) {
        setState(() => forceUpdateInfo = null);
        _syncGlobalOverlay();
      }
      if (mode == 'optional' && !beforeLogin && !optionalUpdatePrompted) {
        optionalUpdatePrompted = true;
        final current = result['current']?.toString() ?? version;
        final latest = result['latest']?.toString() ?? '';
        final notes = result['release_notes']?.toString().trim() ?? '';
        final baseText = context
            .tr('发现新版本 v{latest}，当前版本为 v{current}。是否前往官网下载？')
            .replaceAll('{latest}', latest)
            .replaceAll('{current}', current);
        final body = notes.isNotEmpty ? '$baseText\n\n$notes' : baseText;
        final go = await showClientDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
                  title: Text(context.tr('发现新版本')),
                  content: SizedBox(width: 420, child: Text(body)),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: Text(context.tr('稍后再说'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: Text(context.tr('前往官网下载'))),
                  ],
                ));
        if (go == true && mounted) {
          unawaited(openExternal('https://www.p2premote.top/#download'));
        }
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  void persistLoginPreferences() {
    if (!desktop) return;
    final payload = {
      'identifier': '',
      'remember_me': rememberMe,
      'auto_login': rememberMe && autoLogin,
    };
    loginPrefSaveQueue = loginPrefSaveQueue
        .then((_) => bridge.command('SaveLoginSettings', payload))
        .then((_) {})
        .catchError((_) {});
  }

  Future<void> confirmLogout() async {
    if (forceUpdateInfo != null) return;
    final confirmed = await showClientDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
              title: Text(context.tr('提示')),
              content: Text(context.tr('确定要退出登录吗？')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: Text(context.tr('取消'))),
                FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: Text(context.tr('确定'))),
              ],
            ));
    if (confirmed != true || !mounted) return;
    manualLoggingOut = true;
    try {
      await perform('Logout');
    } finally {
      manualLoggingOut = false;
    }
  }

  Future<void> retryNetworkRecovery() async {
    if (networkRecoveryRunning) return;
    setState(() {
      networkRecoveryRunning = true;
      error = null;
    });
    final wasDown = connectionUnavailable;
    try {
      try {
        await bridge.command('RefreshNetworkInfo');
      } catch (_) {}
      await refresh();
      if (mounted && wasDown && !connectionUnavailable) {
        wasConnectionUnavailable = false;
        _showSnack(context.tr('网络连接已恢复'));
      }
    } finally {
      if (mounted) setState(() => networkRecoveryRunning = false);
    }
  }

  Future<void> refreshTunnels() async {
    try {
      await bridge.command('RefreshTunnelStatus');
    } catch (_) {}
    if (ClientPlatform.isWindows) await windowsEventsQueue;
    await refresh();
  }

  Future<void> connectToDevice(Map<String, dynamic> device) async {
    final lifecycle = lifecycleFor(device['device_id']);
    final graceExpired = lifecycle?['last_result'] == 'health_grace_expired' &&
        lifecycle?['state'] == 'not_established';
    if (lifecycle?['state'] == 'recovering') {
      await cancelRecoveringTunnel(device);
      return;
    }
    if (graceExpired) {
      await perform('StopActiveTunnel', {'peer_device_id': device['device_id']});
      if (error == null) {
        await perform('StartActiveTunnelJob', {
          'peer_device_id': device['device_id'],
          'peer_device_name': deviceDisplayName(device),
          'peer_device_uuid': device['device_uuid'] ?? device['uuid'] ?? '',
        });
      }
      return;
    }
    if (isAndroidDevice(device)) {
      _showSnack(context.tr('Android 设备当前仅支持主动建立隧道，不能作为被动方接收连接'));
      return;
    }
    if (isWindowsDevice(device) && isRdpDisabled(device)) {
      _showSnack(context.tr(isWindowsHomeEdition(device)
          ? '对端设备是Windows家庭版,需升级到高级版本或搜索rdpwrap补丁以开启远程桌面服务'
          : '对端设备未开启远程桌面服务,请在其设置中开启'));
      return;
    }
    final keep = autoKeepFor(device['device_id']);
    if (keep?['enabled'] == true && keep?['state'] == 'paused_remote_stop') {
      try {
        await bridge.command('SetAutoKeep', {
          'target_device_id': device['device_id'],
          'enabled': true,
        });
      } catch (_) {}
    }
    await perform('StartActiveTunnelJob', {
      'peer_device_id': device['device_id'],
      'peer_device_name': deviceDisplayName(device),
      'peer_device_uuid': device['device_uuid'] ?? device['uuid'] ?? '',
    });
  }

  Future<void> cancelRecoveringTunnel(Map<String, dynamic> device) async {
    final lifecycle = lifecycleFor(device['device_id']);
    final isPassive = lifecycle?['role'] == 'passive';
    await perform(
        isPassive ? 'StopTunnel' : 'StopActiveTunnel',
        isPassive
            ? {'source_device_id': device['device_id']}
            : {'peer_device_id': device['device_id']});
    if (error == null && mounted) {
      _showSnack(context.tr('已取消自动建立隧道'));
    }
  }

  Future<void> rebuildAutoKeepTunnel(Map<String, dynamic> device) async {
    await perform('DisconnectActiveTunnel', {
      'peer_device_id': device['device_id'],
      'auto_keep_enabled': true,
    });
    if (error == null && mounted) {
      _showSnack(context.tr('隧道已断开，系统将自动重新建立'));
    }
  }

  Future<bool> confirmHeadlessIfNeeded(Map<String, dynamic> device) async {
    if (!isHeadlessDevice(device) || skipHeadlessDesktopPrompt) return true;
    var skipDraft = false;
    final confirmed = await showClientDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: Text(context.tr('连接前请准备远程桌面服务')),
                  content: SizedBox(
                      width: 420,
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(context.tr(
                                '对端使用的是 headless（无图形界面）版本。你需要在对端自行安装并启用所需的远程桌面服务，才能连接桌面。')),
                            const SizedBox(height: 12),
                            Text(context.tr(
                                '如果已完成配置，请点击“继续连接”；尚未配置，请点击“帮助”查看开启步骤。')),
                            const SizedBox(height: 12),
                            CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: skipDraft,
                                title: Text(context.tr('本次运行不再提示')),
                                onChanged: (v) =>
                                    update(() => skipDraft = v == true)),
                          ])),
                  actions: [
                    TextButton(
                        onPressed: () => openExternal(
                            'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs/remote-desktop#enable-services'),
                        child: Text(context.tr('帮助'))),
                    TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: Text(context.tr('取消'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: Text(context.tr('继续连接'))),
                  ],
                )));
    if (confirmed == true) {
      skipHeadlessDesktopPrompt = skipDraft;
      return true;
    }
    return false;
  }

  Future<void> copyRdpAddress(Map<String, dynamic> device) async {
    final virtualIp =
        sessionFor(device['device_id'])?['peer_virtual_ip']?.toString() ?? '';
    final addr = remoteDesktopAddress(device, virtualIp);
    if (addr.isEmpty) {
      _showSnack(context.tr('无法获取远程桌面地址'));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: addr));
      if (!mounted) return;
      _showSnack(context
          .tr('远程桌面地址已复制：{address}')
          .replaceAll('{address}', addr));
    } catch (_) {
      if (!mounted) return;
      _showSnack(context.tr('复制远程桌面地址失败'));
    }
  }

  Future<void> launchRdpForDevice(Map<String, dynamic> device) async {
    if (!await confirmHeadlessIfNeeded(device)) return;
    if (!mounted) return;
    final virtualIp =
        sessionFor(device['device_id'])?['peer_virtual_ip']?.toString() ?? '';
    final addr = remoteDesktopAddress(device, virtualIp);
    if (addr.isEmpty) {
      _showSnack(context.tr('无法获取远程桌面地址'));
      return;
    }
    await perform('LaunchWindowsRdp', {'address': addr});
    if (error == null && mounted) {
      _showSnack(context.tr('Windows 远程桌面客户端已启动'));
    }
  }

  Future<void> loadExternalTools({String? rustdeskPath}) async {
    if (!desktop || ClientPlatform.isBrowserWeb) return;
    try {
      final compPath = rustdeskPath ??
          (status['desktop_component'] as Map?)?['executable_path']?.toString();
      final raw = await bridge.value('GetExternalTools', {
        if (compPath != null && compPath.isNotEmpty)
          'rustdesk_tiny_path': compPath,
      });
      if (raw is Map && mounted) {
        final list = (raw['tools'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        setState(() => externalTools = list);
      }
    } catch (_) {
      // Widget 测试或精简 mock 桥接未实现 GetExternalTools 时静默忽略。
    }
  }

  Future<void> openSettingsDialog({int initialSection = 0}) =>
      showClientDialog<void>(
          transitionMilliseconds: 300,
          context: context,
          barrierDismissible: false,
          builder: (_) => SettingsForm(
              bridge: bridge,
              loggedIn: status['logged_in'] == true,
              initialSection: initialSection,
              onToolsChanged: () => unawaited(loadExternalTools())));

  Future<void> launchExternalToolForDevice(
      Map<String, dynamic> device, Map<String, dynamic> tool) async {
    final toolId = tool['id']?.toString() ?? '';
    final toolName = tool['name']?.toString() ?? toolId;
    if (toolId == 'rustdesk-tiny') {
      final capabilities = device['capabilities'] as List? ?? [];
      if (!capabilities.contains('rustdesk_tiny')) {
        _showSnack(context.tr(
            '对端设备尚未安装远程桌面组件，请在对端「设置 → 远程控制工具」中一键安装，或使用其他外置远程工具'));
        return;
      }
      if (!await confirmHeadlessIfNeeded(device)) return;
      if (!mounted) return;
    }
    final virtualIp =
        sessionFor(device['device_id'])?['peer_virtual_ip']?.toString() ?? '';
    final portNum = (tool['default_port'] as num?)?.toInt();
    final addr = virtualIp.isEmpty
        ? ''
        : (portNum != null && portNum > 0 ? '$virtualIp:$portNum' : virtualIp);
    final copyOnLaunch = tool['copy_address_on_launch'] != false;
    var copied = false;
    if (copyOnLaunch && addr.isNotEmpty) {
      try {
        await Clipboard.setData(ClipboardData(text: addr));
        copied = true;
      } catch (_) {}
    }
    final remoteAccess = device['remote_access'] as Map?;
    final rdpPort = (remoteAccess?['port'] as num?)?.toInt();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await bridge.command('LaunchExternalTool', {
        'peer_device_id': device['device_id'],
        'tool_id': toolId,
        if (rdpPort != null && rdpPort > 0) 'rdp_port': rdpPort,
        'device_name': deviceDisplayName(device),
      });
      if (mounted) {
        _showSnack(copied
            ? context
                .tr('已启动「{name}」，地址已复制：{address}')
                .replaceAll('{name}', toolName)
                .replaceAll('{address}', addr)
            : context.tr('已启动「{name}」').replaceAll('{name}', toolName));
      }
    } catch (failure) {
      if (mounted) {
        if (copied) {
          _showSnack(context
              .tr('「{name}」未能自动启动，地址已复制：{address}，请手动打开并粘贴')
              .replaceAll('{name}', toolName)
              .replaceAll('{address}', addr));
        } else {
          setState(() => error = failure.toString());
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (ClientPlatform.isWindows) await windowsEventsQueue;
    await refresh();
  }

  Future<void> launchRustDeskForDevice(Map<String, dynamic> device) async {
    final capabilities = device['capabilities'] as List? ?? [];
    if (!capabilities.contains('rustdesk_tiny')) {
      _showSnack(context.tr(
          '对端设备尚未安装远程桌面组件，请在对端「设置 → 远程控制工具」中一键安装，或使用其他外置远程工具'));
      return;
    }
    final desktopComp = status['desktop_component'];
    if (!ClientPlatform.isBrowserWeb &&
        desktopComp is Map &&
        desktopComp['installed'] == false) {
      if (desktopComp['supported'] == false) {
        final reason = desktopComp['unsupported_reason']?.toString().trim();
        _showSnack(reason != null && reason.isNotEmpty
            ? reason
            : context.tr('当前平台暂不支持自动下载 RustDeskTiny，请在「设置 → 远程控制工具」中配置外置工具'));
        return;
      }
      final installedNow = await showClientDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => OnDemandComponentInstallDialog(
          bridge: bridge,
          initialStatus: Map<String, dynamic>.from(desktopComp),
        ),
      );
      if (installedNow != true || !mounted) return;
      await refresh();
      await loadExternalTools();
      final synced = externalTools
          .where((t) => t['id']?.toString() == 'rustdesk-tiny')
          .toList();
      if (synced.isNotEmpty) {
        await launchExternalToolForDevice(device, synced.first);
        return;
      }
    }
    if (!await confirmHeadlessIfNeeded(device)) return;
    if (!mounted) return;
    final virtualIp =
        sessionFor(device['device_id'])?['peer_virtual_ip']?.toString() ?? '';
    final addr = rustdeskTinyAddress(virtualIp);
    if (addr.isEmpty) {
      _showSnack(context.tr('未获取到 RustDeskTiny 连接地址'));
      return;
    }
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: addr));
      copied = true;
    } catch (_) {}
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await bridge.command(
          'StartDesktopSession', {'peer_device_id': device['device_id']});
      if (mounted) {
        _showSnack(context
            .tr('RustDeskTiny 已启动，地址已复制：{address}；如未自动连接，请粘贴地址')
            .replaceAll('{address}', addr));
      }
    } catch (failure) {
      if (mounted) {
        if (copied) {
          _showSnack(context
              .tr('RustDeskTiny 未能自动启动，地址已复制：{address}，请手动打开并粘贴')
              .replaceAll('{address}', addr));
        } else {
          setState(() => error = failure.toString());
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (ClientPlatform.isWindows) await windowsEventsQueue;
    await refresh();
  }

  Future<void> wakeDevice(Map<String, dynamic> device) async {
    final id = device['device_id'];
    if (wakingDeviceIds.contains(id)) return;
    setState(() {
      wakingDeviceIds.add(id);
      error = null;
    });
    try {
      final response = await bridge.command('WakeDevice', {'device_id': id});
      final result = (response['c'] as Map?)?['data']?.toString();
      const map = {
        'sent': '唤醒包已发送',
        'unsupported': '该设备尚未上报唤醒能力',
        'target_online': '设备已经在线',
        'no_relay': '目标局域网内没有可用的在线节点',
        'relay_timeout': '唤醒节点响应超时',
        'send_failed': '唤醒包发送失败',
        'rate_limited': '操作过于频繁，请稍后重试',
      };
      if (mounted) {
        _showSnack(context.tr(map[result] ?? '唤醒包已发送'));
      }
    } catch (failure) {
      if (mounted) {
        _showSnack(context
            .tr('唤醒失败：{error}')
            .replaceAll('{error}', failure.toString()));
      }
    } finally {
      if (mounted) setState(() => wakingDeviceIds.remove(id));
    }
  }

  Future<void> resolveInboundApproval(Map request, bool allow) async {
    if (approvalSubmitting) return;
    setState(() => approvalSubmitting = true);
    _syncGlobalOverlay();
    try {
      await perform(
          allow ? 'ApproveInboundTunnel' : 'RejectInboundTunnel',
          {'attempt_id': request['attempt_id']});
    } finally {
      if (mounted) {
        setState(() => approvalSubmitting = false);
        _syncGlobalOverlay();
      }
    }
  }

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
        'prefer_tcp': false,
        'bypass_virtual_nic': preferences['bypass_virtual_nic'] == true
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
    if (ClientPlatform.isWindows) await windowsEventsQueue;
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

  Future<void> perform(String command,
      [Map<String, dynamic>? content,
      bool? rememberOverride,
      bool? autoLoginOverride]) async {
    if (ClientPlatform.isWindows && !serviceConnected) {
      setState(() => error = context.tr('后台服务连接已断开，正在重连…'));
      return;
    }
    final remember = rememberOverride ?? rememberMe;
    final automatic = remember && (autoLoginOverride ?? autoLogin);
    setState(() {
      busy = true;
      error = null;
    });
    _syncGlobalOverlay();
    try {
      if (command == 'TestTunnelSpeed' && ClientPlatform.isAndroid) {
        setState(() => mobileSpeedTesting = true);
      }
      if (desktop &&
          (command == 'RegisterDevice' || command == 'ResumeSavedSession')) {
        desktopRegistrationChecked = true;
      }
      final response = await bridge.command(command, content);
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
            desktopRegistrationChecked = false;
            loginPreferencesLoaded = false;
            savedIdentifier = null;
          }
          if (command == 'StartActiveTunnelJob' && ClientPlatform.isAndroid) {
            showMobileConnection = false;
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        _syncGlobalOverlay();
      }
    }
    if (ClientPlatform.isWindows) await windowsEventsQueue;
    await refresh();
  }

  Future<void> login() async {
    if (busy) return;
    final trimmedIdentifier = identifier.text.trim();
    final currentPassword = password.text;
    final currentRemember = rememberMe;
    final currentAutoLogin = currentRemember && autoLogin;
    final useSaved = desktop &&
        currentPassword.isEmpty &&
        currentRemember &&
        savedIdentifier != null &&
        trimmedIdentifier == savedIdentifier;
    if (!useSaved && (trimmedIdentifier.isEmpty || currentPassword.isEmpty)) {
      setState(() => loginAttempted = true);
      return;
    }
    if (desktop) {
      setState(() {
        busy = true;
        error = null;
      });
      final allowed = await checkForUpdates(beforeLogin: true);
      if (!mounted) return;
      if (!allowed) {
        setState(() => busy = false);
        return;
      }
      setState(() => busy = false);
    }
    if (useSaved) {
      await perform('ResumeSavedSession', {'auto_login': currentAutoLogin},
          currentRemember, currentAutoLogin);
      return;
    }
    await perform(
        'Login',
        {'identifier': trimmedIdentifier, 'password': currentPassword},
        currentRemember,
        currentAutoLogin);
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

  Widget connectionBanner() {
    final ipcDown = ClientPlatform.isWindows && !serviceConnected;
    return Material(
        color: Color.alphaBlend(
            FluentPalette.of(context).warning.withOpacity(.12),
            FluentPalette.of(context).surface),
        child: Container(
            decoration: BoxDecoration(
                border: Border(
                    bottom: BorderSide(
                        color: FluentPalette.of(context)
                            .warning
                            .withOpacity(.32)))),
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            child: DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 13),
                child: Row(children: [
                  const Icon(Icons.info_outline, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(context.tr(ipcDown
                          ? '后台服务连接已断开，正在重连…'
                          : networkRecoveryRunning
                              ? '正在恢复网络连接…'
                              : '网络连接已断开，正在恢复连接…'))),
                  TextButton(
                      style: TextButton.styleFrom(
                          foregroundColor: FluentPalette.of(context).warning,
                          textStyle: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                      onPressed: ipcDown
                          ? startWindowsEvents
                          : networkRecoveryRunning
                              ? null
                              : retryNetworkRecovery,
                      child: Text(context.tr(ipcDown ? '重新检查' : '立即重试'))),
                ]))));
  }

  Widget forceUpdateOverlay(BuildContext overlayContext) {
    final info = forceUpdateInfo!;
    final current = info['current']?.toString() ?? currentAppVersion;
    final minVer = (info['min_supported']?.toString().isNotEmpty == true
            ? info['min_supported']
            : info['latest'])
        ?.toString() ??
        '';
    final notes = info['release_notes']?.toString().trim() ?? '';
    return Stack(children: [
      const ModalBarrier(dismissible: false, color: Colors.black54),
      Center(
          child: SizedBox(
              width: 480,
              child: Material(
                  color: Colors.transparent,
                  child: FluentCard(
                      child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(overlayContext.tr('客户端需要更新'),
                                    style:
                                        desktopHeadingStyle(overlayContext, 20)),
                                const SizedBox(height: 12),
                                Text(overlayContext
                                    .tr('当前版本 v{current} 已不再受支持，请升级到 v{min} 及以上版本后继续使用。')
                                    .replaceAll('{current}', current)
                                    .replaceAll('{min}', minVer)),
                                if (notes.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  Text(notes,
                                      style: Theme.of(overlayContext)
                                          .textTheme
                                          .bodySmall),
                                ],
                                const SizedBox(height: 20),
                                SizedBox(
                                    width: double.infinity,
                                    child: Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 10,
                                        runSpacing: 8,
                                        children: [
                                          if (!kIsWeb)
                                            OutlinedButton(
                                                onPressed: () => windowChannel
                                                    .invokeMethod<void>('Close'),
                                                child: Text(
                                                    overlayContext.tr('退出程序'))),
                                          FilledButton(
                                              onPressed: () => openExternal(
                                                  'https://www.p2premote.top/#download'),
                                              child: Text(overlayContext
                                                  .tr('前往官网下载'))),
                                        ])),
                              ])))))),
    ]);
  }

  Widget inboundApprovalOverlay(BuildContext overlayContext, Map request) {
    final deviceName =
        request['source_device_alias']?.toString().trim().isNotEmpty == true
            ? request['source_device_alias'].toString().trim()
            : request['source_device_name']?.toString().trim().isNotEmpty ==
                    true
                ? request['source_device_name'].toString().trim()
                : '#${request['source_device_id'] ?? ''}';
    final user =
        request['source_username']?.toString().trim().isNotEmpty == true
            ? request['source_username'].toString().trim()
            : request['source_email']?.toString().trim().isNotEmpty == true
                ? request['source_email'].toString().trim()
                : overlayContext.tr('未知用户');
    final expiresAt = request['expires_at'] as num?;
    final seconds = expiresAt == null
        ? 0
        : (expiresAt.toInt() - approvalNowSeconds).clamp(0, 86400);
    return Stack(children: [
      const ModalBarrier(dismissible: false, color: Colors.black54),
      Center(
          child: SizedBox(
              width: 460,
              child: Material(
                  color: Colors.transparent,
                  child: FluentCard(
                      child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(overlayContext.tr('是否允许远程协助？'),
                                    style:
                                        desktopHeadingStyle(overlayContext, 18)),
                                const SizedBox(height: 12),
                                Text(overlayContext
                                    .tr('{user} 正在使用「{device}」请求远程连接这台电脑。请确认是你认识并信任的人。')
                                    .replaceAll('{user}', user)
                                    .replaceAll('{device}', deviceName)),
                                const SizedBox(height: 10),
                                Text(
                                    overlayContext
                                        .tr('如果不操作，将在 {seconds} 秒后自动拒绝')
                                        .replaceAll('{seconds}', '$seconds'),
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: FluentPalette.of(overlayContext)
                                            .warning)),
                                const SizedBox(height: 20),
                                SizedBox(
                                    width: double.infinity,
                                    child: Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 10,
                                        runSpacing: 8,
                                        children: [
                                          OutlinedButton(
                                              onPressed: approvalSubmitting ||
                                                      busy
                                                  ? null
                                                  : () =>
                                                      resolveInboundApproval(
                                                          request, false),
                                              child: Text(
                                                  overlayContext.tr('拒绝'))),
                                          FilledButton(
                                              onPressed: approvalSubmitting ||
                                                      busy
                                                  ? null
                                                  : () =>
                                                      resolveInboundApproval(
                                                          request, true),
                                              child: Text(
                                                  overlayContext.tr('允许连接'))),
                                        ])),
                              ])))))),
    ]);
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !ClientPlatform.isAndroid ||
          (!mobileDeviceDetails && !showMobileConnection),
      onPopInvoked: (didPop) {
        if (!didPop) mobileBack();
      },
      child: DesktopResizeFrame(
          maximized: maximized,
          child: Stack(fit: StackFit.expand, children: [
            Scaffold(
            appBar: desktop
                ? DesktopTitlebar(
                    maximized: maximized,
                    connectionStatusLabel: connectionUnavailable
                        ? context.tr(backendUnavailable ||
                                (!ClientPlatform.isWindows &&
                                    refreshError != null)
                            ? '连接异常'
                            : '当前处于离线状态')
                        : null,
                    user: status['logged_in'] == true
                        ? userProfile ??
                            {
                              'username': savedIdentifier ?? identifier.text,
                              'member_level': '—'
                            }
                        : null,
                    onHelp: () => openExternal(
                        'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs'),
                    onSettings: () => openSettingsDialog(),
                    onLogout: confirmLogout,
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
              if ((ClientPlatform.isWindows &&
                      startupReady &&
                      (!serviceConnected || wsOffline)) ||
                  (!ClientPlatform.isWindows &&
                      desktop &&
                      (wsOffline ||
                          (refreshError != null &&
                              status['logged_in'] == true))))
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
                                              onRefresh: refreshTunnels,
                                              onDisconnect: disconnectSession,
                                              onCancel: (session) => perform(
                                                  'StopActiveTunnelJob', {
                                                'peer_device_id':
                                                    session['peer_device_id']
                                              }),
                                              onRetry: (session) async {
                                                final peer = devices
                                                    .where((d) =>
                                                        d['device_id'] ==
                                                        session[
                                                            'peer_device_id'])
                                                    .firstOrNull;
                                                final uuid =
                                                    (peer?['device_uuid'] ??
                                                            peer?['uuid'] ??
                                                            '')
                                                        .toString()
                                                        .trim();
                                                if (uuid.isEmpty) {
                                                  setState(() => error =
                                                      context.tr(
                                                          '缺少对端设备 UUID，请刷新设备列表后重试'));
                                                  return;
                                                }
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
                                                    'peer_device_uuid': uuid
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
                                    : (value) {
                                        setState(() {
                                          loginPreferencesEdited = true;
                                          rememberMe = value == true;
                                          if (!rememberMe) autoLogin = false;
                                        });
                                        persistLoginPreferences();
                                      },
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
                                    : (value) {
                                        setState(() {
                                          loginPreferencesEdited = true;
                                          autoLogin = value == true;
                                        });
                                        persistLoginPreferences();
                                      },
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
          ),
            if (widget.overlayHost == null &&
                desktop &&
                status['logged_in'] == true &&
                forceUpdateInfo == null &&
                (status['pending_inbound_approvals'] as List? ?? []).isNotEmpty)
              inboundApprovalOverlay(context,
                  (status['pending_inbound_approvals'] as List).first as Map),
            if (widget.overlayHost == null &&
                desktop &&
                forceUpdateInfo != null)
              forceUpdateOverlay(context),
          ])));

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
                      if (needsRegistration) registrationCard(),
                      if (device != null) ...[
                        DesktopDevicePanel(
                            device: device,
                            local: device['device_id'] == status['device_id'],
                            busy: busy || backendUnavailable,
                            session: sessionFor(device['device_id']),
                            job: jobFor(device['device_id']),
                            lifecycle: lifecycleFor(device['device_id']),
                            onConnect: () => connectToDevice(device),
                            onDisconnect: () => disconnectSession(
                                sessionFor(device['device_id'])!),
                            onCancel: () => perform('StopActiveTunnelJob',
                                {'peer_device_id': device['device_id']}),
                            onCancelRecovering: () =>
                                cancelRecoveringTunnel(device),
                            onRebuild: () => rebuildAutoKeepTunnel(device),
                            onRename: () => renameDevice(device),
                            onDelete: () => deleteDevice(device),
                            onRemote: () => launchRustDeskForDevice(device),
                            onRdp: () => launchRdpForDevice(device),
                            externalTools: externalTools,
                            desktopComponent: status['desktop_component'] is Map
                                ? Map<String, dynamic>.from(
                                    status['desktop_component'] as Map)
                                : null,
                            onLaunchExternalTool: (tool) =>
                                launchExternalToolForDevice(device, tool),
                            onManageTools: () =>
                                openSettingsDialog(initialSection: 6),
                            onCopy: copyAddress,
                            onCopyRdp: () => copyRdpAddress(device),
                            onDisableTcpRetry: () => retryWithoutTcp(device),
                            onNetworkHelp: () => openExternal(
                                'https://www.p2premote.top/${clientLocale.value.languageCode == 'en' ? 'en' : 'zh'}/docs/improve-p2p-success#reduce-nat'),
                            onSpeed: () => perform('TestTunnelSpeed',
                                {'peer_device_id': device['device_id']}),
                            onWake: () => wakeDevice(device),
                            waking: wakingDeviceIds
                                .contains(device['device_id']),
                            pro: userProfile?['is_pro'] == true,
                            autoKeep: autoKeepFor(device['device_id']),
                            onMembership: () => openExternal(
                                'https://www.p2premote.top/console/recharge'),
                            onKeep: (enabled) => perform('SetAutoKeep', {
                                  'target_device_id': device['device_id'],
                                  'enabled': enabled
                                })),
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
