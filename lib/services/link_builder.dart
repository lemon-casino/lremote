import 'package:uuid/uuid.dart';

import '../models/device.dart';

class LinkBuilder {
  static final _roomPath = RegExp(r'^/p/([A-Za-z0-9_-]{8,64})/*$');
  static final _token = RegExp(r'^[A-Za-z0-9_-]{8,128}$');

  static RemoteDevice? parse(String input, {String? id, DateTime? now}) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        RegExp(
          r'^https://[^/?#]*@',
          caseSensitive: false,
        ).hasMatch(input.trim()) ||
        uri.hasQuery) {
      return null;
    }

    final roomId = _roomPath.firstMatch(uri.path)?.group(1);
    if (roomId == null) return null;

    final String? capability;
    try {
      final values = Uri.splitQueryString(uri.fragment);
      capability = values['c']?.trim();
      final tokenFields = uri.fragment
          .split('&')
          .where(
            (field) => Uri.decodeQueryComponent(field.split('=').first) == 'c',
          );
      if (tokenFields.length != 1) return null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    if (capability == null || !_token.hasMatch(capability)) return null;

    // Canonicalize the room URL before deduplication. The invitation belongs
    // exclusively to the fragment, and never becomes part of the stable URL.
    final baseUrl = Uri(
      scheme: 'https',
      host: uri.host,
      port: uri.port == 443 ? null : uri.port,
      path: '/p/$roomId',
    );

    return RemoteDevice(
      id: id ?? const Uuid().v4(),
      baseUrl: baseUrl.toString(),
      roomId: roomId,
      capability: capability,
      label: '',
      createdAt: now ?? DateTime.now(),
    );
  }

  static Uri buildUrl(RemoteDevice device) {
    final url = Uri.parse(device.baseUrl);
    final capability = device.capability;
    return capability == null ? url : url.replace(fragment: 'c=$capability');
  }
}
