import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/device.dart';
import '../state/proxy_settings.dart';
import '../state/session_pool.dart';
import 'device_proxy_relay.dart';

typedef RoomPresenceProbeFn =
    Future<Map<String, bool>> Function(
      List<RemoteDevice> devices,
      ProxySettings? proxy,
    );

final roomPresenceProbeFnProvider = Provider<RoomPresenceProbeFn>((ref) {
  if (Platform.environment['FLUTTER_TEST'] == 'true') {
    return (_, _) async => const <String, bool>{};
  }
  return probeRoomPresence;
});

final _validRoomId = RegExp(r'^[A-Za-z0-9_-]{8,64}$');

/// Calls Worker `POST /api/room-status` without exposing any capability or credential.
Future<Map<String, bool>> probeRoomPresence(
  List<RemoteDevice> devices,
  ProxySettings? proxy, {
  Duration timeout = const Duration(seconds: 5),
  bool allowHttpForTesting = false,
}) async {
  if (devices.isEmpty) return const {};

  final batches =
      <
        (String origin, bool useProxy),
        List<({String deviceId, String roomId, Uri baseUri})>
      >{};
  for (final device in devices) {
    final uri = Uri.tryParse(device.baseUrl);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        !_validRoomId.hasMatch(device.roomId)) {
      continue;
    }
    final validScheme =
        uri.scheme == 'https' || (allowHttpForTesting && uri.scheme == 'http');
    if (!validScheme) continue;
    final useProxy =
        proxy != null && proxy.isValid && proxy.appliesTo(device.id);
    final key = (uri.origin, useProxy);
    (batches[key] ??= []).add((
      deviceId: device.id,
      roomId: device.roomId,
      baseUri: uri,
    ));
  }

  if (batches.isEmpty) return const {};

  final results = <String, bool>{};
  await Future.wait(
    batches.entries.map((entry) async {
      final (_, useProxy) = entry.key;
      final items = entry.value;
      final sample = items.first.baseUri;
      final endpoint = Uri(
        scheme: sample.scheme,
        host: sample.host,
        port: sample.hasPort ? sample.port : null,
        path: '/api/room-status',
      );
      final uniqueRooms = <String>{
        for (final item in items) item.roomId,
      }.toList(growable: false);

      DeviceProxyRelay? relay;
      HttpClient? client;
      try {
        if (useProxy && proxy != null) {
          relay = await DeviceProxyRelay.start(
            proxy,
            endpoint,
          ).timeout(timeout);
        }
        final http = HttpClient()..connectionTimeout = timeout;
        if (relay != null) {
          final relayPort = relay.port;
          http.findProxy = (_) => 'PROXY 127.0.0.1:$relayPort';
        }
        client = http;

        final onlineByRoom = <String, bool>{};
        for (var offset = 0; offset < uniqueRooms.length; offset += 32) {
          final chunk = uniqueRooms.skip(offset).take(32).toList();
          final request = await http.postUrl(endpoint).timeout(timeout);
          request.followRedirects = false;
          request.headers.contentType = ContentType.json;
          request.headers.set(HttpHeaders.acceptHeader, 'application/json');
          request.add(utf8.encode(jsonEncode({'roomIds': chunk})));
          final response = await request.close().timeout(timeout);
          if (response.statusCode < 200 || response.statusCode >= 300) {
            await response.drain<void>().timeout(timeout);
            continue;
          }
          final bodyText = await utf8.decodeStream(response).timeout(timeout);
          final decoded = jsonDecode(bodyText);
          if (decoded is Map && decoded['rooms'] is Map) {
            final roomsMap = decoded['rooms'] as Map;
            for (final roomId in chunk) {
              final info = roomsMap[roomId];
              if (info is Map && info['online'] is bool) {
                onlineByRoom[roomId] = info['online'] as bool;
              }
            }
          }
        }

        for (final item in items) {
          final online = onlineByRoom[item.roomId];
          if (online != null) {
            results[item.deviceId] = online;
          }
        }
      } catch (_) {
        // Presence probe is best-effort; unknown rooms simply remain unprobed.
      } finally {
        client?.close(force: true);
        await relay?.close();
      }
    }),
  );

  return results;
}

class RoomPresenceNotifier extends Notifier<Map<String, bool>> {
  Future<void>? _inFlight;

  @override
  Map<String, bool> build() => const {};

  Future<void> refresh() {
    final active = _inFlight;
    if (active != null) return active;
    final future = _runRefresh();
    _inFlight = future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    return _inFlight!;
  }

  Future<void> _runRefresh() async {
    final devices = ref.read(deviceListProvider);
    if (devices.isEmpty) {
      if (ref.mounted && state.isNotEmpty) state = const {};
      return;
    }
    final proxy = ref.read(proxySettingsProvider).asData?.value;
    final probeFn = ref.read(roomPresenceProbeFnProvider);
    final probed = await probeFn(devices, proxy);
    if (!ref.mounted || probed.isEmpty) return;
    final validIds = {for (final d in ref.read(deviceListProvider)) d.id};
    final merged = <String, bool>{
      for (final entry in state.entries)
        if (validIds.contains(entry.key)) entry.key: entry.value,
      for (final entry in probed.entries)
        if (validIds.contains(entry.key)) entry.key: entry.value,
    };
    state = merged;
  }
}

final roomPresenceProvider =
    NotifierProvider<RoomPresenceNotifier, Map<String, bool>>(
      RoomPresenceNotifier.new,
    );
