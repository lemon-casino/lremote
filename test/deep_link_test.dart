import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/services/deep_link.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const direct = 'https://worker.example:8443/p/room_1234#c=abcdefgh';
  final wrapped = Uri(
    scheme: 'zrsong',
    host: 'import',
    queryParameters: {'url': direct},
  ).toString();

  test('extracts the LCode invitation with its original fragment', () {
    expect(extractRemoteLink('  $direct  '), direct);
    expect(extractRemoteLink(wrapped), direct);
  });

  test('rejects wrapper ambiguities and invalid payloads', () {
    expect(extractRemoteLink(wrapped.replaceFirst('import', 'other')), isNull);
    expect(
      extractRemoteLink('$wrapped&url=${Uri.encodeQueryComponent(direct)}'),
      isNull,
    );
    expect(
      extractRemoteLink('zrsong://import?url=javascript%3Aalert%281%29'),
      isNull,
    );
    expect(
      extractRemoteLink('https://official.example/remote?sid=abc&hash=def'),
      isNull,
    );
  });

  test('reads the platform cold-start invitation', () async {
    const channel = MethodChannel('zremote/deeplink');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'initial' ? wrapped : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await DeepLinkService.initialLink(), wrapped);
  });
}
