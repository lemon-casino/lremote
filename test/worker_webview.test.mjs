import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const dart = readFileSync(new URL('../lib/services/worker_webview.dart', import.meta.url), 'utf8');
const [, script] = /const _storageScript = r'''([\s\S]*?)''';/u.exec(dart);
const key = 'lcode:remote-pairing:device:v1';
const oldKey = 'zcode:remote-pairing:device';
const origin = 'https://remote.example:8443';
const firstRoom = 'roomFirst';
const secondRoom = 'roomSecond';
const thirdRoom = 'roomThird';
const fragment = '#c=example-capability';

function credential(roomId) {
  return JSON.stringify({ roomId, deviceId: 'device', deviceCredential: 'fixture', grantedAt: 1 });
}

function open({
  roomId = firstRoom,
  deviceId = 'native-device',
  href = origin + '/p/' + roomId + fragment,
  backing = new Map(),
  sessionBacking = new Map(),
  top = true,
  blockDurableWrite = false,
  recoveryRooms,
} = {}) {
  const location = new URL(href);
  class Storage {
    constructor(values) {
      this.values = values;
    }

    getItem(name) {
      return this.values.get(name) ?? null;
    }

    setItem(name, value) {
      if (blockDurableWrite && this.values === backing) throw new Error('quota');
      this.values.set(name, value);
    }

    removeItem(name) {
      this.values.delete(name);
    }
  }

  const localStorage = new Storage(backing);
  const sessionStorage = new Storage(sessionBacking);
  const history = {
    state: null,
    replaceState(_, __, path) {
      location.href = new URL(path, location).href;
    },
  };
  const window = { localStorage, sessionStorage };
  const pushed = [];
  window.flutter_inappwebview = {
    callHandler(name, payload) {
      pushed.push([name, payload]);
    },
  };
  window.top = top ? window : {};
  const context = vm.createContext({ window, Storage, location, history, URLSearchParams });
  const install = vm.runInContext(script, context);
  install(origin, '/p/' + roomId, roomId, deviceId, recoveryRooms, arguments[0]?.clientDeviceName);
  return {
    get state() {
      return window.__lremotePairingState;
    },
    get clientDeviceName() {
      return window.__lremoteClientDeviceName;
    },
    pushed,
    location,
    localStorage,
    sessionStorage,
  };
}

