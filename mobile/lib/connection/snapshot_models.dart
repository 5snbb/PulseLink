// 电脑端硬件快照协议模型与解析。
//
// 字段名与 `agent/src/hardware/types.rs` 的 serde JSON 输出保持一致：
// - 容量单位为 bytes，频率为 MHz，温度为 °C，百分比为 0–100；
// - 可选温度、显存、物理核心数、风扇等使用 `null` 表示“未获取”，禁止用 0 冒充。
// - 解析失败抛出 [SnapshotParseException]，由连接层转换为用户可读错误。

class SnapshotParseException implements Exception {
  const SnapshotParseException(this.message);

  final String message;

  @override
  String toString() => 'SnapshotParseException: $message';
}

class HardwareSnapshot {
  const HardwareSnapshot({
    required this.collectedAtUnixMs,
    required this.system,
    required this.cpu,
    required this.memory,
    required this.disks,
    required this.gpus,
    required this.battery,
    required this.warnings,
  });

  final int collectedAtUnixMs;
  final SystemInfo system;
  final CpuInfo cpu;
  final MemoryInfo memory;
  final List<DiskInfo> disks;
  final List<GpuInfo> gpus;
  final BatteryInfo? battery;
  final List<String> warnings;

  DateTime get collectedAt =>
      DateTime.fromMillisecondsSinceEpoch(collectedAtUnixMs, isUtc: true);

  factory HardwareSnapshot.fromJson(Map<String, dynamic> json) {
    final collectedAtRaw = json['collected_at_unix_ms'];
    if (collectedAtRaw is! num) {
      throw const SnapshotParseException('缺少有效字段 collected_at_unix_ms');
    }

    final systemRaw = json['system'];
    final cpuRaw = json['cpu'];
    final memoryRaw = json['memory'];
    if (systemRaw is! Map || cpuRaw is! Map || memoryRaw is! Map) {
      throw const SnapshotParseException('快照缺少 system/cpu/memory 字段');
    }

    final diskList = _parseList(json['disks'], 'disks')
        .map((item) => DiskInfo.fromJson(_asMap(item, 'disks[]')))
        .toList(growable: false);
    final gpuList = _parseList(json['gpus'], 'gpus')
        .map((item) => GpuInfo.fromJson(_asMap(item, 'gpus[]')))
        .toList(growable: false);

    final batteryRaw = json['battery'];
    final warningsRaw = json['warnings'];
    final warnings = warningsRaw == null
        ? const <String>[]
        : warningsRaw is List
        ? warningsRaw.whereType<String>().toList(growable: false)
        : throw const SnapshotParseException('warnings 必须是字符串数组');

    return HardwareSnapshot(
      collectedAtUnixMs: collectedAtRaw.toInt(),
      system: SystemInfo.fromJson(systemRaw.cast<String, dynamic>()),
      cpu: CpuInfo.fromJson(cpuRaw.cast<String, dynamic>()),
      memory: MemoryInfo.fromJson(memoryRaw.cast<String, dynamic>()),
      disks: diskList,
      gpus: gpuList,
      battery: batteryRaw == null
          ? null
          : BatteryInfo.fromJson(_asMap(batteryRaw, 'battery')),
      warnings: warnings,
    );
  }
}

class SystemInfo {
  const SystemInfo({
    required this.osName,
    required this.osVersion,
    required this.kernelVersion,
    required this.arch,
    required this.uptimeSecs,
  });

  final String osName;
  final String? osVersion;
  final String? kernelVersion;
  final String arch;
  final int uptimeSecs;

  factory SystemInfo.fromJson(Map<String, dynamic> json) {
    return SystemInfo(
      osName: _optionalString(json, 'os_name') ?? '未知',
      osVersion: _optionalString(json, 'os_version'),
      kernelVersion: _optionalString(json, 'kernel_version'),
      arch: _optionalString(json, 'arch') ?? '未知',
      uptimeSecs: _optionalInt(json, 'uptime_secs') ?? 0,
    );
  }
}

