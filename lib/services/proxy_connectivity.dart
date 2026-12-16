import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/proxy_settings.dart';
import 'device_proxy_relay.dart';

enum ProxyConnectivityStatus { reachable, httpError, timedOut, failed }

typedef ProxyConnectivityResult = ({
  ProxyConnectivityStatus status,
  int? httpStatus,
});

typedef ProxyTimedCheckResult = ({
  ProxyConnectivityResult result,
  int? elapsedMs,
});

final proxyConnectivityProvider =
    Provider<Future<ProxyConnectivityResult> Function(ProxySettings, Uri)>(
      (ref) => checkProxyConnectivity,
    );

final proxyDirectConnectivityProvider =
    Provider<Future<ProxyTimedCheckResult?> Function(Uri)>((ref) {
      if (Platform.environment['FLUTTER_TEST'] == 'true') {
        return (_) async => null;
      }
      return checkDirectConnectivityTimed;
    });

final _roomPath = RegExp(r'^/p/[A-Za-z0-9_-]{8,64}$');

Uri? _validatedWorkerRoom(Uri worker) {
  if (worker.scheme != 'https' ||
      worker.host.isEmpty ||
      worker.authority.contains('@') ||
      !_roomPath.hasMatch(worker.path)) {
    return null;
  }
  return Uri(
    scheme: 'https',
    host: worker.host,
    port: worker.hasPort ? worker.port : null,
    path: worker.path,
  );
}

/// Checks direct HTTPS reachability and latency to the Worker room document.
Future<ProxyTimedCheckResult> checkDirectConnectivityTimed(
  Uri worker, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  const failed = (status: ProxyConnectivityStatus.failed, httpStatus: null);
  final room = _validatedWorkerRoom(worker);
  if (room == null) return (result: failed, elapsedMs: null);

  HttpClient? client;
  final watch = Stopwatch()..start();
  Future<ProxyConnectivityResult> requestDirect() async {
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    client = http;
    final request = await http.getUrl(room);
    request.followRedirects = false;
    request.headers.set('Sec-Fetch-Mode', 'navigate');
    request.headers.set(HttpHeaders.acceptHeader, 'text/html');
    final response = await request.close();
    final code = response.statusCode;
    return code >= 200 && code < 300
        ? (status: ProxyConnectivityStatus.reachable, httpStatus: null)
        : (status: ProxyConnectivityStatus.httpError, httpStatus: code);
  }

  try {
    final res = await requestDirect().timeout(timeout);
    watch.stop();
    return (result: res, elapsedMs: watch.elapsedMilliseconds);
  } on TimeoutException {
    return (
      result: (status: ProxyConnectivityStatus.timedOut, httpStatus: null),
      elapsedMs: null,
    );
  } catch (_) {
    return (result: failed, elapsedMs: null);
  } finally {
    client?.close(force: true);
  }
}

/// Checks the configured proxy against the Worker room's HTTPS document.
Future<ProxyConnectivityResult> checkProxyConnectivity(
  ProxySettings settings,
  Uri worker, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  const failed = (status: ProxyConnectivityStatus.failed, httpStatus: null);
  final room = _validatedWorkerRoom(worker);
  if (room == null) {
    return failed;
  }

  DeviceProxyRelay? relay;
  HttpClient? client;
  var finished = false;
  Future<ProxyConnectivityResult> requestRoom() async {
    final listener = await DeviceProxyRelay.start(settings, room);
    if (finished) {
      await listener.close();
      return failed;
    }
    relay = listener;
    final http = HttpClient()
      ..findProxy = (_) => 'PROXY 127.0.0.1:${listener.port}';
    client = http;
    final request = await http.getUrl(room);
    request.followRedirects = false;
    request.headers.set('Sec-Fetch-Mode', 'navigate');
    request.headers.set(HttpHeaders.acceptHeader, 'text/html');
    final response = await request.close();
    final code = response.statusCode;
    return code >= 200 && code < 300
        ? (status: ProxyConnectivityStatus.reachable, httpStatus: null)
        : (status: ProxyConnectivityStatus.httpError, httpStatus: code);
  }

  try {
    return await requestRoom().timeout(timeout);
  } on TimeoutException {
    return (status: ProxyConnectivityStatus.timedOut, httpStatus: null);
  } catch (_) {
    return failed;
  } finally {
    finished = true;
    client?.close(force: true);
    await relay?.close();
  }
}
