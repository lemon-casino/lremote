import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/services/proxy_connectivity.dart';
import 'package:zremote/state/proxy_settings.dart';

const _roomPath = '/p/test-room';
const _tlsFixture = 'test/fixtures/device_proxy_tls';

void main() {
  late SecurityContext serverContext;
  setUpAll(() async {
    final trustedCa = await File('$_tlsFixture/test_ca.pem').readAsBytes();
    SecurityContext.defaultContext.setTrustedCertificatesBytes(trustedCa);
    serverContext = SecurityContext()
      ..useCertificateChainBytes(
        await File('$_tlsFixture/localhost_cert.pem').readAsBytes(),
      )
      ..usePrivateKeyBytes(
        await File('$_tlsFixture/localhost_key.pem').readAsBytes(),
      );
  });

  test('checks a stable HTTPS room through the unsaved proxy draft', () async {
    final worker = await _Worker.start(serverContext, HttpStatus.noContent);
    final proxy = await _Proxy.start(workerPort: worker.port);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final request = worker.uri.replace(
      query: 'unused=fixture',
      fragment: 'c=fixture',
    );
    final result = await container.read(proxyConnectivityProvider)(
      proxy.settings,
      request,
    );

    expect(result, (
      status: ProxyConnectivityStatus.reachable,
      httpStatus: null,
    ));
    expect(proxy.tunnels, 1);
    expect(
      proxy.headers.single,
      startsWith('CONNECT 127.0.0.1:${worker.port} HTTP/1.1\r\n'),
    );
    expect(
      proxy.headers.single,
      contains('Proxy-Authorization: Basic Zml4dHVyZTpwYXNzd29yZA=='),
    );
    expect(worker.requests, [
      ('GET', _roomPath, null, null, 'navigate', 'text/html'),
    ]);
  });

  test(
    'reports a redirect response without requesting its destination',
    () async {
      final worker = await _Worker.start(
        serverContext,
        HttpStatus.found,
        location: '/p/different-room',
      );
      final proxy = await _Proxy.start(workerPort: worker.port);
      expect(await checkProxyConnectivity(proxy.settings, worker.uri), (
        status: ProxyConnectivityStatus.httpError,
        httpStatus: HttpStatus.found,
      ));
      expect(worker.requests, [
        ('GET', _roomPath, null, null, 'navigate', 'text/html'),
      ]);
      expect(proxy.tunnels, 1);
    },
  );

  test('reports non-success status from the Worker HTTPS response', () async {
    final worker = await _Worker.start(
      serverContext,
      HttpStatus.serviceUnavailable,
    );
    final proxy = await _Proxy.start(workerPort: worker.port);
    expect(await checkProxyConnectivity(proxy.settings, worker.uri), (
      status: ProxyConnectivityStatus.httpError,
      httpStatus: HttpStatus.serviceUnavailable,
    ));
    expect(worker.requests, hasLength(1));
  });

  test(
    'proxy refusal returns a transport failure without a direct retry',
    () async {
      final worker = await _Worker.start(serverContext, HttpStatus.ok);
      final proxy = await _Proxy.start();
      expect(await checkProxyConnectivity(proxy.settings, worker.uri), (
        status: ProxyConnectivityStatus.failed,
        httpStatus: null,
      ));
      expect(proxy.tunnels, 1);
      expect(worker.requests, isEmpty);
    },
  );

  test('timed out checks close the unfinished proxy CONNECT', () async {
    final worker = await _Worker.start(serverContext, HttpStatus.ok);
    final proxy = await _Proxy.start(stall: true);
    expect(
      await checkProxyConnectivity(
        proxy.settings,
        worker.uri,
        timeout: const Duration(milliseconds: 250),
      ),
      (status: ProxyConnectivityStatus.timedOut, httpStatus: null),
    );
    await proxy.disconnected.future.timeout(const Duration(seconds: 1));
    expect(proxy.tunnels, 1);
    expect(worker.requests, isEmpty);
  });

  test('only Worker room addresses can be checked', () async {
    final worker = await _Worker.start(serverContext, HttpStatus.ok);
    final proxy = await _Proxy.start(workerPort: worker.port);
    final invalid = [
      worker.uri.replace(scheme: 'http'),
      worker.uri.replace(path: '/'),
      worker.uri.replace(userInfo: 'fixture-user:fixture-password'),
    ];
    for (final uri in invalid) {
      expect(await checkProxyConnectivity(proxy.settings, uri), (
        status: ProxyConnectivityStatus.failed,
        httpStatus: null,
      ));
    }
    expect(proxy.tunnels, 0);
    expect(worker.requests, isEmpty);
  });
}

