import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/platform_caps.dart';
import '../services/webview_proxy.dart';
import '../services/worker_connection.dart';
import '../services/worker_toolbox.dart';
import '../services/worker_webview.dart';
import '../state/app_lifecycle.dart';
import '../state/proxy_settings.dart' as proxy_state;
import '../state/session_pool.dart';
import '../state/session_status.dart';
import '../theme.dart';
import 'haptics.dart';
import 'manage_page.dart';
import 'proxy_prompt_sheet.dart';
import 'proxy_settings_page.dart';
import 'sheet_shell.dart';
import 'status_led.dart';
import 'tactile_button.dart';
import 'worker_toolbox_sheet.dart';

final _documentStartSupported = FutureProvider<bool>((ref) async {
  if (PlatformCaps.isIOS || PlatformCaps.isOhos) return true;
  if (!PlatformCaps.isAndroid) return false;
  try {
    return await WebViewFeature.isFeatureSupported(
      WebViewFeature.DOCUMENT_START_SCRIPT,
    );
  } catch (_) {
    return false;
  }
});

/// 缓存 `LLink/<version>` UA 后缀，供 Worker 与桌面端准确识别 LLink 客户端身份。
final _appUserAgentSuffix = FutureProvider<String>((ref) async {
  try {
    final info = await PackageInfo.fromPlatform();
    final version = info.version.trim();
    if (version.isNotEmpty) return 'LLink/$version';
  } catch (_) {
    // 平台通道不可用时仍保留 LLink 标识。
  }
  return 'LLink';
});

class SessionView extends ConsumerStatefulWidget {
  const SessionView({super.key, required this.device});

  final RemoteDevice device;

  @override
  ConsumerState<SessionView> createState() => _SessionViewState();
}

class _SessionViewState extends ConsumerState<SessionView> {
  static const _scriptTimeout = Duration(seconds: 3);
  static const _backHookTimeout = Duration(milliseconds: 350);
  static const _slowLoadThreshold = Duration(seconds: 6);
  static const _bootStallThreshold = Duration(seconds: 5);

  late RemoteDevice _entry = widget.device;
  String _clientNameUsed = '';
  late WorkerWebView? _room = WorkerWebView.forDevice(_entry);
  InAppWebViewController? _controller;
  SessionStatus _status = SessionStatus.loading;
  Timer? _bootStallTimer;
  Timer? _slowLoadTimer;
  int _documentGeneration = 0;
  int? _checkingConnectionGeneration;
  int _webViewKey = 0;
  bool _opened = false;
  int? _checkingPairingGeneration;
  bool _retryUsed = false;
  bool _toolboxOpen = false;
  bool _immersive = false;
  bool _handlingBack = false;
  bool _roomMissing = false;
  int _loadProgress = 0;
  String? _phase;
  int? _closeCode;
  String? _errorDetail;
  bool _slowLoadHint = false;
  bool _assetLoadFailed = false;
  DateTime? _loadStoppedAt;
  int _lastSeenApprovals = 0;

  @override
  void initState() {
    super.initState();
    // The plugin's debug event payload includes the invitation fragment.
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final configuredName = ref.read(clientDeviceNameProvider);
    if (_controller == null && configuredName != _clientNameUsed) {
      _clientNameUsed = configuredName;
      _room = WorkerWebView.forDevice(
        _entry,
        clientDeviceName: _clientNameUsed,
      );
    }
  }

  @override
  void didUpdateWidget(SessionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final device = widget.device;
    if (device.id != oldWidget.device.id ||
        device.baseUrl != oldWidget.device.baseUrl ||
        (device.capability != null &&
            device.capability != oldWidget.device.capability)) {
      // A new fragment on an existing document does not re-run SPA bootstrap.
      // Remount the platform view so only the new QR participates.
      _entry = device;
      _clientNameUsed = ref.read(clientDeviceNameProvider);
      _room = WorkerWebView.forDevice(
        device,
        clientDeviceName: _clientNameUsed,
      );
      _controller = null;
      _resetDocumentWatches();
      _retryUsed = false;
      _roomMissing = false;
      _loadProgress = 0;
      _phase = null;
      _closeCode = null;
      _errorDetail = null;
      _slowLoadHint = false;
      _assetLoadFailed = false;
      _loadStoppedAt = null;
      _lastSeenApprovals = 0;
      _status = SessionStatus.loading;
      _webViewKey++;
    }
  }

  @override
  void dispose() {
    _cancelBootStallTimer();
    _cancelSlowLoadTimer();
    super.dispose();
  }

  void _cancelBootStallTimer() {
    _bootStallTimer?.cancel();
    _bootStallTimer = null;
  }

  void _resetDocumentWatches() {
    _documentGeneration++;
    _cancelBootStallTimer();
    _cancelSlowLoadTimer();
  }

  void _cancelSlowLoadTimer() {
    _slowLoadTimer?.cancel();
    _slowLoadTimer = null;
  }

  void _armSlowLoadTimer() {
    _cancelSlowLoadTimer();
    _slowLoadTimer = Timer(_slowLoadThreshold, () {
      if (!mounted) return;
      final live = ref.read(sessionStatusProvider)[widget.device.id] ?? _status;
      if (live == SessionStatus.online ||
          _status == SessionStatus.error ||
          _phase == 'waiting-confirm') {
        return;
      }
      if (!_slowLoadHint) setState(() => _slowLoadHint = true);
    });
  }

