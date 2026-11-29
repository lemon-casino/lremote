import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/state/proxy_settings.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  test(
    'persists device selection and exact credentials across starts',
    () async {
      final storage = <String, String>{};
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key'] as String;
        if (call.method == 'read') return storage[key];
        if (call.method == 'write') {
          storage[key] = args['value'] as String;
        }
        return null;
      });
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });
      final initial = ProviderContainer();
      addTearDown(initial.dispose);
      expect((await initial.read(proxySettingsProvider.future)).enabled, false);
      await initial
          .read(proxySettingsProvider.notifier)
          .save(
            const ProxySettings(
              enabled: true,
              kind: ProxyKind.socks5,
              host: '[2001:db8::2]',
              port: 1080,
              username: '测试',
              password: ' exact password ',
              deviceIds: {'proxied-device'},
            ),
          );

      final reopened = ProviderContainer();
      addTearDown(reopened.dispose);
      final saved = await reopened.read(proxySettingsProvider.future);
      expect(saved.appliesTo('proxied-device'), true);
      expect(saved.appliesTo('other-device'), false);
      expect(saved.kind, ProxyKind.socks5);
      expect(saved.host, '2001:db8::2');
      expect(saved.port, 1080);
      expect(saved.username, '测试');
      expect(saved.password, ' exact password ');
    },
  );
}
