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

  static WorkerWebView? forDevice(RemoteDevice device) {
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
    final arguments = [
      base.origin,
      base.path,
      device.roomId,
      storageId,
    ].map(_jsString).join(', ');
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

  static String _jsString(String value) =>
      jsonEncode(value).replaceAll('/', r'\u002f').replaceAll('*', r'\u002a');

  static const readState = 'window.__lremotePairingState';
}

// The published SPA uses these keys via Storage.getItem/setItem/removeItem
// in both localStorage and sessionStorage. Scope just those keys, leave other
// browser settings alone, and do not read unscoped credentials.
//
// An already remembered credential has first priority in the SPA. If it is
// removed after an authorization failure while a new QR is present, the frame
// can be retried once. No credential crosses into Dart.
const _storageScript = r'''
(function (origin, path, roomId, deviceId) {
  'use strict';
  const isRoom = () => window.top === window &&
    location.origin === origin && location.pathname === path &&
    !location.search;
  if (!isRoom() || Object.prototype.hasOwnProperty.call(window, '__lremotePairingState')) return;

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

  const isCredential = raw => {
    try {
      const value = JSON.parse(raw);
      return value && value.roomId === roomId &&
        typeof value.deviceId === 'string' && !!value.deviceId.trim() &&
        typeof value.deviceCredential === 'string' && !!value.deviceCredential.trim() &&
        Number.isFinite(value.grantedAt) && value.grantedAt >= 0;
    } catch {
      return false;
    }
  };

  const durableStorage = () => {
    try {
      return window.localStorage;
    } catch {
      return null;
    }
  };

  prototype.getItem = function (key) {
    if (typeof key !== 'string') return originalGet.apply(this, arguments);
    return originalGet.call(this, scoped(key));
  };
  prototype.setItem = function (key, value) {
    if (typeof key !== 'string') return originalSet.apply(this, arguments);
    const storageKey = scoped(key);
    originalSet.call(this, storageKey, value);
    if (invited && key === currentKey && storageKey !== key &&
        this === durableStorage() && isCredential(originalGet.call(this, storageKey))) {
      state = 'stored';
      if (location.hash === fragment) {
        try {
          history.replaceState(history.state, '', path);
        } catch {
          return;
        }
      }
    }
  };
  prototype.removeItem = function (key) {
    if (typeof key !== 'string') return originalRemove.apply(this, arguments);
    const storageKey = scoped(key);
    const removed = invited && state === 'ready' && storageKey !== key &&
      isCredential(originalGet.call(this, storageKey));
    originalRemove.call(this, storageKey);
    if (removed) {
      for (const name of ['localStorage', 'sessionStorage']) {
        try {
          if (isCredential(originalGet.call(window[name], scoped(currentKey)))) return;
        } catch {
          continue;
        }
      }
      state = 'retry';
    }
  };

  Object.defineProperty(window, '__lremotePairingState', {
    get: () => isRoom() ? state : null
  });
})
''';
