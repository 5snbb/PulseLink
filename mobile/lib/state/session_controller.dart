import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/connection_status.dart';
import '../repository/device_config.dart';
import '../repository/device_repository.dart';
import '../repository/device_session_repository.dart';
import '../repository/snapshot_cache.dart';
import 'infrastructure_providers.dart';

/// 状态层界面状态：设备配置与运行状态；快照数据通过仓储与 dataRevision 提供。
class SessionUiState {
  const SessionUiState({
    this.initialized = false,
    this.devices = const <DeviceConfig>[],
    this.activeDevice,
    this.sessionStatus = const SessionStatus(),
    this.dataRevision = 0,
    this.autoRefreshEnabled = true,
  });

  final bool initialized;
  final List<DeviceConfig> devices;
  final DeviceConfig? activeDevice;
  final SessionStatus sessionStatus;
  final int dataRevision;
  final bool autoRefreshEnabled;

  SessionUiState copyWith({
    bool? initialized,
    List<DeviceConfig>? devices,
    DeviceConfig? activeDevice,
    bool clearActiveDevice = false,
    SessionStatus? sessionStatus,
    int? dataRevision,
    bool? autoRefreshEnabled,
  }) {
    return SessionUiState(
      initialized: initialized ?? this.initialized,
      devices: devices ?? this.devices,
      activeDevice: clearActiveDevice
          ? null
          : (activeDevice ?? this.activeDevice),
      sessionStatus: sessionStatus ?? this.sessionStatus,
      dataRevision: dataRevision ?? this.dataRevision,
      autoRefreshEnabled: autoRefreshEnabled ?? this.autoRefreshEnabled,
    );
  }
}

/// 设备配置/会话控制器：协调仓储层完成保存、切换、删除、连接与生命周期暂停。
class SessionController extends Notifier<SessionUiState> {
  late DeviceRepository _deviceRepository;
  late DeviceSessionRepository _sessionRepository;
  late SnapshotRepository _snapshotRepository;
  StreamSubscription<SessionStatus>? _statusSubscription;
  StreamSubscription<void>? _dataSubscription;
  bool _loaded = false;

  @override
  SessionUiState build() {
    _deviceRepository = ref.watch(deviceRepositoryProvider);
    _sessionRepository = ref.watch(sessionRepositoryProvider);
    _snapshotRepository = ref.watch(snapshotRepositoryProvider);

    _statusSubscription = _sessionRepository.statusStream.listen((status) {
      if (!ref.mounted) {
        return;
      }
      final activeId = state.activeDevice?.id;
      if (status.deviceId != null &&
          activeId != null &&
          status.deviceId != activeId) {
        return;
      }
      _update(state.copyWith(sessionStatus: status));
    });
    _dataSubscription = _sessionRepository.dataStream.listen((_) {
      if (!ref.mounted) {
        return;
      }
      _update(state.copyWith(dataRevision: state.dataRevision + 1));
    });

    ref.onDispose(() {
      unawaited(_statusSubscription?.cancel());
      unawaited(_dataSubscription?.cancel());
      _sessionRepository.disconnect();
    });

    return const SessionUiState();
  }

