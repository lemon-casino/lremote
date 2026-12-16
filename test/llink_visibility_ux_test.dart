import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/models/device_label.dart';
import 'package:zremote/services/proxy_connectivity.dart';
import 'package:zremote/services/room_presence_probe.dart';
import 'package:zremote/services/worker_webview.dart';
import 'package:zremote/state/app_lifecycle.dart';
import 'package:zremote/state/keepalive.dart';
import 'package:zremote/state/proxy_settings.dart';
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/state/session_status.dart';
import 'package:zremote/ui/manage_page.dart';
import 'package:zremote/ui/proxy_settings_page.dart';
import 'package:zremote/ui/session_view.dart';
import 'package:zremote/ui/settings_page.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _StubDevices extends DeviceListNotifier {
  _StubDevices(this.initial);

  final List<RemoteDevice> initial;

  @override
  List<RemoteDevice> build() => initial;
}

class _StubKeepAliveSwitch extends KeepAliveEnabledNotifier {
  _StubKeepAliveSwitch([bool initial = false]) : super(initial: initial);

  @override
  bool build() => initial;
}

class _ProxyRecorder extends ProxySettingsNotifier {
  final saved = <ProxySettings>[];

  @override
  Future<ProxySettings> build() async => const ProxySettings();

  @override
  Future<void> save(ProxySettings settings) async {
    saved.add(settings);
    state = AsyncData(settings);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const storageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const keepaliveChannel = MethodChannel('zremote/keepalive');
  const appChannel = MethodChannel('zremote/app');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      storageChannel,
      (_) async => null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keepaliveChannel,
      (_) async => false,
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      storageChannel,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keepaliveChannel,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(appChannel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  group('RemoteDevice 元数据与双标题显示', () {
    test('保留备注名同时暴露不同的桌面主机名，兼容旧版 JSON 反序列化', () {
      final legacy = RemoteDevice.fromJson({
        'id': 'd1',
        'baseUrl': 'https://code.lemon.vin/p/room_12345678',
        'roomId': 'room_12345678',
        'capability': 'cap_pending_123',
        'label': '办公室主力机',
        'desktopName': 'WORK-PC',
        'createdAt': '2026-12-15T10:00:00.000Z',
      });
      expect(legacy.authState, DeviceAuthState.pending);
      expect(legacy.lastConnectedAt, isNull);
      expect(legacy.displayName(null), '办公室主力机');
      expect(legacy.secondaryDesktopName, 'WORK-PC');

      final connectedAt = DateTime.utc(2026, 12, 16, 8, 30);
      final authorized = legacy.copyWith(
        clearCapability: true,
        lastConnectedAt: connectedAt,
      );
      expect(authorized.authState, DeviceAuthState.authorized);
      expect(authorized.capability, isNull);

      final roundTrip = RemoteDevice.fromJson(authorized.toJson());
      expect(roundTrip.authState, DeviceAuthState.authorized);
      expect(roundTrip.lastConnectedAt, connectedAt);

      final sameName = authorized.copyWith(label: 'WORK-PC');
      expect(sameName.secondaryDesktopName, isNull);
    });
  });

  group('ProxySettings.tryParseUri 解析与反例校验', () {
    test('支持 socks5/http/https 认证链接、IPv6 与裸 host:port，拒绝脏输入', () {
      final socks = ProxySettings.tryParseUri(
        '  socks5://user%40a:pa%3Ass@127.0.0.1:7890  ',
        deviceIds: const {'d1'},
      );
      expect(socks, isNotNull);
      expect(socks!.kind, ProxyKind.socks5);
      expect(socks.host, '127.0.0.1');
      expect(socks.port, 7890);
      expect(socks.username, 'user@a');
      expect(socks.password, 'pa:ss');
      expect(socks.deviceIds, {'d1'});

      final socks5h = ProxySettings.tryParseUri('socks5h://[::1]:10808');
      expect(socks5h, isNotNull);
      expect(socks5h!.kind, ProxyKind.socks5);
      expect(socks5h.host, '::1');
      expect(socks5h.port, 10808);

      final bare = ProxySettings.tryParseUri(
        '192.168.1.2:2080',
        defaultKind: ProxyKind.socks5,
      );
      expect(bare, isNotNull);
      expect(bare!.kind, ProxyKind.socks5);
      expect(bare.host, '192.168.1.2');
      expect(bare.port, 2080);

      for (final invalid in [
        '',
        'ftp://127.0.0.1:21',
        'http://127.0.0.1',
        'http://127.0.0.1:99999',
        'http://127.0.0.1:7890/extra',
        'http://127.0.0.1:7890?a=1',
        'socks5://onlyuser@127.0.0.1:1080',
      ]) {
        expect(
          ProxySettings.tryParseUri(invalid),
          isNull,
          reason: 'Should reject invalid URI: $invalid',
        );
      }
    });
  });

  group('probeRoomPresence 零机密批量房间在线探测', () {
    test('按同源合并并去重 roomId 请求 /api/room-status，不携带 capability', () async {
      final receivedBodies = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.method, 'POST');
        expect(request.uri.path, '/api/room-status');
        final raw = await utf8.decoder.bind(request).join();
        receivedBodies.add(jsonDecode(raw) as Map<String, dynamic>);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'ok': true,
            'rooms': {
              'room_online_01': {'online': true},
              'room_offline_02': {'online': false},
            },
          }),
        );
        await request.response.close();
      });

