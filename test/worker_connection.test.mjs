import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const dart = readFileSync(new URL('../lib/services/worker_connection.dart', import.meta.url), 'utf8');
const [, script] = /const _connectionScript = r'''([\s\S]*?)''';/u.exec(dart);
const origin = 'https://relay.example:8443';
const path = '/p/example-room';
const query = '?roomId=example-room&auth=fixture';
const socketUrl = 'wss://relay.example:8443/ws' + query;
const pairingUrl = 'wss://relay.example:8443/ws/pair' + query;
const accepted = JSON.stringify({ type: 'bridge.open', proto: 1, deviceId: 'fixture', resumed: false });
const pairingAccepted = JSON.stringify({ type: 'pairing.accepted', deviceId: 'fixture', deviceCredential: 'fixture' });
const stateKey = '__lremoteWorkerConnectionState';
const desktopNameKey = '__lremoteWorkerDesktopName';
const phaseKey = '__lremoteWorkerConnectionPhase';
const closeCodeKey = '__lremoteWorkerConnectionCloseCode';

function fixture({ href = origin + path, top = true } = {}) {
  class Socket {
    static OPEN = 1;
    constructor(url, protocols) {
      this.listeners = new Map();
      this.url = new URL(url).href;
      this.protocols = protocols;
      this.sent = [];
      this.readyState = 0;
    }

    addEventListener(event, listener) {
      if (!this.listeners.has(event)) this.listeners.set(event, new Set());
      this.listeners.get(event).add(listener);
    }

    removeEventListener(event, listener) {
      this.listeners.get(event)?.delete(listener);
    }

    emit(event, details = {}) {
      if (event === 'open') this.readyState = 1;
      if (event === 'close') this.readyState = 3;
      for (const listener of this.listeners.get(event) ?? []) {
        listener({ isTrusted: true, ...details });
      }
    }

    send(value) {
      this.sent.push(value);
    }
  }
  const location = new URL(href);
  const window = { WebSocket: Socket };
  window.top = top ? window : {};
  const context = vm.createContext({ window, URL, location });
  const install = vm.runInContext(script, context);
  const setup = () => install(origin, path, 'example-room');
  setup();
  return {
    location,
    window,
    Socket,
    setup,
    state: () => window[stateKey],
    phase: () => window[phaseKey],
    closeCode: () => window[closeCodeKey],
  };
}

