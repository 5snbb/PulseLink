import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/snapshot_models.dart';
import '../../state/providers.dart';
import '../formatters.dart';
import '../ui_spacing.dart';
import 'metric_components.dart';

export 'metric_components.dart';

String _formatVramUsed(GpuInfo gpu) {
  final used = gpu.vramUsedBytes;
  if (used == null) {
    return '未获取';
  }
  return formatBytes(used);
}

String _formatVramPercent(GpuInfo gpu) {
  final used = gpu.vramUsedBytes;
  final total = gpu.vramTotalBytes;
  if (used == null || total == null || total <= 0) {
    return '未获取';
  }
  return formatPercent(used / total * 100);
}

double? _maxPercent(Iterable<double?> values) {
  double? result;
  for (final value in values) {
    if (value == null || value.isNaN) {
      continue;
    }
    if (result == null || value > result) {
      result = value;
    }
  }
  return result;
}

Widget _cardDivider(BuildContext context) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: UiSpacing.sectionGap),
    child: Divider(
      height: 1,
      color: Theme.of(context).colorScheme.outlineVariant
          .withValues(alpha: 0.45),
    ),
  );
}

/// 仅监听 CPU 动态指标：总使用率、当前频率、温度与每核心使用率。
/// 型号、物理/逻辑核心数等固定规格已移至“参数”页。
class CpuMetricCard extends ConsumerWidget {
  const CpuMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cpu = ref.watch(cpuMetricProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (cpu == null) {
      return MetricCard(
        title: 'CPU',
        icon: Icons.memory_rounded,
        badge: '未获取',
        badgeColor: scheme.outline,
        child: Text(
          '未获取',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final status = metricUsageStatus(scheme, cpu.usagePercent);
    final frequency = cpu.frequencyMhz == null
        ? '未获取'
        : '${cpu.frequencyMhz} MHz';
    return MetricCard(
      title: 'CPU',
      icon: Icons.memory_rounded,
      badge: status.label,
      badgeColor: status.color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MetricHeroValue(
            label: '总使用率',
            value: formatPercent(cpu.usagePercent),
            color: status.color,
          ),
          const SizedBox(height: UiSpacing.itemGap),
          MetricProgressBar(percent: cpu.usagePercent, color: status.color),
          const SizedBox(height: UiSpacing.sectionGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: '当前频率', value: frequency),
              (label: '温度', value: formatTemperature(cpu.temperatureC)),
            ],
          ),
          if (cpu.perCoreUsagePercent.isNotEmpty) ...<Widget>[
            const SizedBox(height: UiSpacing.sectionGap),
            Text(
              '每核心使用率',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: UiSpacing.smallGap),
            Wrap(
              spacing: UiSpacing.smallGap,
              runSpacing: UiSpacing.smallGap,
              children: <Widget>[
                for (
                  var index = 0;
                  index < cpu.perCoreUsagePercent.length;
                  index += 1
                )
                  _CoreUsageChip(
                    index: index,
                    percent: cpu.perCoreUsagePercent[index],
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CoreUsageChip extends StatelessWidget {
  const _CoreUsageChip({required this.index, required this.percent});

  final int index;
  final double percent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = metricUsageColor(scheme, percent);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '${index + 1}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: UiSpacing.smallGap),
          Text(
            formatPercent(percent),
            style: theme.textTheme.labelSmall?.copyWith(
              color: accent,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// 仅监听内存动态指标：使用率、已用/可用、Swap 占用；总容量在“参数”页。
class MemoryMetricCard extends ConsumerWidget {
  const MemoryMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memory = ref.watch(memoryMetricProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (memory == null) {
      return MetricCard(
        title: '内存',
        icon: Icons.sd_storage_rounded,
        badge: '未获取',
        badgeColor: scheme.outline,
        child: Text(
          '未获取',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final status = metricUsageStatus(scheme, memory.usagePercent);
    return MetricCard(
      title: '内存',
      icon: Icons.sd_storage_rounded,
      badge: status.label,
      badgeColor: status.color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MetricHeroValue(
            label: '使用率',
            value: formatPercent(memory.usagePercent),
            color: status.color,
          ),
          const SizedBox(height: UiSpacing.itemGap),
          MetricProgressBar(percent: memory.usagePercent, color: status.color),
          const SizedBox(height: UiSpacing.sectionGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: '已用', value: formatBytes(memory.usedBytes)),
              (label: '可用', value: formatBytes(memory.availableBytes)),
            ],
          ),
          const SizedBox(height: UiSpacing.itemGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: 'Swap 已用', value: formatBytes(memory.swapUsedBytes)),
              (
                label: 'Swap 占用率',
                value: formatPercent(memory.swapUsagePercent),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 仅监听磁盘动态指标：各分区当前使用率、已用/剩余空间；总容量在“参数”页。
class DiskMetricCard extends ConsumerWidget {
  const DiskMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final disks = ref.watch(disksProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (disks.isEmpty) {
      return MetricCard(
        title: '磁盘',
        icon: Icons.storage_rounded,
        badge: '未获取',
        badgeColor: scheme.outline,
        child: Text(
          '未获取',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final status = metricUsageStatus(
      scheme,
      _maxPercent(disks.map((disk) => disk.usagePercent)),
    );
    return MetricCard(
      title: '磁盘',
      icon: Icons.storage_rounded,
      badge: status.label,
      badgeColor: status.color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (var index = 0; index < disks.length; index += 1) ...<Widget>[
            if (index > 0) _cardDivider(context),
            _DiskSection(disk: disks[index]),
          ],
        ],
      ),
    );
  }
}

class _DiskSection extends StatelessWidget {
  const _DiskSection({required this.disk});

  final DiskInfo disk;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = disk.mountPoint.isNotEmpty
        ? disk.mountPoint
        : (disk.name.isEmpty ? '磁盘' : disk.name);
    final accent = metricUsageColor(scheme, disk.usagePercent);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            MetricStatusBadge(
              label: formatPercent(disk.usagePercent),
              color: accent,
            ),
          ],
        ),
        const SizedBox(height: UiSpacing.itemGap),
        MetricProgressBar(percent: disk.usagePercent, color: accent),
        const SizedBox(height: UiSpacing.sectionGap),
        MetricParameterRow(
          parameters: <MetricParameter>[
            (label: '已用', value: formatBytes(disk.usedBytes)),
            (label: '剩余', value: formatBytes(disk.availableBytes)),
          ],
        ),
      ],
    );
  }
}

/// GPU 动态指标：使用率、显存已用/占用率、温度；型号/厂商/显存总量在“参数”页。
class GpuMetricCard extends ConsumerWidget {
  const GpuMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gpus = ref.watch(gpusProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (gpus.isEmpty) {
      return MetricCard(
        title: 'GPU',
        icon: Icons.developer_board_rounded,
        badge: '未获取',
        badgeColor: scheme.outline,
        child: Text(
          '未获取',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final status = metricUsageStatus(
      scheme,
      _maxPercent(gpus.map((gpu) => gpu.usagePercent)),
    );
    return MetricCard(
      title: 'GPU',
      icon: Icons.developer_board_rounded,
      badge: status.label,
      badgeColor: status.color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (var index = 0; index < gpus.length; index += 1) ...<Widget>[
            if (index > 0) _cardDivider(context),
            _GpuSection(
              index: index,
              gpu: gpus[index],
              showLabel: gpus.length > 1,
            ),
          ],
        ],
      ),
    );
  }
}

class _GpuSection extends StatelessWidget {
  const _GpuSection({
    required this.index,
    required this.gpu,
    required this.showLabel,
  });

  final int index;
  final GpuInfo gpu;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = metricUsageColor(scheme, gpu.usagePercent);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showLabel) ...<Widget>[
          Text(
            'GPU ${index + 1}',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: UiSpacing.itemGap),
        ],
        MetricHeroValue(
          label: '使用率',
          value: formatPercent(gpu.usagePercent),
          color: accent,
        ),
        if (gpu.usagePercent != null) ...<Widget>[
          const SizedBox(height: UiSpacing.itemGap),
          MetricProgressBar(percent: gpu.usagePercent, color: accent),
        ],
        const SizedBox(height: UiSpacing.sectionGap),
        MetricParameterRow(
          parameters: <MetricParameter>[
            (label: '显存已用', value: _formatVramUsed(gpu)),
            (label: '显存占用率', value: _formatVramPercent(gpu)),
            (label: '温度', value: formatTemperature(gpu.temperatureC)),
          ],
        ),
      ],
    );
  }
}

/// 系统运行时长属于动态信息；固定系统规格在“参数”页。
class SystemRuntimeCard extends ConsumerWidget {
  const SystemRuntimeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uptimeSecs = ref.watch(
      latestSnapshotProvider.select((snapshot) => snapshot?.system.uptimeSecs),
    );
    final scheme = Theme.of(context).colorScheme;
    if (uptimeSecs == null) {
      return MetricCard(
        title: '系统运行时长',
        icon: Icons.schedule_rounded,
        badge: '未获取',
        badgeColor: scheme.outline,
        child: Text(
          '未获取',
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return MetricCard(
      title: '系统运行时长',
      icon: Icons.schedule_rounded,
      badge: '实时',
      child: MetricParameterRow(
        parameters: <MetricParameter>[
          (label: '运行时长', value: formatUptime(uptimeSecs)),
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
    final scheme = theme.colorScheme;
    return Card(
      margin: UiSpacing.cardMargin,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          leading: Container(
            width: UiSpacing.iconBox,
            height: UiSpacing.iconBox,
            decoration: BoxDecoration(
              color: scheme.tertiary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.warning_amber_rounded,
              size: 18,
              color: scheme.tertiary,
            ),
          ),
          title: Text(
            '提示（${warnings.length}）',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            '点击展开查看详情',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          children: warnings
              .map(
                (warning) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• $warning', style: theme.textTheme.bodySmall),
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
  }
}

/// 可选电池动态指标（缺失显示未获取）。
class BatteryMetricCard extends ConsumerWidget {
  const BatteryMetricCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final battery = ref.watch(batteryProvider);
    if (battery == null) {
      return const SizedBox.shrink();
    }
    final charging = battery.charging == true;
    return MetricCard(
      title: '电池',
      icon: Icons.battery_charging_full_rounded,
      badge: charging ? '充电中' : '电量',
      child: Text(
        '电量：${formatPercent(battery.percentage)}'
        '${charging ? '（充电中）' : ''}',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }
}
