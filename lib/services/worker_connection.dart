import 'dart:convert';

import '../models/device.dart';
import 'worker_webview.dart';

typedef WorkerConnectionDetails = ({
  String? state,
  String? desktopName,
  String? phase,
  int? closeCode,
  String? bootError,
  bool bootLoading,
});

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

  static const readDetailState =
      'JSON.stringify(['
      'window.__lremoteWorkerConnectionState ?? null, '
      'window.__lremoteWorkerDesktopName ?? null, '
      'window.__lremoteWorkerConnectionPhase ?? null, '
      'window.__lremoteWorkerConnectionCloseCode ?? null, '
      'typeof window.__lremoteBootError === "string" ? window.__lremoteBootError : null, '
      'typeof document === "object" && document ? Boolean(document.querySelector(".lcode-boot-loading")) : false])';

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

  static WorkerConnectionDetails readDetails(Object? result) {
    if (result is String) {
      try {
        final decoded = jsonDecode(result);
        if (decoded case [
          final Object? state,
          final Object? name,
          final Object? phase,
          final Object? closeCode,
          final Object? bootError,
          final Object? bootLoading,
        ]) {
          return (
            state: state is String ? state : null,
            desktopName: RemoteDevice.readDesktopName(name),
            phase: phase is String && phase.length <= 40 ? phase : null,
            closeCode: closeCode is int ? closeCode : null,
            bootError: bootError is String && bootError.isNotEmpty
                ? (bootError.length <= 160
                      ? bootError
                      : bootError.substring(0, 160))
                : null,
            bootLoading: bootLoading == true,
          );
        }
        final fallback = readSnapshot(result);
        return (
          state: fallback.state,
          desktopName: fallback.desktopName,
          phase: null,
          closeCode: null,
          bootError: null,
          bootLoading: false,
        );
      } on FormatException {
        // The document may be loading or the previous context may have closed.
      }
    }
    return (
      state: null,
      desktopName: null,
      phase: null,
      closeCode: null,
      bootError: null,
      bootLoading: false,
    );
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
  const phaseKey = '__lremoteWorkerConnectionPhase';
  const closeCodeKey = '__lremoteWorkerConnectionCloseCode';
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
  const readDomPhase = () => {
    if (typeof document !== 'object' || !document) return null;
    const el = document.querySelector('[data-lcode-pairing-phase]');
    const attr = el?.getAttribute?.('data-lcode-pairing-phase');
    return typeof attr === 'string' && attr.length <= 40 ? attr : null;
  };

  let state = 'connecting';
  let desktopName = null;
  let wsPhase = null;
  let closeCode = null;
  let active = null;
  const nativeWebSocket = window.WebSocket;
  if (typeof nativeWebSocket !== 'function') {
    state = 'offline';
    wsPhase = 'offline';
  } else {
    const proxy = new Proxy(nativeWebSocket, {
      construct(target, args, newTarget) {
        const socket = Reflect.construct(
          target,
          args,
          newTarget === proxy ? target : newTarget
        );
        if (!isRoom()) return socket;
        const role = roomSocketRole(socket);
        if (!role || (role === 'pair' && active?.role === 'data' && !active.failed)) return socket;

        const current = { role, failed: false };
        active = current;
        state = 'connecting';
        desktopName = null;
        closeCode = null;
        wsPhase = role === 'pair' ? 'pairing-connecting' : 'bridging';
        let accepted = false;
        const isCurrent = event => event.isTrusted && active === current && isRoom();
        const onOpen = event => {
          if (!isCurrent(event)) return;
          if (role === 'pair' && !accepted && !current.failed) {
            wsPhase = 'waiting-confirm';
          }
        };
        const onMessage = event => {
          if (!isCurrent(event) || socket.readyState !== nativeWebSocket.OPEN) return;
          const frame = controlFrame(event.data);
          if (role === 'data' && frame?.type === 'bridge.open' && frame.proto === 1) {
            state = 'online';
            wsPhase = 'online';
            if (typeof frame.desktopName === 'string' && frame.desktopName.length <= 64) {
              desktopName = frame.desktopName;
            }
            socket.removeEventListener('message', onMessage);
          } else if (role === 'pair' && frame?.type === 'pairing.accepted') {
            accepted = true;
            wsPhase = 'bridging';
            socket.removeEventListener('message', onMessage);
          } else if (role === 'pair' && frame?.type === 'pairing.rejected') {
            wsPhase = 'pairing-rejected';
          } else if (role === 'pair' &&
              (frame?.type === 'room.expired' || frame?.type === 'room.invalidated')) {
            wsPhase = 'pairing-expired';
          }
        };
        const onError = event => {
          if (!isCurrent(event)) return;
          current.failed = true;
          state = 'offline';
          if (wsPhase !== 'pairing-rejected' && wsPhase !== 'pairing-expired') {
            wsPhase = 'offline';
          }
          socket.removeEventListener('message', onMessage);
        };
        const onClose = event => {
          if (!event.isTrusted) return;
          socket.removeEventListener('open', onOpen);
          socket.removeEventListener('message', onMessage);
          socket.removeEventListener('error', onError);
          socket.removeEventListener('close', onClose);
          if (!isCurrent(event)) return;
          closeCode = typeof event.code === 'number' ? event.code : null;
          active = null;
          if (event.code === 4004) {
            state = 'room-missing';
            wsPhase = 'room-missing';
          } else if (accepted && !current.failed && event.code === 1000) {
            state = 'connecting';
            wsPhase = 'bridging';
          } else {
            state = 'offline';
            if (event.code === 4002 || event.code === 4005 || event.code === 4006) {
              wsPhase = 'pairing-expired';
            } else if (event.code === 4007) {
              wsPhase = event.reason === 'device revoked' ? 'revoked' : 'room-stopped';
            } else if (event.code === 4008) {
              wsPhase = event.reason === 'replaced by newer connection' ? 'replaced' : 'room-busy';
            } else if (event.code === 4009) {
              wsPhase = 'disconnected-by-desktop';
            } else if (event.code === 1013) {
              wsPhase = 'host-reconnecting';
            } else if (wsPhase !== 'pairing-rejected' && wsPhase !== 'pairing-expired') {
              wsPhase = 'offline';
            }
          }
        };
        socket.addEventListener('open', onOpen);
        socket.addEventListener('message', onMessage);
        socket.addEventListener('error', onError);
        socket.addEventListener('close', onClose);
        return socket;
      }
    });
    window.WebSocket = proxy;
  }
  Object.defineProperty(window, stateKey, {
    get: () => isRoom() ? state : 'offline'
  });
  Object.defineProperty(window, desktopNameKey, {
    get: () => isRoom() && state === 'online' ? desktopName : null
  });
  Object.defineProperty(window, phaseKey, {
    get: () => {
      if (!isRoom()) return 'offline';
      if (state === 'online') return 'online';
      if (state === 'room-missing') return 'room-missing';
      if (typeof window.__lremoteBootError === 'string' && window.__lremoteBootError) {
        return 'boot-error';
      }
      if (wsPhase) return wsPhase;
      const domPhase = readDomPhase();
      if (domPhase) return domPhase;
      return 'booting';
    }
  });
  Object.defineProperty(window, closeCodeKey, {
    get: () => isRoom() ? closeCode : null
  });
})
''';