  void _armBootStallTimer(InAppWebViewController controller, int generation) {
    _cancelBootStallTimer();
    _bootStallTimer = Timer(
      _bootStallThreshold + const Duration(milliseconds: 150),
      () {
        if (!_isCurrent(controller, generation)) return;
        unawaited(_checkConnection(controller, generation));
      },
    );
  }

  void _report(SessionStatus status, {String? errorDetail}) {
    if (!mounted) return;
    if (_status != status || _roomMissing || errorDetail != _errorDetail) {
      setState(() {
        _status = status;
        _roomMissing = false;
        if (status == SessionStatus.error) {
          _errorDetail = errorDetail;
          _slowLoadHint = false;
        } else if (status == SessionStatus.loading) {
          _errorDetail = null;
        }
      });
    }
    ref.read(sessionStatusProvider.notifier).report(widget.device.id, status);
  }

  bool _isCurrent(InAppWebViewController controller, [int? generation]) =>
      mounted &&
      identical(controller, _controller) &&
      (generation == null || generation == _documentGeneration);

  bool _isCriticalAsset(Uri? url) {
    final room = _room;
    if (room == null || url == null) return false;
    if (url.origin != room.url.origin) return false;
    final path = url.path;
    return path.startsWith('/assets/') &&
        (path.endsWith('.js') ||
            path.endsWith('.mjs') ||
            path.endsWith('.css'));
  }

