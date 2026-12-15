import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/deep_link.dart';
import '../services/device_import.dart';
import '../services/link_builder.dart';
import '../services/webview_proxy.dart';
import '../state/app_lifecycle.dart';
import '../state/keepalive.dart';
import '../state/proxy_settings.dart';
import '../state/session_pool.dart';
import '../state/session_status.dart';
import '../theme.dart';
import 'manage_page.dart';
import 'proxy_prompt_sheet.dart';
import 'proxy_settings_page.dart';
import 'settings_page.dart';
import 'session_view.dart';
import 'haptics.dart';
import 'status_led.dart';

/// 宽屏双栏断点（P4-5）：≥600dp 设备列表栏 + 会话区。
const double kWideBreakpoint = 600;

/// 左栏宽度（P4-5）。
const double kRailWidth = 240;

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final _managePageKey = GlobalKey();
  bool _handlingDeepLink = false;
  late final _webViewProxy = ref.read(webViewProxyProvider);
  WebViewProxyRoute? _requestedProxy;
  Future<bool>? _proxyChange;
  ({bool isolated, bool ready, String? activeId})? _sessionAvailability;
  String? _keptIsolatedDeviceId;

  @override
  void initState() {
    super.initState();
    DeepLinkService.listen(_handleDeepLink);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initial = await DeepLinkService.initialLink();
      if (initial != null && mounted) await _handleDeepLink(initial);
    });
  }

  @override
  void dispose() {
    DeepLinkService.unlisten(_handleDeepLink);
    unawaited(
      (_proxyChange ?? Future.value(true)).then((_) async {
        try {
          await _webViewProxy.apply(null);
        } catch (_) {
          // The relay has already been closed.
        }
      }),
    );
    super.dispose();
  }

  Future<void> _handleDeepLink(String raw) async {
    if (!mounted || _handlingDeepLink) return;
    final device = LinkBuilder.parse(raw);
    if (device == null) {
      _shellSnack((l10n) => l10n.deepLinkInvalid);
      return;
    }
    _handlingDeepLink = true;
    try {
      await ref.read(deviceListProvider.notifier).whenLoaded;
      if (!mounted) return;
      final duplicate = findDuplicateRoom(ref.read(deviceListProvider), device);
      final l10n = AppLocalizations.of(context)!;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.deepLinkImportTitle),
          content: Text(
            l10n.deepLinkImportBody(
              duplicate?.displayName(l10n) ?? device.displayName(l10n),
            ),
          ),
          actions: [
            TextButton(
              key: const Key('deeplink-import-cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.commonCancel),
            ),
            TextButton(
              key: const Key('deeplink-import-confirm'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.deepLinkImportTitle),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final pendingImports = ref.read(pendingImportDevicesProvider.notifier);
      if (duplicate == null) pendingImports.hold(device.id);
      try {
        await ref.read(deviceListProvider.notifier).add(device);
        if (!mounted) return;
        final saved = findDuplicateRoom(ref.read(deviceListProvider), device);
        if (saved != null) {
          if (duplicate == null) {
            ZrHaptics.success();
            await showPostAddProxyPrompt(context, ref, saved);
            if (!mounted) return;
          }
          if (duplicate == null) pendingImports.release(device.id);
          _jumpTo(saved.id);
        }
        if (duplicate != null && saved != null) {
          _shellSnack((l10n) => l10n.importDuplicate(saved.displayName(l10n)));
        }
      } finally {
        if (duplicate == null) pendingImports.release(device.id);
      }
    } catch (_) {
      _shellSnack((l10n) => l10n.importFailed);
    } finally {
      _handlingDeepLink = false;
    }
  }

  void _shellSnack(String Function(AppLocalizations l10n) message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message(AppLocalizations.of(context)!))),
    );
  }

  void _jumpTo(String deviceId) {
    if (!mounted) return;
    final index = ref
        .read(deviceListProvider)
        .indexWhere((d) => d.id == deviceId);
    if (index >= 0) ref.read(activeTabProvider.notifier).set(index);
  }

  void _requestProxy(WebViewProxyRoute? route) {
    _requestedProxy = route;
    final previous = _proxyChange;
    final detached = WidgetsBinding.instance.endOfFrame;
    late final Future<bool> change;
    change = detached.then((_) async {
      await previous;
      if (!mounted || !identical(_proxyChange, change)) return false;
      try {
        await _webViewProxy.apply(route);
        return true;
      } catch (_) {
        return false;
      }
    });
    _proxyChange = change;
  }

  void _forgetSuspendedSessions(bool isolated, String? activeId, bool ready) {
    final availability = (
      isolated: isolated,
      ready: ready,
      activeId: isolated && ready ? activeId : null,
    );
    if (availability == _sessionAvailability) return;
    _sessionAvailability = availability;
    if (!isolated && ready) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sessionAvailability != availability) return;
      final statuses = ref.read(sessionStatusProvider);
      final notifier = ref.read(sessionStatusProvider.notifier);
      for (final id in statuses.keys) {
        if (id != availability.activeId) notifier.forget(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(deviceListProvider);
    final active = ref.watch(activeTabProvider);
    final proxyState = ref.watch(proxySettingsProvider);
    final pendingImports = ref.watch(pendingImportDevicesProvider);

    ref.watch(keepAliveControllerProvider);

    // 应用从后台恢复前台时检查代理中转是否被系统回收；若已关闭则自动重建路由。
    ref.listen(appLifecycleProvider, (prev, next) {
      if (next == AppLifecycleState.resumed &&
          prev != AppLifecycleState.resumed &&
          _requestedProxy != null &&
          _webViewProxy.isRelayClosed) {
        setState(() => _requestProxy(_requestedProxy));
      }
    });

    ref.listen(deviceListProvider, (prev, next) {
      final count = next.length + 1;
      final hasPendingImport = ref
          .read(pendingImportDevicesProvider)
          .isNotEmpty;
      // 在设备库添加新设备且正在展示代理选择抽屉时，保持停留在 ManagePage 槽位，
      // 防止新设备插入导致原 ManagePage 下标滑落到新设备并提前触发连接。
      if (hasPendingImport &&
          prev != null &&
          next.length > prev.length &&
          ref.read(activeTabProvider) == prev.length) {
        ref.read(activeTabProvider.notifier).set(next.length);
      } else {
        ref.read(activeTabProvider.notifier).clampTo(count);
      }
      if (!hasPendingImport &&
          prev != null &&
          prev.isEmpty &&
          next.isNotEmpty) {
        ref.read(activeTabProvider.notifier).restoreLast();
      }
    });

    final rawActiveDevice = active < devices.length ? devices[active] : null;
    final activeDevice =
        rawActiveDevice != null && !pendingImports.contains(rawActiveDevice.id)
        ? rawActiveDevice
        : null;
    final proxy = proxyState.asData?.value;
    final isolated = proxy != null && devices.any((d) => proxy.appliesTo(d.id));
    if (!isolated) {
      _keptIsolatedDeviceId = null;
    } else if (activeDevice != null) {
      _keptIsolatedDeviceId = activeDevice.id;
    } else if (_keptIsolatedDeviceId != null &&
        !devices.any((d) => d.id == _keptIsolatedDeviceId)) {
      _keptIsolatedDeviceId = null;
    }
    // Returning to ManagePage does not mount any WebView; keep the single
    // isolated session alive so its online status stays accurate and re-entry
    // is instant, while still tearing down before switching devices or routes.
    RemoteDevice? retainedDevice = activeDevice;
    if (retainedDevice == null && isolated && _keptIsolatedDeviceId != null) {
      for (final d in devices) {
        if (d.id == _keptIsolatedDeviceId) {
          retainedDevice = d;
          break;
        }
      }
    }
    final needsProxy =
        retainedDevice != null &&
        (proxy?.appliesTo(retainedDevice.id) ?? false);
    final worker = needsProxy ? Uri.tryParse(retainedDevice.baseUrl) : null;
    final WebViewProxyRoute? route =
        proxy != null && worker != null && proxy.isValid
        ? (
            worker: worker,
            kind: proxy.kind,
            host: proxy.host,
            port: proxy.port,
            username: proxy.username,
            password: proxy.password,
          )
        : null;
    if (_requestedProxy != route ||
        (route != null && _webViewProxy.isRelayClosed)) {
      _requestProxy(route);
    }

    return Scaffold(
      body: SafeArea(
        top: false,
        child: FutureBuilder<bool>(
          future: _proxyChange,
          builder: (context, snapshot) {
            final routePending =
                _proxyChange != null &&
                snapshot.connectionState != ConnectionState.done;
            final failed =
                proxyState.hasError ||
                (needsProxy && route == null) ||
                (!routePending && snapshot.data == false);
            final ready = !failed && proxy != null && !routePending;
            _forgetSuspendedSessions(isolated, retainedDevice?.id, ready);
            final sessionPanes = <Widget>[
              for (final d in devices)
                if (pendingImports.contains(d.id))
                  SizedBox.shrink(key: ValueKey('pending-${d.id}'))
                else if (ready && (!isolated || d.id == retainedDevice?.id))
                  SessionView(key: ValueKey(d.id), device: d)
                else if (d.id == activeDevice?.id)
                  _ProxySessionPlaceholder(
                    key: ValueKey('proxy-placeholder-${d.id}'),
                    error: failed,
                    onRetry: () {
                      if (proxyState.hasError) {
                        ref.invalidate(proxySettingsProvider);
                      } else {
                        setState(() => _requestProxy(route));
                      }
                    },
                    onOpenProxy: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ProxySettingsPage(
                          preselectDeviceId: d.id,
                          popOnSave: true,
                        ),
                      ),
                    ),
                    onManage: () => ref
                        .read(activeTabProvider.notifier)
                        .set(devices.length),
                  )
                else
                  SizedBox.shrink(key: ValueKey('inactive-${d.id}')),
              // 必须带 GlobalKey：IndexedStack 内部用无 Key 的 Offstage 包裹每个子项，
              // 普通 ValueKey 无法跨下标复用 Element；新增/删除设备导致 ManagePage 下标移动时，
              // 若无 GlobalKey 会销毁旧 Element 令代理选择抽屉的 context.mounted 变 false，
              // 导致用户点击「使用代理/添加代理」被静默吞掉。
              ManagePage(key: _managePageKey),
            ];
            return LayoutBuilder(
              builder: (context, constraints) {
                // P4-5：≥600dp 双栏（左设备列表栏 + 右当前会话）；窄屏保持
                // IndexedStack（含 ManagePage 管理页）不变。
                final wide = constraints.maxWidth >= kWideBreakpoint;
                if (!wide) {
                  return IndexedStack(
                    index: active.clamp(0, devices.length),
                    children: sessionPanes,
                  );
                }
                final showSession =
                    active < devices.length && devices.isNotEmpty;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: kRailWidth,
                      child: _WideDeviceRail(
                        devices: devices,
                        activeId: showSession ? devices[active].id : null,
                        onPick: (id) {
                          final i = devices.indexWhere((d) => d.id == id);
                          if (i >= 0) {
                            ref.read(activeTabProvider.notifier).set(i);
                          }
                        },
                      ),
                    ),
                    Container(width: 0.8, color: context.zt.hairline),
                    Expanded(
                      child: IndexedStack(
                        index: active.clamp(0, devices.length),
                        children: sessionPanes,
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _ProxySessionPlaceholder extends StatelessWidget {
  const _ProxySessionPlaceholder({
    super.key,
    required this.error,
    required this.onRetry,
    required this.onOpenProxy,
    required this.onManage,
  });

  final bool error;
  final VoidCallback onRetry;
  final VoidCallback onOpenProxy;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error) ...[
              Text(l10n.proxySettingsRouteFailed, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  TextButton(onPressed: onRetry, child: Text(l10n.retry)),
                  TextButton(
                    onPressed: onOpenProxy,
                    child: Text(l10n.proxySettingsTitle),
                  ),
                ],
              ),
            ] else
              const CircularProgressIndicator(),
            TextButton(onPressed: onManage, child: Text(l10n.manageTitle)),
          ],
        ),
      ),
    );
  }
}

