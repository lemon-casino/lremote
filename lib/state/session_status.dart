import 'package:flutter_riverpod/flutter_riverpod.dart';

enum SessionStatus { loading, ready, online, offline, error }

class SessionStatusNotifier extends Notifier<Map<String, SessionStatus>> {
  @override
  Map<String, SessionStatus> build() => const {};

  void report(String deviceId, SessionStatus status) {
    if (state[deviceId] == status) return;
    state = {...state, deviceId: status};
  }

  void forget(String deviceId) {
    if (!state.containsKey(deviceId)) return;
    state = Map.of(state)..remove(deviceId);
  }
}

final sessionStatusProvider =
    NotifierProvider<SessionStatusNotifier, Map<String, SessionStatus>>(
      SessionStatusNotifier.new,
    );

class WorkspaceTelemetry {
  const WorkspaceTelemetry({
    this.workspaceName,
    this.gitBranch,
    this.agentState = 'idle',
    this.runningTasks = 0,
    this.pendingApprovals = 0,
    this.rttMs,
    this.reconnectCount = 0,
  });

  final String? workspaceName;
  final String? gitBranch;
  final String agentState;
  final int runningTasks;
  final int pendingApprovals;
  final int? rttMs;
  final int reconnectCount;

  bool get isWaitingApproval =>
      pendingApprovals > 0 || agentState == 'waiting_approval';
  bool get isAgentRunning => !isWaitingApproval && agentState == 'running';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is WorkspaceTelemetry &&
          other.workspaceName == workspaceName &&
          other.gitBranch == gitBranch &&
          other.agentState == agentState &&
          other.runningTasks == runningTasks &&
          other.pendingApprovals == pendingApprovals &&
          other.rttMs == rttMs &&
          other.reconnectCount == reconnectCount);

  @override
  int get hashCode => Object.hash(
    workspaceName,
    gitBranch,
    agentState,
    runningTasks,
    pendingApprovals,
    rttMs,
    reconnectCount,
  );
}

class SessionTelemetryNotifier
    extends Notifier<Map<String, WorkspaceTelemetry>> {
  @override
  Map<String, WorkspaceTelemetry> build() => const {};

  void report(String deviceId, WorkspaceTelemetry telemetry) {
    if (state[deviceId] == telemetry) return;
    state = {...state, deviceId: telemetry};
  }

  void forget(String deviceId) {
    if (!state.containsKey(deviceId)) return;
    state = Map.of(state)..remove(deviceId);
  }
}

final sessionTelemetryProvider =
    NotifierProvider<SessionTelemetryNotifier, Map<String, WorkspaceTelemetry>>(
      SessionTelemetryNotifier.new,
    );
