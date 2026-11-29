import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const dart = readFileSync(new URL('../lib/services/worker_toolbox.dart', import.meta.url), 'utf8');
const [, script] = /const _toolboxScript = r'''([\s\S]*?)''';/u.exec(dart);
const origin = 'https://relay.example:8443';
const path = '/p/example-room';
const allTools = ['providers', 'usage', 'automations', 'settings', 'git', 'resources'];
const allSections = ['modelProvider', 'usage', 'general', 'gitManagement', 'skill'];

class Element {
  constructor(tag, attrs = {}, onClick) {
    this.tag = tag;
    this.attrs = attrs;
    this.children = [];
    this.onClick = onClick;
  }

  getAttribute(name) {
    return this.attrs[name] ?? null;
  }

  append(child) {
    this.children.push(child);
    child.parent = this;
    return child;
  }

  matches(selector) {
    if (selector === 'button:not(:disabled)') {
      return this.tag === 'button' && !Object.hasOwn(this.attrs, 'disabled');
    }
    if (selector === 'button[aria-controls][aria-expanded="false"]') {
      return this.tag === 'button' && this.attrs['aria-controls'] &&
        this.attrs['aria-expanded'] === 'false';
    }
    return selector.split(', ').some((part) => {
      const result = /^\[([^=\]]+)(?:="([^"]+)")?\]$/u.exec(part);
      if (!result) throw Error('Unsupported test query: ' + part);
      const [, name, value] = result;
      return Object.hasOwn(this.attrs, name) && (value === undefined || this.attrs[name] === value);
    });
  }

  getClientRects() {
    return this.attrs.styleHidden ? [] : [{}];
  }

  closest(selector) {
    return this.matches(selector) ? this : this.parent?.closest(selector);
  }

  querySelectorAll(selector) {
    return this.children.flatMap((child) => [
      ...(child.matches(selector) ? [child] : []),
      ...child.querySelectorAll(selector),
    ]);
  }

  querySelector(selector) {
    return this.querySelectorAll(selector)[0] ?? null;
  }

  getElementById(id) {
    return this.querySelector('[id="' + id + '"]');
  }

  contains(child) {
    return child === this || this.children.some((part) => part.contains(child));
  }

  click() {
    if (!this.matches('[data-workspace-drawer-backdrop="true"]')) {
      assert.ok(this.matches('button:not(:disabled)'));
      assert.ok(!this.closest('[hidden], [inert], [aria-hidden="true"]'));
    }
    this.onClick?.();
  }
}

function fixture({
  href = origin + path,
  nested = false,
  authorized = true,
  drawerOpen = false,
  otherDrawerOpen = false,
  settingsOpen = false,
  settingsMenu = true,
  automations = true,
  sections = allSections,
  completeSettings = true,
  duringSettings,
} = {}) {
  const location = new URL(href);
  const document = new Element('document');
  const window = {};
  window.top = nested ? {} : window;
  const clicks = [];
  let waits = 0;
  const context = vm.createContext({
    window,
    location,
    document,
    getComputedStyle: () => ({ visibility: 'visible' }),
    performance: { now: () => waits * 70 },
    setTimeout: (resolve) => {
      waits++;
      return setTimeout(resolve, 0);
    },
  });
  const adapter = vm.runInContext(script, context)(origin, path);
  if (authorized) {
    const shell = document.append(new Element('div', {
      'data-workspace-shell': 'true',
    }));
    const panel = shell.append(new Element('div', {
      'data-workspace-sidebar-panel': 'true',
      id: 'sidebar',
    }));
    const drawer = panel.append(new Element('div', {
      'data-workspace-panel-drawer': 'enabled',
      id: 'sidebar-drawer-test',
      ...(!drawerOpen ? { inert: '' } : {}),
    }));
    shell.append(new Element('button', {
      'aria-controls': 'other-drawer',
      'aria-expanded': 'false',
    }, () => clicks.push('wrong-drawer')));
    const toggle = shell.append(new Element('button', {
      'aria-controls': 'sidebar-drawer-test',
      'aria-expanded': drawerOpen ? 'true' : 'false',
      ...(otherDrawerOpen ? { inert: '' } : {}),
    }, () => {
      clicks.push('sidebar');
      delete drawer.attrs.inert;
      toggle.attrs['aria-expanded'] = 'true';
    }));
    if (otherDrawerOpen) {
      shell.append(new Element('div', {
        'data-workspace-drawer-backdrop': 'true',
        'aria-hidden': 'true',
      }, () => {
        clicks.push('close-other-drawer');
        delete toggle.attrs.inert;
      }));
    }
    shell.append(new Element('button', {
      'data-testid': 'git-action-trigger',
    }, () => clicks.push('git-operation')));
    const settings = document.append(new Element('div', {
      'data-testid': 'settings-page',
      'data-active-section': 'configuration',
      ...(!settingsOpen ? { hidden: '' } : {}),
    }));
    settings.append(new Element('button', {
      'data-testid': 'settings-back-button',
    }, () => {
      clicks.push('back');
      settings.attrs.hidden = '';
      delete shell.attrs.inert;
    }));
    for (const section of sections) {
      settings.append(new Element('button', {
        'data-testid': 'settings-section-nav-' + section,
      }, () => {
        clicks.push(section);
        settings.attrs['data-active-section'] = section;
      }));
    }
    if (settingsOpen) shell.attrs.inert = '';
    if (settingsMenu) {
      drawer.append(new Element('button', {
        'data-testid': 'task-settings-button',
      }, () => {
        clicks.push('settings');
        duringSettings?.(location);
        if (completeSettings) setTimeout(() => {
          delete settings.attrs.hidden;
          shell.attrs.inert = '';
        }, 0);
      }));
    }
    if (automations) {
      drawer.append(new Element('button', {
        'data-testid': 'automations-open',
      }, () => {
        clicks.push('automations');
        shell.append(new Element('main', { id: 'automations-main-toast-anchor' }));
      }));
    }
  }
  return {
    probe: () => JSON.parse(adapter.probe()),
    open: adapter.open,
    clicks,
    waits: () => waits,
  };
}

