import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/device.dart';
import '../services/device_import.dart';
import '../services/device_store.dart';
import 'behavior.dart';

class DeviceListNotifier extends Notifier<List<RemoteDevice>> {
  Future<void> _operations = Future.value();
  Future<void> _loading = Future.value();

  Future<void> get whenLoaded => _loading;

  @override
  List<RemoteDevice> build() {
    _loading = _load();
    _operations = _loading;
    return const [];
  }

  Future<void> _load() async {
    try {
      final devices = await DeviceStore.instance.loadAll();
      if (ref.mounted) state = devices;
    } catch (_) {
      debugPrint('[device-list] Could not load saved rooms');
    }
  }

  // Room and index writes share a single queue, including async WebView ACKs.
  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _operations.then((_) async {
      if (ref.mounted) await operation();
    });
    _operations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> add(RemoteDevice device) => _enqueue(() async {
    final existing = findDuplicateRoom(state, device);
    if (existing != null) {
      if (device.capability != null &&
          existing.capability != device.capability) {
        await _saveReplacement(existing, device);
      }
      return;
    }
    await DeviceStore.instance.add(device);
    if (ref.mounted) state = [...state, device];
  });

  Future<void> rename(String id, String label) => _enqueue(() async {
    final target = _device(id);
    final name = label.trim();
    if (target == null || name.isEmpty) return;
    await _update(target.copyWith(label: name));
  });

  Future<void> updateDesktopName(RemoteDevice source, String name) =>
      recordOnlineSession(source, desktopName: name);

  Future<void> recordOnlineSession(
    RemoteDevice source, {
    String? desktopName,
    DateTime? connectedAt,
  }) => _enqueue(() async {
    final current = _device(source.id);
    if (current == null ||
        current.baseUrl != source.baseUrl ||
        (current.capability != null &&
            current.capability != source.capability)) {
      return;
    }
    final cleanName = desktopName != null
        ? RemoteDevice.readDesktopName(desktopName)
        : null;
    final nextName = cleanName ?? current.desktopName;
    final now = connectedAt ?? DateTime.now();
    final prevConnected = current.lastConnectedAt;
    final timeNeedsFlush =
        prevConnected == null ||
        now.difference(prevConnected).inSeconds.abs() >= 60;
    final nameChanged = nextName != current.desktopName;
    final authChanged = current.authState != DeviceAuthState.authorized;
    if (!nameChanged && !authChanged && !timeNeedsFlush) {
      return;
    }
    await _update(
      current.copyWith(
        desktopName: nextName,
        lastConnectedAt: now,
        authState: DeviceAuthState.authorized,
      ),
    );
  });

  Future<void> markAuthRevoked(RemoteDevice source) => _enqueue(() async {
    final current = _device(source.id);
    if (current == null ||
        current.baseUrl != source.baseUrl ||
        current.authState == DeviceAuthState.revoked) {
      return;
    }
    await _update(current.copyWith(authState: DeviceAuthState.revoked));
  });

  bool isPinned(RemoteDevice device) => device.pinned;

  Future<void> setPinned(String id, bool pinned) => _enqueue(() async {
    final target = _device(id);
    if (target == null || target.pinned == pinned) return;
    final updated = target.copyWith(pinned: pinned);
    if (!pinned) {
      await _update(updated);
      return;
    }

    final activeId = _activeDeviceId();
    final next = [updated, ...state.where((device) => device.id != id)];
    await DeviceStore.instance.update(updated);
    await DeviceStore.instance.saveOrder([
      for (final device in next) device.id,
    ]);
    _publishOrder(next, activeId);
  });

  Future<void> remove(String id) => _enqueue(() async {
    await DeviceStore.instance.remove(id);
    if (ref.mounted) state = state.where((device) => device.id != id).toList();
  });

