import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/state/keepalive.dart';
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/ui/manage_page.dart';
import 'package:zremote/ui/tactile_button.dart';

class _FakeDeviceListNotifier extends DeviceListNotifier {
  _FakeDeviceListNotifier(this.initial);

  final List<RemoteDevice> initial;

  @override
  List<RemoteDevice> build() => initial;
}

class _FakeKeepAliveNotifier extends KeepAliveEnabledNotifier {
  @override
  bool build() => false;
}

RemoteDevice _device(String room) => RemoteDevice(
  id: 'id-$room',
  baseUrl: 'https://relay.example/p/$room',
  roomId: room,
  label: '设备$room',
  createdAt: DateTime(2026, 1, 1),
);

Future<void> _pumpManage(WidgetTester tester, List<RemoteDevice> devices) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceListProvider.overrideWith(() => _FakeDeviceListNotifier(devices)),
        keepAliveEnabledProvider.overrideWith(() => _FakeKeepAliveNotifier()),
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

final _l10n = lookupAppLocalizations(const Locale('zh'));

Future<void> _openPaste(WidgetTester tester) async {
  await tester.tap(find.byTooltip(_l10n.importScanLabel));
  await tester.pumpAndSettle();
  await tester.tap(find.text(_l10n.importPasteTooltip));
  await tester.pumpAndSettle();
}

Future<void> _submitPaste(WidgetTester tester) async {
  await tester.tap(find.text(_l10n.importButton));
  await tester.pumpAndSettle();
}

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(storage, (_) async => null);
  });

  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  testWidgets('LLink 空设备页只显示配对入口', (tester) async {
    await _pumpManage(tester, []);
    await tester.pumpAndSettle();

    final title = tester.widget<Text>(
      find.byKey(const Key('manage-brand-title')),
    );
    expect(title.data, 'LLink');
    expect(
      find.widgetWithText(TactileButton, _l10n.importScanLabel),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(TactileButton, _l10n.importPasteTooltip),
      findsOneWidget,
    );
    for (final label in ['登录账号', '账号库', '活动自动领取']) {
      expect(find.textContaining(label), findsNothing);
    }
  });

  testWidgets('旧版和无效链接显示导入失败', (tester) async {
    await _pumpManage(tester, [_device('testdup831')]);
    await tester.pumpAndSettle();

    await _openPaste(tester);
    await tester.enterText(
      find.byType(TextField),
      'https://zcode.example/remote/v4?sid=old-sid&hash=old-hash',
    );
    await tester.pump();
    expect(find.text(_l10n.pasteValidFormat), findsNothing);
    await _submitPaste(tester);
    expect(find.text(_l10n.importFailed), findsOneWidget);
  });

  testWidgets('同房间的新邀请刷新待配对凭据并保留名称', (tester) async {
    final saved = _device('testdup831');
    await _pumpManage(tester, [saved]);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ManagePage)),
    );

    await _openPaste(tester);
    await tester.enterText(
      find.byType(TextField),
      '${saved.baseUrl}#c=fresh-capability',
    );
    await tester.pump();
    await _submitPaste(tester);

    final updated = container.read(deviceListProvider).single;
    expect(updated.id, saved.id);
    expect(updated.label, saved.label);
    expect(updated.capability, 'fresh-capability');
    expect(find.text(_l10n.importDuplicate(saved.label)), findsOneWidget);
  });

  testWidgets('粘贴弹窗的字数和清空控制随输入更新', (tester) async {
    await _pumpManage(tester, [_device('testcnt831')]);
    await tester.pumpAndSettle();

    await _openPaste(tester);
    expect(find.text(_l10n.pasteCharCount(0, 512)), findsOneWidget);
    final clearInField = find.descendant(
      of: find.byType(TextField),
      matching: find.byIcon(Icons.close_rounded),
    );
    expect(clearInField, findsNothing);

    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pump();
    expect(find.text(_l10n.pasteCharCount(3, 512)), findsOneWidget);
    expect(clearInField, findsOneWidget);
    await tester.tap(clearInField);
    await tester.pump();
    expect(find.text(_l10n.pasteCharCount(0, 512)), findsOneWidget);
  });

  testWidgets('从剪贴板填入应用深链并保存新房间', (tester) async {
    final url = Uri(
      scheme: 'zrsong',
      host: 'import',
      queryParameters: {
        'url': 'https://relay.example/p/clipboard-room#c=clipboard-capability',
      },
    ).toString();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': url};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await _pumpManage(tester, [_device('old-device')]);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ManagePage)),
    );
    await _openPaste(tester);

    await tester.tap(find.text(_l10n.smartClipDetected));
    await tester.pump();
    expect(find.text(url), findsOneWidget);
    expect(find.text(_l10n.pasteValidFormat), findsOneWidget);
    expect(find.text(_l10n.smartClipDetected), findsNothing);
    await _submitPaste(tester);

    final saved = container.read(deviceListProvider).last;
    expect(saved.roomId, 'clipboard-room');
    expect(saved.baseUrl, 'https://relay.example/p/clipboard-room');
    expect(saved.capability, 'clipboard-capability');
    expect(find.text(_l10n.roomIdShort(saved.roomIdSuffix)), findsOneWidget);
  });

  testWidgets('复制房间地址省略待配对凭据', (tester) async {
    final saved = RemoteDevice(
      id: 'desk',
      baseUrl: 'https://relay.example/p/desktop-room',
      roomId: 'desktop-room',
      capability: 'pending-capability',
      label: '办公电脑',
      createdAt: DateTime(2026),
    );
    String? clipboard;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await _pumpManage(tester, [saved]);
    await tester.pumpAndSettle();
    await tester.longPress(find.text(saved.label));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('device-quick-menu-copy')));
    await tester.pumpAndSettle();

    expect(clipboard, saved.baseUrl);
  });
}
