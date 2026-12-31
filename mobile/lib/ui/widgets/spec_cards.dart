import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/spec_providers.dart';
import '../formatters.dart';
import '../ui_spacing.dart';
import 'metric_components.dart';

Widget _specDivider(BuildContext context) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: UiSpacing.sectionGap),
    child: Divider(
      height: 1,
      color: Theme.of(context).colorScheme.outlineVariant
          .withValues(alpha: 0.45),
    ),
  );
}

Widget _missingSpec(BuildContext context, String text) {
  final theme = Theme.of(context);
  return Text(
    text,
    style: theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    ),
  );
}

/// CPU 固定规格：型号、物理核心数、逻辑线程数。
class CpuSpecCard extends ConsumerWidget {
  const CpuSpecCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = ref.watch(cpuSpecProvider);
    final scheme = Theme.of(context).colorScheme;
    if (spec == null) {
      return MetricCard(
        title: 'CPU',
        icon: Icons.memory_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未获取'),
      );
    }
    final threads = spec.logicalCores > 0 ? '${spec.logicalCores} 线程' : '未提供';
    return MetricCard(
      title: 'CPU',
      icon: Icons.memory_rounded,
      badge: '固定规格',
      badgeColor: scheme.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MetricParameterRow(
            parameters: <MetricParameter>[(label: '型号', value: spec.model)],
          ),
          const SizedBox(height: UiSpacing.itemGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (
                label: '物理核心',
                value: spec.physicalCores == null
                    ? '未提供'
                    : '${spec.physicalCores} 核',
              ),
              (label: '逻辑线程', value: threads),
            ],
          ),
        ],
      ),
    );
  }
}

/// GPU 固定规格：名称、厂商、显存总量；驱动版本模型未提供。
class GpuSpecCard extends ConsumerWidget {
  const GpuSpecCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final specs = ref.watch(gpuSpecsProvider);
    final scheme = Theme.of(context).colorScheme;
    if (specs == null) {
      return MetricCard(
        title: 'GPU',
        icon: Icons.developer_board_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未获取'),
      );
    }
    if (specs.items.isEmpty) {
      return MetricCard(
        title: 'GPU',
        icon: Icons.developer_board_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未提供'),
      );
    }
    return MetricCard(
      title: 'GPU',
      icon: Icons.developer_board_rounded,
      badge: '${specs.items.length} 个',
      badgeColor: scheme.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (
            var index = 0;
            index < specs.items.length;
            index += 1
          ) ...<Widget>[
            if (index > 0) _specDivider(context),
            MetricParameterRow(
              parameters: <MetricParameter>[
                (label: '型号', value: specs.items[index].name),
                (label: '厂商', value: specs.items[index].vendor ?? '未提供'),
              ],
            ),
            const SizedBox(height: UiSpacing.itemGap),
            MetricParameterRow(
              parameters: <MetricParameter>[
                (
                  label: '显存总量',
                  value: specs.items[index].vramTotalBytes == null
                      ? '未提供'
                      : formatBytes(specs.items[index].vramTotalBytes!),
                ),
                (label: '驱动版本', value: '未提供'),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 内存固定规格：物理内存总量、Swap 总容量；条数/频率模型未提供。
class MemorySpecCard extends ConsumerWidget {
  const MemorySpecCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = ref.watch(memorySpecProvider);
    final scheme = Theme.of(context).colorScheme;
    if (spec == null) {
      return MetricCard(
        title: '内存',
        icon: Icons.sd_storage_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未获取'),
      );
    }
    return MetricCard(
      title: '内存',
      icon: Icons.sd_storage_rounded,
      badge: '固定规格',
      badgeColor: scheme.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: '物理内存总量', value: formatBytes(spec.totalBytes)),
            ],
          ),
          const SizedBox(height: UiSpacing.itemGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: 'Swap 总容量', value: formatBytes(spec.swapTotalBytes)),
              (label: '条数 / 频率', value: '未提供'),
            ],
          ),
        ],
      ),
    );
  }
}

/// 存储固定规格：各磁盘名称/挂载点、文件系统、总容量（不含剩余空间）。
class StorageSpecCard extends ConsumerWidget {
  const StorageSpecCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final specs = ref.watch(diskSpecsProvider);
    final scheme = Theme.of(context).colorScheme;
    if (specs == null) {
      return MetricCard(
        title: '存储',
        icon: Icons.storage_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未获取'),
      );
    }
    if (specs.items.isEmpty) {
      return MetricCard(
        title: '存储',
        icon: Icons.storage_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未提供'),
      );
    }
    return MetricCard(
      title: '存储',
      icon: Icons.storage_rounded,
      badge: '${specs.items.length} 个分区',
      badgeColor: scheme.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (
            var index = 0;
            index < specs.items.length;
            index += 1
          ) ...<Widget>[
            if (index > 0) _specDivider(context),
            MetricParameterRow(
              parameters: <MetricParameter>[
                (
                  label: '名称',
                  value: specs.items[index].name.isEmpty
                      ? '未提供'
                      : specs.items[index].name,
                ),
                (
                  label: '挂载点',
                  value: specs.items[index].mountPoint.isEmpty
                      ? '未提供'
                      : specs.items[index].mountPoint,
                ),
              ],
            ),
            const SizedBox(height: UiSpacing.itemGap),
            MetricParameterRow(
              parameters: <MetricParameter>[
                (label: '文件系统', value: specs.items[index].fileSystem ?? '未提供'),
                (
                  label: '总容量',
                  value: formatBytes(specs.items[index].totalBytes),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 系统固定规格：系统版本、内核版本、架构。
class SystemSpecCard extends ConsumerWidget {
  const SystemSpecCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = ref.watch(systemSpecProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (spec == null) {
      return MetricCard(
        title: '系统',
        icon: Icons.computer_rounded,
        badge: '规格',
        badgeColor: scheme.secondary,
        child: _missingSpec(context, '未获取'),
      );
    }
    final version = <String>[
      spec.osName,
      if (spec.osVersion != null && spec.osVersion!.isNotEmpty) spec.osVersion!,
    ].join(' ');
    return MetricCard(
      title: '系统',
      icon: Icons.computer_rounded,
      badge: spec.arch,
      badgeColor: scheme.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '系统版本：$version',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: UiSpacing.sectionGap),
          MetricParameterRow(
            parameters: <MetricParameter>[
              (label: '内核版本', value: spec.kernelVersion ?? '未提供'),
              (label: '架构', value: spec.arch),
            ],
          ),
        ],
      ),
    );
  }
}
