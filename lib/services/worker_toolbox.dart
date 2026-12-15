import 'dart:convert';

import 'worker_webview.dart';

enum WorkerTool {
  providers,
  usage,
  automations,
  settings,
  git,
  resources,
  proxy,
  diagnostics,
}

/// Opens the controls already rendered by the authorized LCode workspace.
abstract final class WorkerToolbox {
  /// Evaluate with evaluateJavascript. The result is a JSON list of tool names.
  static String probeScript(WorkerWebView room) => '${_script(room)}.probe()';

  /// Evaluate with callAsyncJavaScript and return the awaited JS expression.
  static String openScript(WorkerWebView room, WorkerTool tool) =>
      '${_script(room)}.open(${_jsString(tool.name)})';

  static List<WorkerTool> parseAvailable(Object? value) {
    final Object? decoded;
    try {
      decoded = value is String ? jsonDecode(value) : value;
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    return [
      for (final tool in WorkerTool.values)
        if (tool != WorkerTool.diagnostics &&
            tool != WorkerTool.proxy &&
            decoded.contains(tool.name))
          tool,
    ];
  }

  static String _script(WorkerWebView room) =>
      '$_toolboxScript(${_jsString(room.url.origin)}, '
      '${_jsString(room.url.path)})';

  static String _jsString(String value) =>
      jsonEncode(value).replaceAll('/', r'\u002f').replaceAll('*', r'\u002a');
}

// The workspace and navigation IDs come from LCode's WorkspaceShellSurface,
// WorkspaceSidebar and SettingsPage. The Git entry opens Git management;
// the existing Git action button may perform a repository operation.
const _toolboxScript = r'''
(function (origin, path) {
  'use strict';
  const sections = {
    providers: 'modelProvider',
    usage: 'usage',
    settings: 'general',
    git: 'gitManagement',
    resources: 'skill'
  };
  const toolNames = ['providers', 'usage', 'automations', 'settings', 'git', 'resources'];
  const trusted = () => window.top === window &&
    location.protocol === 'https:' && location.origin === origin &&
    location.pathname === path && !location.search;
  const byTestId = (root, id) => root?.querySelector('[data-testid="' + id + '"]');
  const visible = element => element && !element.closest('[hidden], [inert], [aria-hidden="true"]') &&
    element.getClientRects().length > 0 && getComputedStyle(element).visibility === 'visible';
  const clickable = element => visible(element) && element.matches('button:not(:disabled)');
  const workspace = () => document.querySelector('[data-workspace-shell="true"]');
  const settingsPage = () => {
    const page = byTestId(document, 'settings-page');
    return visible(page) ? page : null;
  };
  const sidebar = () => workspace()?.querySelector('[data-workspace-sidebar-panel="true"]');
  const sidebarButton = id => byTestId(sidebar(), id);
  const drawerBackdrop = () => workspace()?.querySelector('[data-workspace-drawer-backdrop="true"]');
  const sidebarToggle = (allowBlocked = false) => {
    const panel = sidebar();
    if (!panel) return null;
    for (const trigger of document.querySelectorAll('button[aria-controls][aria-expanded="false"]')) {
      if (!clickable(trigger) && !(allowBlocked && drawerBackdrop())) continue;
      const controlled = document.getElementById(trigger.getAttribute('aria-controls'));
      if (controlled === panel || (controlled?.matches('[data-workspace-panel-drawer]') &&
          panel.contains(controlled))) return trigger;
    }
    return null;
  };
  const sectionButton = (page, section) => byTestId(page, 'settings-section-nav-' + section);
  const automationsView = () => visible(document.getElementById('automations-main-toast-anchor'));
  const potentialSidebarButton = id => {
    const button = sidebarButton(id);
    return button?.matches('button:not(:disabled)') &&
      (clickable(button) || sidebarToggle(true) || clickable(byTestId(settingsPage(), 'settings-back-button')));
  };
  const available = tool => {
    if (!trusted()) return false;
    if (tool === 'automations') {
      return automationsView() || Boolean(potentialSidebarButton('automations-open'));
    }
    const page = settingsPage();
    return page
      ? page.getAttribute('data-active-section') === sections[tool] ||
          clickable(sectionButton(page, sections[tool]))
      : Boolean(potentialSidebarButton('task-settings-button'));
  };
  const canContinue = deadline => trusted() && performance.now() < deadline;
  const waitFor = async (find, deadline) => {
    while (canContinue(deadline)) {
      const target = find();
      if (target) return target;
      await new Promise(resolve => setTimeout(resolve, 70));
    }
    return null;
  };
  const waitForSidebarButton = async (id, deadline) => {
    if (!canContinue(deadline)) return null;
    const button = sidebarButton(id);
    if (!button?.matches('button:not(:disabled)')) return null;
    if (clickable(button)) return button;
    let toggle = sidebarToggle();
    if (!toggle && sidebarToggle(true)) {
      drawerBackdrop()?.click();
      toggle = await waitFor(() => sidebarToggle(), deadline);
    }
    if (!toggle || !canContinue(deadline)) return null;
    toggle.click();
    return waitFor(() => {
      const current = sidebarButton(id);
      return clickable(current) ? current : null;
    }, deadline);
  };
  const openAutomations = async deadline => {
    if (automationsView()) return true;
    const page = settingsPage();
    if (page) {
      const back = byTestId(page, 'settings-back-button');
      if (!clickable(back)) return false;
      back.click();
      if (!await waitFor(() => !settingsPage() && workspace(), deadline)) return false;
    }
    const button = await waitForSidebarButton('automations-open', deadline);
    if (!canContinue(deadline) || !clickable(button)) return false;
    button.click();
    return Boolean(await waitFor(automationsView, deadline));
  };
  const openSettings = async (section, deadline) => {
    let page = settingsPage();
    if (!page) {
      const button = await waitForSidebarButton('task-settings-button', deadline);
      if (!canContinue(deadline) || !clickable(button)) return false;
      button.click();
      page = await waitFor(settingsPage, deadline);
    }
    if (!canContinue(deadline) || !page) return false;
    if (page.getAttribute('data-active-section') === section) return true;
    const button = sectionButton(page, section);
    if (!clickable(button)) return false;
    button.click();
    return Boolean(await waitFor(() =>
      settingsPage()?.getAttribute('data-active-section') === section, deadline));
  };
  return {
    probe: () => JSON.stringify(toolNames.filter(available)),
    open: async tool => {
      if (!toolNames.includes(tool) || !available(tool)) return false;
      const deadline = performance.now() + 7000;
      return tool === 'automations'
        ? openAutomations(deadline)
        : openSettings(sections[tool], deadline);
    }
  };
})
''';
