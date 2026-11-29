import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/link_builder.dart';

void main() {
  const direct = 'https://worker.example:8443/p/room_1234#c=abcdefgh';
  String wrap(String link) => Uri(
    scheme: 'zrsong',
    host: 'import',
    queryParameters: {'url': link},
  ).toString();

  test('direct and wrapped invitations produce the same device', () {
    final now = DateTime(2026);
    final plain = LinkBuilder.parse(direct, id: 'local', now: now)!;
    final wrapped = LinkBuilder.parse(wrap(direct), id: 'local', now: now)!;
    expect(wrapped.toJson(), plain.toJson());
    expect(LinkBuilder.buildUrl(wrapped).toString(), direct);
  });

  test('rejects invalid and ambiguous app-link wrappers', () {
    final wrapped = wrap(direct);
    for (final input in [
      wrapped.replaceFirst('://import', '://other'),
      wrapped.replaceFirst('://import', '://@import'),
      wrapped.replaceFirst('://import', '://user@import'),
      wrapped.replaceFirst('://import', '://import/'),
      wrapped.replaceFirst('://import', '://import:1'),
      '$wrapped&url=${Uri.encodeQueryComponent(direct)}',
      '$wrapped#extra',
      wrap('javascript:alert(1)'),
      wrap('http://worker.example/p/room_1234#c=abcdefgh'),
      wrap('https://worker.example/p/room_1234'),
      wrap('https://official.example/remote?sid=abc&hash=def'),
      wrap(wrapped),
    ]) {
      expect(LinkBuilder.parse(input), isNull, reason: input);
    }
  });

  test('keeps a pairing token only in the invitation fragment', () {
    final device = LinkBuilder.parse(
      '  https://Worker.Example:443/p/room_1234/#c=%61bcdefgh_123&v=1  ',
      id: 'local',
      now: DateTime(2026),
    )!;

    expect(device.id, 'local');
    expect(device.baseUrl, 'https://worker.example/p/room_1234');
    expect(device.roomId, 'room_1234');
    expect(device.capability, 'abcdefgh_123');
    expect(device.createdAt, DateTime(2026));
    final invitation = LinkBuilder.buildUrl(device);
    expect(invitation.fragment, 'c=abcdefgh_123');
    expect(invitation.hasQuery, isFalse);

    final paired = device.copyWith(clearCapability: true);
    expect(LinkBuilder.buildUrl(paired).hasFragment, isFalse);
    expect(paired.toJson().containsKey('capability'), isFalse);
  });

  test('preserves a custom Worker port and recovers the secure record', () {
    final device = LinkBuilder.parse(
      'https://worker.example:8443/p/room_1234#c=abcdefgh_123',
    )!.copyWith(label: 'Build machine', pinned: true);
    final restored = RemoteDevice.fromJson(device.toJson());

    expect(restored.toJson(), device.toJson());
    expect(LinkBuilder.buildUrl(restored).port, 8443);
  });

  test('rejects legacy links and malformed or ambiguous invitations', () {
    for (final input in [
      'https://official.example/remote/v4?sid=device&app_version=5',
      'http://worker.example/p/room_1234#c=abcdefgh',
      'https://user@worker.example/p/room_1234#c=abcdefgh',
      'https://@worker.example/p/room_1234#c=abcdefgh',
      'https://worker.example/p/short#c=abcdefgh',
      'https://worker.example/p/room_1234/extra#c=abcdefgh',
      'https://worker.example/p/room_1234?c=abcdefgh',
      'https://worker.example/p/room_1234?',
      'https://worker.example/p/room_1234',
      'https://worker.example/p/room_1234#c=abc',
      'https://worker.example/p/room_1234#c=abcdefgh&%63=ijklmnop',
      'https://worker.example/p/room_1234#c=%FFabcdefgh',
    ]) {
      expect(LinkBuilder.parse(input), isNull, reason: input);
    }
  });
}
