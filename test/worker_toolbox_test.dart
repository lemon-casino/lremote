import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/worker_toolbox.dart';
import 'package:zremote/services/worker_webview.dart';

void main() {
  test('parses known page tools in menu order without local actions', () {
    expect(
      WorkerToolbox.parseAvailable(
        '["git", "providers", "git", "diagnostics", "unknown", null]',
      ),
      [WorkerTool.providers, WorkerTool.git],
    );
    expect(WorkerToolbox.parseAvailable(['usage']), [WorkerTool.usage]);
    for (final malformed in [null, true, '{', '{"tools": ["settings"]}']) {
      expect(WorkerToolbox.parseAvailable(malformed), isEmpty);
    }
  });

  test('generated expressions do not carry the capability', () {
    final room = WorkerWebView.forDevice(
      RemoteDevice(
        id: 'toolbox-fixture',
        baseUrl: 'https://relay.example:8443/p/example-room',
        roomId: 'example-room',
        capability: 'example-secret',
        label: '',
        createdAt: DateTime.utc(2026, 11, 29),
      ),
    )!;
    final probe = WorkerToolbox.probeScript(room);
    final open = WorkerToolbox.openScript(room, WorkerTool.providers);
    expect(probe, endsWith('.probe()'));
    expect(open, endsWith('.open("providers")'));
    for (final script in [probe, open]) {
      expect(script, contains(r'https:\u002f\u002frelay.example:8443'));
      expect(script, contains(r'\u002fp\u002fexample-room'));
      expect(script, isNot(contains('example-secret')));
      expect(script, isNot(matches(RegExp(r'(?<!:)//|/\*'))));
    }
  });

  test('the JavaScript navigation scenarios pass in Node', () async {
    final result = await Process.run('node', [
      '--test',
      'test/worker_toolbox.test.mjs',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });
}
