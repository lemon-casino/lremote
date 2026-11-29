import 'dart:convert';

import 'worker_webview.dart';

/// Observes whether the current room's data socket has an authorized bridge.
abstract final class WorkerConnection {
  static String scriptFor(WorkerWebView room) {
    final arguments = [
      room.url.origin,
      room.url.path,
      room.url.pathSegments.last,
    ].map(_jsString).join(', ');
    return '$_connectionScript($arguments);';
  }

  static const readState = "window.__lremoteWorkerConnectionState ?? 'offline'";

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
  const isRoom = () => window.top === window &&
    location.protocol === 'https:' && location.origin === origin &&
    location.pathname === path && !location.search;
  if (!isRoom() || Object.prototype.hasOwnProperty.call(window, stateKey)) return;

  const socketOrigin = origin.replace(/^https:/u, 'wss:');
  const isRoomDataSocket = socket => {
    try {
      const url = new URL(socket.url);
      return url.origin === socketOrigin &&
        url.pathname === '/ws' && url.searchParams.get('roomId') === roomId;
    } catch {
      return false;
    }
  };
  const isBridgeOpen = value => {
    if (typeof value !== 'string' || value.length > 1024) return false;
    try {
      const frame = JSON.parse(value);
      return frame?.type === 'bridge.open' && frame.proto === 1;
    } catch {
      return false;
    }
  };

  let state = 'connecting';
  let generation = 0;
  const nativeWebSocket = window.WebSocket;
  if (typeof nativeWebSocket !== 'function') {
    state = 'offline';
  } else {
    window.WebSocket = new Proxy(nativeWebSocket, {
      construct(target, args, newTarget) {
        const socket = Reflect.construct(target, args, newTarget);
        if (isRoom() && isRoomDataSocket(socket)) {
          const current = ++generation;
          state = 'connecting';
          const onMessage = event => {
            if (event.isTrusted && current === generation && isRoom() &&
                socket.readyState === nativeWebSocket.OPEN && isBridgeOpen(event.data)) {
              state = 'online';
              socket.removeEventListener('message', onMessage);
            }
          };
          const onDisconnect = event => {
            if (!event.isTrusted) return;
            socket.removeEventListener('message', onMessage);
            socket.removeEventListener('error', onDisconnect);
            socket.removeEventListener('close', onDisconnect);
            if (current === generation && isRoom()) state = 'offline';
          };
          socket.addEventListener('message', onMessage);
          socket.addEventListener('error', onDisconnect);
          socket.addEventListener('close', onDisconnect);
        }
        return socket;
      }
    });
  }
  Object.defineProperty(window, stateKey, {
    get: () => isRoom() ? state : 'offline'
  });
})
''';