class CpuInfo {
  const CpuInfo({
    required this.model,
    required this.physicalCores,
    required this.logicalCores,
    required this.frequencyMhz,
    required this.usagePercent,
    required this.perCoreUsagePercent,
    required this.temperatureC,
    required this.temperatureSource,
  });

  final String model;
  final int? physicalCores;
  final int logicalCores;
  final int? frequencyMhz;
  final double usagePercent;
  final List<double> perCoreUsagePercent;
  final double? temperatureC;
  final String? temperatureSource;

  factory CpuInfo.fromJson(Map<String, dynamic> json) {
    final perCoreRaw = json['per_core_usage_percent'];
    final perCore = perCoreRaw is List
        ? perCoreRaw
              .whereType<num>()
              .map((value) => value.toDouble())
              .toList(growable: false)
        : const <double>[];

    return CpuInfo(
      model: _optionalString(json, 'model') ?? '未知',
      physicalCores: _optionalInt(json, 'physical_cores'),
      logicalCores: _optionalInt(json, 'logical_cores') ?? 0,
      frequencyMhz: _optionalInt(json, 'frequency_mhz'),
      usagePercent: _requiredDouble(json, 'usage_percent'),
      perCoreUsagePercent: perCore,
      temperatureC: _optionalDouble(json, 'temperature_c'),
      temperatureSource: _optionalString(json, 'temperature_source'),
    );
  }
}

class MemoryInfo {
  const MemoryInfo({
    required this.totalBytes,
    required this.usedBytes,
    required this.availableBytes,
    required this.swapTotalBytes,
    required this.swapUsedBytes,
    required this.usagePercent,
    required this.swapUsagePercent,
  });

  final int totalBytes;
  final int usedBytes;
  final int availableBytes;
  final int swapTotalBytes;
  final int swapUsedBytes;
  final double usagePercent;
  final double swapUsagePercent;

  factory MemoryInfo.fromJson(Map<String, dynamic> json) {
    return MemoryInfo(
      totalBytes: _requiredInt(json, 'total_bytes'),
      usedBytes: _requiredInt(json, 'used_bytes'),
      availableBytes: _requiredInt(json, 'available_bytes'),
      swapTotalBytes: _optionalInt(json, 'swap_total_bytes') ?? 0,
      swapUsedBytes: _optionalInt(json, 'swap_used_bytes') ?? 0,
      usagePercent: _requiredDouble(json, 'usage_percent'),
      swapUsagePercent: _optionalDouble(json, 'swap_usage_percent') ?? 0.0,
    );
  }
}

class DiskInfo {
  const DiskInfo({
    required this.name,
    required this.mountPoint,
    required this.fileSystem,
    required this.totalBytes,
    required this.availableBytes,
    required this.usedBytes,
    required this.usagePercent,
  });

  final String name;
  final String mountPoint;
  final String? fileSystem;
  final int totalBytes;
  final int availableBytes;
  final int usedBytes;
  final double usagePercent;

  factory DiskInfo.fromJson(Map<String, dynamic> json) {
    return DiskInfo(
      name: _optionalString(json, 'name') ?? '',
      mountPoint: _optionalString(json, 'mount_point') ?? '',
      fileSystem: _optionalString(json, 'file_system'),
      totalBytes: _requiredInt(json, 'total_bytes'),
      availableBytes: _requiredInt(json, 'available_bytes'),
      usedBytes:
          _optionalInt(json, 'used_bytes') ??
          (_requiredInt(json, 'total_bytes') -
              _requiredInt(json, 'available_bytes')),
      usagePercent: _requiredDouble(json, 'usage_percent'),
    );
  }
}

class GpuInfo {
  const GpuInfo({
    required this.name,
    required this.vendor,
    required this.usagePercent,
    required this.vramTotalBytes,
    required this.vramUsedBytes,
    required this.temperatureC,
    required this.temperatureSource,
  });

