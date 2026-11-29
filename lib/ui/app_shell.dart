import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/deep_link.dart';
import '../services/device_import.dart';
import '../services/link_builder.dart';
import '../state/keepalive.dart';
import '../state/session_pool.dart';
import '../state/session_status.dart';
import '../theme.dart';
import 'manage_page.dart';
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
  bool _handlingDeepLink = false;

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
      await ref.read(deviceListProvider.notifier).add(device);
      if (!mounted) return;
      final saved = findDuplicateRoom(ref.read(deviceListProvider), device);
      if (saved != null) _jumpTo(saved.id);
      if (duplicate != null && saved != null) {
        _shellSnack((l10n) => l10n.importDuplicate(saved.displayName(l10n)));
      }
      ZrHaptics.success();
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

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(deviceListProvider);
    final active = ref.watch(activeTabProvider);

    ref.watch(keepAliveControllerProvider);

    ref.listen(deviceListProvider, (prev, next) {
      final count = next.length + 1;
      ref.read(activeTabProvider.notifier).clampTo(count);
      if (prev != null && prev.isEmpty && next.isNotEmpty) {
        ref.read(activeTabProvider.notifier).restoreLast();
      }
    });

    final sessionPanes = <Widget>[
      for (final d in devices)
        KeyedSubtree(
          key: ValueKey(d.id),
          child: SessionView(device: d),
        ),
    ];

    return Scaffold(
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // P4-5：≥600dp 双栏（左设备列表栏 + 右当前会话）；窄屏保持
            // IndexedStack（含 ManagePage 管理页）不变。
            final wide = constraints.maxWidth >= kWideBreakpoint;
            if (!wide) {
              return IndexedStack(
                index: active.clamp(0, devices.length),
                children: [...sessionPanes, const ManagePage()],
              );
            }
            final showSession = active < devices.length && devices.isNotEmpty;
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
                      if (i >= 0) ref.read(activeTabProvider.notifier).set(i);
                    },
                  ),
                ),
                Container(width: 0.8, color: context.zt.hairline),
                Expanded(
                  child: IndexedStack(
                    index: active.clamp(0, devices.length),
                    children: [...sessionPanes, const ManagePage()],
                  ),
                ),
              ],
            );
          },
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
