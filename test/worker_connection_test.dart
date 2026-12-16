import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/services/worker_connection.dart';
import 'package:zremote/services/worker_webview.dart';

void main() {
  test('reads an optional desktop name without changing connection state', () {
    expect(WorkerConnection.readSnapshot('["online","Lemon"]'), (
      state: 'online',
      desktopName: 'Lemon',
    ));
    expect(WorkerConnection.readSnapshot('["online",null]'), (
      state: 'online',
      desktopName: null,
    ));
    expect(WorkerConnection.readSnapshot(r'["online","lemon\u202e"]'), (
      state: 'online',
      desktopName: null,
    ));
    expect(WorkerConnection.readSnapshot('loading'), (
      state: null,
      desktopName: null,
    ));
  });

  test('reads extended connection details including phase and boot state', () {
    expect(
      WorkerConnection.readDetails(
        '["connecting",null,"waiting-confirm",null,null,false]',
      ),
      (
        state: 'connecting',
        desktopName: null,
        phase: 'waiting-confirm',
        closeCode: null,
        bootError: null,
        bootLoading: false,
        rttMs: null,
        reconnectCount: 0,
        workspaceName: null,
        gitBranch: null,
        agentState: 'idle',
        runningTasks: 0,
        pendingApprovals: 0,
      ),
    );
    expect(
      WorkerConnection.readDetails(
        '["offline",null,"pairing-expired",4005,"script-error",true]',
      ),
      (
        state: 'offline',
        desktopName: null,
        phase: 'pairing-expired',
        closeCode: 4005,
        bootError: 'script-error',
        bootLoading: true,
        rttMs: null,
        reconnectCount: 0,
        workspaceName: null,
        gitBranch: null,
        agentState: 'idle',
        runningTasks: 0,
        pendingApprovals: 0,
      ),
    );
    expect(
      WorkerConnection.readDetails(
        '["online","MainPC","online",null,null,false,68,2,"zcode-full","L-GO","waiting_approval",1,3]',
      ),
      (
        state: 'online',
        desktopName: 'MainPC',
        phase: 'online',
        closeCode: null,
        bootError: null,
        bootLoading: false,
        rttMs: 68,
        reconnectCount: 2,
        workspaceName: 'zcode-full',
        gitBranch: 'L-GO',
        agentState: 'waiting_approval',
        runningTasks: 1,
        pendingApprovals: 3,
      ),
    );
    expect(
      WorkerConnection.readDetailState,
      isNot(matches(RegExp(r'(?<!:)//|/\*'))),
    );
    expect(
      WorkerConnection.handleBackScript,
      isNot(matches(RegExp(r'(?<!:)//|/\*'))),
    );
  });

  test(
    'connection observer receives the origin and room without capability',
    () {
      final room = WorkerWebView.forDevice(
        RemoteDevice(
          id: 'connection-fixture',
          baseUrl: 'https://relay.example:8443/p/example-room',
          roomId: 'example-room',
          capability: 'example-token',
          label: '',
          createdAt: DateTime.utc(2026, 11, 29),
        ),
      )!;
      final script = WorkerConnection.scriptFor(room);
      expect(script, contains(r'https:\u002f\u002frelay.example:8443'));
      expect(script, contains(r'\u002fp\u002fexample-room'));
      expect(script, isNot(contains('example-token')));
      expect(script, isNot(matches(RegExp(r'(?<!:)//|/\*'))));
      expect(WorkerConnection.readState, contains('WorkerConnectionState'));
    },
  );

  test('the JavaScript bridge state scenarios pass in Node', () async {
    final result = await Process.run('node', [
      '--test',
      'test/worker_connection.test.mjs',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });
}
