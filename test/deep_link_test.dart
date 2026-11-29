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