test('document-start script parses and contains no comment delimiters', () => {
  assert.doesNotMatch(script, /\/\*|(?<!:)\/\//u);
  assert.doesNotThrow(() => new vm.Script(script));
});

test('same-origin room views and newly re-added devices have separate recorded credentials', () => {
  const backing = new Map([[key, 'unscoped credential']]);
  const first = open({ backing });
  const second = open({ backing, roomId: secondRoom });
  first.localStorage.setItem(key, credential(firstRoom));
  second.localStorage.setItem(key, credential(secondRoom));
  assert.equal(first.localStorage.getItem(key), credential(firstRoom));
  assert.equal(second.localStorage.getItem(key), credential(secondRoom));
  assert.equal(backing.get(key), 'unscoped credential');
  const readded = open({ backing, deviceId: 'other-device' });
  assert.equal(readded.localStorage.getItem(key), null);
});

test('stable URL restores the same scoped credential without another invitation', () => {
  const backing = new Map();
  open({ backing }).localStorage.setItem(key, credential(firstRoom));
  const stable = open({ backing, href: origin + '/p/' + firstRoom });
  assert.equal(stable.localStorage.getItem(key), credential(firstRoom));
  assert.equal(stable.state, 'ready');
});

test('explicit room replacement can reuse only the same saved device credential', () => {
  const backing = new Map();
  open({ backing }).localStorage.setItem(key, credential(firstRoom));
  const next = { backing, roomId: secondRoom, recoveryRooms: [firstRoom] };
  assert.equal(open({ ...next, deviceId: 'different' }).localStorage.getItem(key), null);
  assert.equal(open({ ...next, href: origin + '/p/' + secondRoom }).localStorage.getItem(key), null);

  const replacement = open(next);
  assert.equal(replacement.localStorage.getItem(key), credential(firstRoom));
  assert.equal(replacement.sessionStorage.getItem(key), null);
  assert.equal(replacement.location.hash, fragment);
  replacement.localStorage.setItem(key, credential(secondRoom));
  assert.equal(replacement.state, 'stored');
  assert.equal(replacement.location.hash, '');
  assert.equal(open({ backing }).localStorage.getItem(key), credential(firstRoom));
  assert.equal(open({ backing, roomId: secondRoom }).localStorage.getItem(key), credential(secondRoom));
  assert.equal(open({
    backing, roomId: thirdRoom, recoveryRooms: [secondRoom, firstRoom],
  }).localStorage.getItem(key), credential(secondRoom));
});

test('a new room rejection blocks reuse there and preserves the previous room', () => {
  const backing = new Map();
  open({ backing }).localStorage.setItem(key, credential(firstRoom));
  const next = { backing, roomId: secondRoom, recoveryRooms: [firstRoom] };
  const replacement = open(next);
  assert.equal(replacement.localStorage.getItem(key), credential(firstRoom));
  replacement.localStorage.removeItem(key);
  assert.equal(replacement.localStorage.getItem(key), null);
  assert.equal(replacement.location.hash, fragment);
  assert.equal(replacement.state, 'ready');
  assert.equal(open(next).localStorage.getItem(key), null);
  assert.equal(open({ backing }).localStorage.getItem(key), credential(firstRoom));
  replacement.localStorage.setItem(key, credential(secondRoom));
  assert.equal(open(next).localStorage.getItem(key), credential(secondRoom));
});

test('only a valid, same-room durable credential reports completion and strips the fragment', () => {
  const page = open();
  page.localStorage.setItem(key, '{');
  page.localStorage.setItem(key, credential(secondRoom));
  page.localStorage.setItem('theme', 'dark');
  assert.equal(page.localStorage.getItem('theme'), 'dark');
  assert.equal(page.state, 'ready');
  assert.equal(page.location.hash, fragment);
  page.localStorage.setItem(key, credential(firstRoom));
  assert.equal(page.location.hash, '');
  assert.equal(page.state, 'stored');
});

test('session fallback does not report durable completion or replace a valid session credential', () => {
  const page = open({ blockDurableWrite: true });
  page.sessionStorage.setItem(oldKey, credential(firstRoom));
  assert.throws(() => page.localStorage.setItem(key, credential(firstRoom)));
  page.sessionStorage.setItem(key, credential(firstRoom));
  page.sessionStorage.removeItem(oldKey);
  assert.equal(page.sessionStorage.getItem(key), credential(firstRoom));
  assert.equal(page.location.hash, fragment);
  assert.equal(page.state, 'ready');
});

test('a removed remembered credential permits retry with a new invitation and leaves other rooms alone', () => {
  const backing = new Map();
  const first = open({ backing });
  const second = open({ roomId: secondRoom, backing });
  first.localStorage.setItem(key, credential(firstRoom));
  second.localStorage.setItem(key, credential(secondRoom));
  const rescanned = open({ backing });
  rescanned.localStorage.removeItem(key);
  assert.equal(rescanned.state, 'retry');
  assert.equal(rescanned.location.hash, fragment);
  assert.equal(open({ backing }).state, 'ready');
  assert.equal(second.localStorage.getItem(key), credential(secondRoom));
});

test('main document at the exact HTTPS origin, port and room is required', () => {
  const disallowed = [
    { top: false },
    { href: 'http://remote.example:8443/p/' + firstRoom + fragment },
    { href: 'https://remote.example/p/' + firstRoom + fragment },
    { href: origin + '/p/' + secondRoom + fragment },
    { href: origin + '/p/' + firstRoom + '?redirect=other' + fragment },
    { href: origin + '/p/' + firstRoom + '/more' + fragment },
  ];
  for (const options of disallowed) {
    const backing = new Map();
    const page = open({ backing, ...options });
    page.localStorage.setItem(key, credential(firstRoom));
    assert.equal(page.state, undefined);
    assert.equal(backing.get(key), credential(firstRoom));
  }
});

test('exposes optional client device name only in the exact room and pushes pairing state events', () => {
  const backing = new Map();
  const page = open({ backing, clientDeviceName: '  Lemon 的手机  ' });
  assert.equal(page.clientDeviceName, 'Lemon 的手机');
  page.localStorage.setItem(key, credential(firstRoom));
  assert.deepEqual(page.pushed, [['lremotePairing', 'stored']]);

  const rescanned = open({ backing, clientDeviceName: 'Lemon 的手机' });
  rescanned.localStorage.removeItem(key);
  assert.deepEqual(rescanned.pushed, [['lremotePairing', 'retry']]);
});
