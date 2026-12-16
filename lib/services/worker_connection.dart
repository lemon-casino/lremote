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
  int? rttMs,
  int reconnectCount,
  String? workspaceName,
  String? gitBranch,
  String agentState,
  int runningTasks,
  int pendingApprovals,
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
      'window.__lremoteWorkerConnectionDetails ?? JSON.stringify(['
      'window.__lremoteWorkerConnectionState ?? null, '
      'window.__lremoteWorkerDesktopName ?? null, '
      'window.__lremoteWorkerConnectionPhase ?? null, '
      'window.__lremoteWorkerConnectionCloseCode ?? null, '
      'typeof window.__lremoteBootError === "string" ? window.__lremoteBootError : null, '
      'typeof document === "object" && document ? Boolean(document.querySelector(".lcode-boot-loading")) : false])';

  static const handleBackScript =
      'typeof window.__lremoteHandleBack === "function" '
      '? Boolean(window.__lremoteHandleBack()) : false';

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

  static String? _cleanLabel(Object? raw, int maxLength) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.length <= maxLength
        ? trimmed
        : trimmed.substring(0, maxLength);
  }

  static int _nonNegativeInt(Object? raw) {
    if (raw is int && raw >= 0) return raw;
    if (raw is num && raw.isFinite && raw >= 0) return raw.toInt();
    return 0;
  }

  static String _agentState(Object? raw) {
    if (raw == 'waiting_approval' || raw == 'running') return raw as String;
    return 'idle';
  }

  static WorkerConnectionDetails readDetails(Object? result) {
    if (result is String) {
      try {
        final decoded = jsonDecode(result);
        if (decoded is List && decoded.length >= 6) {
          final state = decoded[0];
          final name = decoded[1];
          final phase = decoded[2];
          final closeCode = decoded[3];
          final bootError = decoded[4];
          final bootLoading = decoded[5];
          final rttRaw = decoded.length > 6 ? decoded[6] : null;
          final reconnectRaw = decoded.length > 7 ? decoded[7] : null;
          final workspaceRaw = decoded.length > 8 ? decoded[8] : null;
          final branchRaw = decoded.length > 9 ? decoded[9] : null;
          final agentStateRaw = decoded.length > 10 ? decoded[10] : null;
          final runningRaw = decoded.length > 11 ? decoded[11] : null;
          final approvalsRaw = decoded.length > 12 ? decoded[12] : null;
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
            rttMs: rttRaw is num && rttRaw > 0 && rttRaw <= 60000
                ? rttRaw.round()
                : null,
            reconnectCount: _nonNegativeInt(reconnectRaw),
            workspaceName: _cleanLabel(workspaceRaw, 80),
            gitBranch: _cleanLabel(branchRaw, 80),
            agentState: _agentState(agentStateRaw),
            runningTasks: _nonNegativeInt(runningRaw),
            pendingApprovals: _nonNegativeInt(approvalsRaw),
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
          rttMs: null,
          reconnectCount: 0,
          workspaceName: null,
          gitBranch: null,
          agentState: 'idle',
          runningTasks: 0,
          pendingApprovals: 0,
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
      rttMs: null,
      reconnectCount: 0,
      workspaceName: null,
      gitBranch: null,
      agentState: 'idle',
      runningTasks: 0,
      pendingApprovals: 0,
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
  const detailsKey = '__lremoteWorkerConnectionDetails';
  const isRoom = () => window.top === window &&
    location.protocol === 'https:' && location.origin === origin &&
    location.pathname === path && !location.search;
  if (!isRoom() || Object.prototype.hasOwnProperty.call(window, stateKey)) return;

  const socketOrigin = origin.replace(/^https:/u, 'wss:');
  const nowMs = () => typeof performance === 'object' && performance && typeof performance.now === 'function'
    ? performance.now()
    : Date.now();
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
  let rttMs = null;
  let reconnects = 0;
  let hadOnline = false;
  let workspaceSummary = null;
  let active = null;

  const currentPhase = () => {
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
  };

  const readWorkspaceSummary = () => {
    const raw = workspaceSummary || window.__lremoteWorkspaceSummary;
    if (!raw || typeof raw !== 'object') {
      return [null, null, 'idle', 0, 0];
    }
    return [
      typeof raw.workspaceName === 'string' ? raw.workspaceName : null,
      typeof raw.gitBranch === 'string' ? raw.gitBranch : null,
      typeof raw.agentState === 'string' ? raw.agentState : 'idle',
      Number.isFinite(raw.runningTasks) && raw.runningTasks >= 0 ? Math.floor(raw.runningTasks) : 0,
      Number.isFinite(raw.pendingApprovals) && raw.pendingApprovals >= 0 ? Math.floor(raw.pendingApprovals) : 0
    ];
  };

  const buildDetailsJson = () => {
    const summary = readWorkspaceSummary();
    const bootError = typeof window.__lremoteBootError === 'string' ? window.__lremoteBootError : null;
    const bootLoading = typeof document === 'object' && document
      ? Boolean(document.querySelector('.lcode-boot-loading'))
      : false;
    return JSON.stringify([
      isRoom() ? state : 'offline',
      isRoom() && state === 'online' ? desktopName : null,
      currentPhase(),
      isRoom() ? closeCode : null,
      bootError,
      bootLoading,
      isRoom() && state === 'online' ? rttMs : null,
      isRoom() ? reconnects : 0,
      summary[0],
      summary[1],
      summary[2],
      summary[3],
      summary[4]
    ]);
  };

  let pushQueued = false;
  const flushPush = () => {
    pushQueued = false;
    if (!isRoom()) return;
    try {
      window.flutter_inappwebview?.callHandler?.('lremoteState', buildDetailsJson());
    } catch {
      return;
    }
  };
  const schedulePush = () => {
    if (pushQueued || !isRoom()) return;
    pushQueued = true;
    if (typeof queueMicrotask === 'function') queueMicrotask(flushPush);
    else Promise.resolve().then(flushPush);
  };

  if (typeof window.addEventListener === 'function') {
    window.addEventListener('lcode:remote-workspace-summary', event => {
      if (!isRoom()) return;
      if (event && typeof event === 'object' && event.detail && typeof event.detail === 'object') {
        workspaceSummary = event.detail;
      }
      schedulePush();
    });
  }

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
        rttMs = null;
        wsPhase = role === 'pair' ? 'pairing-connecting' : 'bridging';
        let accepted = false;
        let lastPingAt = 0;

        if (role === 'data' && typeof socket.send === 'function') {
          const nativeSend = socket.send;
          socket.send = function (payload) {
            if (active === current && typeof payload === 'string' && payload.length <= 64) {
              const frame = controlFrame(payload);
              if (frame?.type === 'ping') {
                lastPingAt = nowMs();
              }
            }
            return nativeSend.apply(this, arguments);
          };
        }

        const isCurrent = event => event.isTrusted && active === current && isRoom();
        const onOpen = event => {
          if (!isCurrent(event)) return;
          if (role === 'pair' && !accepted && !current.failed) {
            wsPhase = 'waiting-confirm';
            schedulePush();
          }
        };
        const onMessage = event => {
          if (!isCurrent(event) || socket.readyState !== nativeWebSocket.OPEN) return;
          const frame = controlFrame(event.data);
          if (!frame) return;
          if (role === 'data' && frame.type === 'bridge.open' && frame.proto === 1) {
            if (hadOnline && state !== 'online') {
              reconnects += 1;
            }
            hadOnline = true;
            state = 'online';
            wsPhase = 'online';
            if (typeof frame.desktopName === 'string' && frame.desktopName.length <= 64) {
              desktopName = frame.desktopName;
            }
            schedulePush();
          } else if (role === 'data' && frame.type === 'pong' && lastPingAt > 0) {
            rttMs = Math.max(1, Math.round(nowMs() - lastPingAt));
            lastPingAt = 0;
            schedulePush();
          } else if (role === 'pair' && frame.type === 'pairing.accepted') {
            accepted = true;
            wsPhase = 'bridging';
            socket.removeEventListener('message', onMessage);
            schedulePush();
          } else if (role === 'pair' && frame.type === 'pairing.rejected') {
            wsPhase = 'pairing-rejected';
            schedulePush();
          } else if (role === 'pair' &&
              (frame.type === 'room.expired' || frame.type === 'room.invalidated')) {
            wsPhase = 'pairing-expired';
            schedulePush();
          }
        };
        const onError = event => {
          if (!isCurrent(event)) return;
          current.failed = true;
          state = 'offline';
          rttMs = null;
          if (wsPhase !== 'pairing-rejected' && wsPhase !== 'pairing-expired') {
            wsPhase = 'offline';
          }
          socket.removeEventListener('message', onMessage);
          schedulePush();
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
          rttMs = null;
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
          schedulePush();
        };
        socket.addEventListener('open', onOpen);
        socket.addEventListener('message', onMessage);
        socket.addEventListener('error', onError);
        socket.addEventListener('close', onClose);
        schedulePush();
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
    get: currentPhase
  });
  Object.defineProperty(window, closeCodeKey, {
    get: () => isRoom() ? closeCode : null
  });
  Object.defineProperty(window, detailsKey, {
    get: buildDetailsJson
  });
})
''';
