import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';

/// 使用 fl_chart 展示当前设备 CPU 使用率的最近 60 秒缓存曲线。
class CpuTrendChart extends ConsumerWidget {
  const CpuTrendChart({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(cpuHistoryProvider);
    final valid = history.where((point) => point.value != null).toList();
    final theme = Theme.of(context);

    if (valid.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text('暂无 60 秒数据（可点击“立即刷新”）')),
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
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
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
                reservedSize: 34,
                interval: 25,
                getTitlesWidget: (value, meta) => Text(
                  value.toInt().toString(),
                  style: const TextStyle(fontSize: 10),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                interval: bottomInterval,
                getTitlesWidget: (value, meta) => Text(
                  '${value.round()}s',
                  style: const TextStyle(fontSize: 10),
                ),
              ),
            ),
          ),
          lineTouchData: const LineTouchData(enabled: true),
          lineBarsData: <LineChartBarData>[
            LineChartBarData(
              spots: spots,
              isCurved: false,
              barWidth: 2,
              color: theme.colorScheme.primary,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                color: theme.colorScheme.primary.withValues(alpha: 0.12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
