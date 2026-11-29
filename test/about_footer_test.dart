import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/ui/about_page.dart';
import 'package:zremote/ui/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const keepaliveChannel = MethodChannel('zremote/keepalive');
  const packageInfoChannel = MethodChannel(
    'dev.fluttercommunity.plus/package_info',
  );
  const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');

  testWidgets('页尾点 GitHub 地址外开仓库；通道抛错被吞不崩', (tester) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(keepaliveChannel, (call) async => false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          packageInfoChannel,
          (call) async => {
            'appName': 'LLink',
            'packageName': 'cn.song.zremote',
            'version': '1.4.0',
            'buildNumber': '7',
            'buildSignature': '',
          },
        );
    addTearDown(() {
      for (final channel in [
        keepaliveChannel,
        packageInfoChannel,
        urlLauncherChannel,
      ]) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      }
    });

    tester.view.physicalSize = const Size(760, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final launches = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlLauncherChannel, (call) async {
          launches.add(call);
          return true;
        });

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('github.com/pjpv/zremote'), findsNothing);
    final repoLink = find.textContaining('github.com/lemon-casino/lremote');
    await tester.tap(repoLink);
    await tester.pump();

    expect(launches, hasLength(1));
    expect(launches.single.method, 'launch');
    expect(
      launches.single.arguments['url'],
      'https://github.com/lemon-casino/lremote',
    );
    expect(launches.single.arguments['useWebView'], isFalse);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          urlLauncherChannel,
          (call) async => throw PlatformException(code: 'no_activity'),
        );
    await tester.tap(repoLink);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(repoLink, findsOneWidget);
  });

  testWidgets('关于页的源码与问题链接都打开本仓库', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final urls = <String>[];
    messenger.setMockMethodCallHandler(urlLauncherChannel, (call) async {
      urls.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(urlLauncherChannel, null),
    );

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AboutPage(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('about-github-link')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('about-issues-link')));
    await tester.pumpAndSettle();

    expect(urls, [
      'https://github.com/lemon-casino/lremote',
      'https://github.com/lemon-casino/lremote/issues',
    ]);
  });
}
