import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'web_host.dart';
import 'client_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'client_bridge.dart';
import 'account_form.dart';
import 'settings_form.dart';
import 'remote_tools_form.dart';
import 'assistance_form.dart';
import 'device_display.dart';
import 'connection_display.dart';
import 'localization.dart';
import 'client_style.dart';
import 'desktop_titlebar.dart';
import 'desktop_device_panel.dart';
import 'desktop_tunnel_panel.dart';
import 'firewall_blocks_panel.dart';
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
                themeAnimationDuration: WidgetsBinding.instance
                        .platformDispatcher.accessibilityFeatures.disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                themeAnimationCurve: fluentEaseOut,
                locale: locale,
                supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                title: 'p2pRemote',
                debugShowCheckedModeBanner: false,
                theme: clientTheme(Brightness.light),
                darkTheme: clientTheme(Brightness.dark),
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
  const _AliasDialog({required this.initial, required this.save});
  final String initial;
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
          title: Text(context.tr('设置设备别名')),
          content: SizedBox(
              width: 352,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                    controller: alias,
                    autofocus: true,
                    enabled: !submitting,
                    maxLength: 20,
                    decoration: InputDecoration(
                        labelText: context.tr('设备别名'),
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
                child: Text(context.tr('确定'))),
          ]);
}

class _DeviceDivider extends StatefulWidget {
  const _DeviceDivider({required this.width, required this.onResize});

  final double width;
  final ValueChanged<double?> onResize;

  @override
  State<_DeviceDivider> createState() => _DeviceDividerState();
}

class _DeviceDividerState extends State<_DeviceDivider> {
  bool hovered = false;
  double? dragOffset;

  @override
  Widget build(BuildContext context) {
    final active = hovered || dragOffset != null;
    return MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        onEnter: (_) => setState(() => hovered = true),
        onExit: (_) => setState(() => hovered = false),
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onDoubleTap: () => widget.onResize(null),
            onHorizontalDragStart: (details) => setState(() =>
                dragOffset = details.globalPosition.dx - widget.width),
            onHorizontalDragUpdate: (details) =>
                widget.onResize(details.globalPosition.dx - dragOffset!),
            onHorizontalDragEnd: (_) => setState(() => dragOffset = null),
            onHorizontalDragCancel: () => setState(() => dragOffset = null),
            child: SizedBox(
                width: 16,
                child: Center(
                    child: Container(
                        width: 3,
                        height: 40,
                        decoration: BoxDecoration(
                            color: active
                                ? Theme.of(context).colorScheme.primary
                                : FluentPalette.of(context).stroke,
                            borderRadius: BorderRadius.circular(2)))))));
  }
}

