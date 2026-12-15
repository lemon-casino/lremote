import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/proxy_connectivity.dart';
import 'package:zremote/state/proxy_settings.dart';
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/ui/proxy_settings_page.dart';

class _ProxySettingsRecorder extends ProxySettingsNotifier {
  _ProxySettingsRecorder({this.initial = const ProxySettings()});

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

class _DeviceList extends DeviceListNotifier {
  _DeviceList(this.devices);

  final List<RemoteDevice> devices;

  @override
  List<RemoteDevice> build() => devices;
}

Future<void> _open(
  WidgetTester tester,
  _ProxySettingsRecorder recorder, {
  List<RemoteDevice> devices = const [],
  Future<ProxyConnectivityResult> Function(ProxySettings, Uri)? check,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        proxySettingsProvider.overrideWith(() => recorder),
        deviceListProvider.overrideWith(() => _DeviceList(devices)),
        if (check != null) proxyConnectivityProvider.overrideWithValue(check),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ProxySettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _control(String name) => find.byKey(ValueKey('proxy-settings-$name'));

Future<void> _save(WidgetTester tester) async {
  await tester.tap(_control('save'));
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String field, String value) async {
  final control = _control(field);
  await tester.ensureVisible(control);
  await tester.enterText(control, value);
}

void main() {
  testWidgets('连通性测试使用未保存的配置并分别检查选中的房间', (tester) async {
    final recorder = _ProxySettingsRecorder();
    RemoteDevice device(String id, String label) => RemoteDevice(
      id: id,
      baseUrl: 'https://example.invalid/p/room-$id',
      roomId: 'room-$id',
      capability: 'test-invitation',
      label: label,
      createdAt: DateTime(2026),
    );
    final requests = <(ProxySettings, Uri)>[];
    final first = Completer<ProxyConnectivityResult>();
    final second = Completer<ProxyConnectivityResult>();
    await _open(
      tester,
      recorder,
      devices: [
        device('first', '笔记本'),
        device('second', '工作机'),
        device('third', '未选设备'),
      ],
      check: (draft, worker) {
        requests.add((draft, worker));
        return worker.path.endsWith('first') ? first.future : second.future;
      },
    );
    await _enter(tester, 'host', 'edited-proxy.example');
    await _enter(tester, 'port', '3128');
    for (final id in ['first', 'second']) {
      final checkbox = _control('device-$id');
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    }
    await tester.tap(_control('test'));
    await tester.pump();

    expect(requests.map((request) => request.$2.path), [
      '/p/room-first',
      '/p/room-second',
    ]);
    for (final (draft, worker) in requests) {
      expect(draft.host, 'edited-proxy.example');
      expect(draft.port, 3128);
      expect(draft.enabled, isFalse);
      expect(worker.hasFragment, isFalse);
    }
    expect(tester.widget<FilledButton>(_control('save')).onPressed, isNull);
    expect(find.text('正在测试连通性…'), findsOneWidget);
    expect(recorder.saved, isEmpty);

    first.complete((
      status: ProxyConnectivityStatus.reachable,
      httpStatus: 200,
    ));
    second.complete((
      status: ProxyConnectivityStatus.httpError,
      httpStatus: 403,
    ));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.text('Worker HTTPS 连通性'), findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('笔记本')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('工作机')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('未选设备')),
      findsNothing,
    );
    expect(find.textContaining('HTTPS 可达'), findsOneWidget);
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('test-invitation'), findsNothing);
    expect(recorder.saved, isEmpty);
  });

  testWidgets('未选择设备时提示选择并且不测试或保存', (tester) async {
    final recorder = _ProxySettingsRecorder(
      initial: const ProxySettings(host: 'proxy.example', port: 3128),
    );
    var requests = 0;
    await _open(
      tester,
      recorder,
      check: (_, _) async {
        requests++;
        return (status: ProxyConnectivityStatus.reachable, httpStatus: 200);
      },
    );
    await tester.tap(_control('test'));
    await tester.pumpAndSettle();

    expect(find.text('请选择至少一台要测试的设备。'), findsOneWidget);
    expect(requests, 0);
    expect(recorder.saved, isEmpty);
  });

  testWidgets('停用代理时可保存空地址和端口', (tester) async {
    final recorder = _ProxySettingsRecorder();
    await _open(tester, recorder);
    await _save(tester);

    final saved = recorder.saved.single;
    expect(saved.enabled, isFalse);
    expect(saved.host, isEmpty);
    expect(saved.port, 0);
    expect(find.text('代理设置已保存。'), findsOneWidget);
  });

  testWidgets('启用代理时核对地址、端口与 HTTP 用户名', (tester) async {
    final recorder = _ProxySettingsRecorder();
    await _open(tester, recorder);
    await tester.tap(_control('enabled'));
    await tester.pumpAndSettle();
    await _enter(tester, 'port', '65536');
    await _enter(tester, 'username', 'invalid:name');
    await _save(tester);

    expect(recorder.saved, isEmpty);
    expect(find.text('请输入主机名或 IP 地址。'), findsOneWidget);
    expect(find.text('请输入 1 到 65535 之间的端口。'), findsOneWidget);
    expect(find.text('HTTP 或 HTTPS 用户名不能包含英文冒号。'), findsOneWidget);
  });

