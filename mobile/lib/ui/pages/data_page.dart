import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../charts/cpu_trend_chart.dart';
import '../ui_spacing.dart';
import '../widgets/device_status_bar.dart';
import '../widgets/empty_state.dart';
import '../widgets/metric_cards.dart';

/// 兼容入口：默认渲染竖屏数据页视图。
class DataPage extends StatelessWidget {
  const DataPage({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context) {
    return DataPortraitView(onGoToConfig: onGoToConfig);
  }
}

/// 竖屏数据页：状态条 + 可滚动的实时动态指标卡片。
///
/// 是否展示卡片仅通过 `latestSnapshotProvider.select` 监听“有无快照”，
/// 具体指标由各卡片自己的 provider 订阅，单个指标变化不会重建整页。
class DataPortraitView extends ConsumerWidget {
  const DataPortraitView({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSnapshot = ref.watch(
      latestSnapshotProvider.select((snapshot) => snapshot != null),
    );

    return ListView(
      padding: UiSpacing.pagePadding,
      children: <Widget>[
        const DeviceStatusBar(),
        if (!hasSnapshot)
          DataEmptyState(onGoToConfig: onGoToConfig)
        else ...const <Widget>[
          CpuMetricCard(),
          CpuTrendCard(),
          GpuMetricCard(),
          MemoryMetricCard(),
          DiskMetricCard(),
          SystemRuntimeCard(),
          BatteryMetricCard(),
          WarningsCard(),
        ],
      ],
    );
  }
}
