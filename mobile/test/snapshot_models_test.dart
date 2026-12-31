import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';

import 'test_support.dart';

void main() {
  group('HardwareSnapshot 解析', () {
    test('正确解析完整快照与单位字段', () {
      final snapshot = HardwareSnapshot.fromJson(
        sampleSnapshotJson(
          cpuUsage: 37.5,
          cpuTemperature: null,
          memoryUsage: 62.25,
        ),
      );

      expect(snapshot.collectedAtUnixMs, 1700000000000);
      expect(snapshot.cpu.usagePercent, 37.5);
      expect(snapshot.cpu.frequencyMhz, 3600);
      expect(snapshot.cpu.temperatureC, isNull);
      expect(snapshot.cpu.temperatureSource, isNull);
      expect(snapshot.memory.usagePercent, 62.25);
      expect(snapshot.memory.totalBytes, 16 * 1024 * 1024 * 1024);
      expect(snapshot.disks.single.mountPoint, 'C:\\');
      expect(snapshot.gpus.single.usagePercent, isNull);
      expect(snapshot.gpus.single.vramTotalBytes, isNull);
      expect(snapshot.battery, isNull);
      expect(snapshot.warnings, <String>['temperature disabled']);
    });

    test('缺失可选字段时保持 null/空集合，不伪造 0', () {
      final json = <String, dynamic>{
        'collected_at_unix_ms': 1234,
        'system': <String, dynamic>{'os_name': 'Linux', 'arch': 'x86_64'},
        'cpu': <String, dynamic>{'usage_percent': 0},
        'memory': <String, dynamic>{
          'total_bytes': 10,
          'used_bytes': 5,
          'available_bytes': 5,
          'usage_percent': 50,
        },
      };

      final snapshot = HardwareSnapshot.fromJson(json);
      expect(snapshot.cpu.temperatureC, isNull);
      expect(snapshot.cpu.temperatureSource, isNull);
      expect(snapshot.cpu.physicalCores, isNull);
      expect(snapshot.cpu.frequencyMhz, isNull);
      expect(snapshot.cpu.perCoreUsagePercent, isEmpty);
      expect(snapshot.disks, isEmpty);
      expect(snapshot.gpus, isEmpty);
      expect(snapshot.battery, isNull);
      expect(snapshot.warnings, isEmpty);
      expect(snapshot.system.osVersion, isNull);
      expect(snapshot.system.uptimeSecs, 0);
    });

    test('GPU 缺失显存/温度为 null 且可解析电池', () {
      final json = sampleSnapshotJson();
      json['gpus'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'GPU',
          'usage_percent': null,
          'vram_total_bytes': null,
          'vram_used_bytes': null,
          'temperature_c': null,
          'temperature_source': null,
        },
      ];
      json['battery'] = <String, dynamic>{
        'name': null,
        'percentage': 80,
        'charging': true,
        'plugged_in': true,
        'time_to_empty_secs': null,
        'time_to_full_secs': null,
        'health_percent': null,
      };

      final snapshot = HardwareSnapshot.fromJson(json);
      expect(snapshot.gpus.single.vramTotalBytes, isNull);
      expect(snapshot.gpus.single.vramUsedBytes, isNull);
      expect(snapshot.gpus.single.temperatureC, isNull);
      expect(snapshot.battery?.percentage, 80);
      expect(snapshot.battery?.charging, isTrue);
    });

    test('关键字段缺失或类型错误抛出 SnapshotParseException', () {
      expect(
        () => HardwareSnapshot.fromJson(<String, dynamic>{}),
        throwsA(isA<SnapshotParseException>()),
      );

      final missingUsage = sampleSnapshotJson();
      (missingUsage['cpu'] as Map<String, dynamic>).remove('usage_percent');
      expect(
        () => HardwareSnapshot.fromJson(missingUsage),
        throwsA(isA<SnapshotParseException>()),
      );

      final badWarnings = sampleSnapshotJson();
      badWarnings['warnings'] = 'not-a-list';
      expect(
        () => HardwareSnapshot.fromJson(badWarnings),
        throwsA(isA<SnapshotParseException>()),
      );
    });

    test('指标提取保留空值为 null', () {
      final withTemp = sampleSnapshot(
        cpuTemperature: 55.5,
        gpus: const <GpuInfo>[
          GpuInfo(
            name: 'GPU',
            vendor: null,
            usagePercent: null,
            vramTotalBytes: null,
            vramUsedBytes: null,
            temperatureC: 61,
            temperatureSource: 'nvml',
          ),
        ],
      );
      expect(MetricKind.cpuUsage.valueOf(withTemp), 12.5);
      expect(MetricKind.memoryUsage.valueOf(withTemp), 50);
      expect(MetricKind.cpuTemperature.valueOf(withTemp), 55.5);
      expect(MetricKind.gpuTemperature.valueOf(withTemp), 61);

      final noTemp = sampleSnapshot();
      expect(MetricKind.cpuTemperature.valueOf(noTemp), isNull);
      expect(MetricKind.gpuTemperature.valueOf(noTemp), isNull);
      final noGpu = sampleSnapshot(gpus: const <GpuInfo>[]);
      expect(MetricKind.gpuTemperature.valueOf(noGpu), isNull);
    });
  });
}
