import 'dart:async';

import 'package:pulselink_mobile/connection/cancel_token.dart';
import 'package:pulselink_mobile/connection/connection_config.dart';
import 'package:pulselink_mobile/connection/snapshot_client.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';

HardwareSnapshot sampleSnapshot({
  int collectedAtUnixMs = 1700000000000,
  double cpuUsage = 12.5,
  double? cpuTemperature,
  double memoryUsage = 50,
  List<String> warnings = const <String>['温度采集后端默认关闭'],
  List<GpuInfo> gpus = const <GpuInfo>[
    GpuInfo(
      name: 'Test GPU',
      vendor: 'Test',
      usagePercent: null,
      vramTotalBytes: null,
      vramUsedBytes: null,
      temperatureC: null,
      temperatureSource: null,
    ),
  ],
}) {
  return HardwareSnapshot(
    collectedAtUnixMs: collectedAtUnixMs,
    system: const SystemInfo(
      osName: 'Windows',
      osVersion: '11',
      kernelVersion: null,
      arch: 'x86_64',
      uptimeSecs: 100,
    ),
    cpu: CpuInfo(
      model: 'Test CPU',
      physicalCores: 4,
      logicalCores: 8,
      frequencyMhz: 3600,
      usagePercent: cpuUsage,
      perCoreUsagePercent: const <double>[10, 15],
      temperatureC: cpuTemperature,
      temperatureSource: cpuTemperature == null ? null : 'nvml',
    ),
    memory: MemoryInfo(
      totalBytes: 16 * 1024 * 1024 * 1024,
      usedBytes: 8 * 1024 * 1024 * 1024,
      availableBytes: 8 * 1024 * 1024 * 1024,
      swapTotalBytes: 0,
      swapUsedBytes: 0,
      usagePercent: memoryUsage,
      swapUsagePercent: 0,
    ),
    disks: const <DiskInfo>[
      DiskInfo(
        name: 'C',
        mountPoint: 'C:\\',
        fileSystem: 'NTFS',
        totalBytes: 1000,
        availableBytes: 400,
        usedBytes: 600,
        usagePercent: 60,
      ),
    ],
    gpus: gpus,
    battery: null,
    warnings: warnings,
  );
}

Map<String, dynamic> sampleSnapshotJson({
  double cpuUsage = 12.5,
  double? cpuTemperature,
  double memoryUsage = 50,
  List<String> warnings = const <String>['temperature disabled'],
}) {
  return <String, dynamic>{
    'collected_at_unix_ms': 1700000000000,
    'system': <String, dynamic>{
      'os_name': 'Windows',
      'os_version': '11',
      'kernel_version': null,
      'arch': 'x86_64',
      'uptime_secs': 100,
    },
    'cpu': <String, dynamic>{
      'model': 'Test CPU',
      'physical_cores': 4,
      'logical_cores': 8,
      'frequency_mhz': 3600,
      'usage_percent': cpuUsage,
      'per_core_usage_percent': <double>[10, 15],
      'temperature_c': cpuTemperature,
      'temperature_source': cpuTemperature == null ? null : 'nvml',
    },
    'memory': <String, dynamic>{
      'total_bytes': 16 * 1024 * 1024 * 1024,
      'used_bytes': 8 * 1024 * 1024 * 1024,
      'available_bytes': 8 * 1024 * 1024 * 1024,
      'swap_total_bytes': 0,
      'swap_used_bytes': 0,
      'usage_percent': memoryUsage,
      'swap_usage_percent': 0,
    },
    'disks': <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'C',
        'mount_point': 'C:\\',
        'file_system': 'NTFS',
        'total_bytes': 1000,
        'available_bytes': 400,
        'used_bytes': 600,
        'usage_percent': 60,
      },
    ],
    'gpus': <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'Test GPU',
        'vendor': 'Test',
        'usage_percent': null,
        'vram_total_bytes': null,
        'vram_used_bytes': null,
        'temperature_c': null,
        'temperature_source': null,
      },
    ],
    'battery': null,
    'warnings': warnings,
  };
}

class FakeSnapshotClient implements SnapshotClient {
  FakeSnapshotClient(this.handler);

  Future<HardwareSnapshot> Function(
    ConnectionConfig config,
    Duration timeout,
    CancelToken? cancelToken,
  )
  handler;

  int fetchCount = 0;
  final List<ConnectionConfig> requests = <ConnectionConfig>[];
  final List<CancelToken?> cancelTokens = <CancelToken?>[];
  int cancelPendingCount = 0;
  int disposeCount = 0;

  @override
  Future<HardwareSnapshot> fetchSnapshot(
    ConnectionConfig config, {
    Duration timeout = const Duration(seconds: 5),
    CancelToken? cancelToken,
  }) {
    fetchCount += 1;
    requests.add(config);
    cancelTokens.add(cancelToken);
    return handler(config, timeout, cancelToken);
  }

  @override
  void cancelPending() {
    cancelPendingCount += 1;
  }

  @override
  void dispose() {
    disposeCount += 1;
  }
}

class FakeTimer implements Timer {
  FakeTimer(this.duration, this._callback, this._scheduler);

  final Duration duration;
  final void Function() _callback;
  final FakeTimerScheduler _scheduler;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) {
      return;
    }
    _active = false;
    _tick += 1;
    _scheduler._firedDurations.add(duration);
    _callback();
  }
}

class FakeTimerScheduler {
  final List<FakeTimer> timers = <FakeTimer>[];
  final List<Duration> scheduledDurations = <Duration>[];
  final List<Duration> _firedDurations = <Duration>[];

  Timer create(Duration duration, void Function() callback) {
    final timer = FakeTimer(duration, callback, this);
    timers.add(timer);
    scheduledDurations.add(duration);
    return timer;
  }

  List<FakeTimer> get activeTimers =>
      timers.where((timer) => timer.isActive).toList(growable: false);

  int get activeCount => activeTimers.length;

  FakeTimer get latestActive {
    final active = activeTimers;
    if (active.isEmpty) {
      throw StateError('没有活动定时器');
    }
    return active.last;
  }

  List<Duration> get firedDurations =>
      List<Duration>.unmodifiable(_firedDurations);

  void fireLatest() {
    latestActive.fire();
  }
}

Future<void> settle() async {
  for (var i = 0; i < 8; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}
