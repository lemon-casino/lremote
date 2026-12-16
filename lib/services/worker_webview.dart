import 'dart:convert';

import '../models/device.dart';
import 'link_builder.dart';

/// The only native integration with the Worker SPA's browser credential store.
final class WorkerWebView {
  WorkerWebView._(this.url, this.storageScript);

  static final _roomId = RegExp(r'^[A-Za-z0-9_-]{8,64}$');
  static final _capability = RegExp(r'^[A-Za-z0-9_-]{8,128}$');

  final Uri url;
  final String storageScript;

  static WorkerWebView? forDevice(
    RemoteDevice device, {
    String? clientDeviceName,
  }) {
    final base = Uri.tryParse(device.baseUrl);
    final capability = device.capability;
    if (base == null ||
        base.scheme != 'https' ||
        base.host.isEmpty ||
        base.authority.contains('@') ||
        base.hasQuery ||
        base.hasFragment ||
        !_roomId.hasMatch(device.roomId) ||
        base.path != '/p/${device.roomId}' ||
        (capability != null && !_capability.hasMatch(capability))) {
      return null;
    }
    final storageId = base64Url.encode(utf8.encode(device.id));
    final sanitizedClientName = RemoteDevice.readDesktopName(clientDeviceName);
    final recoveryList = capability != null
        ? device.recoveryRoomIds
              .where((room) => room != device.roomId && _roomId.hasMatch(room))
              .take(2)
              .toList(growable: false)
        : const <String>[];
    final arguments = <Object?>[
      base.origin,
      base.path,
      device.roomId,
      storageId,
      if (capability != null || sanitizedClientName != null) recoveryList,
      ?sanitizedClientName,
    ].map(_jsValue).join(', ');
    return WorkerWebView._(
      LinkBuilder.buildUrl(device),
      '$_storageScript($arguments);',
    );
  }

  bool matchesRoom(Uri? candidate) =>
      candidate != null &&
      candidate.scheme == 'https' &&
      candidate.host.isNotEmpty &&
      !candidate.authority.contains('@') &&
      candidate.origin == url.origin &&
      candidate.path == url.path &&
      !candidate.hasQuery;

  bool allowsNavigation(Uri? candidate) =>
      candidate != null &&
      matchesRoom(candidate) &&
      (!candidate.hasFragment || candidate.fragment == url.fragment);

  static String _jsValue(Object? value) =>
      jsonEncode(value).replaceAll('/', r'\u002f').replaceAll('*', r'\u002a');

  static const readState = 'window.__lremotePairingState';
}

// The published SPA uses these keys via Storage.getItem/setItem/removeItem
// in both localStorage and sessionStorage. Scope just those keys, leave other
// browser settings alone, and do not read unscoped credentials.
//
// A same-origin link replacement can borrow this device's last stored grant
// until the SPA verifies it or falls back to the new invitation.
const _storageScript = r'''
(function (origin, path, roomId, deviceId, recoveryRooms, clientDeviceName) {
  'use strict';
  const isRoom = () => window.top === window &&
    location.origin === origin && location.pathname === path &&
    !location.search;
  if (!isRoom() || Object.prototype.hasOwnProperty.call(window, '__lremotePairingState')) return;

  const normalizedClientName = typeof clientDeviceName === 'string' && clientDeviceName.length <= 64
    ? clientDeviceName.trim()
    : '';
  if (normalizedClientName) {
    Object.defineProperty(window, '__lremoteClientDeviceName', {
      get: () => isRoom() ? normalizedClientName : undefined
    });
  }

  const currentKey = 'lcode:remote-pairing:device:v1';
  const keys = new Set([currentKey, 'lcode:remote-pairing:device', 'zcode:remote-pairing:device']);
  const scoped = key => keys.has(key) && isRoom()
    ? key + ':lremote:' + roomId + ':' + deviceId
    : key;
  const prototype = Storage.prototype;
  const originalGet = prototype.getItem;
  const originalSet = prototype.setItem;
  const originalRemove = prototype.removeItem;
  const fragment = location.hash;
  const invited = new URLSearchParams(fragment.slice(1)).has('c');
  let state = 'ready';

  const pushPairingState = next => {
    state = next;
    if (!isRoom()) return;
    try {
      window.flutter_inappwebview?.callHandler?.('lremotePairing', next);
    } catch {
      return;
    }
  };

  const credential = (raw, expectedRoom = roomId) => {
    try {
      const value = JSON.parse(raw);
      return value && value.roomId === expectedRoom &&
        typeof value.deviceId === 'string' && !!value.deviceId.trim() &&
        typeof value.deviceCredential === 'string' && !!value.deviceCredential.trim() &&
        Number.isFinite(value.grantedAt) && value.grantedAt >= 0 ? value : null;
    } catch {
      return null;
    }
  };

  const durableStorage = () => {
    try {
      return window.localStorage;
    } catch {
      return null;
    }
  };

  const rejectedKey = scoped(currentKey) + ':recovery-rejected';
  let recovery = null;
  if (invited && recoveryRooms?.length) {
    try {
      const storage = durableStorage();
      if (storage && originalGet.call(storage, scoped(currentKey)) === null) {
        for (const previousRoom of recoveryRooms) {
          const key = currentKey + ':lremote:' + previousRoom + ':' + deviceId;
          const previous = credential(originalGet.call(storage, key), previousRoom);
          if (previous) {
            const stamp = previousRoom + ':' + previous.grantedAt;
            if (originalGet.call(storage, rejectedKey) !== stamp) {
              recovery = { key, room: previousRoom, stamp };
            }
            break;
          }
        }
      }
    } catch {
      recovery = null;
    }
  }

  prototype.getItem = function (key) {
    if (typeof key !== 'string') return originalGet.apply(this, arguments);
    const storageKey = scoped(key);
    const value = originalGet.call(this, storageKey);
    if (value !== null || !recovery || key !== currentKey ||
        storageKey === key || this !== durableStorage()) return value;
    const previous = originalGet.call(this, recovery.key);
    return credential(previous, recovery.room) ? previous : null;
  };
  prototype.setItem = function (key, value) {
    if (typeof key !== 'string') return originalSet.apply(this, arguments);
    const storageKey = scoped(key);
    originalSet.call(this, storageKey, value);
    if (invited && key === currentKey && storageKey !== key &&
        this === durableStorage() && credential(originalGet.call(this, storageKey))) {
      recovery = null;
      if (location.hash === fragment) {
        try {
          history.replaceState(history.state, '', path);
        } catch {
          pushPairingState('stored');
          return;
        }
      }
      pushPairingState('stored');
    }
  };
  prototype.removeItem = function (key) {
    if (typeof key !== 'string') return originalRemove.apply(this, arguments);
    const storageKey = scoped(key);
    if (recovery && key === currentKey && storageKey !== key &&
        this === durableStorage() && originalGet.call(this, storageKey) === null) {
      const stamp = recovery.stamp;
      recovery = null;
      originalSet.call(this, rejectedKey, stamp);
      return;
    }
    const removed = invited && state === 'ready' && storageKey !== key &&
      credential(originalGet.call(this, storageKey));
    originalRemove.call(this, storageKey);
    if (removed) {
      for (const name of ['localStorage', 'sessionStorage']) {
        try {
          if (credential(originalGet.call(window[name], scoped(currentKey)))) return;
        } catch {
          continue;
        }
      }
      pushPairingState('retry');
    }
  };

  Object.defineProperty(window, '__lremotePairingState', {
    get: () => isRoom() ? state : null
  });
})
''';