  Future<void> reorder(int oldIndex, int newIndex) => _enqueue(() async {
    if (oldIndex < 0 || oldIndex >= state.length) return;
    if (oldIndex < newIndex) newIndex -= 1;
    if (newIndex < 0 || newIndex >= state.length || oldIndex == newIndex) {
      return;
    }

    final activeId = _activeDeviceId();
    final next = [...state];
    final moved = next.removeAt(oldIndex);
    next.insert(newIndex, moved);
    await DeviceStore.instance.saveOrder([
      for (final device in next) device.id,
    ]);
    _publishOrder(next, activeId);
  });

  Future<void> replaceLink(String id, RemoteDevice parsed) =>
      _enqueue(() async {
        final target = _device(id);
        if (target == null ||
            findDuplicateRoomExcept(state, parsed, id) != null) {
          return;
        }
        await _saveReplacement(target, parsed);
      });

  Future<void> clearCapability(RemoteDevice paired) => _enqueue(() async {
    final current = _device(paired.id);
    if (current == null ||
        current.baseUrl != paired.baseUrl ||
        current.capability == null ||
        current.capability != paired.capability) {
      return;
    }
    await _update(current.copyWith(clearCapability: true));
  });

  Future<void> _saveReplacement(RemoteDevice target, RemoteDevice parsed) {
    final previousUrl = Uri.tryParse(target.baseUrl);
    final nextUrl = Uri.tryParse(parsed.baseUrl);
    final sameWorker =
        previousUrl != null &&
        nextUrl != null &&
        previousUrl.scheme == 'https' &&
        nextUrl.scheme == 'https' &&
        previousUrl.host.isNotEmpty &&
        nextUrl.host.isNotEmpty &&
        previousUrl.origin == nextUrl.origin;
    final recoveryRooms = sameWorker && parsed.capability != null
        ? {target.roomId, ...target.recoveryRoomIds}
              .where((room) => room != parsed.roomId)
              .take(2)
              .toList(growable: false)
        : const <String>[];
    return _update(
      RemoteDevice(
        id: target.id,
        baseUrl: parsed.baseUrl,
        roomId: parsed.roomId,
        capability: parsed.capability,
        recoveryRoomIds: recoveryRooms,
        label: target.label.isNotEmpty ? target.label : parsed.label,
        desktopName: target.baseUrl == parsed.baseUrl
            ? target.desktopName
            : null,
        createdAt: target.createdAt,
        lastConnectedAt: target.baseUrl == parsed.baseUrl
            ? target.lastConnectedAt
            : null,
        authState: parsed.capability != null
            ? DeviceAuthState.pending
            : DeviceAuthState.authorized,
        pinned: target.pinned,
      ),
    );
  }

  Future<void> _update(RemoteDevice updated) async {
    await DeviceStore.instance.update(updated);
    if (ref.mounted) {
      state = [
        for (final device in state)
          if (device.id == updated.id) updated else device,
      ];
    }
  }

  RemoteDevice? _device(String id) =>
      state.where((device) => device.id == id).firstOrNull;

  String? _activeDeviceId() {
    final active = ref.read(activeTabProvider);
    return active < state.length ? state[active].id : null;
  }

  void _publishOrder(List<RemoteDevice> next, String? activeId) {
    if (!ref.mounted) return;
    state = next;
    if (activeId != null) {
      final index = next.indexWhere((device) => device.id == activeId);
      if (index >= 0 && ref.read(activeTabProvider) != index) {
        ref.read(activeTabProvider.notifier).set(index);
      }
    }
  }
}

final deviceListProvider =
    NotifierProvider<DeviceListNotifier, List<RemoteDevice>>(
      DeviceListNotifier.new,
    );

class ActiveTabNotifier extends Notifier<int> {
  bool _restoreDone = false;

  bool _jumpedBeforeRestore = false;

  @override
  int build() => 0;

  void set(int index) {
    final count = ref.read(deviceListProvider).length;
    if (index < 0 || index > count) return;
    state = index;
    if (index < count) {
      _jumpedBeforeRestore = true;
      unawaited(
        DeviceStore.instance
            .setLastDeviceId(ref.read(deviceListProvider)[index].id)
            .catchError((e) {
              debugPrint('[ZR] lastDevice 落盘失败: $e');
            }),
      );
    }
  }

