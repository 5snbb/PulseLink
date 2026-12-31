import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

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

/// 仅监听 CPU 指标，其他指标更新不会触发本组件重建。
class CpuMetricCard extends ConsumerWidget {
  const CpuMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cpu = ref.watch(cpuMetricProvider);
    if (cpu == null) {
      return const MetricCard(title: 'CPU', child: Text('未获取'));
    }
    return MetricCard(
      title: 'CPU',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('使用率：${formatPercent(cpu.usagePercent)}'),
          Text(
            '频率：${cpu.frequencyMhz == null ? '未获取' : '${cpu.frequencyMhz} MHz'}',
          ),
          Text('温度：${formatTemperature(cpu.temperatureC)}'),
          if (cpu.temperatureSource != null)
            Text(
              '温度来源：${cpu.temperatureSource}',
              style: Theme.of(context).textTheme.bodySmall,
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
    return MetricCard(
      title: '内存',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('使用率：${formatPercent(memory.usagePercent)}'),
          Text(
            '已用 / 总计：${formatBytes(memory.usedBytes)} / ${formatBytes(memory.totalBytes)}',
          ),
          Text(
            'Swap：${formatBytes(memory.swapUsedBytes)} / ${formatBytes(memory.swapTotalBytes)}',
          ),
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
    return MetricCard(
      title: '磁盘',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: disks
            .map((disk) {
              final label = disk.mountPoint.isNotEmpty
                  ? disk.mountPoint
                  : (disk.name.isEmpty ? '磁盘' : disk.name);
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '$label  使用率 ${formatPercent(disk.usagePercent)}  '
                  '(${formatBytes(disk.usedBytes)} / ${formatBytes(disk.totalBytes)})',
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
    return MetricCard(
      title: 'GPU',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: gpus
            .map((gpu) {
              final vram =
                  (gpu.vramUsedBytes == null && gpu.vramTotalBytes == null)
                  ? '未获取'
                  : '${gpu.vramUsedBytes == null ? '未获取' : formatBytes(gpu.vramUsedBytes!)} / '
                        '${gpu.vramTotalBytes == null ? '未获取' : formatBytes(gpu.vramTotalBytes!)}';
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(gpu.name),
                    Text('使用率：${formatPercent(gpu.usagePercent)}'),
                    Text('温度：${formatTemperature(gpu.temperatureC)}'),
                    Text('显存：$vram'),
                  ],
                ),
              );
            })
            .toList(growable: false),
      ),
    );
  }
}

/// 显示电脑端 warnings，便于定位温度后端关闭等降级原因。
class WarningsCard extends ConsumerWidget {
  const WarningsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final warnings = ref.watch(warningsProvider);
    if (warnings.isEmpty) {
      return const SizedBox.shrink();
    }
    return MetricCard(
      title: '提示（${warnings.length}）',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: warnings
            .map(
              (warning) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• $warning',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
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
