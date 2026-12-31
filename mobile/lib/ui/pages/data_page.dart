import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../charts/cpu_trend_chart.dart';
import '../widgets/device_status_bar.dart';
import '../widgets/empty_state.dart';
import '../widgets/metric_cards.dart';

/// “数据”页：状态条 + 按卡片拆分的硬件监测数据。
///
/// 是否展示卡片仅通过 `latestSnapshotProvider.select` 监听“有无快照”，
/// 具体指标由各卡片自己的 provider 订阅，单个指标变化不会重建整页。
class DataPage extends ConsumerWidget {
  const DataPage({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSnapshot = ref.watch(
      latestSnapshotProvider.select((snapshot) => snapshot != null),
    );

    return ListView(
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        const DeviceStatusBar(),
        if (!hasSnapshot)
          DataEmptyState(onGoToConfig: onGoToConfig)
        else ...const <Widget>[
          CpuMetricCard(),
          MetricCard(title: 'CPU 使用率（最近 60 秒）', child: CpuTrendChart()),
          GpuMetricCard(),
          MemoryMetricCard(),
          DiskMetricCard(),
          SystemInfoCard(),
          BatteryMetricCard(),
          WarningsCard(),
        ],
        const SizedBox(height: 10),
      ],
    );
  }
}
