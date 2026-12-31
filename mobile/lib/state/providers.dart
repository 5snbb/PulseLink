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

/// 主 GPU：横屏焦点卡与状态带统一读取第一块 GPU，避免同一份快照重复订阅。
final primaryGpuProvider = Provider<GpuInfo?>((ref) {
  return ref.watch(
    gpusProvider.select((gpus) => gpus.isEmpty ? null : gpus.first),
  );
});

/// GPU 使用率的最近 60 秒时间序列，直接读取现有每设备缓存样本。
final gpuUsageHistoryProvider = Provider<List<MetricPoint>>((ref) {
  ref.watch(dataRevisionProvider);
  final deviceId = ref.watch(
    sessionControllerProvider.select((state) => state.activeDevice?.id),
  );
  final samples = ref.watch(snapshotRepositoryProvider).samplesFor(deviceId);
  return samples
      .map(
        (sample) => MetricPoint(
          timestamp: sample.receivedAt,
          value: sample.snapshot.gpus.isEmpty
              ? null
              : sample.snapshot.gpus.first.usagePercent,
        ),
      )
      .toList(growable: false);
});

/// 内存已用字节的最近 60 秒时间序列，直接读取现有每设备缓存样本。
final memoryUsedBytesHistoryProvider = Provider<List<MetricPoint>>((ref) {
  ref.watch(dataRevisionProvider);
  final deviceId = ref.watch(
    sessionControllerProvider.select((state) => state.activeDevice?.id),
  );
  final samples = ref.watch(snapshotRepositoryProvider).samplesFor(deviceId);
  return samples
      .map(
        (sample) => MetricPoint(
          timestamp: sample.receivedAt,
          value: sample.snapshot.memory.usedBytes.toDouble(),
        ),
      )
      .toList(growable: false);
});
