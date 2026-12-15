import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/webview_proxy.dart';
import 'package:zremote/state/app_lifecycle.dart';
import 'package:zremote/state/keepalive.dart';
import 'package:zremote/state/proxy_settings.dart' as settings;
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/state/session_status.dart';
import 'package:zremote/ui/app_shell.dart';
import 'package:zremote/ui/session_view.dart';

class _SavedDevices extends DeviceListNotifier {
  @override
  List<RemoteDevice> build() => [_selected, _direct];
}

class _SavedProxySettings extends settings.ProxySettingsNotifier {
  @override
  Future<settings.ProxySettings> build() async => const settings.ProxySettings(
    enabled: true,
    host: 'proxy.example',
    port: 3128,
    deviceIds: {'selected'},
  );
}

class _KeepAliveDisabled extends KeepAliveEnabledNotifier {
  @override
  bool build() => false;
}

final _selected = RemoteDevice(
  id: 'selected',
  baseUrl: 'https://relay.example/p/proxy-room',
  roomId: 'proxy-room',
  label: 'Proxied device',
  createdAt: DateTime.utc(2026),
);

final _direct = RemoteDevice(
  id: 'direct',
  baseUrl: 'https://relay.example/p/direct-room',
  roomId: 'direct-room',
  label: 'Direct device',
  createdAt: DateTime.utc(2026),
);

final _sessions = find.byType(SessionView, skipOffstage: false);
final _webViews = find.byType(InAppWebView, skipOffstage: false);
const _withoutNativeWebView = TargetPlatformVariant({TargetPlatform.windows});

class _ControlledProxy extends WebViewProxy {
  _ControlledProxy(this.completions);

  final List<Completer<void>> completions;
  final routes = <WebViewProxyRoute?>[];
  final sessionCountsWhenApplied = <int>[];
  bool simulatedRelayClosed = false;

  @override
  bool get isRelayClosed => simulatedRelayClosed;

  @override
  Future<void> apply(WebViewProxyRoute? route) async {
    final position = routes.length;
    routes.add(route);
    sessionCountsWhenApplied.add(_sessions.evaluate().length);
    simulatedRelayClosed = false;
    if (position < completions.length) {
      await completions[position].future;
    }
  }
}

Future<void> _pumpShell(WidgetTester tester, _ControlledProxy control) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceListProvider.overrideWith(_SavedDevices.new),
        settings.proxySettingsProvider.overrideWith(_SavedProxySettings.new),
        keepAliveEnabledProvider.overrideWith(_KeepAliveDisabled.new),
        webViewProxyProvider.overrideWithValue(control),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AppShell(),
      ),
    ),
  );
  // The secure settings future and the end-of-frame route change each
  // schedule a frame. The pending placeholder continuously animates.
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('切换同一 Worker 的直连设备前等待代理清除', (tester) async {
    final install = Completer<void>();
    final clear = Completer<void>();
    final control = _ControlledProxy([install, clear]);
    await _pumpShell(tester, control);

    expect(
      control.routes.single?.worker.origin,
      Uri.parse(_selected.baseUrl).origin,
    );
    expect(control.sessionCountsWhenApplied, [0]);
    expect(_sessions, findsNothing);
    expect(_webViews, findsNothing);

    install.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<SessionView>(_sessions).device.id, _selected.id);

    await tester.tap(find.text(_direct.label));
    await tester.pump();
    await tester.pump();
    expect(control.routes, hasLength(2));
    expect(control.routes.last, isNull);
    expect(control.sessionCountsWhenApplied, [0, 0]);
    expect(_sessions, findsNothing);
    expect(_webViews, findsNothing);

    clear.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<SessionView>(_sessions).device.id, _direct.id);
  }, variant: _withoutNativeWebView);

  testWidgets('代理应用失败时保留错误页，重试成功后才创建会话', (tester) async {
    final install = Completer<void>();
    final retry = Completer<void>();
    final control = _ControlledProxy([install, retry]);
    await _pumpShell(tester, control);

    install.completeError(UnsupportedError('Proxy unavailable in test'));
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final message = find.text(l10n.proxySettingsRouteFailed);
    expect(message, findsOneWidget);
    expect(_sessions, findsNothing);
    expect(_webViews, findsNothing);

    await tester.tap(find.widgetWithText(TextButton, l10n.retry));
    await tester.pump();
    await tester.pump();
    expect(control.routes, hasLength(2));
    expect(control.routes.last, control.routes.first);
    expect(control.sessionCountsWhenApplied, [0, 0]);
    expect(_sessions, findsNothing);

    retry.complete();
    await tester.pumpAndSettle();
    expect(message, findsNothing);
    expect(tester.widget<SessionView>(_sessions).device.id, _selected.id);
  }, variant: _withoutNativeWebView);

  testWidgets('返回设备库保留当前隔离代理会话与状态，切到直连设备时再清除代理', (tester) async {
    final install = Completer<void>();
    final clear = Completer<void>();
    final control = _ControlledProxy([install, clear]);
    await _pumpShell(tester, control);

    install.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<SessionView>(_sessions).device.id, _selected.id);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppShell)),
    );
    container
        .read(sessionStatusProvider.notifier)
        .report(_selected.id, SessionStatus.online);
    await tester.pump();

    // 返回设备库（ManagePage）不应卸载当前代理会话，也不应把状态清空为未知。
    container.read(activeTabProvider.notifier).set(2);
    await tester.pumpAndSettle();
    expect(control.routes, hasLength(1));
    expect(tester.widget<SessionView>(_sessions).device.id, _selected.id);
    expect(
      container.read(sessionStatusProvider)[_selected.id],
      SessionStatus.online,
    );

    // 切换到另一台直连设备时，必须先卸载代理会话再清除原生代理。
    container.read(activeTabProvider.notifier).set(1);
    await tester.pump();
    await tester.pump();
    expect(control.routes, hasLength(2));
    expect(control.routes.last, isNull);
    expect(control.sessionCountsWhenApplied, [0, 0]);
    expect(_sessions, findsNothing);

    clear.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<SessionView>(_sessions).device.id, _direct.id);
  }, variant: _withoutNativeWebView);

  testWidgets('应用从后台恢复前台时，若代理中转已关闭则自动重建路由', (tester) async {
    final install = Completer<void>();
    final recover = Completer<void>();
    final control = _ControlledProxy([install, recover]);
    await _pumpShell(tester, control);

    install.complete();
    await tester.pumpAndSettle();
    expect(control.routes, hasLength(1));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppShell)),
    );
    container.read(appLifecycleProvider.notifier).set(AppLifecycleState.paused);
    await tester.pump();
    control.simulatedRelayClosed = true;
    container
        .read(appLifecycleProvider.notifier)
        .set(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();

    expect(control.routes, hasLength(2));
    expect(control.routes.last, control.routes.first);
    recover.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<SessionView>(_sessions).device.id, _selected.id);
  }, variant: _withoutNativeWebView);

  test('Android ProxyController 返回 false 时 fail-closed 抛出异常而非静默直连', () async {
    const channel = MethodChannel('test/android_proxy_controller');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setProxyOverride') return false;
      return true;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final proxy = WebViewProxy(
      androidProxyChannel: channel,
      androidProxySupported: () async => true,
    );
    await expectLater(
      proxy.apply((
        worker: Uri.parse('https://relay.example/p/room-1'),
        kind: settings.ProxyKind.http,
        host: '127.0.0.1',
        port: 7890,
        username: '',
        password: '',
      )),
      throwsA(isA<UnsupportedError>()),
    );
    expect(proxy.relayStats, isNull);
  });
}