class _ClientHomeState extends State<ClientHome> with WidgetsBindingObserver {
  late final bridge = widget.bridge ?? ClientBridge();
  final identifier = TextEditingController();
  final password = TextEditingController();
  Map<String, dynamic> status = {};
  List<Map<String, dynamic>> devices = [];
  List<Map<String, dynamic>> externalTools = [];
  String? externalToolsError;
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
  Timer? timer;
  StreamSubscription<dynamic>? tunnelEvents;
  int? selectedDeviceId;
  double? deviceListWidth;
  int workspace = 0;
  bool workspaceMotion = true;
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
  bool get backendUnavailable => ClientPlatform.isWindows && !serviceConnected;
  bool get wsOffline =>
      status['logged_in'] == true && status['ws_connected'] == false;
  bool get connectionUnavailable =>
      backendUnavailable ||
      wsOffline ||
      (!ClientPlatform.isWindows &&
          refreshError != null &&
          status['logged_in'] == true);
  String get currentAppVersion =>
      resolvedRunnerVersion ??
      ClientPlatform.hostVersion ??
      const String.fromEnvironment('P2PREMOTE_CLIENT_VERSION',
          defaultValue: '1.15.0');
  final workspaceScrollController = ScrollController();
  Set<String> knownApprovals = {};
  static const windowChannel = MethodChannel('top.p2premote/window');
  void Function()? openApprovalsDisposer;
  void Function()? trayActionDisposer;
  String? pendingTrayAction;
  bool trayActionWasHidden = false;
  bool trayActionBusy = false;
  String? trayActionError;
  bool shuttingDownAll = false;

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
        if (call.method == 'TrayAction') {
          final args = call.arguments;
          if (args is Map) {
            final action = args['action']?.toString() ?? '';
            final wasHidden = args['was_hidden'] == true;
            await _handleTrayAction(action, wasHidden: wasHidden);
          } else if (args is String) {
            await _handleTrayAction(args);
          }
        }
      });
    }
    openApprovalsDisposer =
        registerClientOpenApprovalsHandler(_openApprovalsFromHost);
    trayActionDisposer = registerClientTrayActionHandler(
        (action, wasHidden) => _handleTrayAction(action, wasHidden: wasHidden));
    if (!ClientPlatform.isBrowserWeb) {
      unawaited(loadExternalTools());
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
        if (shuttingDownAll && !connected) {
          break;
        }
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
        if (!startupUpdateChecked) {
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
    clientLocale.removeListener(syncWindowLocale);
    openApprovalsDisposer?.call();
    trayActionDisposer?.call();
    windowChannel.setMethodCallHandler(null);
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
    }
  }

  Future<void> refresh() async {
    if (refreshing || busy || shuttingDownAll) return;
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
      if (next['logged_in'] != true) {
        if (status['logged_in'] == true) desktopRegistrationChecked = false;
        profileLoaded = false;
        userProfile = null;
      }
      if (status['logged_in'] == true && next['logged_in'] != true) {
        loginPreferencesLoaded = false;
        savedIdentifier = null;
        identifier.clear();
        password.clear();
      }
      if (!loginPreferencesLoaded) await loadLoginPreferences();
      if (next['logged_in'] == true &&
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
        if (!nextProfileLoaded) {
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
          if (!startupUpdateChecked) {
            startupUpdateChecked = true;
            unawaited(checkForUpdates());
          }
        }
        if (!ClientPlatform.isWindows && !ClientPlatform.isBrowserWeb) {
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
    await syncClientWindowLocale(clientLocale.value.languageCode);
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
    if (pendingTrayAction != null) {
      host.value = (ctx) => trayActionOverlay(ctx);
      return;
    }
    if (forceUpdateInfo != null) {
      host.value = (ctx) => forceUpdateOverlay(ctx);
      return;
    }
    final approvals = status['pending_inbound_approvals'] as List? ?? [];
    if (status['logged_in'] == true && approvals.isNotEmpty) {
      final first = approvals.first as Map;
      host.value = (ctx) => inboundApprovalOverlay(ctx, first);
      return;
    }
    if (host.value != null) host.value = null;
  }

  void _syncApprovalCountdownTimer(Map<String, dynamic> next) {
    final approvals = next['pending_inbound_approvals'] as List? ?? [];
    final needTicker = next['logged_in'] == true && approvals.isNotEmpty;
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
    final comp = next['desktop_component'];
    if (!ClientPlatform.isBrowserWeb && comp is Map) {
      final installedNow = comp['installed'] == true;
      final pathNow = comp['executable_path']?.toString();
      if (_lastSyncedComponentInstalled != installedNow ||
          _lastSyncedRustDeskPath != pathNow) {
        final hadPrevious = _lastSyncedComponentInstalled != null;
        _lastSyncedComponentInstalled = installedNow;
        _lastSyncedRustDeskPath = pathNow;
        if (hadPrevious || installedNow) {
          unawaited(loadExternalTools(
            rustdeskPath: installedNow ? pathNow : null,
            syncManaged: true,
          ));
        }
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
      Navigator.of(context).popUntil((route) => route.isFirst);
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

  String _resolveUpdateDownloadUrl(Map? info) {
    final url = info?['download_url']?.toString().trim() ?? '';
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return url;
    }
    return 'https://www.p2premote.top/#download';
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
          unawaited(openExternal(_resolveUpdateDownloadUrl(result)));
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
          unawaited(openExternal(_resolveUpdateDownloadUrl(result)));
        }
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  void persistLoginPreferences() {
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
    } catch (failure) {
      _showSnack(failure.toString());
    }
    if (ClientPlatform.isWindows) await windowsEventsQueue;
    await refresh();
  }

  Future<void> cancelTunnelJob(Map session) async {
    await perform('StopActiveTunnelJob',
        {'peer_device_id': session['peer_device_id']});
    showTunnelError();
  }

  Future<void> retryTunnel(Map session) async {
    final id = session['peer_device_id'];
    final peer = devices.where((d) => d['device_id'] == id).firstOrNull;
    final uuid = (peer?['device_uuid'] ?? peer?['uuid'] ?? '').toString().trim();
    if (uuid.isEmpty) {
      _showSnack(context.tr('缺少对端设备 UUID，请刷新设备列表后重试'));
      return;
    }
    await perform('StopActiveTunnel', {'peer_device_id': id});
    if (!mounted) return;
    if (error == null) {
      await perform('StartActiveTunnelJob',
          {'peer_device_id': id, 'peer_device_uuid': uuid});
    }
    showTunnelError();
  }

  void showTunnelError() {
    if (!mounted || error == null) return;
    _showSnack(error!);
    setState(() => error = null);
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

  Future<void> loadExternalTools({
    String? rustdeskPath,
    bool syncManaged = false,
  }) async {
    if (ClientPlatform.isBrowserWeb) return;
    try {
      final compPath = rustdeskPath ??
          (status['desktop_component'] as Map?)?['executable_path']?.toString();
      final raw = await fetchExternalTools(
        bridge,
        syncManaged: syncManaged,
        rustdeskPath: compPath,
      );
      if (raw != null && mounted) {
        final list = (raw['tools'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        setState(() {
          externalTools = list;
          externalToolsError = null;
        });
      }
    } catch (failure) {
      if (isUnsupportedBridgeCommandError(failure, 'GetExternalTools') ||
          isUnsupportedBridgeCommandError(failure, 'SyncExternalTools')) {
        return;
      }
      // 真实配置解析或 IO 错误：保留已有合法工具快照，不静默吞掉。
      if (mounted) {
        setState(() => externalToolsError = failure.toString());
      }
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
    Map<String, dynamic> device,
    Map<String, dynamic> tool, {
    String? overrideHost,
    int? overridePort,
    String? username,
  }) async {
    final toolId = tool['id']?.toString() ?? '';
    final toolName = tool['name']?.toString() ?? toolId;
    if (toolId == 'rustdesk-tiny') {
      if (!await confirmHeadlessIfNeeded(device)) return;
      if (!mounted) return;
    }
    final targetHost = (overrideHost != null && overrideHost.trim().isNotEmpty)
        ? overrideHost.trim()
        : (sessionFor(device['device_id'])?['peer_virtual_ip']?.toString() ??
            '');
    final portNum = overridePort ?? (tool['default_port'] as num?)?.toInt();
    final addr = targetHost.isEmpty
        ? ''
        : (portNum != null && portNum > 0
            ? '$targetHost:$portNum'
            : targetHost);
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
        if (overrideHost != null && overrideHost.trim().isNotEmpty)
          'host': overrideHost.trim(),
        if (overridePort != null && overridePort > 0) 'port': overridePort,
        if (username != null && username.trim().isNotEmpty)
          'username': username.trim(),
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
          final message = context
              .tr('「{name}」未能自动启动，地址已复制：{address}，请手动打开并粘贴')
              .replaceAll('{name}', toolName)
              .replaceAll('{address}', addr);
          _showSnack('$message\n$failure');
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

  Future<void> launchRustDeskForDevice(
    Map<String, dynamic> device, {
    String? overrideHost,
    int? overridePort,
  }) async {
    final desktopComp = status['desktop_component'];
    if (!ClientPlatform.isBrowserWeb &&
        desktopComp is Map &&
        desktopComp['installed'] == false) {
      if (desktopComp['supported'] == false) {
        final reason = desktopComp['unsupported_reason']?.toString().trim();
        _showSnack(reason != null && reason.isNotEmpty
            ? reason
            : context.tr('当前平台暂不支持自动下载 RustDeskTiny，请在「设置 → 外部客户端」中配置外置工具'));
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
        await launchExternalToolForDevice(
          device,
          synced.first,
          overrideHost: overrideHost,
          overridePort: overridePort,
        );
        return;
      }
      if ((overrideHost != null && overrideHost.trim().isNotEmpty) ||
          (overridePort != null && overridePort > 0)) {
        final fallbackHost = overrideHost?.trim().isNotEmpty == true
            ? overrideHost!.trim()
            : (sessionFor(device['device_id'])?['peer_virtual_ip']
                    ?.toString() ??
                '');
        final fallbackAddr = fallbackHost.isEmpty
            ? ''
            : (overridePort != null && overridePort > 0
                ? '$fallbackHost:$overridePort'
                : fallbackHost);
        if (fallbackAddr.isNotEmpty) {
          try {
            await Clipboard.setData(ClipboardData(text: fallbackAddr));
          } catch (_) {}
        }
        if (!mounted) return;
        _showSnack(fallbackAddr.isNotEmpty
            ? context
                .tr('组件已安装但未同步到外置工具，请重试；地址已复制：{address}')
                .replaceAll('{address}', fallbackAddr)
            : context.tr('组件已安装但未同步到外置工具，请重试'));
        return;
      }
    }
    if ((overrideHost != null && overrideHost.trim().isNotEmpty) ||
        (overridePort != null && overridePort > 0)) {
      if (!mounted) return;
      _showSnack(context.tr('请先在「设置 → 外部客户端」中确认 RustDesk 工具配置'));
      return;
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
          final message = context
              .tr('RustDeskTiny 未能自动启动，地址已复制：{address}，请手动打开并粘贴')
              .replaceAll('{address}', addr);
          _showSnack('$message\n$failure');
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
      if (command == 'RegisterDevice' || command == 'ResumeSavedSession') {
        desktopRegistrationChecked = true;
      }
      final response = await bridge.command(command, content);
      if (command == 'Logout' && mounted) {
        identifier.clear();
        password.clear();
        setState(() {
          selectedDeviceId = null;
          workspace = 0;
          savedIdentifier = null;
          desktopRegistrationChecked = false;
          loginPreferencesLoaded = false;
          loginPreferencesEdited = false;
        });
      }
      if (command == 'TestTunnelSpeed' && mounted) {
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
        await bridge.command('SaveLoginSettings', {
          'identifier': content!['identifier'],
          'remember_me': remember,
          'auto_login': automatic,
        });
        desktopRegistrationChecked = true;
        await bridge.command('RegisterDevice');
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          error = failure.toString();
          if (command == 'ResumeSavedSession') {
            desktopRegistrationChecked = false;
            loginPreferencesLoaded = false;
            savedIdentifier = null;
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
    final useSaved = currentPassword.isEmpty &&
        currentRemember &&
        savedIdentifier != null &&
        trimmedIdentifier == savedIdentifier;
    if (!useSaved && (trimmedIdentifier.isEmpty || currentPassword.isEmpty)) {
      setState(() => loginAttempted = true);
      return;
    }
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
                                                  _resolveUpdateDownloadUrl(
                                                      info)),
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

  Future<void> _handleTrayAction(String action, {bool wasHidden = false}) async {
    if (!mounted || trayActionBusy) return;
    if (action != 'logout' && action != 'close_ui' && action != 'quit_all') {
      return;
    }
    setState(() {
      pendingTrayAction = action;
      trayActionWasHidden = wasHidden;
      trayActionError = null;
    });
    _syncGlobalOverlay();
  }

  void _dismissTrayAction({bool restoreHidden = true}) {
    if (trayActionBusy || !mounted) return;
    final shouldHide = restoreHidden && trayActionWasHidden;
    setState(() {
      pendingTrayAction = null;
      trayActionWasHidden = false;
      trayActionError = null;
    });
    _syncGlobalOverlay();
    if (shouldHide) {
      unawaited(hideClientWindow());
    }
  }

  Future<void> _confirmTrayAction() async {
    final action = pendingTrayAction;
    if (!mounted || trayActionBusy || action == null) return;
    if (action == 'logout') {
      if (status['logged_in'] != true) {
        _dismissTrayAction();
        return;
      }
      setState(() {
        trayActionBusy = true;
        trayActionError = null;
      });
      _syncGlobalOverlay();
      manualLoggingOut = true;
      try {
        await perform('Logout');
        if (!mounted) return;
        if (error != null) {
          setState(() {
            trayActionBusy = false;
            trayActionError = context
                .tr('退出登录失败：{error}')
                .replaceAll('{error}', error!);
          });
          _syncGlobalOverlay();
          return;
        }
        Navigator.of(context).popUntil((route) => route.isFirst);
        setState(() {
          pendingTrayAction = null;
          trayActionWasHidden = false;
          trayActionBusy = false;
          trayActionError = null;
        });
        _syncGlobalOverlay();
      } finally {
        manualLoggingOut = false;
      }
      return;
    }
    if (action == 'close_ui') {
      setState(() {
        trayActionBusy = true;
        trayActionError = null;
      });
      _syncGlobalOverlay();
      try {
        await quitClientInterface();
      } catch (failure) {
        if (!mounted) return;
        setState(() {
          trayActionBusy = false;
          trayActionError = context
              .tr('关闭界面失败：{error}')
              .replaceAll('{error}', failure.toString());
        });
        _syncGlobalOverlay();
      }
      return;
    }
    if (action == 'quit_all') {
      setState(() {
        trayActionBusy = true;
        trayActionError = null;
        shuttingDownAll = true;
      });
      _syncGlobalOverlay();
      try {
        await bridge.command('ShutdownAll');
        await quitClientInterface();
      } catch (failure) {
        if (!mounted) return;
        setState(() {
          trayActionBusy = false;
          shuttingDownAll = false;
          trayActionError = context
              .tr('完全关闭失败：{error}')
              .replaceAll('{error}', failure.toString());
        });
        _syncGlobalOverlay();
      }
    }
  }

  Widget trayActionOverlay(BuildContext overlayContext) {
    final action = pendingTrayAction!;
    final palette = FluentPalette.of(overlayContext);
    final isLoggedIn = status['logged_in'] == true;
    final String title;
    final String description;
    final String confirmLabel;
    final bool danger;
    final bool infoOnly;
    final String? busyLabel;
    switch (action) {
      case 'logout':
        title = overlayContext.tr('退出登录');
        if (!isLoggedIn) {
          description = overlayContext.tr('当前尚未登录账号。');
          confirmLabel = overlayContext.tr('知道了');
          danger = false;
          infoOnly = true;
          busyLabel = null;
        } else {
          description = overlayContext.tr(
              '确定要退出登录吗？退出后将断开当前所有远程连接，需要重新登录才能继续使用。');
          confirmLabel = overlayContext.tr('退出登录');
          danger = false;
          infoOnly = false;
          busyLabel = overlayContext.tr('正在退出登录…');
        }
        break;
      case 'close_ui':
        title = overlayContext.tr('关闭 UI');
        description = overlayContext
            .tr('确定要关闭客户端界面吗？关闭后后台服务仍会继续运行，远程连接不受影响。');
        confirmLabel = overlayContext.tr('关闭 UI');
        danger = false;
        infoOnly = false;
        busyLabel = null;
        break;
      case 'quit_all':
      default:
        title = overlayContext.tr('完全关闭');
        description = overlayContext.tr(
            '确定要完全关闭 p2pRemote 吗？这将关闭客户端界面并停止后台服务，所有远程连接都会断开，本机在重新启动前将无法被远程访问。');
        confirmLabel = overlayContext.tr('完全关闭');
        danger = true;
        infoOnly = false;
        busyLabel = overlayContext.tr('正在停止后台服务…');
        break;
    }
    return Stack(children: [
      const ModalBarrier(dismissible: false, color: Colors.black54),
      Center(
          child: SizedBox(
              width: 440,
              child: Material(
                  color: Colors.transparent,
                  child: FluentCard(
                      child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(title,
                                    style: desktopHeadingStyle(
                                        overlayContext, 18)),
                                const SizedBox(height: 12),
                                Text(description),
                                if (trayActionBusy && busyLabel != null) ...[
                                  const SizedBox(height: 14),
                                  Row(children: [
                                    const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2)),
                                    const SizedBox(width: 10),
                                    Expanded(
                                        child: Text(busyLabel,
                                            style: Theme.of(overlayContext)
                                                .textTheme
                                                .bodySmall)),
                                  ]),
                                ],
                                if (trayActionError != null) ...[
                                  const SizedBox(height: 12),
                                  Text(trayActionError!,
                                      style: TextStyle(
                                          fontSize: 13, color: palette.danger)),
                                ],
                                const SizedBox(height: 20),
                                SizedBox(
                                    width: double.infinity,
                                    child: Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 10,
                                        runSpacing: 8,
                                        children: [
                                          if (!infoOnly)
                                            OutlinedButton(
                                                onPressed: trayActionBusy
                                                    ? null
                                                    : () =>
                                                        _dismissTrayAction(),
                                                child: Text(
                                                    overlayContext.tr('取消'))),
                                          FilledButton(
                                              style: danger
                                                  ? FilledButton.styleFrom(
                                                      backgroundColor:
                                                          palette.danger,
                                                      foregroundColor:
                                                          Colors.white)
                                                  : null,
                                              onPressed: trayActionBusy
                                                  ? null
                                                  : () => infoOnly
                                                      ? _dismissTrayAction()
                                                      : _confirmTrayAction(),
                                              child: Text(confirmLabel)),
                                        ])),
                              ])))))),
    ]);
  }

  @override
  Widget build(BuildContext context) => DesktopResizeFrame(
      maximized: maximized,
      child: Stack(fit: StackFit.expand, children: [
        Scaffold(
          appBar: DesktopTitlebar(
              maximized: maximized,
              connectionStatusLabel: connectionUnavailable
                  ? context.tr(backendUnavailable ||
                          (!ClientPlatform.isWindows && refreshError != null)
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
              onError: (message) => setState(() => error = message)),
          body: SafeArea(
              child: Column(children: [
            if ((ClientPlatform.isWindows &&
                    startupReady &&
                    (!serviceConnected || wsOffline)) ||
                (!ClientPlatform.isWindows &&
                    (wsOffline ||
                        (refreshError != null && status['logged_in'] == true))))
              connectionBanner(),
            Expanded(
                child: Center(
                    child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: double.infinity),
              child: LayoutBuilder(builder: (context, constraints) {
                if (ClientPlatform.isWindows && !startupReady) {
                  return startupPanel();
                }
                if (status['logged_in'] == true) {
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
                                              onCancel: cancelTunnelJob,
                                              onRetry: retryTunnel,
                                              onCopy: copyAddress)
                                          : workspace == 3
                                              ? FirewallBlocksPanel(
                                                  bridge: bridge,
                                                  devices: devices,
                                                  onOpenAccessControl: () =>
                                                      openSettingsDialog(
                                                          initialSection: 3))
                                              : desktopWorkspace()))),
                    ]);
                  }
                if (accountReset != null) {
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
                        padding: const EdgeInsets.fromLTRB(42, 26, 42, 34),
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
                                          letterSpacing: clientLocale
                                                      .value.languageCode ==
                                                  'en'
                                              ? -.24
                                              : null)),
                              const SizedBox(height: 4),
                              Text(context.tr('远程桌面连接客户端'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(fontSize: 14)),
                            ])
                      ]),
                      const SizedBox(height: 28),
                      TextField(
                          controller: identifier,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                              prefixIconConstraints:
                                  const BoxConstraints.tightFor(
                                      width: 36, height: 42),
                              hintText: context.tr('邮箱或用户名'),
                              errorText: loginAttempted &&
                                      identifier.text.trim().isEmpty
                                  ? context.tr('请输入邮箱或用户名')
                                  : null,
                              prefixIcon: const SizedBox(
                                  width: 36,
                                  child: Center(
                                      child: SourceIcon('User', size: 16))))),
                      const SizedBox(height: 18),
                      TextField(
                          controller: password,
                          onChanged: (_) {
                            if (loginAttempted) setState(() {});
                          },
                          obscureText: !showPassword,
                          decoration: InputDecoration(
                              prefixIconConstraints:
                                  const BoxConstraints.tightFor(
                                      width: 36, height: 42),
                              suffixIconConstraints:
                                  const BoxConstraints.tightFor(
                                      width: 36, height: 42),
                              hintText: rememberMe &&
                                      savedIdentifier != null &&
                                      identifier.text.trim() == savedIdentifier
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
                              prefixIcon: const SizedBox(
                                  width: 36,
                                  child: Center(
                                      child: SourceIcon('Lock', size: 16)))),
                          onSubmitted: (_) => login()),
                      Row(children: [
                        Expanded(
                            child: CheckboxListTile(
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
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
                          controlAffinity: ListTileControlAffinity.leading,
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
                      const SizedBox(height: 24),
                      SizedBox(
                          height: 42,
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
                                    onPressed:
                                        busy ? null : () => openAccount(true),
                                    child: Text(context.tr('忘记密码'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis))),
                          ]),
                      ...connectionCards(),
                    ]));
              }),
            )))
          ])),
        ),
        if (widget.overlayHost == null &&
            status['logged_in'] == true &&
            forceUpdateInfo == null &&
            (status['pending_inbound_approvals'] as List? ?? []).isNotEmpty)
          inboundApprovalOverlay(context,
              (status['pending_inbound_approvals'] as List).first as Map),
        if (widget.overlayHost == null && forceUpdateInfo != null)
          forceUpdateOverlay(context),
      ]));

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

  Widget deviceListTitle(Map<String, dynamic> item) {
    final palette = FluentPalette.of(context);
    final session = sessionFor(item['device_id']);
    final connected = peerReady(item['device_id']);
    final latency = session?['latency_ms'] as num?;
    return Row(children: [
      Flexible(
          fit: connected ? FlexFit.tight : FlexFit.loose,
          child: Tooltip(
              message: deviceDisplayName(item),
              child: Text(deviceDisplayName(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)))),
      if (connected) ...[
        const SizedBox(width: 8),
        Tooltip(
            message: context
                .tr(session?['is_active'] == true ? '主动隧道已连接' : '被动隧道已连接'),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.circle, size: 7, color: palette.success),
              const SizedBox(width: 5),
              Text(context.tr(session?['is_active'] == true ? '主动' : '被动'),
                  style: TextStyle(fontSize: 12, color: palette.success)),
            ])),
        if (latency != null) ...[
          const SizedBox(width: 8),
          Text('${latency.round()} ms',
              style: TextStyle(
                  fontSize: 12,
                  color: latency > 300
                      ? palette.danger
                      : latency > 100
                          ? palette.warning
                          : palette.secondary)),
        ],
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
      final defaultWidth = (constraints.maxWidth * .4).clamp(268.0, 408.0);
      // Reserve 400 px for details plus the divider and outer margin.
      final maxWidth =
          (constraints.maxWidth - 436).clamp(defaultWidth, double.infinity);
      final listWidth = (deviceListWidth ?? defaultWidth).clamp(268.0, maxWidth);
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
                            style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 12)),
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
                                      onTap: () {
                                        if (item['device_id'] != device?['device_id']) {
                                          workspaceScrollController.jumpTo(0);
                                        }
                                        setState(() => selectedDeviceId =
                                            item['device_id'] as int);
                                      },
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
        _DeviceDivider(
            width: listWidth,
            onResize: (width) => setState(() =>
                deviceListWidth = width?.clamp(268.0, maxWidth))),
        Expanded(
            child: Container(
                margin: const EdgeInsets.fromLTRB(0, 16, 20, 20),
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
                      if (externalToolsError != null &&
                          (device == null ||
                              device['device_id'] == status['device_id']))
                        FluentCard(
                            child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(children: [
                                  Expanded(
                                      child: SelectableText(externalToolsError!,
                                          style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .error))),
                                  TextButton(
                                      onPressed: busy
                                          ? null
                                          : () => loadExternalTools(),
                                      child: Text(context.tr('重试'))),
                                ]))),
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
                            externalToolsError: externalToolsError,
                            onReloadExternalTools: () => loadExternalTools(),
                            desktopComponent: status['desktop_component'] is Map
                                ? Map<String, dynamic>.from(
                                    status['desktop_component'] as Map)
                                : null,
                            onLaunchExternalTool: (tool) =>
                                launchExternalToolForDevice(device, tool),
                            onLaunchToolForService:
                                (tool, host, port, username) =>
                                    launchExternalToolForDevice(
                              device,
                              tool,
                              overrideHost: host,
                              overridePort: port,
                              username: username,
                            ),
                            onDownloadRustDeskForService: (host, port) =>
                                launchRustDeskForDevice(
                              device,
                              overrideHost: host,
                              overridePort: port,
                            ),
                            onOpenUrl: openExternal,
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

  void openAccount(bool reset) => setState(() => accountReset = reset);

  Future<void> renameDevice(Map<String, dynamic> device) async {
    await showClientDialog<void>(
        context: context,
        builder: (_) => _AliasDialog(
            initial: device['device_alias']?.toString() ?? '',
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
            if (session['is_active'] == true)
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