/// 宽屏左栏提供设备切换、设置和添加设备入口。
class _WideDeviceRail extends ConsumerWidget {
  const _WideDeviceRail({
    required this.devices,
    required this.activeId,
    required this.onPick,
  });

  final List<RemoteDevice> devices;
  final String? activeId;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final statuses = ref.watch(sessionStatusProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: Row(
            children: [
              Image.asset('assets/brand/mark.png', width: 20, height: 20),
              const SizedBox(width: 8),
              Text(
                l10n.appName,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2.2,
                  color: context.zt.textHi,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: l10n.manageTitle,
                onPressed: () =>
                    ref.read(activeTabProvider.notifier).set(devices.length),
                icon: Icon(Icons.devices, color: context.zt.textLo),
              ),
              IconButton(
                tooltip: l10n.settingsEntryTitle,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                ),
                icon: Icon(Icons.settings_outlined, color: context.zt.textLo),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: context.zt.hairline),
        Expanded(
          child: devices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    l10n.emptyBody,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: context.zt.textLo,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: devices.length,
                  itemBuilder: (context, i) {
                    final d = devices[i];
                    final isActive = d.id == activeId;
                    final status = statuses[d.id];
                    return InkWell(
                      onTap: () => onPick(d.id),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: isActive
                              ? context.zt.accentSubtle
                              : Colors.transparent,
                          border: Border(
                            left: BorderSide(
                              width: 2.5,
                              color: isActive
                                  ? context.zt.accent
                                  : Colors.transparent,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            StatusLed(status: status, size: 7),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    d.displayName(l10n),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: isActive
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: isActive
                                          ? context.zt.accent
                                          : context.zt.textHi,
                                    ),
                                  ),
                                  Text(
                                    deviceStatusLabel(status, l10n),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: context.zt.textLo,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        Divider(height: 1, color: context.zt.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  key: const Key('rail-add-device'),
                  onPressed: () => ManagePage.showImportOptions(context, ref),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(l10n.addDeviceCardTitle),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
