import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/snapshot_models.dart';
import '../../state/providers.dart';
import '../formatters.dart';

class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

double _ratio(double? percent) {
  if (percent == null || percent.isNaN) {
    return 0;
  }
  return (percent / 100).clamp(0.0, 1.0).toDouble();
}

Widget _usageBar({required double? percent, Color? color}) {
  return ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: LinearProgressIndicator(
      value: _ratio(percent),
      minHeight: 8,
      color: color,
      backgroundColor: color?.withValues(alpha: 0.18),
    ),
  );
}

String _formatVram(GpuInfo gpu) {
  final used = gpu.vramUsedBytes;
  final total = gpu.vramTotalBytes;
  if (used == null && total == null) {
    return '未获取';
  }
  final usedText = used == null ? '未获取' : formatBytes(used);
  final totalText = total == null ? '未获取' : formatBytes(total);
  return '$usedText / $totalText';
}

/// 仅监听 CPU 指标，其他指标更新不会触发本组件重建。
class CpuMetricCard extends ConsumerWidget {
  const CpuMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cpu = ref.watch(cpuMetricProvider);
    if (cpu == null) {
      return const MetricCard(title: 'CPU', child: Text('未获取'));
    }
    final frequency = cpu.frequencyMhz == null
        ? '未获取'
        : '${cpu.frequencyMhz} MHz';
    final cores = cpu.logicalCores <= 0
        ? '未获取'
        : '${cpu.physicalCores ?? '未获取'} 物理核 / ${cpu.logicalCores} 逻辑核';
    final theme = Theme.of(context);
    return MetricCard(
      title: 'CPU',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('型号：${cpu.model}'),
          const SizedBox(height: 6),
          Text('总使用率：${formatPercent(cpu.usagePercent)}'),
          const SizedBox(height: 6),
          _usageBar(
            percent: cpu.usagePercent,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 6),
          Text('频率：$frequency'),
          Text('核心：$cores'),
          Text('温度：${formatTemperature(cpu.temperatureC)}'),
          if (cpu.temperatureSource != null)
            Text(
              '温度来源：${cpu.temperatureSource}',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

/// 仅监听内存指标。
class MemoryMetricCard extends ConsumerWidget {
  const MemoryMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memory = ref.watch(memoryMetricProvider);
    if (memory == null) {
      return const MetricCard(title: '内存', child: Text('未获取'));
    }
    final theme = Theme.of(context);
    return MetricCard(
      title: '内存',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('使用率：${formatPercent(memory.usagePercent)}'),
          const SizedBox(height: 6),
          _usageBar(
            percent: memory.usagePercent,
            color: theme.colorScheme.tertiary,
          ),
          const SizedBox(height: 6),
          Text(
            '已用 / 总量：${formatBytes(memory.usedBytes)} / ${formatBytes(memory.totalBytes)}',
          ),
          Text(
            'Swap：${formatBytes(memory.swapUsedBytes)} / ${formatBytes(memory.swapTotalBytes)}',
          ),
          Text('Swap 使用率：${formatPercent(memory.swapUsagePercent)}'),
        ],
      ),
    );
  }
}

/// 仅监听磁盘列表。
class DiskMetricCard extends ConsumerWidget {
  const DiskMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final disks = ref.watch(disksProvider);
    if (disks.isEmpty) {
      return const MetricCard(title: '磁盘', child: Text('未获取'));
    }
    final theme = Theme.of(context);
    return MetricCard(
      title: '磁盘',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: disks
            .map((disk) {
              final label = disk.mountPoint.isNotEmpty
                  ? disk.mountPoint
                  : (disk.name.isEmpty ? '磁盘' : disk.name);
              final fileSystem = disk.fileSystem == null
                  ? ''
                  : '（${disk.fileSystem}）';
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('$label$fileSystem'),
                    const SizedBox(height: 4),
                    Text(
                      '容量：${formatBytes(disk.totalBytes)}  ·  '
                      '已用：${formatBytes(disk.usedBytes)}',
                    ),
                    Text(
                      '剩余：${formatBytes(disk.availableBytes)}  ·  '
                      '使用率：${formatPercent(disk.usagePercent)}',
                    ),
                    const SizedBox(height: 4),
                    _usageBar(
                      percent: disk.usagePercent,
                      color: theme.colorScheme.secondary,
                    ),
                  ],
                ),
              );
            })
            .toList(growable: false),
      ),
    );
  }
}

/// GPU 指标：显存/温度缺失时显示“未获取”，不显示 0。
class GpuMetricCard extends ConsumerWidget {
  const GpuMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gpus = ref.watch(gpusProvider);
    if (gpus.isEmpty) {
      return const MetricCard(title: 'GPU', child: Text('未获取'));
    }
    final theme = Theme.of(context);
    return MetricCard(
      title: 'GPU',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: gpus
            .map((gpu) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('型号：${gpu.name}'),
                    if (gpu.vendor != null)
                      Text(
                        '厂商：${gpu.vendor}',
                        style: theme.textTheme.bodySmall,
                      ),
                    Text('使用率：${formatPercent(gpu.usagePercent)}'),
                    Text('显存：${_formatVram(gpu)}'),
                    Text('温度：${formatTemperature(gpu.temperatureC)}'),
                    if (gpu.temperatureSource != null)
                      Text(
                        '温度来源：${gpu.temperatureSource}',
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              );
            })
            .toList(growable: false),
      ),
    );
  }
}

/// 系统信息：系统版本与运行时长。
class SystemInfoCard extends ConsumerWidget {
  const SystemInfoCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final system = ref.watch(systemInfoProvider);
    if (system == null) {
      return const MetricCard(title: '系统信息', child: Text('未获取'));
    }
    final version = <String>[
      system.osName,
      if (system.osVersion != null && system.osVersion!.isNotEmpty)
        system.osVersion!,
    ].join(' ');
    final theme = Theme.of(context);
    return MetricCard(
      title: '系统信息',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('系统版本：$version'),
          if (system.kernelVersion != null)
            Text(
              '内核版本：${system.kernelVersion}',
              style: theme.textTheme.bodySmall,
            ),
          Text('架构：${system.arch}'),
          Text('运行时长：${formatUptime(system.uptimeSecs)}'),
        ],
      ),
    );
  }
}

/// 非空 warnings 折叠区，便于定位温度后端关闭等降级原因。
class WarningsCard extends ConsumerWidget {
  const WarningsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final warnings = ref.watch(warningsProvider);
    if (warnings.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        title: Text(
          '提示（${warnings.length}）',
          style: theme.textTheme.titleMedium,
        ),
        subtitle: const Text('点击展开查看详情'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: warnings
            .map(
              (warning) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('• $warning', style: theme.textTheme.bodySmall),
              ),
            )
            .toList(growable: false),
      ),
    );
  }
}

/// 可选电池指标（缺失显示未获取）。
class BatteryMetricCard extends ConsumerWidget {
  const BatteryMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final battery = ref.watch(batteryProvider);
    if (battery == null) {
      return const SizedBox.shrink();
    }
    return MetricCard(
      title: '电池',
      child: Text(
        '电量：${formatPercent(battery.percentage)}'
        '${battery.charging == true ? '（充电中）' : ''}',
      ),
    );
  }
}
