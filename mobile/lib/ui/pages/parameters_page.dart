import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../state/providers.dart';
import '../ui_spacing.dart';
import '../widgets/spec_cards.dart';

/// “参数”页：只展示 CPU/GPU/内存/存储/系统等固定硬件规格与总容量。
///
/// 各卡片通过静态规格 provider（select + 值相等）订阅，动态指标每秒变化
/// 不会导致本页无意义重建；离线时仍展示最近一次已知规格并标注非实时。
class ParametersPage extends ConsumerWidget {
  const ParametersPage({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSnapshot = ref.watch(
      latestSnapshotProvider.select((snapshot) => snapshot != null),
    );
    if (!hasSnapshot) {
      return ListView(
        padding: UiSpacing.pagePadding,
        children: <Widget>[_SpecEmptyState(onGoToConfig: onGoToConfig)],
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: UiSpacing.pagePadding,
      children: <Widget>[
        const _SpecFreshnessNotice(),
        const CpuSpecCard(),
        const GpuSpecCard(),
        const MemorySpecCard(),
        const StorageSpecCard(),
        const SystemSpecCard(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: UiSpacing.smallGap + 2),
              Expanded(
                child: Text(
                  '说明：GPU 驱动版本、内存条数与频率等固定规格当前快照模型未提供，'
                  '界面以“未提供”标注或省略，不编造参数。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 离线/重连等非在线状态但有旧快照时，标注参数为最近一次已知规格。
class _SpecFreshnessNotice extends ConsumerWidget {
  const _SpecFreshnessNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phase = ref.watch(
      connectionStatusProvider.select((status) => status.phase),
    );
    if (phase == ConnectionPhase.online) {
      return const SizedBox.shrink();
    }
    final active = ref.watch(activeDeviceProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: UiSpacing.cardMargin,
      elevation: 0,
      color: scheme.tertiaryContainer.withValues(alpha: 0.55),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.tertiary.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.history_rounded,
              size: 18,
              color: scheme.onTertiaryContainer,
            ),
            const SizedBox(width: UiSpacing.itemGap),
            Expanded(
              child: Text(
                '离线快照 · ${active?.name ?? '当前设备'}：以下为最近一次已知规格，非实时数据',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onTertiaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SpecEmptyState extends StatelessWidget {
  const _SpecEmptyState({required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: UiSpacing.cardMargin,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.tune_rounded, size: 48, color: scheme.outline),
              const SizedBox(height: 10),
              Text('暂无硬件参数', style: theme.textTheme.titleMedium),
              const SizedBox(height: UiSpacing.itemGap),
              Text(
                '连接设备并获取快照后，这里会展示 CPU、GPU、内存与存储的固定规格。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: onGoToConfig,
                icon: const Icon(Icons.settings_outlined),
                label: const Text('去配置'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