  final String name;
  final String? vendor;
  final double? usagePercent;
  final int? vramTotalBytes;
  final int? vramUsedBytes;
  final double? temperatureC;
  final String? temperatureSource;

  factory GpuInfo.fromJson(Map<String, dynamic> json) {
    return GpuInfo(
      name: _optionalString(json, 'name') ?? '未知 GPU',
      vendor: _optionalString(json, 'vendor'),
      usagePercent: _optionalDouble(json, 'usage_percent'),
      vramTotalBytes: _optionalInt(json, 'vram_total_bytes'),
      vramUsedBytes: _optionalInt(json, 'vram_used_bytes'),
      temperatureC: _optionalDouble(json, 'temperature_c'),
      temperatureSource: _optionalString(json, 'temperature_source'),
    );
  }
}

class BatteryInfo {
  const BatteryInfo({
    required this.name,
    required this.percentage,
    required this.charging,
    required this.pluggedIn,
    required this.timeToEmptySecs,
    required this.timeToFullSecs,
    required this.healthPercent,
  });

  final String? name;
  final double? percentage;
  final bool? charging;
  final bool? pluggedIn;
  final int? timeToEmptySecs;
  final int? timeToFullSecs;
  final double? healthPercent;

  factory BatteryInfo.fromJson(Map<String, dynamic> json) {
    return BatteryInfo(
      name: _optionalString(json, 'name'),
      percentage: _optionalDouble(json, 'percentage'),
      charging: _optionalBool(json, 'charging'),
      pluggedIn: _optionalBool(json, 'plugged_in'),
      timeToEmptySecs: _optionalInt(json, 'time_to_empty_secs'),
      timeToFullSecs: _optionalInt(json, 'time_to_full_secs'),
      healthPercent: _optionalDouble(json, 'health_percent'),
    );
  }
}

/// 可绘制/查询的历史指标类型。
enum MetricKind {
  cpuUsage('CPU 使用率', '%'),
  memoryUsage('内存使用率', '%'),
  cpuTemperature('CPU 温度', '°C'),
  gpuTemperature('GPU 温度', '°C');

  const MetricKind(this.label, this.unit);

  final String label;
  final String unit;

  double? valueOf(HardwareSnapshot snapshot) {
    return switch (this) {
      MetricKind.cpuUsage => snapshot.cpu.usagePercent,
      MetricKind.memoryUsage => snapshot.memory.usagePercent,
      MetricKind.cpuTemperature => snapshot.cpu.temperatureC,
      MetricKind.gpuTemperature =>
        snapshot.gpus.isEmpty ? null : snapshot.gpus.first.temperatureC,
    };
  }
}

class MetricPoint {
  const MetricPoint({required this.timestamp, required this.value});

  final DateTime timestamp;
  final double? value;
}

Map<String, dynamic> _asMap(Object? value, String field) {
  if (value is Map) {
    return value.cast<String, dynamic>();
  }
  throw SnapshotParseException('$field 必须是对象');
}

List<Object?> _parseList(Object? value, String field) {
  if (value == null) {
    return const <Object?>[];
  }
  if (value is List) {
    return value;
  }
  throw SnapshotParseException('$field 必须是数组');
}

double _requiredDouble(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is num) {
    return value.toDouble();
  }
  throw SnapshotParseException('缺少有效数字字段 $key');
}

double? _optionalDouble(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is num) {
    return value.toDouble();
  }
  throw SnapshotParseException('字段 $key 必须是数字或 null');
}

int _requiredInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is num) {
    return value.toInt();
  }
  throw SnapshotParseException('缺少有效整数字段 $key');
}

int? _optionalInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is num) {
    return value.toInt();
  }
  throw SnapshotParseException('字段 $key 必须是整数或 null');
}

String? _optionalString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is String) {
    return value;
  }
  throw SnapshotParseException('字段 $key 必须是字符串或 null');
}

bool? _optionalBool(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is bool) {
    return value;
  }
  throw SnapshotParseException('字段 $key 必须是布尔值或 null');
}
