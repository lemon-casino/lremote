import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/webview_proxy.dart';
import 'package:zremote/state/keepalive.dart';
import 'package:zremote/state/proxy_settings.dart';
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/ui/app_shell.dart';
import 'package:zremote/ui/manage_page.dart';
import 'package:zremote/ui/proxy_settings_page.dart';
import 'package:zremote/ui/session_view.dart';

class _FakeDeviceList extends DeviceListNotifier {
  _FakeDeviceList(this.initial);

  final List<RemoteDevice> initial;

  @override
  List<RemoteDevice> build() => initial;
}

class _FakeKeepAlive extends KeepAliveEnabledNotifier {
  @override
  bool build() => false;
}

class _RecordingWebViewProxy extends WebViewProxy {
  final routes = <WebViewProxyRoute?>[];

  @override
  Future<void> apply(WebViewProxyRoute? route) async {
    routes.add(route);
  }
}

class _ProxyRecorder extends ProxySettingsNotifier {
  _ProxyRecorder(this.initial);

  final ProxySettings initial;
  final saved = <ProxySettings>[];

  @override
  Future<ProxySettings> build() async => initial;

  @override
  Future<void> save(ProxySettings settings) async {
    saved.add(settings);
    state = AsyncData(settings);
  }
}

final _l10n = lookupAppLocalizations(const Locale('zh'));

Future<void> _pumpManage(
  WidgetTester tester, {
  List<RemoteDevice> devices = const [],
  required _ProxyRecorder proxy,
}) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceListProvider.overrideWith(() => _FakeDeviceList(devices)),
        keepAliveEnabledProvider.overrideWith(_FakeKeepAlive.new),
        proxySettingsProvider.overrideWith(() => proxy),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ManagePage(),
      ),
    ),
  );
}

Future<void> _pasteNewRoom(WidgetTester tester, String room) async {
  await tester.tap(find.byTooltip(_l10n.addDeviceCardTitle));
  await tester.pumpAndSettle();
  await tester.tap(find.text(_l10n.importPasteTooltip).last);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byType(TextField),
    'https://code.example.com/p/$room#c=fresh-cap',
  );
  await tester.pump();
  await tester.tap(find.text(_l10n.importButton));
  await tester.pumpAndSettle();
}

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const keepalive = MethodChannel('zremote/keepalive');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(storage, (_) async => null);
    messenger.setMockMethodCallHandler(keepalive, (_) async => false);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(keepalive, null);
  });

  testWidgets('未配置代理时导入新设备提供非强制直连与添加代理加速入口', (tester) async {
    final proxy = _ProxyRecorder(const ProxySettings());
    await _pumpManage(tester, proxy: proxy);
    await tester.pumpAndSettle();

    await _pasteNewRoom(tester, 'new-room-01');
    expect(find.text(_l10n.postAddProxyTitle), findsOneWidget);
    expect(find.byKey(const Key('post-add-direct')), findsOneWidget);
    expect(find.byKey(const Key('post-add-setup-proxy')), findsOneWidget);

    await tester.tap(find.byKey(const Key('post-add-setup-proxy')));
    await tester.pumpAndSettle();
    expect(find.byType(ProxySettingsPage), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProxySettingsPage)),
    );
    final addedId = container.read(deviceListProvider).single.id;
    await tester.enterText(
      find.byKey(const Key('proxy-settings-host')),
      '127.0.0.1',
    );
    await tester.enterText(
      find.byKey(const Key('proxy-settings-port')),
      '7890',
    );
    await tester.tap(find.byKey(const Key('proxy-settings-save')));
    await tester.pumpAndSettle();

    expect(proxy.saved.single.enabled, isTrue);
    expect(proxy.saved.single.deviceIds, contains(addedId));
    expect(find.byKey(ValueKey('device-proxy-badge-$addedId')), findsOneWidget);
  });

  testWidgets('未配置代理时选择直接连接不强制开启代理', (tester) async {
    final proxy = _ProxyRecorder(const ProxySettings());
    await _pumpManage(tester, proxy: proxy);
    await tester.pumpAndSettle();

    await _pasteNewRoom(tester, 'new-room-direct');
    await tester.tap(find.byKey(const Key('post-add-direct')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ManagePage)),
    );
    final addedId = container.read(deviceListProvider).single.id;
    expect(proxy.saved, isEmpty);
    expect(find.byKey(ValueKey('device-proxy-badge-$addedId')), findsNothing);
    expect(container.read(activeTabProvider), 0);
  });

  testWidgets('已配置有效代理时导入新设备支持一键使用代理或直连', (tester) async {
    final proxy = _ProxyRecorder(
      const ProxySettings(
        enabled: false,
        kind: ProxyKind.socks5,
        host: '127.0.0.1',
        port: 7890,
      ),
    );
    await _pumpManage(tester, proxy: proxy);
    await tester.pumpAndSettle();

    await _pasteNewRoom(tester, 'new-room-02');
    expect(find.text(_l10n.postAddProxyUseSaved), findsOneWidget);
    expect(find.text('SOCKS5 127.0.0.1:7890'), findsOneWidget);

    await tester.tap(find.byKey(const Key('post-add-use-proxy')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ManagePage)),
    );
    final addedId = container.read(deviceListProvider).single.id;
    expect(proxy.saved.single.enabled, isTrue);
    expect(proxy.saved.single.deviceIds, {addedId});
    expect(find.byKey(ValueKey('device-proxy-badge-$addedId')), findsOneWidget);
  });

  testWidgets(
    'AppShell：新设备弹出代理抽屉期间不提前挂载 SessionView，选定代理后先切路由再挂载',
    (tester) async {
      final proxy = _ProxyRecorder(
        const ProxySettings(
          enabled: false,
          kind: ProxyKind.socks5,
          host: '127.0.0.1',
          port: 7890,
        ),
      );
      final webViewProxy = _RecordingWebViewProxy();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceListProvider.overrideWith(() => _FakeDeviceList(const [])),
            keepAliveEnabledProvider.overrideWith(_FakeKeepAlive.new),
            proxySettingsProvider.overrideWith(() => proxy),
            webViewProxyProvider.overrideWithValue(webViewProxy),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const AppShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _pasteNewRoom(tester, 'new-room-shell-01');
      // 抽屉打开期间 ManagePage 仍保持可见，SessionView 绝对不能提前挂载发起直连！
      expect(find.text(_l10n.postAddProxyTitle), findsOneWidget);
      expect(find.byType(SessionView, skipOffstage: false), findsNothing);
      expect(webViewProxy.routes.where((r) => r != null), isEmpty);

      // 选择使用代理后，先应用代理路由再进入会话。
      await tester.tap(find.byKey(const Key('post-add-use-proxy')));
      await tester.pumpAndSettle();

      expect(proxy.saved.single.enabled, isTrue);
      expect(webViewProxy.routes.where((r) => r != null), hasLength(1));
      expect(find.byType(SessionView, skipOffstage: false), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