test('script has valid syntax and no comment delimiters', () => {
  assert.doesNotMatch(script, /\/\*|(?<!:)\/\//u);
  assert.doesNotThrow(() => new vm.Script(script));
});

test('only the current authorized data bridge exposes its optional desktop name', () => {
  const page = fixture();
  const frame = JSON.stringify({ type: 'bridge.open', proto: 1, desktopName: 'Lemon' });
  const pair = new page.window.WebSocket(pairingUrl);
  pair.emit('open');
  pair.emit('message', { data: frame });
  assert.equal(page.window[desktopNameKey], null);
  const socket = new page.window.WebSocket(socketUrl);
  socket.emit('open');
  socket.emit('message', { data: frame, isTrusted: false });
  assert.equal(page.window[desktopNameKey], null);
  socket.emit('message', { data: frame });
  assert.equal(page.window[desktopNameKey], 'Lemon');
  const resumed = new page.window.WebSocket(socketUrl);
  resumed.emit('open');
  resumed.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  assert.equal(page.window[desktopNameKey], null);
});

test('only trusted bridge.open on the current authorized data socket reports online', () => {
  const page = fixture();
  const socket = new page.window.WebSocket(socketUrl, ['fixture-protocol']);
  const seen = [];
  socket.addEventListener('message', (event) => seen.push(event.data));
  assert.ok(socket instanceof page.Socket);
  assert.ok(socket instanceof page.window.WebSocket);
  assert.equal(page.window.WebSocket.OPEN, page.Socket.OPEN);
  assert.deepEqual(socket.protocols, ['fixture-protocol']);
  socket.emit('open');
  assert.equal(page.state(), 'connecting');
  for (const data of [
    new Uint8Array([1, 2]),
    '{"type":"pong"}',
    '{"type":"bridge.open","proto":2}',
    '{',
    ' '.repeat(1024) + accepted,
  ]) {
    socket.emit('message', { data });
    assert.equal(page.state(), 'connecting');
  }
  socket.emit('message', { data: accepted, isTrusted: false });
  assert.equal(page.state(), 'connecting');
  socket.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  assert.equal(seen.length, 7);
  assert.equal(seen.at(-1), accepted);
  socket.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  assert.equal(seen.length, 8);
  socket.send('fixture');
  assert.deepEqual(socket.sent, ['fixture']);
  socket.emit('close', { code: 4007, reason: 'room stopped' });
  assert.equal(page.state(), 'offline');
});

test('unscoped and other-room sockets cannot change the state', () => {
  const page = fixture();
  const urls = [
    'wss://relay.example:8443/websocket' + query,
    'wss://relay.example:8443/ws?roomId=other-room&auth=fixture',
    'wss://relay.example:8443/ws/pair?roomId=other-room&auth=fixture',
    'wss://relay.example:8443/ws?roomId=example-room&roomId=other-room&auth=fixture',
    'wss://relay.example/ws' + query,
    'wss://other.example:8443/ws' + query,
    'ws://relay.example:8443/ws' + query,
  ];
  for (const url of urls) {
    const socket = new page.window.WebSocket(url);
    socket.emit('open');
    socket.emit('message', { data: accepted });
    socket.emit('close', { code: 4007 });
    assert.equal(page.state(), 'connecting');
  }
});

test('room missing takes precedence over a preceding socket error', () => {
  for (const url of [socketUrl, pairingUrl]) {
    const page = fixture();
    const socket = new page.window.WebSocket(url);
    socket.emit('error');
    assert.equal(page.state(), 'offline');
    socket.emit('close', { code: 4004, isTrusted: false });
    assert.equal(page.state(), 'offline');
    socket.emit('close', { code: 4004 });
    assert.equal(page.state(), 'room-missing');
  }
});

test('rejected and expired pairings become offline instead of connecting forever', () => {
  for (const code of [1000, 1006, 4002, 4005]) {
    const page = fixture();
    const socket = new page.window.WebSocket(pairingUrl);
    socket.emit('open');
    socket.emit('message', { data: accepted });
    assert.equal(page.state(), 'connecting');
    socket.emit('close', { code });
    assert.equal(page.state(), 'offline');
  }
});

test('normal accepted pairing close waits for the authorized data connection', () => {
  const page = fixture();
  const pairing = new page.window.WebSocket(pairingUrl);
  pairing.emit('open');
  pairing.emit('message', { data: pairingAccepted });
  pairing.emit('close', { code: 1000 });
  assert.equal(page.state(), 'connecting');
  const data = new page.window.WebSocket(socketUrl);
  data.emit('open');
  data.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  data.emit('close', { code: 4004 });
  assert.equal(page.state(), 'room-missing');
});

test('late or concurrent pairing messages cannot displace the current data socket', () => {
  const page = fixture();
  const pairing = new page.window.WebSocket(pairingUrl);
  pairing.emit('open');
  pairing.emit('message', { data: pairingAccepted });
  const data = new page.window.WebSocket(socketUrl);
  data.emit('open');
  data.emit('message', { data: accepted });
  pairing.emit('close', { code: 4004 });
  const concurrent = new page.window.WebSocket(pairingUrl);
  concurrent.emit('error');
  concurrent.emit('close', { code: 4004 });
  assert.equal(page.state(), 'online');
});

test('an earlier socket cannot change the latest socket status after retries', () => {
  const page = fixture();
  const first = new page.window.WebSocket(socketUrl);
  first.emit('error');
  assert.equal(page.state(), 'offline');
  const second = new page.window.WebSocket(socketUrl);
  assert.equal(page.state(), 'connecting');
  first.emit('close', { code: 4004 });
  assert.equal(page.state(), 'connecting');
  second.emit('open');
  second.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  second.emit('close', { code: 1006 });
  assert.equal(page.state(), 'offline');
});

test('the observer only installs once per exact room main document', () => {
  for (const options of [
    { top: false },
    { href: origin + '/p/other-room' },
    { href: origin + path + '?query=1' },
    { href: 'https://relay.example' + path },
    { href: 'http://relay.example:8443' + path },
  ]) {
    const page = fixture(options);
    assert.equal(page.window.WebSocket, page.Socket);
    assert.equal(page.state(), undefined);
  }

  const page = fixture();
  const original = page.window.WebSocket;
  page.setup();
  assert.equal(page.window.WebSocket, original);
  const socket = new page.window.WebSocket(socketUrl);
  socket.emit('open');
  socket.emit('message', { data: accepted });
  assert.equal(page.state(), 'online');
  page.location.pathname = '/p/other-room';
  assert.equal(page.state(), 'offline');
});

test('tracks pairing and data phases, close codes, and boot errors', () => {
  const page = fixture();
  assert.equal(page.phase(), 'booting');
  assert.equal(page.closeCode(), null);

  page.window.__lremoteBootError = 'script-error';
  assert.equal(page.phase(), 'boot-error');
  delete page.window.__lremoteBootError;

  const pair = new page.window.WebSocket(pairingUrl);
  assert.equal(page.phase(), 'pairing-connecting');
  pair.emit('open');
  assert.equal(page.phase(), 'waiting-confirm');
  pair.emit('message', { data: pairingAccepted });
  assert.equal(page.phase(), 'bridging');
  pair.emit('close', { code: 1000 });
  assert.equal(page.state(), 'connecting');
  assert.equal(page.phase(), 'bridging');
  assert.equal(page.closeCode(), 1000);

  const data = new page.window.WebSocket(socketUrl);
  assert.equal(page.phase(), 'bridging');
  assert.equal(page.closeCode(), null);
  data.emit('open');
  data.emit('message', { data: accepted });
  assert.equal(page.phase(), 'online');

  data.emit('close', { code: 4007, reason: 'device revoked' });
  assert.equal(page.state(), 'offline');
  assert.equal(page.phase(), 'revoked');
  assert.equal(page.closeCode(), 4007);

  const retry = new page.window.WebSocket(socketUrl);
  retry.emit('close', { code: 1013 });
  assert.equal(page.phase(), 'host-reconnecting');
  assert.equal(page.closeCode(), 1013);

  const disconnectedByDesktop = new page.window.WebSocket(socketUrl);
  disconnectedByDesktop.emit('close', { code: 4009, reason: 'disconnected by desktop' });
  assert.equal(page.state(), 'offline');
  assert.equal(page.phase(), 'disconnected-by-desktop');
  assert.equal(page.closeCode(), 4009);

  const replaced = new page.window.WebSocket(socketUrl);
  replaced.emit('close', { code: 4008, reason: 'replaced by newer connection' });
  assert.equal(page.state(), 'offline');
  assert.equal(page.phase(), 'replaced');
  assert.equal(page.closeCode(), 4008);

  const busy = new page.window.WebSocket(socketUrl);
  busy.emit('close', { code: 4008, reason: 'room busy' });
  assert.equal(page.phase(), 'room-busy');
  assert.equal(page.closeCode(), 4008);

  const expired = new page.window.WebSocket(pairingUrl);
  expired.emit('close', { code: 4005 });
  assert.equal(page.phase(), 'pairing-expired');
  assert.equal(page.closeCode(), 4005);

  const rejected = new page.window.WebSocket(pairingUrl);
  rejected.emit('open');
  rejected.emit('message', { data: JSON.stringify({ type: 'pairing.rejected' }) });
  assert.equal(page.phase(), 'pairing-rejected');
  rejected.emit('close', { code: 1000 });
  assert.equal(page.phase(), 'pairing-rejected');
});

test('Reflect.construct passes native WebSocket as newTarget rather than the Proxy', () => {
  const seenTargets = [];
  class NativeSocket {
    static OPEN = 1;
    constructor(url) {
      seenTargets.push(new.target);
      this.url = new URL(url).href;
      this.readyState = 0;
    }
    addEventListener() {}
    removeEventListener() {}
  }
  const location = new URL(origin + path);
  const window = { WebSocket: NativeSocket };
  window.top = window;
  const context = vm.createContext({ window, URL, location });
  const install = vm.runInContext(script, context);
  install(origin, path, 'example-room');
  const sock = new window.WebSocket(pairingUrl);
  assert.ok(sock instanceof NativeSocket);
  assert.ok(sock instanceof window.WebSocket);
  assert.equal(seenTargets.length, 1);
  assert.equal(seenTargets[0], NativeSocket);
});

test('pushes coalesced lremoteState updates with ping-pong RTT, reconnect count, and workspace summary', async () => {
  let clock = 1000;
  const pushed = [];
  const winListeners = new Map();
  class TimedSocket {
    static OPEN = 1;
    constructor(url) {
      this.listeners = new Map();
      this.url = new URL(url).href;
      this.readyState = 0;
      this.sent = [];
    }
    addEventListener(event, fn) {
      if (!this.listeners.has(event)) this.listeners.set(event, new Set());
      this.listeners.get(event).add(fn);
    }
    removeEventListener(event, fn) {
      this.listeners.get(event)?.delete(fn);
    }
    emit(event, details = {}) {
      if (event === 'open') this.readyState = 1;
      if (event === 'close') this.readyState = 3;
      for (const fn of this.listeners.get(event) ?? []) {
        fn({ isTrusted: true, ...details });
      }
    }
    send(payload) {
      this.sent.push(payload);
    }
  }
  const location = new URL(origin + path);
  const window = {
    WebSocket: TimedSocket,
    addEventListener(event, fn) {
      winListeners.set(event, fn);
    },
    flutter_inappwebview: {
      callHandler(name, payload) {
        pushed.push([name, JSON.parse(payload)]);
      },
    },
  };
  window.top = window;
  const performance = { now: () => clock };
  const context = vm.createContext({ window, URL, location, performance, queueMicrotask });
  const install = vm.runInContext(script, context);
  install(origin, path, 'example-room');

  const first = new window.WebSocket(socketUrl);
  first.emit('open');
  first.emit('message', {
    data: JSON.stringify({ type: 'bridge.open', proto: 1, desktopName: 'WorkPC' }),
  });
  await Promise.resolve();
  assert.equal(pushed.at(-1)[0], 'lremoteState');
  assert.equal(pushed.at(-1)[1][0], 'online');
  assert.equal(pushed.at(-1)[1][1], 'WorkPC');
  assert.equal(pushed.at(-1)[1][6], null);
  assert.equal(pushed.at(-1)[1][7], 0);

  // Heartbeat ping -> pong measures RTT without affecting binary frames
  const binaryFrame = new Uint8Array([1, 0, 0, 0, 1]);
  first.send(binaryFrame);
  assert.equal(first.sent[0], binaryFrame);
  clock = 2000;
  first.send('{"type":"ping"}');
  clock = 2068;
  first.emit('message', { data: '{"type":"pong"}' });
  await Promise.resolve();
  assert.equal(pushed.at(-1)[1][6], 68);

  // Workspace summary event triggers immediate push
  winListeners.get('lcode:remote-workspace-summary')({
    detail: {
      workspaceName: 'zcode-full',
      gitBranch: 'L-GO',
      agentState: 'waiting_approval',
      runningTasks: 1,
      pendingApprovals: 2,
    },
  });
  await Promise.resolve();
  assert.deepEqual(pushed.at(-1)[1].slice(8, 13), [
    'zcode-full',
    'L-GO',
    'waiting_approval',
    1,
    2,
  ]);

  // Disconnect and reconnect increments reconnect count
  first.emit('close', { code: 1006 });
  const second = new window.WebSocket(socketUrl);
  second.emit('open');
  second.emit('message', { data: accepted });
  await Promise.resolve();
  assert.equal(pushed.at(-1)[1][0], 'online');
  assert.equal(pushed.at(-1)[1][6], null);
  assert.equal(pushed.at(-1)[1][7], 1);
});