      final origin = 'http://127.0.0.1:${server.port}';
      final d1 = RemoteDevice(
        id: 'dev-1',
        baseUrl: '$origin/p/room_online_01',
        roomId: 'room_online_01',
        capability: 'secret_cap_must_not_leak',
        label: 'A',
        createdAt: DateTime(2026),
      );
      final d2 = RemoteDevice(
        id: 'dev-2',
        baseUrl: '$origin/p/room_offline_02',
        roomId: 'room_offline_02',
        label: 'B',
        createdAt: DateTime(2026),
      );

      final result = await HttpOverrides.runWithHttpOverrides(
        () => probeRoomPresence([d1, d2], null, allowHttpForTesting: true),
        _RealHttpOverrides(),
      );
      expect(result, {'dev-1': true, 'dev-2': false});
      expect(receivedBodies, hasLength(1));
      expect(receivedBodies.single['roomIds'], [
        'room_online_01',
        'room_offline_02',
      ]);
      expect(jsonEncode(receivedBodies), isNot(contains('secret_cap')));
    });
  });

  group('ManagePage 首页房间探测、卡片富信息与剪贴板智能提示', () {
    testWidgets('展示探测在线态、备注+主机双标题、待审批徽标与剪贴板胶囊', (tester) async {
      const clipUrl = 'https://code.lemon.vin/p/room_newclip99#c=cap_newclip99';
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return {'text': clipUrl};
          }
          return null;
        },
      );

      final devOnline = RemoteDevice(
        id: 'dev-live',
        baseUrl: 'https://code.lemon.vin/p/room_live_1111',
        roomId: 'room_live_1111',
        label: '主力开发机',
        desktopName: 'LEMON-WORKSTATION',
        createdAt: DateTime(2026, 12, 1),
        lastConnectedAt: DateTime.now().subtract(const Duration(minutes: 5)),
        authState: DeviceAuthState.authorized,
      );
      final devProbed = RemoteDevice(
        id: 'dev-probed',
        baseUrl: 'https://code.lemon.vin/p/room_probed_22',
        roomId: 'room_probed_22',
        label: '家里电脑',
        createdAt: DateTime(2026, 12, 2),
        authState: DeviceAuthState.revoked,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceListProvider.overrideWith(
              () => _StubDevices([devOnline, devProbed]),
            ),
            keepAliveEnabledProvider.overrideWith(() => _StubKeepAliveSwitch()),
            roomPresenceProbeFnProvider.overrideWithValue(
              (devices, _) async => {'dev-probed': true},
            ),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ManagePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ManagePage)),
      );
      container
          .read(sessionStatusProvider.notifier)
          .report('dev-live', SessionStatus.online);
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            'dev-live',
            const WorkspaceTelemetry(
              workspaceName: 'zcode-full',
              gitBranch: 'L-GO',
              agentState: 'waiting_approval',
              runningTasks: 1,
              pendingApprovals: 2,
              rttMs: 64,
            ),
          );
      await tester.pumpAndSettle();

      // 首页剪贴板智能提示出现并支持关闭且不重复打扰
      expect(find.byKey(const Key('home-smart-clip-banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home-smart-clip-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-smart-clip-banner')), findsNothing);

      // 双标题（备注 + 桌面主机名）、待审批徽标、RTT、工作区与分支、探测桌面在线、需重配状态齐全
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('LEMON-WORKSTATION'), findsOneWidget);
      expect(find.text('2 项待审批'), findsOneWidget);
      expect(find.text('64ms'), findsOneWidget);
      expect(find.text('zcode-full · L-GO'), findsOneWidget);
      expect(find.text('桌面在线'), findsOneWidget);
      expect(find.textContaining('需重配'), findsOneWidget);
    });
  });

  group('ProxySettingsPage 端口预设、剪贴板解析与双路测速对比', () {
    testWidgets('一键套用预设、粘贴代理 URI 并对比直连与代理延迟', (tester) async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return {'text': 'socks5://alice:secret@127.0.0.1:10808'};
          }
          return null;
        },
      );

      final recorder = _ProxyRecorder();
      final device = RemoteDevice(
        id: 'dev-speed',
        baseUrl: 'https://code.lemon.vin/p/room_speed_01',
        roomId: 'room_speed_01',
        label: '测速主机',
        createdAt: DateTime(2026),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            proxySettingsProvider.overrideWith(() => recorder),
            deviceListProvider.overrideWith(() => _StubDevices([device])),
            proxyConnectivityProvider.overrideWithValue(
              (_, _) async =>
                  (status: ProxyConnectivityStatus.reachable, httpStatus: null),
            ),
            proxyDirectConnectivityProvider.overrideWithValue(
              (_) async => (
                result: (
                  status: ProxyConnectivityStatus.timedOut,
                  httpStatus: null,
                ),
                elapsedMs: null,
              ),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ProxySettingsPage(preselectDeviceId: 'dev-speed'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 点击 Clash SOCKS5 :7890 预设
      await tester.tap(find.byKey(const Key('proxy-preset-clash-socks')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('proxy-settings-host')))
            .controller!
            .text,
        '127.0.0.1',
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('proxy-settings-port')))
            .controller!
            .text,
        '7890',
      );

      // 点击从剪贴板解析代理链接
      await tester.tap(find.byKey(const Key('proxy-settings-paste-uri')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('proxy-settings-port')))
            .controller!
            .text,
        '10808',
      );
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('proxy-settings-username')),
            )
            .controller!
            .text,
        'alice',
      );

      // 测试连通性：展示直连超时 vs 代理可达延迟对比
      await tester.tap(find.byKey(const Key('proxy-settings-test')));
      await tester.pumpAndSettle();
      expect(find.textContaining('直连：连接超时'), findsOneWidget);
      expect(find.textContaining('代理：可达'), findsOneWidget);
    });
  });

  group('SessionView 顶栏 RTT/审批徽标、快速切换、沉浸全屏与 KeepAlive 提醒', () {
    testWidgets('会话顶栏实时展示延迟与待审批、快速切换设备与沉浸全屏切换', (tester) async {
      final d1 = RemoteDevice(
        id: 's1',
        baseUrl: 'https://code.lemon.vin/p/room_sess_001',
        roomId: 'room_sess_001',
        label: '工位台式机',
        createdAt: DateTime(2026),
      );
      final d2 = RemoteDevice(
        id: 's2',
        baseUrl: 'https://code.lemon.vin/p/room_sess_002',
        roomId: 'room_sess_002',
        label: 'MacBook',
        createdAt: DateTime(2026),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceListProvider.overrideWith(() => _StubDevices([d1, d2])),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SessionView(device: d1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SessionView)),
      );
      container
          .read(sessionStatusProvider.notifier)
          .report('s1', SessionStatus.online);
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            's1',
            const WorkspaceTelemetry(
              workspaceName: 'lremote',
              gitBranch: 'main',
              agentState: 'waiting_approval',
              runningTasks: 1,
              pendingApprovals: 3,
              rttMs: 72,
            ),
          );
      await tester.pumpAndSettle();

      expect(find.textContaining('直连 72ms · lremote'), findsOneWidget);
      expect(find.byKey(const Key('session-approval-pill')), findsOneWidget);
      expect(find.text('3 项待审批'), findsOneWidget);

      // 打开快速设备切换抽屉并切换到第二台设备
      await tester.tap(find.byKey(const Key('session-title-switcher')));
      await tester.pumpAndSettle();
      expect(find.text('切换设备'), findsOneWidget);
      expect(find.byKey(const Key('quick-switch-device-s2')), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick-switch-device-s2')));
      await tester.pumpAndSettle();
      expect(container.read(activeTabProvider), 1);

      // 进入沉浸全屏，隐藏 AppBar 并显示带待审批数的退出胶囊
      await tester.tap(find.byKey(const Key('session-fullscreen-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(find.byKey(const Key('session-fullscreen-exit')), findsOneWidget);
      await tester.tap(find.byKey(const Key('session-fullscreen-exit')));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
    });

    test('后台保活通知随工作区状态更新，并在后台新增待审批或任务完成时发提醒', () async {
      final calls = <(String, Map<Object?, Object?>?)>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        keepaliveChannel,
        (call) async {
          calls.add((call.method, call.arguments as Map<Object?, Object?>?));
          return null;
        },
      );

      final dev = RemoteDevice(
        id: 'ka-1',
        baseUrl: 'https://code.lemon.vin/p/room_ka_0001',
        roomId: 'room_ka_0001',
        label: '主力机',
        createdAt: DateTime(2026),
      );
      final container = ProviderContainer(
        overrides: [
          keepAliveEnabledProvider.overrideWith(
            () => _StubKeepAliveSwitch(true),
          ),
          deviceListProvider.overrideWith(() => _StubDevices([dev])),
        ],
      );
      addTearDown(container.dispose);

      container.read(keepAliveControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      calls.clear();

      container
          .read(appLifecycleProvider.notifier)
          .set(AppLifecycleState.paused);
      container
          .read(sessionStatusProvider.notifier)
          .report('ka-1', SessionStatus.online);
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            'ka-1',
            const WorkspaceTelemetry(
              workspaceName: 'zcode-full',
              agentState: 'running',
              runningTasks: 1,
              pendingApprovals: 0,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        calls.any(
          (c) =>
              c.$1 == 'updateNotification' &&
              (c.$2?['title'] as String).contains('主力机') &&
              (c.$2?['body'] as String).contains('zcode-full'),
        ),
        isTrue,
      );

      // 后台出现待审批 0 -> 1：触发 notifyAlert
      calls.clear();
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            'ka-1',
            const WorkspaceTelemetry(
              workspaceName: 'zcode-full',
              agentState: 'waiting_approval',
              runningTasks: 1,
              pendingApprovals: 1,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        calls.any(
          (c) =>
              c.$1 == 'notifyAlert' &&
              (c.$2?['title'] as String).contains('等待审批确认'),
        ),
        isTrue,
      );

      // 审批通过后从 running -> idle：触发任务完成提醒
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            'ka-1',
            const WorkspaceTelemetry(
              workspaceName: 'zcode-full',
              agentState: 'running',
              runningTasks: 1,
              pendingApprovals: 0,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      calls.clear();
      container
          .read(sessionTelemetryProvider.notifier)
          .report(
            'ka-1',
            const WorkspaceTelemetry(
              workspaceName: 'zcode-full',
              agentState: 'idle',
              runningTasks: 0,
              pendingApprovals: 0,
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        calls.any(
          (c) =>
              c.$1 == 'notifyAlert' &&
              (c.$2?['title'] as String).contains('任务执行完成'),
        ),
        isTrue,
      );
    });

    testWidgets('设置页可自定义本机显示名称并注入到 WorkerWebView 脚本', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tile = find.byKey(const Key('settings-client-device-name-tile'));
      await tester.scrollUntilVisible(
        tile,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('settings-client-device-name-input')),
        'Lemon 的小米 15',
      );
      await tester.tap(
        find.byKey(const Key('settings-client-device-name-save')),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SettingsPage)),
      );
      expect(container.read(clientDeviceNameProvider), 'Lemon 的小米 15');

      final room = WorkerWebView.forDevice(
        RemoteDevice(
          id: 'c1',
          baseUrl: 'https://code.lemon.vin/p/room_name_01',
          roomId: 'room_name_01',
          capability: 'cap_name_01',
          label: '',
          createdAt: DateTime(2026),
        ),
        clientDeviceName: container.read(clientDeviceNameProvider),
      );
      expect(room, isNotNull);
      expect(room!.storageScript, contains('Lemon 的小米 15'));
    });

    testWidgets('扫码页相册按钮调用原生 zremote/app pickImage 通道', (tester) async {
      var pickImageCalled = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(appChannel, (
        call,
      ) async {
        if (call.method == 'pickImage') {
          pickImageCalled += 1;
          return null;
        }
        return null;
      });

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ScannerPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('scanner-pick-album')));
      await tester.pumpAndSettle();
      expect(pickImageCalled, 1);
    });
  });
}
