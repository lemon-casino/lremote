import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/worker_webview.dart';

RemoteDevice device({
  String? capability = 'example-capability',
  String baseUrl = 'https://remote.example:8443/p/roomFirst',
  String roomId = 'roomFirst',
}) => RemoteDevice(
  id: 'native/device*id',
  baseUrl: baseUrl,
  roomId: roomId,
  capability: capability,
  label: '',
  createdAt: DateTime.utc(2026, 11, 29),
);

void main() {
  test('the pending invitation is used only as the room URL fragment', () {
    final session = WorkerWebView.forDevice(device())!;
    expect(session.url.fragment, 'c=example-capability');
    expect(session.url.query, isEmpty);
    expect(session.storageScript, isNot(contains('example-capability')));
    expect(session.storageScript, isNot(contains('native/device*id')));
    expect(session.storageScript, isNot(matches(RegExp(r'(?<!:)//|/\*'))));
    final stable = WorkerWebView.forDevice(device(capability: null))!;
    expect(stable.url.toString(), 'https://remote.example:8443/p/roomFirst');
  });

  test('the main frame can only navigate the same room and known fragment', () {
    final session = WorkerWebView.forDevice(device())!;
    expect(session.allowsNavigation(session.url), isTrue);
    expect(session.allowsNavigation(Uri.parse(device().baseUrl)), isTrue);
    for (final value in [
      'https://remote.example/p/roomFirst',
      'https://other.example:8443/p/roomFirst',
      'http://remote.example:8443/p/roomFirst',
      'https://remote.example:8443/p/roomOther',
      'https://remote.example:8443/p/roomFirst?query=1',
      'https://remote.example:8443/p/roomFirst#c=other-invitation',
      'https://someone@remote.example:8443/p/roomFirst',
    ]) {
      expect(session.allowsNavigation(Uri.parse(value)), isFalse);
    }
  });

  test('invalid stored devices cannot create a Worker view', () {
    for (final candidate in [
      device(baseUrl: 'https://remote.example:8443/p/roomOther'),
      device(baseUrl: 'https://remote.example:8443/p/roomFirst#c=forged'),
      device(baseUrl: 'http://remote.example:8443/p/roomFirst'),
      device(roomId: '../bad'),
      device(capability: 'invalid capability'),
    ]) {
      expect(WorkerWebView.forDevice(candidate), isNull);
    }
  });

  test('document-start storage script behavior under Node', () async {
    final result = await Process.run('node', [
      '--test',
      'test/worker_webview.test.mjs',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });
}
