import 'dart:async';

import '../connection/connection_status.dart';
import '../connection/polling_service.dart';
import '../connection/snapshot_client.dart';
import 'device_config.dart';
import 'snapshot_cache.dart';

/// 附带设备 ID 的会话状态，防止旧设备事件污染当前设备界面。
class SessionStatus {
  const SessionStatus({
    this.deviceId,
    this.connection = const ConnectionStatus(),
  });

  final String? deviceId;
  final ConnectionStatus connection;

  @override
  bool operator ==(Object other) {
    return other is SessionStatus &&
        other.deviceId == deviceId &&
        other.connection == connection;
  }

  @override
  int get hashCode => Object.hash(deviceId, connection);
}

/// 会话仓储：把连接层轮询结果写入快照仓储，并向状态层暴露状态与数据更新流。
class DeviceSessionRepository {
  DeviceSessionRepository({
    required this.client,
    required this.snapshots,
    this.requestTimeout = const Duration(seconds: 5),
    this.backoffBase = const Duration(seconds: 1),
    this.backoffMax = const Duration(seconds: 30),
    this.timerFactory,
    this.clock,
  });

  final SnapshotClient client;
  final SnapshotRepository snapshots;
  final Duration requestTimeout;
  final Duration backoffBase;
  final Duration backoffMax;
  final PollingTimerFactory? timerFactory;
  final DateTime Function()? clock;

  final StreamController<SessionStatus> _statusController =
      StreamController<SessionStatus>.broadcast();
  final StreamController<void> _dataController =
      StreamController<void>.broadcast();

  PollingService? _polling;
  DeviceConfig? _activeConfig;
  SessionStatus _status = const SessionStatus();
  bool _appActive = true;
  bool _disposed = false;

  DeviceConfig? get activeConfig => _activeConfig;

  SessionStatus get currentStatus => _status;

  Stream<SessionStatus> get statusStream => _statusController.stream;

  Stream<void> get dataStream => _dataController.stream;

  /// 启动/切换设备会话；切换时先彻底释放旧定时器与在途请求，杜绝旧设备串数据。
  void start(DeviceConfig config, {bool enabled = true}) {
    if (_disposed) {
      return;
    }
    _disposePolling();
    final device = config.validated();
    _activeConfig = device;

    _setStatus(
      SessionStatus(
        deviceId: device.id,
        connection: ConnectionStatus(
          phase: enabled ? ConnectionPhase.connecting : ConnectionPhase.paused,
          autoRefreshEnabled: enabled,
        ),
      ),
    );

    late final PollingService service;
    service = PollingService(
      client: client,
      config: device.toConnectionConfig(),
      pollInterval: Duration(seconds: device.pollIntervalSeconds),
      requestTimeout: requestTimeout,
      backoffBase: backoffBase,
      backoffMax: backoffMax,
      timerFactory: timerFactory,
      clock: clock,
      onSnapshot: (snapshot) {
        if (_disposed || !identical(_polling, service)) {
          return;
        }
        snapshots.addSnapshot(device.id, snapshot);
        if (!_dataController.isClosed) {
          _dataController.add(null);
        }
      },
      onStatus: (connection) {
        if (_disposed || !identical(_polling, service)) {
          return;
        }
        _setStatus(SessionStatus(deviceId: device.id, connection: connection));
      },
    );

    _polling = service;
    if (!_appActive) {
      service.setAppActive(false);
    }
    service.setEnabled(enabled);
  }

  void setEnabled(bool enabled) {
    _polling?.setEnabled(enabled);
  }

  void setAppActive(bool active) {
    if (_disposed) {
      return;
    }
    _appActive = active;
    _polling?.setAppActive(active);
  }

  void setInterval(Duration interval) {
    _polling?.setInterval(interval);
  }

  /// 立即刷新。调用前应确保已通过 [start] 或控制器建立会话。
  Future<void> refreshNow() {
    final polling = _polling;
    if (polling == null) {
      return Future<void>.value();
    }
    return polling.refreshNow();
  }

  /// 主动断开：取消定时器与在途请求，保留快照缓存用于离线查看最近值。
  void disconnect() {
    final lastUpdated = _status.connection.lastUpdatedAt;
    _disposePolling();
    _activeConfig = null;
    _setStatus(
      SessionStatus(
        connection: ConnectionStatus(
          phase: ConnectionPhase.disconnected,
          lastUpdatedAt: lastUpdated,
        ),
      ),
    );
  }

  void _disposePolling() {
    final polling = _polling;
    _polling = null;
    polling?.dispose();
  }

  void _setStatus(SessionStatus status) {
    if (_disposed) {
      return;
    }
    if (_status == status) {
      return;
    }
    _status = status;
    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _disposePolling();
    _activeConfig = null;
    _statusController.close();
    _dataController.close();
  }
}