  String? _safeErrorDetail(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains('://') || trimmed.contains('#')) return null;
    return trimmed.length <= 120 ? trimmed : trimmed.substring(0, 120);
  }

  void _loadStarted(InAppWebViewController controller, Uri? url) {
    if (!_isCurrent(controller)) return;
    _resetDocumentWatches();
    _loadProgress = 0;
    _phase = 'booting';
    _closeCode = null;
    _slowLoadHint = false;
    _assetLoadFailed = false;
    _loadStoppedAt = null;
    _report(SessionStatus.loading);
    _armSlowLoadTimer();
  }

  void _loadFailed(InAppWebViewController controller, {String? detail}) {
    if (!_isCurrent(controller)) return;
    _resetDocumentWatches();
    _report(SessionStatus.error, errorDetail: detail);
  }

  Future<void> _loadStopped(InAppWebViewController controller, Uri? url) async {
    if (!_isCurrent(controller) || _status == SessionStatus.error) return;
    final generation = _documentGeneration;
    try {
      if (_room?.matchesRoom(url) != true) {
        _loadFailed(controller);
        return;
      }
      final state = await controller
          .evaluateJavascript(source: WorkerWebView.readState)
          .timeout(_scriptTimeout);
      if (!_isCurrent(controller, generation) ||
          _status != SessionStatus.loading) {
        return;
      }
      if (state != 'ready' && state != 'stored' && state != 'retry') {
        _loadFailed(controller);
        return;
      }
      _loadStoppedAt = DateTime.now();
      setState(() {
        _status = SessionStatus.ready;
        _loadProgress = 100;
      });
      final status = ref.read(sessionStatusProvider)[widget.device.id];
      if (status == null || status == SessionStatus.loading) {
        ref
            .read(sessionStatusProvider.notifier)
            .report(widget.device.id, SessionStatus.ready);
      }
      _armBootStallTimer(controller, generation);
      unawaited(_checkConnection(controller, generation));
      if (widget.device.capability != null) {
        await _applyPairingState(controller, generation, state);
      }
    } catch (_) {
      if (_isCurrent(controller, generation)) _loadFailed(controller);
    }
  }

  Future<void> _checkConnection(
    InAppWebViewController controller,
    int generation,
  ) async {
    if (_checkingConnectionGeneration == generation ||
        !_isCurrent(controller, generation)) {
      return;
    }

    _checkingConnectionGeneration = generation;
    try {
      final result = await controller
          .evaluateJavascript(source: WorkerConnection.readDetailState)
          .timeout(_scriptTimeout);
      if (!_isCurrent(controller, generation)) return;
      await _applyConnectionPayload(controller, generation, result);
    } catch (_) {
      // During page transitions the JavaScript context can disappear.
    } finally {
      if (_checkingConnectionGeneration == generation) {
        _checkingConnectionGeneration = null;
      }
    }
  }

  Future<void> _applyConnectionPayload(
    InAppWebViewController controller,
    int generation,
    Object? rawPayload,
  ) async {
    if (!_isCurrent(controller, generation)) return;
    final l10n = AppLocalizations.of(context);
    final source = widget.device;
    final details = WorkerConnection.readDetails(rawPayload);
    final nextPhase = details.phase;
    final nextCloseCode = details.closeCode;

    if (details.bootError != null && details.state != 'online') {
      _loadFailed(controller, detail: l10n?.sessionAssetLoadFailed);
      return;
    }

    if (details.bootLoading &&
        details.state != 'online' &&
        (nextPhase == null || nextPhase == 'booting')) {
      if (_assetLoadFailed) {
        _loadFailed(controller, detail: l10n?.sessionAssetLoadFailed);
        return;
      }
      final stoppedAt = _loadStoppedAt;
      if (stoppedAt != null &&
          DateTime.now().difference(stoppedAt) >= _bootStallThreshold) {
        _loadFailed(controller, detail: l10n?.sessionBootStalledDetail);
        return;
      }
    } else if (details.state == 'online' ||
        (nextPhase != null && nextPhase != 'booting')) {
      _cancelBootStallTimer();
    }

    final state = details.state;
    final desktopName = details.desktopName;
    final reachedInteractive =
        state == 'online' || nextPhase == 'waiting-confirm';
    if (reachedInteractive) _cancelSlowLoadTimer();

    final roomMissing = state == 'room-missing';
    final clearSlow = reachedInteractive && _slowLoadHint;
    final promoteReady = state == 'online' && _status == SessionStatus.loading;
    if (nextPhase != _phase ||
        nextCloseCode != _closeCode ||
        roomMissing != _roomMissing ||
        clearSlow ||
        promoteReady) {
      setState(() {
        _phase = nextPhase;
        _closeCode = nextCloseCode;
        _roomMissing = roomMissing;
        if (reachedInteractive) _slowLoadHint = false;
        if (promoteReady) {
          _status = SessionStatus.ready;
          _loadProgress = 100;
        }
      });
    }

    final telemetry = WorkspaceTelemetry(
      workspaceName: details.workspaceName,
      gitBranch: details.gitBranch,
      agentState: details.agentState,
      runningTasks: details.runningTasks,
      pendingApprovals: details.pendingApprovals,
      rttMs: state == 'online' ? details.rttMs : null,
      reconnectCount: details.reconnectCount,
    );
    ref
        .read(sessionTelemetryProvider.notifier)
        .report(widget.device.id, telemetry);

    if (details.pendingApprovals > _lastSeenApprovals &&
        details.pendingApprovals > 0) {
      ZrHaptics.tap();
    }
    _lastSeenApprovals = details.pendingApprovals;

    final status = switch (state) {
      'online' => SessionStatus.online,
      'offline' || 'room-missing' => SessionStatus.offline,
      'connecting' when _status != SessionStatus.loading => SessionStatus.ready,
      _ => null,
    };
    if (status != null) {
      ref.read(sessionStatusProvider.notifier).report(widget.device.id, status);
      if (status == SessionStatus.online) {
        await ref
            .read(deviceListProvider.notifier)
            .recordOnlineSession(source, desktopName: desktopName);
      } else if (nextPhase == 'revoked' ||
          (nextCloseCode == 4002 && source.capability == null)) {
        await ref.read(deviceListProvider.notifier).markAuthRevoked(source);
      }
    }
  }

  Future<void> _checkPairing(InAppWebViewController controller) async {
    final generation = _documentGeneration;
    if (!_isCurrent(controller) || _checkingPairingGeneration == generation) {
      return;
    }
    final paired = _entry;
    if (paired.capability == null ||
        widget.device.capability != paired.capability) {
      return;
    }
    _checkingPairingGeneration = generation;
    try {
      final state = await controller
          .evaluateJavascript(source: WorkerWebView.readState)
          .timeout(_scriptTimeout);
      await _applyPairingState(controller, generation, state);
    } catch (_) {
      // A closed or navigating view can reject the read.
    } finally {
      if (_checkingPairingGeneration == generation) {
        _checkingPairingGeneration = null;
      }
    }
  }

  Future<void> _applyPairingState(
    InAppWebViewController controller,
    int generation,
    Object? state,
  ) async {
    final paired = _entry;
    if (!_isCurrent(controller, generation) ||
        paired.capability == null ||
        widget.device.capability != paired.capability) {
      return;
    }
    if (state == 'stored') {
      await ref.read(deviceListProvider.notifier).clearCapability(paired);
    } else if (state == 'retry' && !_retryUsed) {
      _retryUsed = true;
      await _reload(controller);
    }
  }

  void _goHome() {
    if (_immersive) {
      setState(() => _immersive = false);
    }
    ZrHaptics.tap();
    ref
        .read(activeTabProvider.notifier)
        .set(ref.read(deviceListProvider).length);
  }

  Future<void> _handleSystemBack({required bool hasError}) async {
    if (_handlingBack) return;
    _handlingBack = true;
    try {
      final controller = _controller;
      final room = _room;
      if (controller != null &&
          room != null &&
          !hasError &&
          _status == SessionStatus.ready) {
        try {
          final consumed = await controller
              .evaluateJavascript(source: WorkerConnection.handleBackScript)
              .timeout(_backHookTimeout);
          if (consumed == true || consumed == 'true') {
            ZrHaptics.tap();
            return;
          }
        } catch (_) {
          // Fall back to host navigation if JS evaluation times out or fails.
        }
      }
      if (!mounted) return;
      if (_immersive) {
        ZrHaptics.tap();
        setState(() => _immersive = false);
        return;
      }
      _goHome();
    } finally {
      _handlingBack = false;
    }
  }

  void _refresh() {
    ZrHaptics.tap();
    final controller = _controller;
    if (controller == null) {
      ref.invalidate(_documentStartSupported);
      return;
    }
    _resetDocumentWatches();
    _loadProgress = 0;
    _phase = 'booting';
    _closeCode = null;
    _slowLoadHint = false;
    _assetLoadFailed = false;
    _loadStoppedAt = null;
    _report(SessionStatus.loading);
    _armSlowLoadTimer();
    unawaited(_reload(controller));
  }

  Future<void> _reload(InAppWebViewController controller) async {
    final generation = _documentGeneration;
    try {
      final current = await controller.getUrl();
      if (!_isCurrent(controller, generation)) return;
      final clientName = ref.read(clientDeviceNameProvider);
      final target = WorkerWebView.forDevice(
        widget.device,
        clientDeviceName: clientName,
      )?.url;
      if (target == null) {
        _loadFailed(controller);
      } else if (current?.toString() == target.toString()) {
        await controller.reload();
      } else if (_room?.matchesRoom(current) == true) {
        // A fragment-only navigation leaves the current SPA bootstrapped.
        setState(() {
          _entry = widget.device;
          _clientNameUsed = clientName;
          _room = WorkerWebView.forDevice(
            _entry,
            clientDeviceName: _clientNameUsed,
          );
          _controller = null;
          _webViewKey++;
        });
      } else {
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri.uri(target)),
        );
      }
    } catch (_) {
      if (_isCurrent(controller, generation)) _loadFailed(controller);
    }
  }

  Future<void> _openProxySettings({bool enableForDevice = false}) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProxySettingsPage(
          preselectDeviceId: widget.device.id,
          enableForPreselected: enableForDevice,
          popOnSave: true,
        ),
      ),
    );
  }

  Future<void> _showQuickDeviceSwitcher() async {
    ZrHaptics.tap();
    final l10n = AppLocalizations.of(context)!;
    final choice = await showZrSheet<int>(
      context: context,
      builder: (sheetContext) {
        return Consumer(
          builder: (context, sheetRef, _) {
            final zt = context.zt;
            final devices = sheetRef.watch(deviceListProvider);
            final statuses = sheetRef.watch(sessionStatusProvider);
            final telemetries = sheetRef.watch(sessionTelemetryProvider);
            final maxHeight = MediaQuery.sizeOf(context).height * 0.62;
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
                    child: Text(
                      l10n.quickSwitcherTitle,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: zt.textHi,
                      ),
                    ),
                  ),
                  Divider(height: 1, color: zt.hairline),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: devices.length,
                      separatorBuilder: (_, _) => Container(
                        height: 1,
                        margin: const EdgeInsets.symmetric(horizontal: 16),
                        color: zt.hairline,
                      ),
                      itemBuilder: (context, idx) {
                        final item = devices[idx];
                        final st = statuses[item.id];
                        final tel = telemetries[item.id];
                        final selected = item.id == widget.device.id;
                        final subParts = <String>[
                          deviceStatusLabel(st, l10n),
                          if (st == SessionStatus.online &&
                              tel?.workspaceName != null)
                            tel!.workspaceName!,
                          if (st == SessionStatus.online &&
                              tel != null &&
                              tel.isWaitingApproval)
                            l10n.agentPendingApprovals(tel.pendingApprovals)
                          else if (st == SessionStatus.online &&
                              tel != null &&
                              tel.isAgentRunning)
                            l10n.agentStateRunning,
                        ];
                        return ListTile(
                          key: ValueKey('quick-switch-device-${item.id}'),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 2,
                          ),
                          leading: StatusLed(status: st, size: 9),
                          title: Text(
                            item.displayName(l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: zt.textHi,
                            ),
                          ),
                          subtitle: Text(
                            subParts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: (tel != null && tel.isWaitingApproval)
                                  ? zt.warn
                                  : zt.textLo,
                            ),
                          ),
                          trailing: selected
                              ? Icon(
                                  Icons.check_circle_rounded,
                                  size: 19,
                                  color: zt.accent,
                                )
                              : null,
                          onTap: () => Navigator.pop(sheetContext, idx),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                    child: TactileButton(
                      key: const Key('quick-switch-back-library'),
                      icon: const Icon(Icons.devices_outlined, size: 16),
                      label: l10n.quickSwitcherBackToLibrary,
                      onPressed: () =>
                          Navigator.pop(sheetContext, devices.length),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (choice == null || !mounted) return;
    final count = ref.read(deviceListProvider).length;
    if (choice == count) {
      _goHome();
    } else if (choice >= 0 && choice < count) {
      if (_immersive) setState(() => _immersive = false);
      ZrHaptics.tap();
      ref.read(activeTabProvider.notifier).set(choice);
    }
  }

  Future<void> _openToolbox() async {
    if (_toolboxOpen) return;
    _toolboxOpen = true;
    ZrHaptics.tap();

    final controller = _controller;
    final room = _room;
    try {
      final tools = await _availableTools(controller, room);
      if (!mounted) return;
      final selected = await showWorkerToolbox(
        context: context,
        tools: [...tools, WorkerTool.proxy, WorkerTool.diagnostics],
      );
      if (!mounted || selected == null) return;
      if (selected == WorkerTool.proxy) {
        await _openProxySettings();
      } else if (selected == WorkerTool.diagnostics) {
        await _showDiagnostics();
      } else if (controller == null ||
          room == null ||
          !await _openWebTool(controller, room, selected)) {
        if (!mounted) return;
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.workerToolboxOpenFailed)));
      }
    } finally {
      _toolboxOpen = false;
    }
  }

  Future<List<WorkerTool>> _availableTools(
    InAppWebViewController? controller,
    WorkerWebView? room,
  ) async {
    if (controller == null || room == null || _status != SessionStatus.ready) {
      return const [];
    }

    try {
      final result = await controller
          .evaluateJavascript(source: WorkerToolbox.probeScript(room))
          .timeout(const Duration(seconds: 2));
      if (!_isCurrent(controller) || !identical(room, _room)) return const [];
      return WorkerToolbox.parseAvailable(result);
    } catch (_) {
      return const [];
    }
  }

  Future<bool> _openWebTool(
    InAppWebViewController controller,
    WorkerWebView room,
    WorkerTool tool,
  ) async {
    if (!_isCurrent(controller) ||
        !identical(room, _room) ||
        _status != SessionStatus.ready) {
      return false;
    }

    try {
      final result = await controller
          .callAsyncJavaScript(
            functionBody:
                'return await ${WorkerToolbox.openScript(room, tool)};',
          )
          .timeout(const Duration(seconds: 9));
      return _isCurrent(controller) &&
          identical(room, _room) &&
          result?.error == null &&
          result?.value == true;
    } catch (_) {
      return false;
    }
  }

  String _phaseLabel(
    String? phase,
    SessionStatus effectiveStatus,
    AppLocalizations l10n,
  ) {
    switch (phase) {
      case 'waiting-confirm':
        return l10n.sessionPhaseWaitingConfirm;
      case 'bridging':
        return l10n.sessionPhaseBridging;
      case 'pairing-connecting':
        return l10n.sessionPhasePairingConnecting;
      case 'host-reconnecting':
        return l10n.sessionPhaseHostReconnecting;
      case 'room-missing':
        return l10n.sessionPhaseRoomMissing;
      case 'pairing-expired':
        return l10n.sessionPhasePairingExpired;
      case 'pairing-rejected':
        return l10n.sessionPhasePairingRejected;
      case 'revoked':
        return l10n.sessionPhaseRevoked;
      case 'room-stopped':
        return l10n.sessionPhaseRoomStopped;
      case 'room-busy':
        return l10n.sessionPhaseRoomBusy;
      case 'disconnected-by-desktop':
        return l10n.sessionPhaseDisconnectedByDesktop;
      case 'replaced':
        return l10n.sessionPhaseReplaced;
      case 'booting':
        if (_status == SessionStatus.loading) {
          return _loadProgress > 0 && _loadProgress < 100
              ? l10n.sessionPhaseLoadingPercent(_loadProgress)
              : l10n.statusConnecting;
        }
        return l10n.sessionPhaseBooting;
      case 'offline':
        return l10n.sessionPhaseOffline;
      case 'online':
        return l10n.chipOnline;
    }
    if (_status == SessionStatus.loading) {
      return _loadProgress > 0 && _loadProgress < 100
          ? l10n.sessionPhaseLoadingPercent(_loadProgress)
          : l10n.statusConnecting;
    }
    if (effectiveStatus == SessionStatus.offline) {
      return _roomMissing
          ? l10n.sessionPhaseRoomMissing
          : l10n.sessionPhaseOffline;
    }
    return l10n.sessionPhaseBooting;
  }

  bool get _needsLinkReplacement =>
      _roomMissing ||
      _phase == 'room-missing' ||
      _phase == 'pairing-expired' ||
      _phase == 'pairing-rejected' ||
      _phase == 'revoked';

  String _routeDescription(
    proxy_state.ProxySettings? proxy,
    AppLocalizations l10n,
  ) {
    if (proxy != null && proxy.appliesTo(widget.device.id) && proxy.isValid) {
      return l10n.diagnosticsRouteProxy(
        proxyProtocolLabel(proxy.kind),
        proxy.host,
        proxy.port,
      );
    }
    return l10n.diagnosticsRouteDirect;
  }

  Future<void> _showDiagnostics() async {
    final l10n = AppLocalizations.of(context)!;
    final supported = ref.read(_documentStartSupported).asData?.value;
    final session =
        ref.read(sessionStatusProvider)[widget.device.id] ?? _status;
    final telemetry = ref.read(sessionTelemetryProvider)[widget.device.id];
    final proxy = ref.read(proxy_state.proxySettingsProvider).asData?.value;
    final relayStats =
        (proxy != null && proxy.appliesTo(widget.device.id) && proxy.isValid)
        ? ref.read(webViewProxyProvider).relayStats
        : null;
    final status = switch ((_room, supported, session)) {
      (null, _, _) => l10n.statusError,
      (_, false, _) => l10n.workerWebViewUnsupported,
      (_, _, SessionStatus.loading) => l10n.statusConnecting,
      (_, _, SessionStatus.ready) => l10n.statusLive,
      (_, _, SessionStatus.online) => l10n.chipOnline,
      (_, _, SessionStatus.offline) => l10n.chipOffline,
      (_, _, SessionStatus.error) => l10n.statusError,
    };
    final origin = _room?.url.origin;
    final appVersion = PackageInfo.fromPlatform();
    final workspaceLabel = telemetry?.workspaceName != null
        ? (telemetry!.gitBranch != null
              ? '${telemetry.workspaceName} (${telemetry.gitBranch})'
              : telemetry.workspaceName!)
        : null;
    final aiStateLabel = telemetry == null
        ? null
        : (telemetry.isWaitingApproval
              ? l10n.agentPendingApprovals(telemetry.pendingApprovals)
              : (telemetry.isAgentRunning
                    ? l10n.agentStateRunning
                    : l10n.agentStateIdle));

    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.workerToolDiagnostics),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(status),
            if (_phase != null) ...[
              const SizedBox(height: 6),
              Text(
                l10n.diagnosticsPhaseLine(_phaseLabel(_phase, session, l10n)),
              ),
            ],
            if (telemetry?.rttMs != null) ...[
              const SizedBox(height: 4),
              Text(
                l10n.diagnosticsRttLine(
                  telemetry!.rttMs!,
                  telemetry.reconnectCount,
                ),
              ),
            ] else if ((telemetry?.reconnectCount ?? 0) > 0) ...[
              const SizedBox(height: 4),
              Text(
                l10n.diagnosticsReconnectsOnlyLine(telemetry!.reconnectCount),
              ),
            ],
            if (workspaceLabel != null && aiStateLabel != null) ...[
              const SizedBox(height: 4),
              Text(l10n.diagnosticsWorkspaceLine(workspaceLabel, aiStateLabel)),
            ],
            if (_closeCode != null) ...[
              const SizedBox(height: 4),
              Text(l10n.diagnosticsCloseCodeLine(_closeCode!)),
            ],
            if (_errorDetail != null) ...[
              const SizedBox(height: 6),
              Text(_errorDetail!),
            ] else if (session == SessionStatus.offline) ...[
              const SizedBox(height: 8),
              Text(
                _roomMissing
                    ? l10n.workerRoomMissingDetail
                    : l10n.errorBannerDetail,
              ),
            ],
            const SizedBox(height: 8),
            Text(_routeDescription(proxy, l10n)),
            if (relayStats != null) ...[
              const SizedBox(height: 4),
              Text(
                l10n.diagnosticsRelayStatsLine(
                  relayStats.isolated
                      ? l10n.diagnosticsRelayIsolateMode
                      : l10n.diagnosticsRelayMainMode,
                  relayStats.activeConnections,
                  relayStats.totalConnections,
                  relayStats.failedConnections,
                  relayStats.lastHandshakeMs != null
                      ? l10n.diagnosticsRelayHandshakeSuffix(
                          relayStats.lastHandshakeMs!,
                        )
                      : '',
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text(l10n.roomIdShort(widget.device.roomIdSuffix)),
            if (origin != null) SelectableText(origin),
            FutureBuilder<PackageInfo>(
              future: appVersion,
              builder: (context, snapshot) {
                final info = snapshot.data;
                if (info == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${l10n.appName} ${l10n.aboutVersionValue(info.version, info.buildNumber)}',
                  ),
                );
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('proxy'),
            child: Text(l10n.proxySettingsTitle),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('rename'),
            child: Text(l10n.menuRename),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(
              MaterialLocalizations.of(dialogContext).closeButtonLabel,
            ),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      await ManagePage.showRenameDevice(context, ref, widget.device);
    } else if (action == 'proxy') {
      await _openProxySettings();
    }
  }

  Widget _buildAppBarTitle({
    required BuildContext context,
    required AppLocalizations l10n,
    required bool isOnline,
    required bool proxyApplied,
    required WorkspaceTelemetry? telemetry,
  }) {
    final zt = context.zt;
    final rtt = telemetry?.rttMs;
    final highLatency = rtt != null && rtt > 800;
    final routeLabel = rtt != null
        ? (proxyApplied
              ? l10n.sessionRttProxy(rtt)
              : l10n.sessionRttDirect(rtt))
        : (proxyApplied ? l10n.proxyBadgeLabel : l10n.directBadgeLabel);
    final wsPart = telemetry?.workspaceName != null
        ? (telemetry!.isAgentRunning
              ? '${telemetry.workspaceName} (${l10n.agentStateRunning})'
              : telemetry.workspaceName!)
        : null;

    return InkWell(
      key: const Key('session-title-switcher'),
      borderRadius: BorderRadius.circular(8),
      onTap: _showQuickDeviceSwitcher,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.device.displayName(l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.expand_more_rounded, size: 17, color: zt.textLo),
              ],
            ),
            if (isOnline) ...[
              const SizedBox(height: 1),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: highLatency ? zt.warn : zt.live,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      wsPart != null ? '$routeLabel · $wsPart' : routeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: highLatency ? zt.warn : zt.textLo,
                      ),
                    ),
                  ),
                  if (telemetry != null && telemetry.isWaitingApproval) ...[
                    const SizedBox(width: 6),
                    Container(
                      key: const Key('session-approval-pill'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: zt.warn.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: zt.warn.withValues(alpha: 0.4),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        l10n.agentPendingApprovals(telemetry.pendingApprovals),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: zt.warn,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildImmersiveOverlay({
    required BuildContext context,
    required AppLocalizations l10n,
    required SessionStatus effectiveStatus,
    required WorkspaceTelemetry? telemetry,
  }) {
    final zt = context.zt;
    final approvals = telemetry?.pendingApprovals ?? 0;
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 8,
      right: 10,
      child: Material(
        color: zt.surface.withValues(alpha: 0.86),
        shape: StadiumBorder(
          side: BorderSide(
            color: approvals > 0 ? zt.warn : zt.hairlineBright,
            width: 0.8,
          ),
        ),
        elevation: 3,
        child: InkWell(
          key: const Key('session-fullscreen-exit'),
          customBorder: const StadiumBorder(),
          onTap: () {
            ZrHaptics.tap();
            setState(() => _immersive = false);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusLed(status: effectiveStatus, size: 7),
                if (approvals > 0) ...[
                  const SizedBox(width: 5),
                  Text(
                    '$approvals',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: zt.warn,
                    ),
                  ),
                ],
                const SizedBox(width: 5),
                Tooltip(
                  message: l10n.sessionFullscreenExit,
                  child: Icon(
                    Icons.fullscreen_exit_rounded,
                    size: 17,
                    color: zt.textHi,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBanner({
    required BuildContext context,
    required SessionStatus effectiveStatus,
    required proxy_state.ProxySettings? proxy,
    required AppLocalizations l10n,
  }) {
    final zt = context.zt;
    final proxyApplied = proxy?.appliesTo(widget.device.id) ?? false;
    final hasSavedProxy = proxy?.isValid ?? false;
    final phaseText = _phaseLabel(_phase, effectiveStatus, l10n);
    final showSlowAction =
        _slowLoadHint && !proxyApplied && !_needsLinkReplacement;
    final showReplaceAction = _needsLinkReplacement;

    return Container(
      key: const Key('session-status-banner'),
      padding: const EdgeInsets.fromLTRB(12, 7, 10, 7),
      decoration: BoxDecoration(
        color: zt.surface,
        border: Border(bottom: BorderSide(color: zt.hairline, width: 0.8)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusLed(status: effectiveStatus, size: 8),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  phaseText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: zt.textHi,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                key: const Key('session-route-chip'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => _openProxySettings(enableForDevice: !proxyApplied),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: proxyApplied ? zt.accentSubtle : zt.surfaceHi,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: proxyApplied ? zt.accentBorder : zt.hairline,
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        proxyApplied
                            ? Icons.alt_route_rounded
                            : Icons.public_rounded,
                        size: 12,
                        color: proxyApplied ? zt.accent : zt.textLo,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        proxyApplied
                            ? l10n.proxyBadgeLabel
                            : l10n.directBadgeLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: proxyApplied ? zt.accent : zt.textLo,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (showSlowAction) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.bolt_rounded, size: 14, color: zt.warn),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.sessionSlowLoadHint,
                    style: TextStyle(fontSize: 11.5, color: zt.textLo),
                  ),
                ),
                TextButton(
                  key: const Key('session-slow-proxy-action'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () async {
                    if (hasSavedProxy) {
                      await enableSavedProxyForDevice(
                        context,
                        ref,
                        widget.device,
                      );
                    } else {
                      await _openProxySettings(enableForDevice: true);
                    }
                  },
                  child: Text(
                    hasSavedProxy
                        ? l10n.sessionEnableProxyNow
                        : l10n.sessionConfigureProxy,
                  ),
                ),
              ],
            ),
          ] else if (showReplaceAction) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const Key('session-banner-replace-link'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => ManagePage.showReplacePairingLink(
                  context,
                  ref,
                  widget.device,
                ),
                icon: const Icon(Icons.link_rounded, size: 15),
                label: Text(l10n.menuReplace),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWebView(WorkerWebView room) {
    final viewKey = _webViewKey;
    final uaSuffix = ref.watch(_appUserAgentSuffix).asData?.value ?? 'LLink';
    return InAppWebView(
      key: ValueKey(viewKey),
      initialUrlRequest: URLRequest(url: WebUri.uri(room.url)),
      initialUserScripts: UnmodifiableListView([
        UserScript(
          source: room.storageScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: true,
          allowedOriginRules: {room.url.origin},
        ),
        UserScript(
          source: WorkerConnection.scriptFor(room),
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: true,
          allowedOriginRules: {room.url.origin},
        ),
      ]),
      initialSettings: InAppWebViewSettings(
        applicationNameForUserAgent: uaSuffix,
        useShouldOverrideUrlLoading: true,
        useOnRenderProcessGone: true,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        allowFileAccess: false,
        // 允许读取系统文件选择器返回的 content:// URI 以支持对话内上传图片/文件，仍禁止 file:// 本地文件访问。
        allowContentAccess: true,
        thirdPartyCookiesEnabled: false,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
      ),
      onWebViewCreated: (controller) {
        if (!mounted || viewKey != _webViewKey) return;
        _controller = controller;
        controller.addJavaScriptHandler(
          handlerName: 'lremoteState',
          callback: (args) {
            if (!_isCurrent(controller)) return null;
            unawaited(
              _applyConnectionPayload(
                controller,
                _documentGeneration,
                args.isNotEmpty ? args.first : null,
              ),
            );
            return null;
          },
        );
        controller.addJavaScriptHandler(
          handlerName: 'lremotePairing',
          callback: (args) {
            if (!_isCurrent(controller)) return null;
            unawaited(
              _applyPairingState(
                controller,
                _documentGeneration,
                args.isNotEmpty ? args.first : null,
              ),
            );
            return null;
          },
        );
        _report(SessionStatus.loading);
        _armSlowLoadTimer();
      },
      shouldOverrideUrlLoading: (_, action) async =>
          !action.isForMainFrame || room.allowsNavigation(action.request.url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
      onLoadStart: _loadStarted,
      onProgressChanged: (controller, progress) {
        if (!_isCurrent(controller)) return;
        final clamped = progress.clamp(0, 100);
        if (clamped != _loadProgress) {
          setState(() => _loadProgress = clamped);
        }
      },
      onLoadStop: _loadStopped,
      onUpdateVisitedHistory: (controller, url, _) {
        if (_room?.matchesRoom(url) == true && url?.hasFragment == false) {
          unawaited(_checkPairing(controller));
        }
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame == true) {
          _loadFailed(controller, detail: _safeErrorDetail(error.description));
        } else if (_isCriticalAsset(request.url)) {
          _assetLoadFailed = true;
          final live = ref.read(sessionStatusProvider)[widget.device.id];
          if (_status != SessionStatus.error &&
              live != SessionStatus.online &&
              (_phase == null || _phase == 'booting')) {
            final l10n = AppLocalizations.of(context);
            _loadFailed(controller, detail: l10n?.sessionAssetLoadFailed);
          }
        }
      },
      onReceivedHttpError: (controller, request, response) {
        final code = response.statusCode ?? 0;
        if (code < 400) return;
        if (request.isForMainFrame == true) {
          _loadFailed(controller, detail: 'HTTP $code');
        } else if (_isCriticalAsset(request.url)) {
          _assetLoadFailed = true;
          final live = ref.read(sessionStatusProvider)[widget.device.id];
          if (_status != SessionStatus.error &&
              live != SessionStatus.online &&
              (_phase == null || _phase == 'booting')) {
            final l10n = AppLocalizations.of(context);
            final prefix = l10n?.sessionAssetLoadFailed ?? '';
            _loadFailed(
              controller,
              detail: prefix.isEmpty ? 'HTTP $code' : '$prefix (HTTP $code)',
            );
          }
        }
      },
      onRenderProcessGone: (controller, detail) {
        if (!_isCurrent(controller)) return;
        final l10n = AppLocalizations.of(context);
        _loadFailed(controller, detail: l10n?.sessionRendererGone);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(deviceListProvider);
    final activeIndex = ref.watch(activeTabProvider);
    final liveStatus = ref.watch(sessionStatusProvider)[widget.device.id];
    final telemetry = ref.watch(sessionTelemetryProvider)[widget.device.id];
    final proxy = ref.watch(proxy_state.proxySettingsProvider).asData?.value;
    final proxyApplied = proxy?.appliesTo(widget.device.id) ?? false;
    final isActive =
        activeIndex >= 0 &&
        activeIndex < devices.length &&
        devices[activeIndex].id == widget.device.id;
    _opened |= isActive;

    ref.listen<AppLifecycleState>(appLifecycleProvider, (prev, next) {
      if (next == AppLifecycleState.resumed) {
        final ctrl = _controller;
        if (ctrl != null) {
          unawaited(_checkConnection(ctrl, _documentGeneration));
          if (widget.device.capability != null) {
            unawaited(_checkPairing(ctrl));
          }
        }
      }
    });

    final supported = _opened ? ref.watch(_documentStartSupported) : null;
    final room = _room;
    final l10n = AppLocalizations.of(context)!;
    final canOpen = supported?.asData?.value == true;
    final unsupported = supported?.asData?.value == false;
    final hasError =
        room == null || unsupported || _status == SessionStatus.error;
    final effectiveStatus = liveStatus ?? _status;
    final isOnline = liveStatus == SessionStatus.online;
    final showStatusBanner =
        !_immersive && canOpen && room != null && !hasError && !isOnline;

    return PopScope(
      canPop: !isActive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && isActive) {
          unawaited(_handleSystemBack(hasError: hasError));
        }
      },
      child: Scaffold(
        appBar: _immersive
            ? null
            : AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: l10n.manageTitle,
                  onPressed: _goHome,
                ),
                titleSpacing: 0,
                title: _buildAppBarTitle(
                  context: context,
                  l10n: l10n,
                  isOnline: isOnline,
                  proxyApplied: proxyApplied,
                  telemetry: telemetry,
                ),
                actions: [
                  IconButton(
                    key: const Key('session-fullscreen-toggle'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.fullscreen_rounded),
                    tooltip: l10n.sessionFullscreenEnter,
                    onPressed: () {
                      ZrHaptics.tap();
                      setState(() => _immersive = true);
                    },
                  ),
                  IconButton(
                    key: const Key('session-replace-link'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.link_rounded),
                    tooltip: l10n.menuReplace,
                    onPressed: () => ManagePage.showReplacePairingLink(
                      context,
                      ref,
                      widget.device,
                    ),
                  ),
                  IconButton(
                    key: const Key('session-toolbox'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.grid_view_rounded),
                    tooltip: l10n.workerToolboxTitle,
                    onPressed: _openToolbox,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.refresh),
                    tooltip: l10n.refreshTooltip,
                    onPressed: _refresh,
                  ),
                ],
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child:
                      _opened &&
                          !hasError &&
                          !_roomMissing &&
                          _status == SessionStatus.loading
                      ? LinearProgressIndicator(
                          minHeight: 2,
                          value: _loadProgress > 5 && _loadProgress < 100
                              ? _loadProgress / 100
                              : null,
                        )
                      : const SizedBox(height: 2),
                ),
              ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showStatusBanner)
              _buildStatusBanner(
                context: context,
                effectiveStatus: effectiveStatus,
                proxy: proxy,
                l10n: l10n,
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (canOpen && room != null)
                    Padding(
                      padding: EdgeInsets.only(
                        top: _immersive ? MediaQuery.paddingOf(context).top : 0,
                      ),
                      child: _buildWebView(room),
                    ),
                  if (hasError)
                    ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                unsupported
                                    ? l10n.workerWebViewUnsupported
                                    : l10n.statusError,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (!unsupported) ...[
                                const SizedBox(height: 8),
                                Text(
                                  _errorDetail ?? l10n.errorBannerDetail,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: context.zt.textLo,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _routeDescription(proxy, l10n),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: context.zt.textTertiary,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                alignment: WrapAlignment.center,
                                children: [
                                  TextButton(
                                    key: const Key('session-retry'),
                                    onPressed: _refresh,
                                    child: Text(l10n.retry),
                                  ),
                                  if (!unsupported && room != null) ...[
                                    TextButton(
                                      key: const Key('session-error-proxy'),
                                      onPressed: () => _openProxySettings(
                                        enableForDevice:
                                            !(proxy?.appliesTo(
                                                  widget.device.id,
                                                ) ??
                                                false),
                                      ),
                                      child: Text(l10n.proxySettingsTitle),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          ManagePage.showReplacePairingLink(
                                            context,
                                            ref,
                                            widget.device,
                                          ),
                                      child: Text(l10n.menuReplace),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_immersive)
                    _buildImmersiveOverlay(
                      context: context,
                      l10n: l10n,
                      effectiveStatus: effectiveStatus,
                      telemetry: telemetry,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
