import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/services/device_import.dart';
import 'package:zremote/services/link_builder.dart';

void main() {
  test('deduplicates a room independently of its new invitation', () {
    final original = LinkBuilder.parse(
      'https://worker.example/p/room_1234#c=abcdefgh',
    )!;
    final duplicate = LinkBuilder.parse(
      'https://worker.example:443/p/room_1234/#c=ijklmnop',
    )!;
    expect(findDuplicateRoom([original], duplicate), same(original));
    expect(findDuplicateRoomExcept([original], duplicate, original.id), isNull);

    for (final url in [
      'https://other.example/p/room_1234#c=abcdefgh',
      'https://worker.example:8443/p/room_1234#c=abcdefgh',
      'https://worker.example/p/room_5678#c=abcdefgh',
    ]) {
      expect(findDuplicateRoom([original], LinkBuilder.parse(url)!), isNull);
    }
  });
}
