/// 连接生命周期阶段。
enum ConnectionPhase { disconnected, connecting, online, retrying, paused }

/// 连接层对外暴露的不可变状态。
class ConnectionStatus {
  const ConnectionStatus({
    this.phase = ConnectionPhase.disconnected,
    this.errorMessage,
    this.lastUpdatedAt,
    this.retryAttempt = 0,
    this.autoRefreshEnabled = false,
    this.isFetching = false,
  });

  final ConnectionPhase phase;
  final String? errorMessage;
  final DateTime? lastUpdatedAt;
  final int retryAttempt;
  final bool autoRefreshEnabled;
  final bool isFetching;

  ConnectionStatus copyWith({
    ConnectionPhase? phase,
    String? errorMessage,
    bool clearError = false,
    DateTime? lastUpdatedAt,
    int? retryAttempt,
    bool? autoRefreshEnabled,
    bool? isFetching,
  }) {
    return ConnectionStatus(
      phase: phase ?? this.phase,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      retryAttempt: retryAttempt ?? this.retryAttempt,
      autoRefreshEnabled: autoRefreshEnabled ?? this.autoRefreshEnabled,
      isFetching: isFetching ?? this.isFetching,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ConnectionStatus &&
        other.phase == phase &&
        other.errorMessage == errorMessage &&
        other.lastUpdatedAt == lastUpdatedAt &&
        other.retryAttempt == retryAttempt &&
        other.autoRefreshEnabled == autoRefreshEnabled &&
        other.isFetching == isFetching;
  }

  @override
  int get hashCode => Object.hash(
    phase,
    errorMessage,
    lastUpdatedAt,
    retryAttempt,
    autoRefreshEnabled,
    isFetching,
  );

  @override
  String toString() =>
      'ConnectionStatus(phase: $phase, error: $errorMessage, retry: $retryAttempt)';
}
