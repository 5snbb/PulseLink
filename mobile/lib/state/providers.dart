import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/connection_status.dart';
import '../connection/snapshot_models.dart';
import '../repository/device_config.dart';
import 'infrastructure_providers.dart';
import 'session_controller.dart';

export 'infrastructure_providers.dart';

final sessionControllerProvider =
    NotifierProvider<SessionController, SessionUiState>(
      SessionController.new,
      isAutoDispose: true,
    );

final initializedProvider = Provider<bool>((ref) {
  return ref.watch(
    sessionControllerProvider.select((state) => state.initialized),
  );
});

final devicesProvider = Provider<List<DeviceConfig>>((ref) {
  return ref.watch(sessionControllerProvider.select((state) => state.devices));
});

final activeDeviceProvider = Provider<DeviceConfig?>((ref) {
  return ref.watch(
    sessionControllerProvider.select((state) => state.activeDevice),
  );
});

final autoRefreshEnabledProvider = Provider<bool>((ref) {
  return ref.watch(
    sessionControllerProvider.select((state) => state.autoRefreshEnabled),
  );
});

final connectionStatusProvider = Provider<ConnectionStatus>((ref) {
  return ref.watch(
    sessionControllerProvider.select((state) => state.sessionStatus.connection),
  );
});

final dataRevisionProvider = Provider<int>((ref) {
  return ref.watch(
    sessionControllerProvider.select((state) => state.dataRevision),
  );
});

/// 当前设备最近一次快照；仅在 dataRevision 或当前设备变化时重算。
final latestSnapshotProvider = Provider<HardwareSnapshot?>((ref) {
  ref.watch(dataRevisionProvider);
  final deviceId = ref.watch(
    sessionControllerProvider.select((state) => state.activeDevice?.id),
  );
  return ref.watch(snapshotRepositoryProvider).latestFor(deviceId);
});

/// 按指标拆分的细粒度 Provider，界面只订阅自己需要的部分。
final cpuMetricProvider = Provider<CpuInfo?>((ref) {
  return ref.watch(latestSnapshotProvider.select((snapshot) => snapshot?.cpu));
});

final memoryMetricProvider = Provider<MemoryInfo?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.memory),
  );
});

final disksProvider = Provider<List<DiskInfo>>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.disks ?? const []),
  );
});

final gpusProvider = Provider<List<GpuInfo>>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.gpus ?? const []),
  );
});

final batteryProvider = Provider<BatteryInfo?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.battery),
  );
});

final warningsProvider = Provider<List<String>>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.warnings ?? const []),
  );
});

final systemInfoProvider = Provider<SystemInfo?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) => snapshot?.system),
  );
});

/// 指定指标的 60 秒历史序列，来自当前设备独立缓存。
final metricHistoryProvider = Provider.family<List<MetricPoint>, MetricKind>((
  ref,
  kind,
) {
  ref.watch(dataRevisionProvider);
  final deviceId = ref.watch(
    sessionControllerProvider.select((state) => state.activeDevice?.id),
  );
  return ref.watch(snapshotRepositoryProvider).metricHistory(deviceId, kind);
});

final cpuHistoryProvider = Provider<List<MetricPoint>>((ref) {
  return ref.watch(metricHistoryProvider(MetricKind.cpuUsage));
});
