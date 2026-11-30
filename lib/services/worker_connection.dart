import 'dart:convert';

import '../models/device.dart';
import 'worker_webview.dart';

/// Observes the current room's pairing and data connection lifecycle.
abstract final class WorkerConnection {
  static String scriptFor(WorkerWebView room) {
    final arguments = [
      room.url.origin,
      room.url.path,
      room.url.pathSegments.last,
    ].map(_jsString).join(', ');
    return '$_connectionScript($arguments);';
  }

  static const readState =
      'JSON.stringify(['
      'window.__lremoteWorkerConnectionState ?? null, '
      'window.__lremoteWorkerDesktopName ?? null])';

  static ({String? state, String? desktopName}) readSnapshot(Object? result) {
    if (result is String) {
      try {
        final decoded = jsonDecode(result);
        if (decoded case [final String state, final Object? name]) {
          return (
            state: state,
            desktopName: RemoteDevice.readDesktopName(name),
          );
        }
      } on FormatException {
        // The document may be loading or the previous context may have closed.
      }
    }
    return (state: null, desktopName: null);
  }

  static String _jsString(String value) =>
      jsonEncode(value).replaceAll('/', r'\u002f').replaceAll('*', r'\u002a');
}

// Both Worker modes send bridge.open on the authenticated /ws data socket.
// /ws/pair grants a credential and does not prove that its data socket opened.
// Preserve the native constructor, its socket and all original listeners.
const _connectionScript = r'''
(function (origin, path, roomId) {
  'use strict';
  const stateKey = '__lremoteWorkerConnectionState';
  const desktopNameKey = '__lremoteWorkerDesktopName';
  const isRoom = () => window.top === window &&
    location.protocol === 'https:' && location.origin === origin &&
    location.pathname === path && !location.search;
  if (!isRoom() || Object.prototype.hasOwnProperty.call(window, stateKey)) return;

  const socketOrigin = origin.replace(/^https:/u, 'wss:');
  const roomSocketRole = socket => {
    try {
      const url = new URL(socket.url);
      const rooms = url.searchParams.getAll('roomId');
      if (url.origin === socketOrigin && rooms.length === 1 && rooms[0] === roomId) {
        if (url.pathname === '/ws') return 'data';
        if (url.pathname === '/ws/pair') return 'pair';
      }
    } catch {
      return null;
    }
    return null;
  };
  const controlFrame = value => {
    if (typeof value !== 'string' || value.length > 1024) return null;
    try {
      return JSON.parse(value);
    } catch {
      return null;
    }
  };

  let state = 'connecting';
  let desktopName = null;
  let active = null;
  const nativeWebSocket = window.WebSocket;
  if (typeof nativeWebSocket !== 'function') {
    state = 'offline';
  } else {
    window.WebSocket = new Proxy(nativeWebSocket, {
      construct(target, args, newTarget) {
        const socket = Reflect.construct(target, args, newTarget);
        if (!isRoom()) return socket;
        const role = roomSocketRole(socket);
        if (!role || (role === 'pair' && active?.role === 'data' && !active.failed)) return socket;

        const current = { role, failed: false };
        active = current;
        state = 'connecting';
        desktopName = null;
        let accepted = false;
        const isCurrent = event => event.isTrusted && active === current && isRoom();
        const onMessage = event => {
          if (!isCurrent(event) || socket.readyState !== nativeWebSocket.OPEN) return;
          const frame = controlFrame(event.data);
          if (role === 'data' && frame?.type === 'bridge.open' && frame.proto === 1) {
            state = 'online';
            if (typeof frame.desktopName === 'string' && frame.desktopName.length <= 64) {
              desktopName = frame.desktopName;
            }
            socket.removeEventListener('message', onMessage);
          } else if (role === 'pair' && frame?.type === 'pairing.accepted') {
            accepted = true;
            socket.removeEventListener('message', onMessage);
          }
        };
        const onError = event => {
          if (!isCurrent(event)) return;
          current.failed = true;
          state = 'offline';
          socket.removeEventListener('message', onMessage);
        };
        const onClose = event => {
          if (!event.isTrusted) return;
          socket.removeEventListener('message', onMessage);
          socket.removeEventListener('error', onError);
          socket.removeEventListener('close', onClose);
          if (!isCurrent(event)) return;
          active = null;
          if (event.code === 4004) {
            state = 'room-missing';
          } else if (accepted && !current.failed && event.code === 1000) {
            state = 'connecting';
          } else {
            state = 'offline';
          }
        };
        socket.addEventListener('message', onMessage);
        socket.addEventListener('error', onError);
        socket.addEventListener('close', onClose);
        return socket;
      }
    });
  }
  Object.defineProperty(window, stateKey, {
    get: () => isRoom() ? state : 'offline'
  });
  Object.defineProperty(window, desktopNameKey, {
    get: () => isRoom() && state === 'online' ? desktopName : null
  });
})
''';
