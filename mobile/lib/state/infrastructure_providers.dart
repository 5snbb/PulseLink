import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/snapshot_client.dart';
import '../repository/device_repository.dart';
import '../repository/device_session_repository.dart';
import '../repository/key_value_store.dart';
import '../repository/snapshot_cache.dart';

/// 基础设施 Provider：测试时可 override `keyValueStoreProvider` 与 `snapshotClientProvider`。
final snapshotClientProvider = Provider<SnapshotClient>((ref) {
  final client = HttpSnapshotClient();
  ref.onDispose(client.dispose);
  return client;
});

final keyValueStoreProvider = Provider<KeyValueStore>((ref) {
  return SecureKeyValueStore();
});

final deviceRepositoryProvider = Provider<DeviceRepository>((ref) {
  return DeviceRepository(ref.watch(keyValueStoreProvider));
});

final snapshotRepositoryProvider = Provider<SnapshotRepository>((ref) {
  return SnapshotRepository();
});

final sessionRepositoryProvider = Provider<DeviceSessionRepository>((ref) {
  final repository = DeviceSessionRepository(
    client: ref.watch(snapshotClientProvider),
    snapshots: ref.watch(snapshotRepositoryProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});