final class _Worker {
  _Worker(this.port);

  final int port;
  final requests = <(String, String, String?, String?, String?, String?)>[];

  Uri get uri => Uri.parse('https://127.0.0.1:$port$_roomPath');

  static Future<_Worker> start(
    SecurityContext context,
    int status, {
    String? location,
  }) async {
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(() => server.close(force: true));
    final worker = _Worker(server.port);
    server.listen((request) async {
      worker.requests.add((
        request.method,
        request.uri.toString(),
        request.headers.value(HttpHeaders.authorizationHeader),
        request.headers.value(HttpHeaders.cookieHeader),
        request.headers.value('Sec-Fetch-Mode'),
        request.headers.value(HttpHeaders.acceptHeader),
      ));
      request.response.statusCode = status;
      if (location != null) {
        request.response.headers.set(HttpHeaders.locationHeader, location);
      }
      await request.response.close();
    });
    return worker;
  }
}

final class _Proxy {
  _Proxy(this.server, this.workerPort, this.stall);

  final ServerSocket server;
  final int? workerPort;
  final bool stall;
  final clients = <Socket>{};
  final headers = <String>[];
  final disconnected = Completer<void>();

  int get tunnels => headers.length;

  ProxySettings get settings => ProxySettings(
    host: '127.0.0.1',
    port: server.port,
    username: 'fixture',
    password: 'password',
  );

  static Future<_Proxy> start({int? workerPort, bool stall = false}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _Proxy(server, workerPort, stall);
    server.listen(proxy.accept);
    addTearDown(proxy.close);
    return proxy;
  }

  Future<void> accept(Socket client) async {
    clients.add(client);
    Socket? destination;
    try {
      final input = StreamIterator(client);
      var header = '';
      while (!header.endsWith('\r\n\r\n')) {
        if (!await input.moveNext()) return;
        header += ascii.decode(input.current);
      }
      headers.add(header);
      if (stall) {
        await input.moveNext();
        disconnected.complete();
        return;
      }
      final port = workerPort;
      if (port == null) {
        client.add(
          ascii.encode('HTTP/1.1 407 Proxy Authentication Required\r\n\r\n'),
        );
        await client.flush();
        return;
      }
      destination = await Socket.connect(InternetAddress.loopbackIPv4, port);
      clients.add(destination);
      client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      await client.flush();
      await Future.wait([
        _pipe(_remaining(input), destination),
        _pipe(destination, client),
      ], eagerError: true);
    } catch (_) {
      // Connectivity checks may force-close the tunnel after reading headers.
    } finally {
      clients.remove(client);
      client.destroy();
      if (destination != null) {
        clients.remove(destination);
        destination.destroy();
      }
    }
  }

  static Stream<Uint8List> _remaining(StreamIterator<Uint8List> input) async* {
    while (await input.moveNext()) {
      yield input.current;
    }
  }

  static Future<void> _pipe(
    Stream<List<int>> source,
    Socket destination,
  ) async {
    await destination.addStream(source);
    await destination.close();
  }

  Future<void> close() async {
    final sockets = clients.toList();
    clients.clear();
    for (final socket in sockets) {
      socket.destroy();
    }
    await server.close();
  }
}