  Future<void> load() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    try {
      final devices = await _deviceRepository.loadDevices();
      final currentId = await _deviceRepository.loadCurrentDeviceId();
      DeviceConfig? active;
      for (final device in devices) {
        if (device.id == currentId) {
          active = device;
          break;
        }
      }
      active ??= devices.isEmpty ? null : devices.first;
      if (active != null && active.id != currentId) {
        await _deviceRepository.setCurrentDeviceId(active.id);
      }
      if (!ref.mounted) {
        return;
      }
      _update(
        state.copyWith(
          initialized: true,
          devices: devices,
          activeDevice: active,
          clearActiveDevice: active == null,
        ),
      );
    } on Object {
      if (!ref.mounted) {
        return;
      }
      _update(state.copyWith(initialized: true));
    }
  }

  /// 保存设备并切换为当前设备；若该设备正在连接则主动断开以应用新配置。
  Future<DeviceConfig> saveDevice({
    String? id,
    required String name,
    required String host,
    required int port,
    required String protocol,
    required String token,
    required int pollIntervalSeconds,
  }) async {
    final saved = DeviceConfig.create(
      id: id,
      name: name,
      host: host,
      port: port,
      protocol: protocol,
      token: token,
      pollIntervalSeconds: pollIntervalSeconds,
    );
    await _deviceRepository.saveDevice(saved);
    _sessionRepository.disconnect();
    await _deviceRepository.setCurrentDeviceId(saved.id);
    final devices = await _deviceRepository.loadDevices();
    if (!ref.mounted) {
      return saved;
    }
    _update(
      state.copyWith(
        initialized: true,
        devices: devices,
        activeDevice: saved,
        sessionStatus: _sessionRepository.currentStatus,
        dataRevision: state.dataRevision + 1,
      ),
    );
    return saved;
  }

  Future<void> selectDevice(String deviceId) async {
    if (state.activeDevice?.id == deviceId) {
      return;
    }
    final match = state.devices.where((item) => item.id == deviceId);
    if (match.isEmpty) {
      return;
    }
    final device = match.first;
    _sessionRepository.disconnect();
    await _deviceRepository.setCurrentDeviceId(device.id);
    if (!ref.mounted) {
      return;
    }
    _update(
      state.copyWith(
        activeDevice: device,
        sessionStatus: _sessionRepository.currentStatus,
        dataRevision: state.dataRevision + 1,
      ),
    );
  }

  Future<void> deleteDevice(String deviceId) async {
    await _deviceRepository.deleteDevice(deviceId);
    _snapshotRepository.removeDevice(deviceId);
    final remaining = state.devices
        .where((item) => item.id != deviceId)
        .toList();
    var active = state.activeDevice;
    if (active?.id == deviceId) {
      _sessionRepository.disconnect();
      active = remaining.isEmpty ? null : remaining.first;
      if (active != null) {
        await _deviceRepository.setCurrentDeviceId(active.id);
      }
      if (!ref.mounted) {
        return;
      }
      _update(
        state.copyWith(
          devices: remaining,
          activeDevice: active,
          clearActiveDevice: active == null,
          sessionStatus: _sessionRepository.currentStatus,
          dataRevision: state.dataRevision + 1,
        ),
      );
      return;
    }
    if (!ref.mounted) {
      return;
    }
    _update(
      state.copyWith(devices: remaining, dataRevision: state.dataRevision + 1),
    );
  }

  /// 连接当前设备并启用/暂停定时请求（沿用当前自动刷新开关）。
  void connect() {
    final device = state.activeDevice;
    if (device == null) {
      throw StateError('请先保存设备配置');
    }
    _sessionRepository.start(device, enabled: state.autoRefreshEnabled);
    _update(state.copyWith(sessionStatus: _sessionRepository.currentStatus));
  }

  /// 立即刷新；若尚未建立会话则先按当前配置建立（不改变自动刷新开关）。
  Future<void> refreshNow() async {
    final device = state.activeDevice;
    if (device == null) {
      throw StateError('请先保存设备配置');
    }
    final active = _sessionRepository.activeConfig;
    if (active == null || active.id != device.id) {
      _sessionRepository.start(device, enabled: state.autoRefreshEnabled);
      _update(state.copyWith(sessionStatus: _sessionRepository.currentStatus));
    }
    await _sessionRepository.refreshNow();
  }

  void setAutoRefresh(bool enabled) {
    _update(state.copyWith(autoRefreshEnabled: enabled));
    if (_sessionRepository.activeConfig != null) {
      _sessionRepository.setEnabled(enabled);
      _update(state.copyWith(sessionStatus: _sessionRepository.currentStatus));
    }
  }

  /// 修改当前设备的轮询周期并持久化；不会中断已有连接。
  Future<void> setPollInterval(int seconds) async {
    final device = state.activeDevice;
    if (device == null) {
      return;
    }
    if (!DeviceConfig.allowedPollIntervals.contains(seconds)) {
      throw ArgumentError('轮询周期必须是 2/5/10/30 秒之一');
    }
    final updated = device.copyWith(pollIntervalSeconds: seconds);
    await _deviceRepository.saveDevice(updated);
    _sessionRepository.setInterval(Duration(seconds: seconds));
    final devices = state.devices
        .map((item) => item.id == updated.id ? updated : item)
        .toList(growable: false);
    if (!ref.mounted) {
      return;
    }
    _update(state.copyWith(activeDevice: updated, devices: devices));
  }

  /// 前后台切换：后台暂停定时请求，回前台按配置恢复。
  void setAppActive(bool active) {
    _sessionRepository.setAppActive(active);
    if (!ref.mounted) {
      return;
    }
    _update(state.copyWith(sessionStatus: _sessionRepository.currentStatus));
  }

  void disconnect() {
    _sessionRepository.disconnect();
    _update(state.copyWith(sessionStatus: _sessionRepository.currentStatus));
  }

  void _update(SessionUiState next) {
    if (ref.mounted) {
      state = next;
    }
  }
}

/// 供界面快速读取当前阶段（不暴露完整状态）。
ConnectionStatus connectionStatusOf(SessionUiState state) =>
    state.sessionStatus.connection;
