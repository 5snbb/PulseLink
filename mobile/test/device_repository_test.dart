import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/repository/device_config.dart';
import 'package:pulselink_mobile/repository/device_repository.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';

void main() {
  test('令牌存入独立安全存储键，不出现在设备元数据 JSON 中', () async {
    final store = InMemoryKeyValueStore();
    final repository = DeviceRepository(store);
    final device = DeviceConfig.create(
      id: 'device-1',
      name: '书房电脑',
      host: '192.168.1.20',
      port: 8765,
      protocol: 'http',
      token: 'super-secret-token',
      pollIntervalSeconds: 10,
    );

    await repository.saveDevice(device);

    final rawMetadata = store.snapshot[DeviceRepository.devicesKey];
    expect(rawMetadata, isNotNull);
    expect(rawMetadata, isNot(contains('super-secret-token')));
    expect(
      store.snapshot[repository.tokenKey('device-1')],
      'super-secret-token',
    );

    final decoded = jsonDecode(rawMetadata!) as List<dynamic>;
    expect((decoded.single as Map<String, dynamic>)['host'], '192.168.1.20');
    expect(
      (decoded.single as Map<String, dynamic>).containsKey('token'),
      isFalse,
    );

    final loaded = await repository.loadDevices();
    expect(loaded, hasLength(1));
    expect(loaded.single.token, 'super-secret-token');
    expect(loaded.single.pollIntervalSeconds, 10);
  });

  test('保存、更新、切换当前设备与删除设备', () async {
    final store = InMemoryKeyValueStore();
    final repository = DeviceRepository(store);
    final first = DeviceConfig.create(
      id: 'a',
      name: 'A',
      host: '10.0.0.1',
      port: 8765,
      protocol: 'http',
      token: 'token-a',
    );
    final second = DeviceConfig.create(
      id: 'b',
      name: 'B',
      host: '10.0.0.2',
      port: 8766,
      protocol: 'https',
      token: 'token-b',
      pollIntervalSeconds: 30,
    );

    await repository.saveDevice(first);
    await repository.saveDevice(second);
    await repository.setCurrentDeviceId('b');
    expect(await repository.loadCurrentDeviceId(), 'b');
    expect(await repository.loadDevices(), hasLength(2));

    final updated = first.copyWith(name: 'A2', token: 'token-a2');
    await repository.saveDevice(updated);
    final loaded = await repository.loadDevices();
    expect(loaded.firstWhere((item) => item.id == 'a').name, 'A2');
    expect(loaded.firstWhere((item) => item.id == 'a').token, 'token-a2');

    await repository.deleteDevice('b');
    expect(await repository.loadCurrentDeviceId(), isNull);
    expect(await repository.loadDevices(), hasLength(1));
    expect(store.snapshot.containsKey(repository.tokenKey('b')), isFalse);
  });

  test('设备配置校验与令牌为空时清理旧令牌', () async {
    expect(
      () => DeviceConfig.create(
        id: 'x',
        name: 'x',
        host: '10.0.0.1',
        port: 70000,
        protocol: 'http',
        token: '',
      ),
      throwsArgumentError,
    );
    expect(
      () => DeviceConfig.create(
        id: 'x',
        name: 'x',
        host: '10.0.0.1',
        port: 8765,
        protocol: 'ftp',
        token: '',
      ),
      throwsArgumentError,
    );
    expect(
      () => DeviceConfig.create(
        id: 'x',
        name: 'x',
        host: '10.0.0.1',
        port: 8765,
        protocol: 'http',
        token: '',
        pollIntervalSeconds: 7,
      ),
      throwsArgumentError,
    );

    final store = InMemoryKeyValueStore();
    final repository = DeviceRepository(store);
    final withToken = DeviceConfig.create(
      id: 'x',
      name: 'x',
      host: '10.0.0.1',
      port: 8765,
      protocol: 'http',
      token: 'secret',
    );
    await repository.saveDevice(withToken);
    await repository.saveDevice(withToken.copyWith(token: ''));
    expect(store.snapshot.containsKey(repository.tokenKey('x')), isFalse);
    final loaded = await repository.loadDevices();
    expect(loaded.single.token, isEmpty);
  });
}
