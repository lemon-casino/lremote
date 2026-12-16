import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState, Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/device_store.dart';
import '../services/keepalive.dart';
import 'app_lifecycle.dart';
import 'locale.dart';
import 'session_pool.dart';
import 'session_status.dart';

class KeepAliveEnabledNotifier extends Notifier<bool> {
  KeepAliveEnabledNotifier({this.initial = true});

  final bool initial;

  @override
  bool build() {
    _load();
    return initial;
  }

  Future<void> _load() async {
    state = await DeviceStore.instance.keepAliveEnabled();
  }

  Future<void> set(bool value) async {
    await DeviceStore.instance.setKeepAliveEnabled(value);
    state = value;
  }
}

final keepAliveEnabledProvider =
    NotifierProvider<KeepAliveEnabledNotifier, bool>(
      KeepAliveEnabledNotifier.new,
    );

enum KeepAliveDecision { run, stop }

KeepAliveDecision keepAliveDecision({
  required bool enabled,
  required bool hasDevices,
}) => enabled && hasDevices ? KeepAliveDecision.run : KeepAliveDecision.stop;

final keepAliveControllerProvider = Provider<void>((ref) {
  final lastTelemetry = <String, WorkspaceTelemetry>{};
  String? lastNotificationKey;

  void sync() => _syncService(ref);
  ref.listen(keepAliveEnabledProvider, (_, _) => sync(), fireImmediately: true);
  ref.listen(deviceListProvider, (_, _) => sync());
  ref.listen(appLifecycleProvider, (_, next) {
    if (next == AppLifecycleState.resumed) sync();
  });

  void syncTelemetry({Map<String, WorkspaceTelemetry>? updatedTelemetry}) {
    if (!ref.read(keepAliveEnabledProvider)) return;
    final devices = ref.read(deviceListProvider);
    if (devices.isEmpty) return;

    final statuses = ref.read(sessionStatusProvider);
    final Map<String, WorkspaceTelemetry> telemetries =
        updatedTelemetry ?? ref.read(sessionTelemetryProvider);
    final l10n = _resolveKeepAliveL10n(ref);
    final backgrounded =
        ref.read(appLifecycleProvider) != AppLifecycleState.resumed;

    // Detect background transitions: 0 -> >0 pending approvals, or running -> idle.
    for (final device in devices) {
      final prev = lastTelemetry[device.id];
      final curr = telemetries[device.id];
      if (curr != null) {
        if (backgrounded && statuses[device.id] == SessionStatus.online) {
          final deviceName = device.displayName(l10n);
          final workspace = curr.workspaceName ?? deviceName;
          final prevApprovals = prev?.pendingApprovals ?? 0;
          if (curr.pendingApprovals > prevApprovals &&
              curr.pendingApprovals > 0) {
            unawaited(
              KeepAliveService.instance.notifyAlert(
                id: 910 + (device.id.hashCode.abs() % 500),
                title: l10n.alertApprovalTitle(deviceName),
                body: l10n.keepAliveApprovalBody(
                  workspace,
                  curr.pendingApprovals,
                ),
              ),
            );
          } else if (prev != null &&
              prev.isAgentRunning &&
              curr.agentState == 'idle' &&
              curr.pendingApprovals == 0) {
            unawaited(
              KeepAliveService.instance.notifyAlert(
                id: 1500 + (device.id.hashCode.abs() % 500),
                title: l10n.alertCompletedTitle(deviceName),
                body: l10n.alertCompletedBody(workspace),
              ),
            );
          }
        }
        lastTelemetry[device.id] = curr;
      } else {
        lastTelemetry.remove(device.id);
      }
    }

    if (statuses.isEmpty && telemetries.isEmpty) return;

    RemoteDevice? primaryOnline;
    final activeIdx = ref.read(activeTabProvider);
    if (activeIdx >= 0 &&
        activeIdx < devices.length &&
        statuses[devices[activeIdx].id] == SessionStatus.online) {
      primaryOnline = devices[activeIdx];
    } else {
      for (final d in devices) {
        if (statuses[d.id] == SessionStatus.online) {
          primaryOnline = d;
          break;
        }
      }
    }

    final String title;
    final String body;
    if (primaryOnline == null) {
      title = l10n.keepAliveIdleTitle;
      body = l10n.keepAliveIdleBody;
    } else {
      final name = primaryOnline.displayName(l10n);
      final t = telemetries[primaryOnline.id];
      final ws = t?.workspaceName ?? name;
      title = l10n.keepAliveConnectedTitle(name);
      if (t != null && t.isWaitingApproval) {
        body = l10n.keepAliveApprovalBody(ws, t.pendingApprovals);
      } else if (t != null && t.isAgentRunning) {
        body = l10n.keepAliveRunningBody(ws);
      } else {
        body = ws;
      }
    }

    final key = '$title\n$body';
    if (key == lastNotificationKey) return;
    lastNotificationKey = key;
    unawaited(
      KeepAliveService.instance.updateNotification(title: title, body: body),
    );
  }

  ref.listen(sessionStatusProvider, (_, _) => syncTelemetry());
  ref.listen(
    sessionTelemetryProvider,
    (_, next) => syncTelemetry(updatedTelemetry: next),
  );
});

AppLocalizations _resolveKeepAliveL10n(Ref ref) {
  final pref = ref.read(localeSettingProvider);
  final code = pref == 'en' ? 'en' : 'zh';
  return lookupAppLocalizations(Locale(code));
}

int _syncGeneration = 0;

Future<void> _syncService(Ref ref) async {
  final generation = ++_syncGeneration;
  final decision = keepAliveDecision(
    enabled: ref.read(keepAliveEnabledProvider),
    hasDevices: ref.read(deviceListProvider).isNotEmpty,
  );
  if (generation != _syncGeneration) return;
  if (decision == KeepAliveDecision.run) {
    await KeepAliveService.instance.start();
  } else {
    await KeepAliveService.instance.stop();
  }
}
