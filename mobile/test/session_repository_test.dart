import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/connection_status.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';
import 'package:pulselink_mobile/repository/device_config.dart';
import 'package:pulselink_mobile/repository/device_session_repository.dart';
import 'package:pulselink_mobile/repository/snapshot_cache.dart';

import 'test_support.dart';

void main() {
  DeviceConfig deviceA() => DeviceConfig.create(
    id: 'a',
    name: 'A',
    host: '10.0.0.1',
    port: 8765,
    protocol: 'http',
    token: 'token-a',
    pollIntervalSeconds: 5,
  );
  DeviceConfig deviceB() => DeviceConfig.create(
    id: 'b',
    name: 'B',
    host: '10.0.0.2',
    port: 8765,
    protocol: 'http',
    token: 'token-b',
    pollIntervalSeconds: 2,
  );

  test('切换设备会释放旧定时器，快照缓存按设备隔离', () async {
    final scheduler = FakeTimerScheduler();
    final snapshotsByHost = <String, List<HardwareSnapshot>>{};
    final client = FakeSnapshotClient((config, timeout, token) async {
      final list = snapshotsByHost.putIfAbsent(config.host, () => []);
      final usage = config.host == '10.0.0.1'
          ? 10.0 + list.length
          : 20.0 + list.length;
      list.add(sampleSnapshot(cpuUsage: usage));
      return list.last;
    });
    final snapshotRepository = SnapshotRepository();
    final repository = DeviceSessionRepository(
      client: client,
      snapshots: snapshotRepository,
      timerFactory: scheduler.create,
    );

    repository.start(deviceA(), enabled: true);
    await settle();
    expect(repository.currentStatus.deviceId, 'a');
    expect(repository.currentStatus.connection.phase, ConnectionPhase.online);
    expect(snapshotRepository.latestFor('a')?.cpu.usagePercent, 10);
    expect(scheduler.activeCount, 1);
    expect(scheduler.latestActive.duration, const Duration(seconds: 5));
    expect(client.requests.single.host, '10.0.0.1');

    repository.start(deviceB(), enabled: true);
    await settle();
    expect(repository.currentStatus.deviceId, 'b');
    expect(repository.currentStatus.connection.phase, ConnectionPhase.online);
    expect(snapshotRepository.latestFor('b')?.cpu.usagePercent, 20);
    expect(snapshotRepository.latestFor('a')?.cpu.usagePercent, 10);
    expect(scheduler.activeCount, 1);
    expect(scheduler.latestActive.duration, const Duration(seconds: 2));
    expect(client.requests.map((item) => item.host).toList(), <String>[
      '10.0.0.1',
      '10.0.0.2',
    ]);

    scheduler.fireLatest();
    await settle();
    expect(client.requests.map((item) => item.host).toList(), <String>[
      '10.0.0.1',
      '10.0.0.2',
      '10.0.0.2',
    ]);
    expect(snapshotRepository.latestFor('b')?.cpu.usagePercent, 21);
    expect(snapshotRepository.latestFor('a')?.cpu.usagePercent, 10);
    expect(snapshotRepository.cacheFor('a')?.length, 1);
    expect(snapshotRepository.cacheFor('b')?.length, 2);

    repository.disconnect();
    expect(scheduler.activeCount, 0);
    expect(
      repository.currentStatus.connection.phase,
      ConnectionPhase.disconnected,
    );
    expect(snapshotRepository.latestFor('a')?.cpu.usagePercent, 10);
    expect(repository.currentStatus.deviceId, isNull);
    repository.dispose();
  });

  test('后台暂停/恢复与会话 dispose 取消定时器', () async {
    final scheduler = FakeTimerScheduler();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );
    final repository = DeviceSessionRepository(
      client: client,
      snapshots: SnapshotRepository(),
      timerFactory: scheduler.create,
    );

    repository.start(deviceA(), enabled: true);
    await settle();
    expect(scheduler.activeCount, 1);

    repository.setAppActive(false);
    expect(scheduler.activeCount, 0);
    expect(repository.currentStatus.connection.phase, ConnectionPhase.paused);

    repository.setAppActive(true);
    await settle();
    expect(client.fetchCount, 2);
    expect(scheduler.activeCount, 1);

    repository.dispose();
    expect(scheduler.activeCount, 0);
    await repository.refreshNow();
    expect(client.fetchCount, 2);
  });

  test('启动时 enabled=false 不自动请求，立即刷新可用', () async {
    final scheduler = FakeTimerScheduler();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(cpuUsage: 44),
    );
    final snapshots = SnapshotRepository();
    final repository = DeviceSessionRepository(
      client: client,
      snapshots: snapshots,
      timerFactory: scheduler.create,
    );

    repository.start(deviceA(), enabled: false);
    await settle();
    expect(client.fetchCount, 0);
    expect(repository.currentStatus.connection.phase, ConnectionPhase.paused);
    expect(scheduler.activeCount, 0);

    await repository.refreshNow();
    await settle();
    expect(client.fetchCount, 1);
    expect(snapshots.latestFor('a')?.cpu.usagePercent, 44);
    expect(scheduler.activeCount, 0);
    repository.dispose();
  });
}
