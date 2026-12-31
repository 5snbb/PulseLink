import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../ui_spacing.dart';
import '../widgets/metric_components.dart';

/// CPU 曲线卡片：标题与“最近 60 秒”标签分区，内部只消费 60 秒缓存序列。
class CpuTrendCard extends ConsumerWidget {
  const CpuTrendCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return MetricCard(
      title: 'CPU 使用率',
      icon: Icons.show_chart_rounded,
      badge: '最近 60 秒',
      badgeColor: scheme.secondary,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: const CpuTrendChart(),
    );
  }
}

/// 使用 fl_chart 展示当前设备 CPU 使用率的最近 60 秒缓存曲线。
class CpuTrendChart extends ConsumerWidget {
  const CpuTrendChart({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(cpuHistoryProvider);
    final valid = history.where((point) => point.value != null).toList();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (valid.isEmpty) {
      return _ChartHint(
        icon: Icons.timeline_rounded,
        title: '暂无 60 秒曲线数据',
        message: '等待设备上报，或点击右上角刷新按钮',
      );
    }
    if (valid.length == 1) {
      return const _ChartHint(
        icon: Icons.timeline_rounded,
        title: '已收到 1 个采样点',
        message: '继续采集后将自动显示趋势曲线',
      );
    }

    final base = valid.first.timestamp;
    final spots = valid
        .map(
          (point) => FlSpot(
            point.timestamp.difference(base).inMilliseconds / 1000.0,
            point.value!.clamp(0.0, 100.0),
          ),
        )
        .toList(growable: false);
    final maxX = spots.last.x <= 0 ? 1.0 : spots.last.x;
    final bottomInterval = maxX / 3 < 1 ? 1.0 : maxX / 3;

    return SizedBox(
      height: 190,
      child: LineChart(
        LineChartData(
          minX: 0,
          maxX: maxX,
          minY: 0,
          maxY: 100,
          clipData: const FlClipData.all(),
          gridData: FlGridData(
            show: true,
            horizontalInterval: 25,
            drawVerticalLine: false,
            getDrawingHorizontalLine: (value) => FlLine(
              color: scheme.outlineVariant.withValues(alpha: 0.28),
              strokeWidth: 1,
            ),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 30,
                interval: 25,
                getTitlesWidget: (value, meta) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    value.toInt().toString(),
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                interval: bottomInterval,
                getTitlesWidget: (value, meta) => Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${value.round()}s',
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
          lineTouchData: const LineTouchData(enabled: true),
          lineBarsData: <LineChartBarData>[
            LineChartBarData(
              spots: spots,
              isCurved: true,
              curveSmoothness: 0.22,
              preventCurveOverShooting: true,
              barWidth: 2.6,
              isStrokeCapRound: true,
              isStrokeJoinRound: true,
              color: scheme.primary,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    scheme.primary.withValues(alpha: 0.24),
                    scheme.primary.withValues(alpha: 0.02),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartHint extends StatelessWidget {
  const _ChartHint({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      height: 190,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 30, color: scheme.outline),
            const SizedBox(height: UiSpacing.itemGap),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
