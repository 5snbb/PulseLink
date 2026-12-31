import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/snapshot_models.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';
import 'package:pulselink_mobile/state/providers.dart';

import 'test_support.dart';

void main() {
  test('控制器完成保存/连接/立即刷新，并按设备隔离指标与历史', () async {
    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient((config, timeout, token) async {
      final usage = config.host == '10.0.0.1' ? 11.0 : 22.0;
      return sampleSnapshot(cpuUsage: usage, cpuTemperature: null);
    });
    final container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        snapshotClientProvider.overrideWithValue(client),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(sessionControllerProvider, (_, _) {});
    addTearDown(subscription.close);

    final controller = container.read(sessionControllerProvider.notifier);
    await controller.load();
    expect(container.read(initializedProvider), isTrue);
    expect(container.read(devicesProvider), isEmpty);
    expect(container.read(cpuMetricProvider), isNull);

    await controller.saveDevice(
      id: 'a',
      name: 'A',
      host: '10.0.0.1',
      port: 8765,
      protocol: 'http',
      token: 'token-a',
      pollIntervalSeconds: 5,
    );
    expect(container.read(activeDeviceProvider)?.id, 'a');
    controller.setAutoRefresh(false);
    await controller.refreshNow();
    await settle();

    expect(client.fetchCount, 1);
    expect(container.read(cpuMetricProvider)?.usagePercent, 11.0);
    expect(container.read(memoryMetricProvider)?.usagePercent, 50.0);
    expect(container.read(cpuHistoryProvider), hasLength(1));
    expect(container.read(cpuHistoryProvider).single.value, 11.0);
    expect(
      container
          .read(metricHistoryProvider(MetricKind.cpuTemperature))
          .single
          .value,
      isNull,
    );

    await controller.saveDevice(
      id: 'b',
      name: 'B',
      host: '10.0.0.2',
      port: 8765,
      protocol: 'http',
      token: 'token-b',
      pollIntervalSeconds: 10,
    );
    expect(container.read(activeDeviceProvider)?.id, 'b');
    // 新设备没有缓存，不能显示旧设备 A 的数据。
    expect(container.read(cpuMetricProvider), isNull);
    expect(container.read(cpuHistoryProvider), isEmpty);

    controller.setAutoRefresh(false);
    await controller.refreshNow();
    await settle();
    expect(container.read(cpuMetricProvider)?.usagePercent, 22.0);
    expect(container.read(cpuHistoryProvider).single.value, 22.0);

    await controller.selectDevice('a');
    expect(container.read(activeDeviceProvider)?.id, 'a');
    expect(container.read(cpuMetricProvider)?.usagePercent, 11.0);
    expect(container.read(cpuHistoryProvider).single.value, 11.0);

    await controller.deleteDevice('b');
    expect(
      container.read(devicesProvider).map((device) => device.id).toList(),
      <String>['a'],
    );
    await controller.setPollInterval(30);
    expect(container.read(activeDeviceProvider)?.pollIntervalSeconds, 30);
    // 令牌只写入安全存储键，元数据中不出现明文。
    expect(
      store.snapshot.values.any((value) => value.contains('token-a')),
      isTrue,
    );
    expect(
      store.snapshot[DeviceRepositoryKeys.devices]?.contains('token-a'),
      isFalse,
    );

    controller.disconnect();
    expect(container.read(connectionStatusProvider).phase.name, 'disconnected');
    expect(container.read(cpuMetricProvider)?.usagePercent, 11.0);
  });
}

/// 测试中引用与实现一致的存储键常量，避免硬编码错误。
class DeviceRepositoryKeys {
  static const String devices = 'pulselink.devices.v1';
}