  Future<void> restoreLast() async {
    if (_restoreDone || _jumpedBeforeRestore) return;
    _restoreDone = true;
    // P3-4 启动恢复策略：lastDevice（现状）/first/none。
    final policy = (await DeviceStore.instance.behaviorPrefs()).restorePolicy;
    if (_jumpedBeforeRestore) return;
    if (policy == ZrRestorePolicy.none) {
      state = ref.read(deviceListProvider).length;
      return;
    }
    if (policy == ZrRestorePolicy.first) {
      if (ref.read(deviceListProvider).isNotEmpty) state = 0;
      return;
    }
    final id = await DeviceStore.instance.lastDeviceId();
    if (_jumpedBeforeRestore) return;
    if (id == null) return;
    final index = ref.read(deviceListProvider).indexWhere((d) => d.id == id);
    if (index >= 0) state = index;
  }

  void clampTo(int childCount) {
    if (state >= childCount) state = childCount - 1;
    if (state < 0) state = 0;
  }
}

final activeTabProvider = NotifierProvider<ActiveTabNotifier, int>(
  ActiveTabNotifier.new,
);

/// 新设备导入后正在弹出「连接方式（代理/直连）」抽屉的设备 ID 集合。
/// 挂起期间 AppShell 禁止提前挂载其 SessionView，避免尚未选择代理时就直连消耗配对凭据。
class PendingImportDevicesNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const <String>{};

  void hold(String deviceId) {
    if (state.contains(deviceId)) return;
    state = {...state, deviceId};
  }

  void release(String deviceId) {
    if (!state.contains(deviceId)) return;
    final next = {...state}..remove(deviceId);
    state = next;
  }
}

final pendingImportDevicesProvider =
    NotifierProvider<PendingImportDevicesNotifier, Set<String>>(
      PendingImportDevicesNotifier.new,
    );

class BiometricNotifier extends Notifier<bool> {
  BiometricNotifier({this.initial = false});

  final bool initial;

  @override
  bool build() {
    _load();
    return initial;
  }

  Future<void> _load() async {
    state = await DeviceStore.instance.biometricEnabled();
  }

  Future<void> set(bool value) async {
    await DeviceStore.instance.setBiometricEnabled(value);
    state = value;
  }
}

final biometricProvider = NotifierProvider<BiometricNotifier, bool>(
  BiometricNotifier.new,
);

/// 自动锁定延时（P3-8，秒；0=立即）。BiometricGate relockAfter 的数据源。
class RelockDelayNotifier extends Notifier<int> {
  RelockDelayNotifier({this.initial = 10});

  final int initial;

  @override
  int build() {
    _load();
    return initial;
  }

  Future<void> _load() async {
    state = await DeviceStore.instance.relockDelaySeconds();
  }

  Future<void> set(int seconds) async {
    if (!DeviceStore.kRelockChoices.contains(seconds)) return;
    await DeviceStore.instance.setRelockDelaySeconds(seconds);
    state = seconds;
  }
}

final relockDelayProvider = NotifierProvider<RelockDelayNotifier, int>(
  RelockDelayNotifier.new,
);

class ClientDeviceNameNotifier extends Notifier<String> {
  @override
  String build() {
    _load();
    return '';
  }

  Future<void> _load() async {
    final saved = await DeviceStore.instance.clientDeviceName();
    if (ref.mounted) state = saved;
  }

  Future<void> setName(String raw) async {
    await DeviceStore.instance.setClientDeviceName(raw);
    final sanitized = RemoteDevice.readDesktopName(raw) ?? '';
    if (ref.mounted) state = sanitized;
  }
}

final clientDeviceNameProvider =
    NotifierProvider<ClientDeviceNameNotifier, String>(
      ClientDeviceNameNotifier.new,
    );
