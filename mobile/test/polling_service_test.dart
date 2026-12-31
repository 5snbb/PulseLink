import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/connection_config.dart';
import 'package:pulselink_mobile/connection/connection_status.dart';
import 'package:pulselink_mobile/connection/polling_service.dart';
import 'package:pulselink_mobile/connection/snapshot_client.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';

import 'test_support.dart';

void main() {
  const config = ConnectionConfig(
    host: '192.168.1.10',
    port: 8765,
    protocol: 'http',
    token: 'test-token',
  );
  final fixedNow = DateTime.utc(2026, 1, 1, 12, 0, 0);

  PollingService buildService({
    required FakeSnapshotClient client,
    required FakeTimerScheduler scheduler,
    required List<HardwareSnapshot> snapshots,
    required List<ConnectionStatus> statuses,
    Duration pollInterval = const Duration(seconds: 5),
  }) {
    return PollingService(
      client: client,
      config: config,
      pollInterval: pollInterval,
      timerFactory: scheduler.create,
      clock: () => fixedNow,
      onSnapshot: snapshots.add,
      onStatus: statuses.add,
    );
  }

  test('成功请求更新在线状态并按周期调度下一次请求', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(cpuUsage: 15),
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();

    expect(client.fetchCount, 1);
    expect(snapshots.single.cpu.usagePercent, 15);
    expect(statuses.last.phase, ConnectionPhase.online);
    expect(statuses.last.lastUpdatedAt, fixedNow);
    expect(statuses.last.autoRefreshEnabled, isTrue);
    expect(scheduler.activeCount, 1);
    expect(scheduler.latestActive.duration, const Duration(seconds: 5));

    scheduler.fireLatest();
    await settle();
    expect(client.fetchCount, 2);
    expect(scheduler.activeCount, 1);

    service.dispose();
    expect(scheduler.activeCount, 0);
  });

  test('防重入：请求在途时定时触发与手动刷新不会并发发起新请求', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final completer = Completer<HardwareSnapshot>();
    final client = FakeSnapshotClient(
      (config, timeout, token) => completer.future,
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();
    expect(client.fetchCount, 1);

    final first = service.refreshNow();
    final second = service.refreshNow();
    final third = service.refreshNow();
    await settle();
    expect(client.fetchCount, 1);
    expect(scheduler.activeCount, 0);

    completer.complete(sampleSnapshot(cpuUsage: 33));
    await Future.wait(<Future<void>>[first, second, third]);
    await settle();

    expect(snapshots.single.cpu.usagePercent, 33);
    expect(client.fetchCount, 1);
    expect(scheduler.activeCount, 1);
    service.dispose();
  });

  test('失败后按 1s/2s/4s/… 指数退避并在成功后恢复周期与清零重试次数', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    var calls = 0;
    final client = FakeSnapshotClient((config, timeout, token) async {
      calls += 1;
      if (calls <= 3) {
        throw const SnapshotConnectionException('connection refused');
      }
      return sampleSnapshot(cpuUsage: 20);
    });
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    expect(service.backoffFor(1), const Duration(seconds: 1));
    expect(service.backoffFor(2), const Duration(seconds: 2));
    expect(service.backoffFor(3), const Duration(seconds: 4));
    expect(service.backoffFor(6), const Duration(seconds: 30));
    expect(service.backoffFor(100), const Duration(seconds: 30));

    service.setEnabled(true);
    await settle();
    expect(statuses.last.phase, ConnectionPhase.retrying);
    expect(statuses.last.retryAttempt, 1);
    expect(statuses.last.errorMessage, contains('connection refused'));
    expect(scheduler.latestActive.duration, const Duration(seconds: 1));

    scheduler.fireLatest();
    await settle();
    expect(statuses.last.retryAttempt, 2);
    expect(scheduler.latestActive.duration, const Duration(seconds: 2));

    scheduler.fireLatest();
    await settle();
    expect(statuses.last.retryAttempt, 3);
    expect(scheduler.latestActive.duration, const Duration(seconds: 4));

    scheduler.fireLatest();
    await settle();
    expect(calls, 4);
    expect(snapshots, hasLength(1));
    expect(statuses.last.phase, ConnectionPhase.online);
    expect(statuses.last.retryAttempt, 0);
    expect(statuses.last.errorMessage, isNull);
    expect(scheduler.latestActive.duration, const Duration(seconds: 5));
    expect(scheduler.firedDurations, const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ]);

    service.dispose();
  });

  test('持续失败时退避封顶 30 秒', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final client = FakeSnapshotClient((config, timeout, token) async {
      throw const SnapshotTimeoutException('timeout');
    });
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    for (var i = 0; i < 7; i += 1) {
      await settle();
      if (i < 6) {
        scheduler.fireLatest();
      }
    }
    expect(scheduler.scheduledDurations, const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 16),
      Duration(seconds: 30),
      Duration(seconds: 30),
    ]);
    service.dispose();
  });

  test('暂停/后台/断开取消定时器与在途请求，旧结果不回调', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final completer = Completer<HardwareSnapshot>();
    final client = FakeSnapshotClient(
      (config, timeout, token) => completer.future,
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();
    expect(client.fetchCount, 1);
    final token = client.cancelTokens.single!;
    expect(token.isCancelled, isFalse);

    service.setEnabled(false);
    expect(token.isCancelled, isTrue);
    expect(statuses.last.phase, ConnectionPhase.paused);
    expect(statuses.last.isFetching, isFalse);

    completer.complete(sampleSnapshot());
    await settle();
    expect(snapshots, isEmpty);
    expect(statuses.last.phase, ConnectionPhase.paused);

    service.setEnabled(true);
    await settle();
    expect(client.fetchCount, 2);
    service.dispose();
  });

  test('App 后台暂停、回前台按配置恢复', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();
    expect(client.fetchCount, 1);
    expect(scheduler.activeCount, 1);

    service.setAppActive(false);
    expect(scheduler.activeCount, 0);
    expect(statuses.last.phase, ConnectionPhase.paused);
    await settle();
    expect(client.fetchCount, 1);

    service.setAppActive(true);
    await settle();
    expect(client.fetchCount, 2);
    expect(statuses.last.phase, ConnectionPhase.online);
    expect(scheduler.activeCount, 1);
    service.dispose();
  });

  test('dispose 后取消定时器且不再发起请求', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();
    expect(scheduler.activeCount, 1);
    final statusCount = statuses.length;
    service.dispose();
    expect(scheduler.activeCount, 0);

    await service.refreshNow();
    await settle();
    expect(client.fetchCount, 1);
    expect(statuses.length, statusCount);
    expect(snapshots, hasLength(1));
  });

  test('更新周期会按新周期重新调度', () async {
    final scheduler = FakeTimerScheduler();
    final snapshots = <HardwareSnapshot>[];
    final statuses = <ConnectionStatus>[];
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );
    final service = buildService(
      client: client,
      scheduler: scheduler,
      snapshots: snapshots,
      statuses: statuses,
    );

    service.setEnabled(true);
    await settle();
    expect(scheduler.latestActive.duration, const Duration(seconds: 5));
    service.setInterval(const Duration(seconds: 10));
    expect(scheduler.activeCount, 1);
    expect(scheduler.latestActive.duration, const Duration(seconds: 10));
    service.dispose();
  });
}
