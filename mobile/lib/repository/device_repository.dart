import 'dart:convert';

import 'device_config.dart';
import 'key_value_store.dart';

/// 设备配置持久化：设备元数据与令牌分开存储，令牌只写入安全存储键。
class DeviceRepository {
  DeviceRepository(this._store);

  static const String devicesKey = 'pulselink.devices.v1';
  static const String currentDeviceKey = 'pulselink.current_device.v1';
  static const String tokenKeyPrefix = 'pulselink.token.';

  final KeyValueStore _store;

  String tokenKey(String deviceId) => '$tokenKeyPrefix$deviceId';

  Future<List<DeviceConfig>> loadDevices() async {
    final raw = await _store.read(devicesKey);
    if (raw == null || raw.trim().isEmpty) {
      return const <DeviceConfig>[];
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const <DeviceConfig>[];
    }
    if (decoded is! List) {
      return const <DeviceConfig>[];
    }

    final devices = <DeviceConfig>[];
    for (final item in decoded) {
      if (item is! Map) {
        continue;
      }
      try {
        final map = item.cast<String, dynamic>();
        final id = map['id'];
        if (id is! String) {
          continue;
        }
        final token = await _store.read(tokenKey(id)) ?? '';
        devices.add(DeviceConfig.fromMetadataJson(map, token: token));
      } on Object {
        // 跳过损坏的单条配置，避免影响其他设备。
        continue;
      }
    }
    return devices;
  }

  Future<void> saveDevice(DeviceConfig config) async {
    final device = config.validated();
    final existing = await loadDevices();
    final updated = <DeviceConfig>[];
    var replaced = false;
    for (final item in existing) {
      if (item.id == device.id) {
        updated.add(device);
        replaced = true;
      } else {
        updated.add(item);
      }
    }
    if (!replaced) {
      updated.add(device);
    }

    final metadata = updated
        .map((item) => item.toMetadataJson())
        .toList(growable: false);
    await _store.write(devicesKey, jsonEncode(metadata));
    if (device.token.isEmpty) {
      await _store.delete(tokenKey(device.id));
    } else {
      await _store.write(tokenKey(device.id), device.token);
    }
  }

  Future<void> deleteDevice(String deviceId) async {
    final existing = await loadDevices();
    final remaining = existing
        .where((item) => item.id != deviceId)
        .map((item) => item.toMetadataJson())
        .toList(growable: false);
    await _store.write(devicesKey, jsonEncode(remaining));
    await _store.delete(tokenKey(deviceId));
    if (await loadCurrentDeviceId() == deviceId) {
      await setCurrentDeviceId(null);
    }
  }

  Future<String?> loadCurrentDeviceId() => _store.read(currentDeviceKey);

  Future<void> setCurrentDeviceId(String? deviceId) async {
    if (deviceId == null || deviceId.isEmpty) {
      await _store.delete(currentDeviceKey);
    } else {
      await _store.write(currentDeviceKey, deviceId);
    }
  }
}