test('injected script parses without comment delimiters', () => {
  assert.doesNotMatch(script, /\/\*|(?<!:)\/\//u);
  assert.doesNotThrow(() => new vm.Script(script));
});

test('probe discovers supported destinations without clicking a closed mobile drawer', () => {
  const page = fixture();
  assert.deepEqual(page.probe(), allTools);
  assert.deepEqual(page.clicks, []);
});

test('settings navigation opens the mobile drawer and waits for the settings page', async () => {
  const page = fixture();
  assert.equal(await page.open('providers'), true);
  assert.deepEqual(page.clicks, ['sidebar', 'settings', 'modelProvider']);
  assert.ok(page.waits() > 0);
  assert.equal(await page.open('providers'), true);
  assert.deepEqual(page.clicks, ['sidebar', 'settings', 'modelProvider']);
});

test('each settings shortcut uses an ordinary navigation button', async () => {
  const page = fixture({ settingsOpen: true });
  for (const tool of ['usage', 'settings', 'git', 'resources']) {
    assert.equal(await page.open(tool), true);
  }
  assert.deepEqual(page.clicks, ['usage', 'general', 'gitManagement', 'skill']);
});

test('automations opens its existing workspace view from settings', async () => {
  const page = fixture({ settingsOpen: true });
  assert.equal(await page.open('automations'), true);
  assert.deepEqual(page.clicks, ['back', 'sidebar', 'automations']);
  assert.equal(await page.open('automations'), true);
  assert.deepEqual(page.clicks, ['back', 'sidebar', 'automations']);
});

test('missing targets stay unavailable when their settings page is already rendered', async () => {
  const page = fixture({ settingsOpen: true, sections: ['general'], automations: false });
  assert.deepEqual(page.probe(), ['settings']);
  assert.equal(await page.open('resources'), false);
  assert.equal(await page.open('diagnostics'), false);
  assert.equal(await page.open('constructor'), false);
  assert.deepEqual(page.clicks, []);
});

test('hidden settings tiles alone are not proof that a tool is accessible', async () => {
  const page = fixture({ settingsMenu: false, automations: false });
  assert.deepEqual(page.probe(), []);
  assert.equal(await page.open('git'), false);
  assert.deepEqual(page.clicks, []);
});

test('pairing, non-room documents and subframes cannot probe or activate controls', async () => {
  const variants = [
    { authorized: false },
    { href: origin + '/p/different-room' },
    { href: origin + path + '?source=foreign' },
    { href: 'https://relay.example' + path },
    { href: 'http://relay.example:8443' + path },
    { nested: true },
  ];
  for (const options of variants) {
    const page = fixture(options);
    assert.deepEqual(page.probe(), []);
    assert.equal(await page.open('providers'), false);
    assert.deepEqual(page.clicks, []);
  }
});

test('navigation stops after the document leaves the authorized room', async () => {
  const page = fixture({
    duringSettings: (location) => { location.pathname = '/p/different-room'; },
  });
  assert.equal(await page.open('providers'), false);
  assert.deepEqual(page.clicks, ['sidebar', 'settings']);
});

test('existing mobile backdrop closes another drawer before opening settings', async () => {
  const page = fixture({ otherDrawerOpen: true });
  assert.ok(page.probe().includes('providers'));
  assert.deepEqual(page.clicks, []);
  assert.equal(await page.open('providers'), true);
  assert.deepEqual(page.clicks, ['close-other-drawer', 'sidebar', 'settings', 'modelProvider']);
});

test('waiting for absent content is bounded', async () => {
  const page = fixture({ drawerOpen: true, completeSettings: false });
  assert.equal(await page.open('providers'), false);
  assert.deepEqual(page.clicks, ['settings']);
  assert.equal(page.waits(), 100);
});
