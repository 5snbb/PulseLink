import '../connection/snapshot_models.dart';

/// 缓存中的一个采样点（接收时间由本机时钟记录，避免电脑时钟漂移影响窗口）。
class CachedSample {
  const CachedSample({required this.receivedAt, required this.snapshot});

  final DateTime receivedAt;
  final HardwareSnapshot snapshot;
}

/// 单设备最近 60 秒缓存。
///
/// 淘汰策略：时间窗口（默认 60 秒，含边界）。每次写入时以本次接收时间为基准，
/// 删除 `receivedAt` 早于 `now - 60s` 的样本；不会用 0 填充缺失指标。
class DeviceSnapshotCache {
  DeviceSnapshotCache({this.window = const Duration(seconds: 60)});

  final Duration window;
  final List<CachedSample> _samples = <CachedSample>[];
  HardwareSnapshot? _latest;
  DateTime? _latestReceivedAt;

  HardwareSnapshot? get latest => _latest;

  DateTime? get latestReceivedAt => _latestReceivedAt;

  List<CachedSample> get samples => List<CachedSample>.unmodifiable(_samples);

  void add(HardwareSnapshot snapshot, DateTime now) {
    prune(now);
    _samples.add(CachedSample(receivedAt: now, snapshot: snapshot));
    _latest = snapshot;
    _latestReceivedAt = now;
  }

  /// 删除窗口外样本。
  void prune(DateTime now) {
    final cutoff = now.subtract(window);
    _samples.removeWhere((sample) => sample.receivedAt.isBefore(cutoff));
  }

  int get length => _samples.length;
}

/// 按设备 ID 隔离的快照仓储：最近快照与 60 秒窗口互不串扰。
class SnapshotRepository {
  final Map<String, DeviceSnapshotCache> _caches =
      <String, DeviceSnapshotCache>{};
  final Duration window;

  SnapshotRepository({this.window = const Duration(seconds: 60)});

  void addSnapshot(
    String deviceId,
    HardwareSnapshot snapshot, {
    DateTime? now,
  }) {
    final cache = _caches.putIfAbsent(
      deviceId,
      () => DeviceSnapshotCache(window: window),
    );
    cache.add(snapshot, now ?? DateTime.now());
  }

  DeviceSnapshotCache? cacheFor(String? deviceId) {
    if (deviceId == null) {
      return null;
    }
    return _caches[deviceId];
  }

  HardwareSnapshot? latestFor(String? deviceId) => cacheFor(deviceId)?.latest;

  List<CachedSample> samplesFor(String? deviceId) {
    return cacheFor(deviceId)?.samples ?? const <CachedSample>[];
  }

  List<MetricPoint> metricHistory(String? deviceId, MetricKind kind) {
    return samplesFor(deviceId)
        .map(
          (sample) => MetricPoint(
            timestamp: sample.receivedAt,
            value: kind.valueOf(sample.snapshot),
          ),
        )
        .toList(growable: false);
  }

  void removeDevice(String deviceId) {
    _caches.remove(deviceId);
  }

  void clear() {
    _caches.clear();
  }
}