  testWidgets('SOCKS5 认证需要两项凭据，保存时保留实际选中的设备', (tester) async {
    final recorder = _ProxySettingsRecorder(
      initial: const ProxySettings(
        enabled: true,
        kind: ProxyKind.socks5,
        host: 'proxy.example',
        port: 1080,
        username: 'auth-user',
      ),
    );
    final device = RemoteDevice(
      id: 'laptop',
      baseUrl: 'https://example.invalid/p/laptop-room',
      roomId: 'laptop-room',
      label: '笔记本',
      createdAt: DateTime(2026),
    );
    await _open(tester, recorder, devices: [device]);
    await _save(tester);
    expect(recorder.saved, isEmpty);
    expect(find.text('填写 SOCKS5 用户名时需同时填写密码。'), findsOneWidget);

    final password = find.descendant(
      of: _control('password'),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(password).obscureText, isTrue);

    await _enter(tester, 'password', ' password with spaces ');
    final controller = tester.widget<TextField>(password).controller!;
    controller.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();
    final edited = controller.value;
    final toggle = _control('password-visibility');
    expect(tester.widget<IconButton>(toggle).tooltip, '显示密码');

    await tester.tap(toggle);
    await tester.pump();
    expect(tester.widget<TextField>(password).obscureText, isFalse);
    expect(controller.value, edited);
    expect(tester.widget<IconButton>(toggle).tooltip, '隐藏密码');

    await tester.tap(toggle);
    await tester.pump();
    expect(tester.widget<TextField>(password).obscureText, isTrue);
    expect(controller.value, edited);

    final selection = _control('device-laptop');
    await tester.ensureVisible(selection);
    await tester.tap(selection);
    await tester.pumpAndSettle();
    await _save(tester);

    final saved = recorder.saved.single;
    expect(saved.kind, ProxyKind.socks5);
    expect(saved.host, 'proxy.example');
    expect(saved.port, 1080);
    expect(saved.username, 'auth-user');
    expect(saved.password, ' password with spaces ');
    expect(saved.deviceIds, {'laptop'});
  });

  testWidgets('主机格式校验、协议切换刷新与空设备提示生效', (tester) async {
    final recorder = _ProxySettingsRecorder();
    final device = RemoteDevice(
      id: 'desk',
      baseUrl: 'https://example.invalid/p/desk-room',
      roomId: 'desk-room',
      label: '工作站',
      createdAt: DateTime(2026),
    );
    await _open(tester, recorder, devices: [device]);
    await tester.tap(_control('enabled'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('proxy-settings-no-device-hint')),
      findsOneWidget,
    );

    await _enter(tester, 'host', 'http://proxy.example');
    await _enter(tester, 'port', '7890');
    await _save(tester);
    expect(recorder.saved, isEmpty);
    expect(find.textContaining('勿包含 http://'), findsOneWidget);

    // 切换协议到 SOCKS5 后，仅填用户名应立刻触发 SOCKS5 密码校验。
    await tester.ensureVisible(_control('kind'));
    await tester.tap(_control('kind'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SOCKS5').last);
    await tester.pumpAndSettle();
    await _enter(tester, 'host', '127.0.0.1');
    await _enter(tester, 'username', 'user');
    await _save(tester);
    expect(recorder.saved, isEmpty);
    expect(find.text('填写 SOCKS5 用户名时需同时填写密码。'), findsOneWidget);
  });

  testWidgets('预选设备入口自动启用并保存后自动返回', (tester) async {
    final recorder = _ProxySettingsRecorder();
    final device = RemoteDevice(
      id: 'fresh-dev',
      baseUrl: 'https://example.invalid/p/fresh-room',
      roomId: 'fresh-room',
      label: '新电脑',
      createdAt: DateTime(2026),
    );
    bool? poppedResult;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          proxySettingsProvider.overrideWith(() => recorder),
          deviceListProvider.overrideWith(() => _DeviceList([device])),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                poppedResult = await Navigator.of(context).push<bool>(
                  MaterialPageRoute<bool>(
                    builder: (_) => const ProxySettingsPage(
                      preselectDeviceId: 'fresh-dev',
                      enableForPreselected: true,
                      popOnSave: true,
                    ),
                  ),
                );
              },
              child: const Text('打开代理'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开代理'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('proxy-settings-no-device-hint')),
      findsNothing,
    );
    await _enter(tester, 'host', '127.0.0.1');
    await _enter(tester, 'port', '7890');
    await _save(tester);

    expect(poppedResult, isTrue);
    expect(recorder.saved.single.enabled, isTrue);
    expect(recorder.saved.single.deviceIds, {'fresh-dev'});
    expect(find.text('打开代理'), findsOneWidget);
  });
}
