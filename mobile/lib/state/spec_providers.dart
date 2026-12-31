import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';

typedef CpuSpec = ({String model, int? physicalCores, int logicalCores});
typedef MemorySpec = ({int totalBytes, int swapTotalBytes});
typedef SystemSpec = ({
  String osName,
  String? osVersion,
  String? kernelVersion,
  String arch,
});

/// GPU 固定规格（不含使用率、温度、已用显存等动态字段）。
class GpuSpec {
  const GpuSpec({
    required this.name,
    required this.vendor,
    required this.vramTotalBytes,
  });

  final String name;
  final String? vendor;
  final int? vramTotalBytes;

  @override
  bool operator ==(Object other) {
    return other is GpuSpec &&
        other.name == name &&
        other.vendor == vendor &&
        other.vramTotalBytes == vramTotalBytes;
  }

  @override
  int get hashCode => Object.hash(name, vendor, vramTotalBytes);
}

class GpuSpecList {
  const GpuSpecList(this.items);

  final List<GpuSpec> items;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! GpuSpecList || other.items.length != items.length) {
      return false;
    }
    for (var index = 0; index < items.length; index += 1) {
      if (items[index] != other.items[index]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(items);
}

/// 磁盘固定属性（不含已用、剩余、实时使用率）。
class DiskSpec {
  const DiskSpec({
    required this.name,
    required this.mountPoint,
    required this.fileSystem,
    required this.totalBytes,
  });

  final String name;
  final String mountPoint;
  final String? fileSystem;
  final int totalBytes;

  @override
  bool operator ==(Object other) {
    return other is DiskSpec &&
        other.name == name &&
        other.mountPoint == mountPoint &&
        other.fileSystem == fileSystem &&
        other.totalBytes == totalBytes;
  }

  @override
  int get hashCode => Object.hash(name, mountPoint, fileSystem, totalBytes);
}

class DiskSpecList {
  const DiskSpecList(this.items);

  final List<DiskSpec> items;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DiskSpecList || other.items.length != items.length) {
      return false;
    }
    for (var index = 0; index < items.length; index += 1) {
      if (items[index] != other.items[index]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(items);
}

/// 参数页用的静态规格 provider：通过 select + 值相等，仅规格变化时触发重建。
final cpuSpecProvider = Provider<CpuSpec?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) {
      final cpu = snapshot?.cpu;
      if (cpu == null) {
        return null;
      }
      return (
        model: cpu.model,
        physicalCores: cpu.physicalCores,
        logicalCores: cpu.logicalCores,
      );
    }),
  );
});

final gpuSpecsProvider = Provider<GpuSpecList?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) {
      if (snapshot == null) {
        return null;
      }
      return GpuSpecList(
        snapshot.gpus
            .map(
              (gpu) => GpuSpec(
                name: gpu.name,
                vendor: gpu.vendor,
                vramTotalBytes: gpu.vramTotalBytes,
              ),
            )
            .toList(growable: false),
      );
    }),
  );
});

final memorySpecProvider = Provider<MemorySpec?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) {
      final memory = snapshot?.memory;
      if (memory == null) {
        return null;
      }
      return (
        totalBytes: memory.totalBytes,
        swapTotalBytes: memory.swapTotalBytes,
      );
    }),
  );
});

final diskSpecsProvider = Provider<DiskSpecList?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) {
      if (snapshot == null) {
        return null;
      }
      return DiskSpecList(
        snapshot.disks
            .map(
              (disk) => DiskSpec(
                name: disk.name,
                mountPoint: disk.mountPoint,
                fileSystem: disk.fileSystem,
                totalBytes: disk.totalBytes,
              ),
            )
            .toList(growable: false),
      );
    }),
  );
});

final systemSpecProvider = Provider<SystemSpec?>((ref) {
  return ref.watch(
    latestSnapshotProvider.select((snapshot) {
      final system = snapshot?.system;
      if (system == null) {
        return null;
      }
      return (
        osName: system.osName,
        osVersion: system.osVersion,
        kernelVersion: system.kernelVersion,
        arch: system.arch,
      );
    }),
  );
});
