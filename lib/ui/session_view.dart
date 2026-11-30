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
import '../services/worker_connection.dart';
import '../services/worker_toolbox.dart';
import '../services/worker_webview.dart';
import '../state/session_pool.dart';
import '../state/session_status.dart';
import 'haptics.dart';
import 'manage_page.dart';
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

class SessionView extends ConsumerStatefulWidget {
  const SessionView({super.key, required this.device});

  final RemoteDevice device;

  @override
  ConsumerState<SessionView> createState() => _SessionViewState();
}

class _SessionViewState extends ConsumerState<SessionView> {
  static const _scriptTimeout = Duration(seconds: 3);

  late RemoteDevice _entry = widget.device;
  late WorkerWebView? _room = WorkerWebView.forDevice(_entry);
  InAppWebViewController? _controller;
  SessionStatus _status = SessionStatus.loading;
  Timer? _pairingProbe;
  Timer? _connectionProbe;
  int _documentGeneration = 0;
  int? _checkingConnectionGeneration;
  int _webViewKey = 0;
  bool _opened = false;
  int? _checkingPairingGeneration;
  bool _retryUsed = false;
  bool _toolboxOpen = false;
  bool _roomMissing = false;

  @override
  void initState() {
    super.initState();
    // The plugin's debug event payload includes the invitation fragment.
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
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
      _room = WorkerWebView.forDevice(device);
      _controller = null;
      _stopProbe();
      _stopConnectionProbe();
      _retryUsed = false;
      _roomMissing = false;
      _status = SessionStatus.loading;
      _webViewKey++;
    }
  }

  @override
  void dispose() {
    _stopProbe();
    _stopConnectionProbe();
    super.dispose();
  }

  void _stopProbe() {
    _pairingProbe?.cancel();
    _pairingProbe = null;
  }

  void _report(SessionStatus status) {
    if (!mounted) return;
    if (_status != status || _roomMissing) {
      setState(() {
        _status = status;
        _roomMissing = false;
      });
    }
    ref.read(sessionStatusProvider.notifier).report(widget.device.id, status);
  }

  bool _isCurrent(InAppWebViewController controller, [int? generation]) =>
      mounted &&
      identical(controller, _controller) &&
      (generation == null || generation == _documentGeneration);

  void _loadStarted(InAppWebViewController controller, Uri? url) {
    if (!_isCurrent(controller)) return;
    _stopProbe();
    _stopConnectionProbe();
    _report(SessionStatus.loading);
    if (_room?.matchesRoom(url) == true) _startConnectionProbe(controller);
  }

  void _loadFailed(InAppWebViewController controller) {
    if (!_isCurrent(controller)) return;
    _stopProbe();
    _stopConnectionProbe();
    _report(SessionStatus.error);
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
      setState(() => _status = SessionStatus.ready);
      final status = ref.read(sessionStatusProvider)[widget.device.id];
      if (status == null || status == SessionStatus.loading) {
        ref
            .read(sessionStatusProvider.notifier)
            .report(widget.device.id, SessionStatus.ready);
      }
      _startConnectionProbe(controller);
      unawaited(_checkConnection(controller, generation));
      if (widget.device.capability != null) {
        _stopProbe();
        _pairingProbe = Timer.periodic(const Duration(seconds: 1), (_) {
          unawaited(_checkPairing(controller));
        });
        await _checkPairing(controller);
      }
    } catch (_) {
      if (_isCurrent(controller, generation)) _loadFailed(controller);
    }
  }

  void _stopConnectionProbe() {
    _documentGeneration++;
    _connectionProbe?.cancel();
    _connectionProbe = null;
  }

  void _startConnectionProbe(InAppWebViewController controller) {
    if (_connectionProbe != null) return;
    final generation = _documentGeneration;
    _connectionProbe = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_checkConnection(controller, generation));
    });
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
      final source = widget.device;
      final result = await controller
          .evaluateJavascript(source: WorkerConnection.readState)
          .timeout(_scriptTimeout);
      if (!_isCurrent(controller, generation)) return;
      final (:state, :desktopName) = WorkerConnection.readSnapshot(result);
      if (_status == SessionStatus.loading && state != 'room-missing') return;
      final status = switch (state) {
        'online' => SessionStatus.online,
        'offline' || 'room-missing' => SessionStatus.offline,
        'connecting' => SessionStatus.ready,
        _ => null,
      };
      if (status != null) {
        final roomMissing = state == 'room-missing';
        if (roomMissing != _roomMissing) {
          setState(() => _roomMissing = roomMissing);
        }
        ref
            .read(sessionStatusProvider.notifier)
            .report(widget.device.id, status);
        if (status == SessionStatus.online &&
            desktopName != null &&
            desktopName != widget.device.desktopName) {
          await ref
              .read(deviceListProvider.notifier)
              .updateDesktopName(source, desktopName);
        }
      }
    } catch (_) {
      // During page transitions the JavaScript context can disappear.
    } finally {
      if (_checkingConnectionGeneration == generation) {
        _checkingConnectionGeneration = null;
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
      _stopProbe();
      return;
    }
    _checkingPairingGeneration = generation;
    try {
      final state = await controller
          .evaluateJavascript(source: WorkerWebView.readState)
          .timeout(_scriptTimeout);
      if (!_isCurrent(controller, generation) ||
          widget.device.capability != paired.capability) {
        return;
      }
      if (state == 'stored') {
        await ref.read(deviceListProvider.notifier).clearCapability(paired);
        if (_isCurrent(controller, generation)) _stopProbe();
      } else if (state == 'retry' && !_retryUsed) {
        _retryUsed = true;
        _stopProbe();
        await _reload(controller);
      }
    } catch (_) {
      // A closed or navigating view can reject the read. The next read is
      // bound to the current document and does not carry credentials.
    } finally {
      if (_checkingPairingGeneration == generation) {
        _checkingPairingGeneration = null;
      }
    }
  }

  void _goHome() {
    ZrHaptics.tap();
    ref
        .read(activeTabProvider.notifier)
        .set(ref.read(deviceListProvider).length);
  }

  void _refresh() {
    ZrHaptics.tap();
    final controller = _controller;
    if (controller == null) {
      ref.invalidate(_documentStartSupported);
      return;
    }
    _stopProbe();
    _stopConnectionProbe();
    _report(SessionStatus.loading);
    unawaited(_reload(controller));
  }

  Future<void> _reload(InAppWebViewController controller) async {
    final generation = _documentGeneration;
    try {
      final current = await controller.getUrl();
      if (!_isCurrent(controller, generation)) return;
      final target = WorkerWebView.forDevice(widget.device)?.url;
      if (target == null) {
        _loadFailed(controller);
      } else if (current?.toString() == target.toString()) {
        await controller.reload();
      } else if (_room?.matchesRoom(current) == true) {
        // A fragment-only navigation leaves the current SPA bootstrapped.
        setState(() {
          _entry = widget.device;
          _room = WorkerWebView.forDevice(_entry);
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
        tools: [...tools, WorkerTool.diagnostics],
      );
      if (!mounted || selected == null) return;
      if (selected == WorkerTool.diagnostics) {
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

  Future<void> _showDiagnostics() async {
    final l10n = AppLocalizations.of(context)!;
    final supported = ref.read(_documentStartSupported).asData?.value;
    final session =
        ref.read(sessionStatusProvider)[widget.device.id] ?? _status;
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
    final rename = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.workerToolDiagnostics),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(status),
            if (session == SessionStatus.offline) ...[
              const SizedBox(height: 8),
              Text(
                _roomMissing
                    ? l10n.workerRoomMissingDetail
                    : l10n.errorBannerDetail,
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
            onPressed: () => Navigator.of(dialogContext).pop(true),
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
    if (rename == true && mounted) {
      await ManagePage.showRenameDevice(context, ref, widget.device);
    }
  }

  Widget _buildWebView(WorkerWebView room) {
    final viewKey = _webViewKey;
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
        useShouldOverrideUrlLoading: true,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        allowFileAccess: false,
        allowContentAccess: false,
        thirdPartyCookiesEnabled: false,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
      ),
      onWebViewCreated: (controller) {
        if (!mounted || viewKey != _webViewKey) return;
        _controller = controller;
        _startConnectionProbe(controller);
      },
      shouldOverrideUrlLoading: (_, action) async =>
          !action.isForMainFrame || room.allowsNavigation(action.request.url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
      onLoadStart: _loadStarted,
      onLoadStop: _loadStopped,
      onUpdateVisitedHistory: (controller, url, _) {
        if (_room?.matchesRoom(url) == true && url?.hasFragment == false) {
          unawaited(_checkPairing(controller));
        }
      },
      onReceivedError: (controller, request, _) {
        if (request.isForMainFrame == true) _loadFailed(controller);
      },
      onReceivedHttpError: (controller, request, response) {
        if (request.isForMainFrame == true &&
            (response.statusCode ?? 0) >= 400) {
          _loadFailed(controller);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(deviceListProvider);
    final activeIndex = ref.watch(activeTabProvider);
    final isActive =
        activeIndex >= 0 &&
        activeIndex < devices.length &&
        devices[activeIndex].id == widget.device.id;
    _opened |= isActive;
    final supported = _opened ? ref.watch(_documentStartSupported) : null;
    final room = _room;
    final l10n = AppLocalizations.of(context)!;
    final canOpen = supported?.asData?.value == true;
    final unsupported = supported?.asData?.value == false;
    final hasError =
        room == null || unsupported || _status == SessionStatus.error;

    return PopScope(
      canPop: !isActive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && isActive) _goHome();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: l10n.manageTitle,
            onPressed: _goHome,
          ),
          title: Text(widget.device.displayName(l10n)),
          actions: [
            IconButton(
              key: const Key('session-replace-link'),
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
              icon: const Icon(Icons.grid_view_rounded),
              tooltip: l10n.workerToolboxTitle,
              onPressed: _openToolbox,
            ),
            IconButton(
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
                ? const LinearProgressIndicator(minHeight: 2)
                : const SizedBox(height: 2),
          ),
        ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (canOpen && room != null) _buildWebView(room),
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
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          key: const Key('session-retry'),
                          onPressed: _refresh,
                          child: Text(l10n.retry),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
