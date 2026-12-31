import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';
import 'package:pulselink_mobile/repository/snapshot_cache.dart';

import 'test_support.dart';

void main() {
  final base = DateTime.utc(2026, 1, 1, 12, 0, 0);

  group('60 秒时间窗口缓存', () {
    test('超过 60 秒的样本在下次写入时淘汰，边界保留', () {
      final cache = DeviceSnapshotCache();
      final s0 = sampleSnapshot(cpuUsage: 10);
      final s30 = sampleSnapshot(cpuUsage: 20);
      final s60 = sampleSnapshot(cpuUsage: 30);
      final s61 = sampleSnapshot(cpuUsage: 40);

      cache.add(s0, base);
      cache.add(s30, base.add(const Duration(seconds: 30)));
      cache.add(s60, base.add(const Duration(seconds: 60)));
      expect(cache.samples, hasLength(3));
      expect(cache.samples.first.receivedAt, base);

      cache.add(s61, base.add(const Duration(seconds: 61)));
      expect(cache.samples, hasLength(3));
      expect(
        cache.samples.first.receivedAt,
        base.add(const Duration(seconds: 30)),
      );
      expect(cache.latest, same(s61));
      expect(cache.latestReceivedAt, base.add(const Duration(seconds: 61)));
    });

    test('相同时间窗口内持续写入保持最新数据', () {
      final cache = DeviceSnapshotCache();
      for (var second = 0; second <= 120; second += 5) {
        cache.add(
          sampleSnapshot(cpuUsage: second.toDouble()),
          base.add(Duration(seconds: second)),
        );
      }
      expect(cache.samples.length, 13);
      expect(cache.latest?.cpu.usagePercent, 120);
      expect(
        cache.samples.first.receivedAt,
        base.add(const Duration(seconds: 60)),
      );
    });
  });

  group('多设备隔离', () {
    test('不同设备快照与历史互不串扰，删除只影响目标设备', () {
      final repository = SnapshotRepository();
      final t0 = base;
      final t1 = base.add(const Duration(seconds: 10));

      repository.addSnapshot(
        'device-a',
        sampleSnapshot(cpuUsage: 11, cpuTemperature: 40),
        now: t0,
      );
      repository.addSnapshot(
        'device-b',
        sampleSnapshot(cpuUsage: 22, cpuTemperature: null),
        now: t0,
      );
      repository.addSnapshot(
        'device-a',
        sampleSnapshot(cpuUsage: 12, cpuTemperature: 41),
        now: t1,
      );

      expect(repository.latestFor('device-a')?.cpu.usagePercent, 12);
      expect(repository.latestFor('device-b')?.cpu.usagePercent, 22);
      expect(repository.cacheFor('device-a')?.length, 2);
      expect(repository.cacheFor('device-b')?.length, 1);
      expect(repository.latestFor('unknown'), isNull);
      expect(repository.samplesFor(null), isEmpty);

      final historyA = repository.metricHistory(
        'device-a',
        MetricKind.cpuUsage,
      );
      expect(historyA.map((point) => point.value), <double>[11, 12]);
      expect(historyA.first.timestamp, t0);
      final tempA = repository.metricHistory(
        'device-a',
        MetricKind.cpuTemperature,
      );
      expect(tempA.map((point) => point.value), <double>[40, 41]);
      final tempB = repository.metricHistory(
        'device-b',
        MetricKind.cpuTemperature,
      );
      expect(tempB.single.value, isNull);

      repository.removeDevice('device-a');
      expect(repository.latestFor('device-a'), isNull);
      expect(repository.latestFor('device-b')?.cpu.usagePercent, 22);
      expect(repository.cacheFor('device-b')?.length, 1);
    });

    test('每个设备独立按 60 秒窗口淘汰', () {
      final repository = SnapshotRepository();
      repository.addSnapshot(
        'device-a',
        sampleSnapshot(cpuUsage: 11),
        now: base,
      );
      repository.addSnapshot(
        'device-b',
        sampleSnapshot(cpuUsage: 22),
        now: base.add(const Duration(seconds: 70)),
      );
      repository.addSnapshot(
        'device-a',
        sampleSnapshot(cpuUsage: 12),
        now: base.add(const Duration(seconds: 61)),
      );

      expect(repository.cacheFor('device-a')?.length, 1);
      expect(repository.cacheFor('device-a')?.latest?.cpu.usagePercent, 12);
      expect(repository.cacheFor('device-b')?.length, 1);
      expect(repository.cacheFor('device-b')?.latest?.cpu.usagePercent, 22);
    });
  });
}
