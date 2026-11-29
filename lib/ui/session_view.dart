import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/platform_caps.dart';
import '../services/worker_webview.dart';
import '../state/session_pool.dart';
import '../state/session_status.dart';
import 'haptics.dart';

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
  late RemoteDevice _entry = widget.device;
  late WorkerWebView? _room = WorkerWebView.forDevice(_entry);
  InAppWebViewController? _controller;
  SessionStatus _status = SessionStatus.loading;
  Timer? _pairingProbe;
  int _webViewKey = 0;
  bool _opened = false;
  bool _probing = false;
  bool _retryUsed = false;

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
      _retryUsed = false;
      _status = SessionStatus.loading;
      _webViewKey++;
    }
  }

  @override
  void dispose() {
    _stopProbe();
    super.dispose();
  }

  void _stopProbe() {
    _pairingProbe?.cancel();
    _pairingProbe = null;
  }

  void _report(SessionStatus status) {
    if (!mounted) return;
    if (_status != status) setState(() => _status = status);
    ref.read(sessionStatusProvider.notifier).report(widget.device.id, status);
  }

  bool _isCurrent(InAppWebViewController controller) =>
      mounted && identical(controller, _controller);

  void _loadStarted(InAppWebViewController controller) {
    if (!_isCurrent(controller)) return;
    _stopProbe();
    _report(SessionStatus.loading);
  }

  void _loadFailed(InAppWebViewController controller) {
    if (!_isCurrent(controller)) return;
    _stopProbe();
    _report(SessionStatus.error);
  }

  Future<void> _loadStopped(InAppWebViewController controller, Uri? url) async {
    if (!_isCurrent(controller) || _status == SessionStatus.error) return;
    try {
      if (_room?.matchesRoom(url) != true) {
        _loadFailed(controller);
        return;
      }
      final state = await controller.evaluateJavascript(
        source: WorkerWebView.readState,
      );
      if (!_isCurrent(controller) || _status != SessionStatus.loading) return;
      if (state != 'ready' && state != 'stored' && state != 'retry') {
        _loadFailed(controller);
        return;
      }
      _report(SessionStatus.ready);
      if (widget.device.capability != null) {
        _stopProbe();
        _pairingProbe = Timer.periodic(const Duration(seconds: 1), (_) {
          unawaited(_checkPairing(controller));
        });
        await _checkPairing(controller);
      }
    } catch (_) {
      _loadFailed(controller);
    }
  }

  Future<void> _checkPairing(InAppWebViewController controller) async {
    if (!_isCurrent(controller) || _probing) return;
    final paired = _entry;
    if (paired.capability == null ||
        widget.device.capability != paired.capability) {
      _stopProbe();
      return;
    }
    _probing = true;
    try {
      final state = await controller.evaluateJavascript(
        source: WorkerWebView.readState,
      );
      if (!_isCurrent(controller) ||
          widget.device.capability != paired.capability) {
        return;
      }
      if (state == 'stored') {
        await ref.read(deviceListProvider.notifier).clearCapability(paired);
        if (_isCurrent(controller)) _stopProbe();
      } else if (state == 'retry' && !_retryUsed) {
        _retryUsed = true;
        _stopProbe();
        await _reload(controller);
      }
    } catch (_) {
      // A closed or navigating view can reject the read. The next read is
      // bound to the current document and does not carry credentials.
    } finally {
      _probing = false;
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
    _report(SessionStatus.loading);
    unawaited(_reload(controller));
  }

  Future<void> _reload(InAppWebViewController controller) async {
    try {
      final current = await controller.getUrl();
      if (!_isCurrent(controller)) return;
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
      _loadFailed(controller);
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
        if (mounted && viewKey == _webViewKey) _controller = controller;
      },
      shouldOverrideUrlLoading: (_, action) async =>
          !action.isForMainFrame || room.allowsNavigation(action.request.url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
      onLoadStart: (controller, _) => _loadStarted(controller),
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
              icon: const Icon(Icons.refresh),
              tooltip: l10n.refreshTooltip,
              onPressed: _refresh,
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: _opened && !hasError && _status == SessionStatus.loading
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
