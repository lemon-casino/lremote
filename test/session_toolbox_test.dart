import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/state/session_pool.dart';
import 'package:zremote/state/session_status.dart';
import 'package:zremote/ui/session_view.dart';

class _SavedDevices extends DeviceListNotifier {
  _SavedDevices(this.device);

  final RemoteDevice device;
  String? replacedId;
  RemoteDevice? invitation;

  @override
  List<RemoteDevice> build() => [device];

  @override
  Future<void> replaceLink(String id, RemoteDevice parsed) async {
    replacedId = id;
    invitation = parsed;
  }
}

void main() {
  testWidgets('session toolbox still shows local diagnostics before pairing', (
    tester,
  ) async {
    const packageInfo = MethodChannel('dev.fluttercommunity.plus/package_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      packageInfo,
      (_) async => {
        'appName': 'LLink',
        'packageName': 'cn.song.zremote',
        'version': '3.0.0',
        'buildNumber': '20',
        'buildSignature': '',
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(packageInfo, null));
    final device = RemoteDevice(
      id: 'stored-device',
      baseUrl: 'https://relay.example:8443/p/exampleRoom',
      roomId: 'exampleRoom',
      capability: 'test-secret-invitation',
      label: 'LCode',
      createdAt: DateTime.utc(2026, 11, 29),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          deviceListProvider.overrideWith(() => _SavedDevices(device)),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SessionView(device: device),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.tap(find.byKey(const Key('session-toolbox')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.workerToolboxTitle), findsOneWidget);
    expect(find.text(l10n.workerToolProxy), findsOneWidget);
    expect(find.text('福利中心'), findsNothing);
    expect(find.text('权益中心'), findsNothing);
    expect(find.text('额度中心'), findsNothing);

    await tester.tap(find.text(l10n.workerToolDiagnostics));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(l10n.diagnosticsRouteDirect), findsOneWidget);
    expect(find.text(l10n.roomIdShort(device.roomIdSuffix)), findsOneWidget);
    expect(find.text('https://relay.example:8443'), findsOneWidget);
    expect(
      find.text('LLink ${l10n.aboutVersionValue('3.0.0', '20')}'),
      findsOneWidget,
    );
    expect(find.textContaining('test-secret-invitation'), findsNothing);

    final diagnostics = find.byType(AlertDialog);
    await tester.tap(
      find.descendant(of: diagnostics, matching: find.text(l10n.menuRename)),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.renameDialogTitle), findsOneWidget);
  });

  testWidgets('session can replace its room before an offline state is known', (
    tester,
  ) async {
    final device = RemoteDevice(
      id: 'saved-device',
      baseUrl: 'https://relay.example/p/original-room',
      roomId: 'original-room',
      label: 'Desktop',
      createdAt: DateTime.utc(2026, 11, 29),
    );
    final devices = _SavedDevices(device);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [deviceListProvider.overrideWith(() => devices)],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SessionView(device: device),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(SessionView));
    final container = ProviderScope.containerOf(context, listen: false);
    final l10n = lookupAppLocalizations(const Locale('en'));
    final replaceButton = find.byKey(const Key('session-replace-link'));
    expect(container.read(sessionStatusProvider)[device.id], isNull);
    expect(replaceButton, findsOneWidget);
    container
        .read(sessionStatusProvider.notifier)
        .report(device.id, SessionStatus.loading);
    await tester.pumpAndSettle();

    await tester.tap(replaceButton);
    await tester.pumpAndSettle();
    expect(find.text(l10n.replaceScan), findsOneWidget);
    await tester.tap(find.text(l10n.replacePaste));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(EditableText),
      'https://new-relay.example/p/replaced-room#c=new-pairing-token',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.commonSave));
    await tester.pumpAndSettle();

    expect(devices.replacedId, device.id);
    expect(
      devices.invitation?.baseUrl,
      'https://new-relay.example/p/replaced-room',
    );
    expect(devices.invitation?.capability, 'new-pairing-token');
  });
}
