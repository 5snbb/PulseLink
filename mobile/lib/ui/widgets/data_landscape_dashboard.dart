import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../connection/snapshot_models.dart';
import '../../state/providers.dart';
import '../formatters.dart';

/// 方案 3 色板：横屏视图只使用设计稿定义的蓝/青系列色与中性色。
class _S3 {
  static const Color bgPage = Color(0xFFF5F7FA);
  static const Color bgCard = Color(0xFFFFFFFF);
  static const Color textPrimary = Color(0xFF111827);
  static const Color textSecondary = Color(0xFF6B7280);
  static const Color border = Color(0xFFE5E7EB);
  static const Color bgMuted = Color(0xFFF1F5F9);
  static const Color bgControl = Color(0xFFF3F4F6);
  static const Color dotInactive = Color(0xFFD1D5DB);
  static const Color cpuBlue = Color(0xFF2563EB);
  static const Color gpuTeal = Color(0xFF0D9488);
  static const Color bgBlueTint = Color(0xFFEFF6FF);
}

const List<String> _channelNames = <String>['CPU', 'GPU', '内存'];

TextStyle _s3Style({
  double size = 12,
  FontWeight weight = FontWeight.w400,
  Color color = _S3.textPrimary,
  double? height,
  bool tabular = false,
}) {
  return TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    fontFeatures: tabular
        ? const <FontFeature>[FontFeature.tabularFigures()]
        : null,
  );
}

/// 管理横屏焦点卡索引；放在非 autoDispose Provider 中，旋转回横屏后仍保留。
class _LandscapeFocusController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) {
    if (index < 0 || index >= _channelNames.length || index == state) {
      return;
    }
    state = index;
  }

  void next() => state = (state + 1) % _channelNames.length;

  void previous() =>
      state = (state + _channelNames.length - 1) % _channelNames.length;
}

final _landscapeFocusProvider =
    NotifierProvider<_LandscapeFocusController, int>(
      _LandscapeFocusController.new,
    );

String _phaseLabel(ConnectionPhase phase) {
  return switch (phase) {
    ConnectionPhase.disconnected => '离线',
    ConnectionPhase.connecting => '连接中',
    ConnectionPhase.online => '在线',
    ConnectionPhase.retrying => '重连中',
    ConnectionPhase.paused => '已暂停',
  };
}

const String _missing = '—';

String _pctOrDash(double? value) {
  if (value == null || !value.isFinite) {
    return _missing;
  }
  return '${value.toStringAsFixed(1)}%';
}

String _tempOrDash(double? value) {
  if (value == null || !value.isFinite) {
    return _missing;
  }
  final rounded = value.roundToDouble();
  final text = (value - rounded).abs() < 0.05
      ? rounded.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return '$text°C';
}

String _freqOrDash(int? mhz) {
  if (mhz == null || mhz <= 0) {
    return _missing;
  }
  if (mhz < 1000) {
    return '${mhz}MHz';
  }
  return '${(mhz / 1000).toStringAsFixed(2)}GHz';
}

String _gbNumber(int bytes) {
  return (bytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
}

String _bytesShort(int? bytes) {
  if (bytes == null) {
    return _missing;
  }
  const kib = 1024;
  const mib = kib * 1024;
  const gib = mib * 1024;
  if (bytes >= gib) {
    return '${_gbNumber(bytes)}GB';
  }
  if (bytes >= mib) {
    return '${(bytes / mib).toStringAsFixed(1)}MB';
  }
  if (bytes >= kib) {
    return '${(bytes / kib).toStringAsFixed(1)}KB';
  }
  return '${bytes}B';
}

String _gbRange(int? used, int? total) {
  if (used == null && total == null) {
    return _missing;
  }
  final usedText = used == null ? _missing : _gbNumber(used);
  final totalText = total == null ? _missing : '${_gbNumber(total)}GB';
  return '$usedText / $totalText';
}

String _joinDot(String first, String second) {
  if (first == _missing && second == _missing) {
    return _missing;
  }
  return '$first · $second';
}

double? _vramRatio(GpuInfo? gpu) {
  final used = gpu?.vramUsedBytes;
  final total = gpu?.vramTotalBytes;
  if (used == null || total == null || total <= 0) {
    return null;
  }
  return (used / total * 100).clamp(0.0, 100.0).toDouble();
}

double? _maxCorePercent(List<double>? values) {
  if (values == null || values.isEmpty) {
    return null;
  }
  double? result;
  for (final value in values) {
    if (!value.isFinite) {
      continue;
    }
    if (result == null || value > result) {
      result = value;
    }
  }
  return result;
}

List<double> _validValues(List<MetricPoint> points) {
  final values = <double>[];
  for (final point in points) {
    final value = point.value;
    if (value != null && value.isFinite) {
      values.add(value);
    }
  }
  return values;
}

double? _averageOf(List<MetricPoint> points) {
  final values = _validValues(points);
  if (values.isEmpty) {
    return null;
  }
  return values.reduce((left, right) => left + right) / values.length;
}

String _percentAvgPeakStat(List<MetricPoint> points) {
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  final peak = values.reduce(math.max);
  return '均 ${_pctOrDash(average)} · 峰 ${_pctOrDash(peak)}';
}

String _tempAverageStat(List<MetricPoint> points) {
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  return '温均 ${_tempOrDash(average)}';
}

String _capacityAverageStat(List<MetricPoint> points, {required bool enabled}) {
  if (!enabled) {
    return _missing;
  }
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  return '均 ${_bytesShort(average.round())}';
}

String _triplePercentStat(List<MetricPoint> points) {
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  final minimum = values.reduce(math.min);
  final maximum = values.reduce(math.max);
  return '最小 ${_pctOrDash(minimum)} · 平均 ${_pctOrDash(average)} · 最大 ${_pctOrDash(maximum)}';
}

String _tripleTempStat(List<MetricPoint> points) {
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  final minimum = values.reduce(math.min);
  final maximum = values.reduce(math.max);
  return '最小 ${_tempOrDash(minimum)} · 平均 ${_tempOrDash(average)} · 最大 ${_tempOrDash(maximum)}';
}

String _tripleCapacityStat(List<MetricPoint> points, {required bool enabled}) {
  if (!enabled) {
    return _missing;
  }
  final values = _validValues(points);
  if (values.isEmpty) {
    return _missing;
  }
  final average = values.reduce((left, right) => left + right) / values.length;
  final minimum = values.reduce(math.min);
  final maximum = values.reduce(math.max);
  return '最小 ${_bytesShort(minimum.round())} · 平均 ${_bytesShort(average.round())} · 最大 ${_bytesShort(maximum.round())}';
}

List<FlSpot>? _buildSpots(
  List<MetricPoint> points, {
  required double minY,
  required double maxY,
}) {
  if (points.isEmpty) {
    return null;
  }
  final end = points.last.timestamp;
  final valid = <({DateTime timestamp, double value})>[];
  for (final point in points) {
    final value = point.value;
    if (value == null || !value.isFinite) {
      continue;
    }
    valid.add((timestamp: point.timestamp, value: value));
  }
  if (valid.isEmpty) {
    return null;
  }

  var selected = valid;
  if (valid.length > 120) {
    final step = valid.length / 120;
    selected = <({DateTime timestamp, double value})>[
      for (var index = 0; index < 120; index += 1)
        valid[math.min((index * step).floor(), valid.length - 1)],
      valid.last,
    ];
  }

  final spots = selected
      .map((sample) {
        final ageMs = end.difference(sample.timestamp).inMilliseconds;
        final ageSeconds = ageMs / 1000.0;
        final x = (60.0 - ageSeconds).clamp(0.0, 60.0).toDouble();
        final y = sample.value.clamp(minY, maxY).toDouble();
        return FlSpot(x, y);
      })
      .toList(growable: false);
  spots.sort((left, right) => left.x.compareTo(right.x));
  return spots;
}

/// 横屏全屏实时仪表盘：顶部标题 + 常驻三通道状态带 + 焦点卡/Peek 卡 + 底部控制栏。
///
/// 无外层滚动容器；只读取当前设备的真实快照与 60 秒缓存。
class DataLandscapeDashboard extends ConsumerStatefulWidget {
  const DataLandscapeDashboard({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  ConsumerState<DataLandscapeDashboard> createState() =>
      _DataLandscapeDashboardState();
}

class _DataLandscapeDashboardState
    extends ConsumerState<DataLandscapeDashboard> {
  double _dragDx = 0;

  void _selectFocus(int index) {
    ref.read(_landscapeFocusProvider.notifier).select(index);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _dragDx += details.primaryDelta ?? 0;
  }

  void _handleDragEnd(DragEndDetails details) {
    final dx = _dragDx;
    _dragDx = 0;
    final velocity = details.primaryVelocity ?? 0;
    final shouldNext = dx < -48 || velocity < -350;
    final shouldPrevious = dx > 48 || velocity > 350;
    if (shouldNext) {
      ref.read(_landscapeFocusProvider.notifier).next();
    } else if (shouldPrevious) {
      ref.read(_landscapeFocusProvider.notifier).previous();
    }
  }

  Future<void> _showSheet({required String title, required Widget child}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (sheetContext) {
        final sheetHeight = MediaQuery.sizeOf(sheetContext).height * 0.8;
        return SizedBox(
          height: sheetHeight,
          child: Container(
            decoration: const BoxDecoration(
              color: _S3.bgCard,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _s3Style(size: 16, weight: FontWeight.w600),
                        ),
                      ),
                      Tooltip(
                        message: '关闭',
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(22),
                              onTap: () => Navigator.of(sheetContext).pop(),
                              child: const Icon(
                                Icons.close_rounded,
                                size: 20,
                                color: _S3.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(height: 1, color: _S3.border),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openDetailSheet(int index) {
    unawaited(
      _showSheet(
        title: '${_channelNames[index]} 详情',
        child: _DetailSheetContent(channelIndex: index),
      ),
    );
  }

  void _openProcessSheet() {
    unawaited(
      _showSheet(
        title: 'Top 进程',
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '暂无进程数据',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: _S3.textPrimary,
                ),
              ),
              SizedBox(height: 8),
              Text(
                '当前后端快照未提供进程列表，前端不生成示例进程。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: _S3.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final focusIndex = ref.watch(_landscapeFocusProvider);
    final media = MediaQuery.of(context);
    final size = media.size;
    final insets = media.padding;
    final horizontalInsetLeft = math.max(24.0, insets.left);
    final horizontalInsetRight = math.max(24.0, insets.right);
    final topInset = math.max(4.0, insets.top);
    final bottomInset = math.max(4.0, insets.bottom);
    final contentWidth = math.max(
      0.0,
      size.width - horizontalInsetLeft - horizontalInsetRight,
    );
    final compactWidth = contentWidth < 720;
    final peekWidth = compactWidth ? 120.0 : 166.0;

    return ColoredBox(
      color: _S3.bgPage,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalInsetLeft,
          topInset,
          horizontalInsetRight,
          bottomInset,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactHeight = constraints.maxHeight < 370;
            final headerHeight = compactHeight ? 36.0 : 44.0;
            final bandHeight = compactHeight ? 48.0 : 56.0;
            final bottomBarHeight = compactHeight ? 40.0 : 44.0;
            final topGap = compactHeight ? 2.0 : 4.0;
            final bandGap = compactHeight ? 6.0 : 8.0;
            final bottomGap = compactHeight ? 6.0 : 8.0;
            final fixedHeight =
                topGap +
                headerHeight +
                bandGap +
                bandHeight +
                bandGap +
                bottomGap +
                bottomBarHeight;
            final availableDeckHeight = constraints.maxHeight - fixedHeight;
            final deckHeight = math.min(
              math.max(availableDeckHeight, 150.0),
              200.0,
            );

            return Column(
              children: <Widget>[
                SizedBox(
                  height: headerHeight,
                  child: _HeaderBar(
                    onGoToConfig: widget.onGoToConfig,
                    compact: compactWidth,
                  ),
                ),
                SizedBox(height: topGap),
                SizedBox(
                  height: bandHeight,
                  child: _StatusBand(
                    focusIndex: focusIndex,
                    height: bandHeight,
                    onSelect: _selectFocus,
                  ),
                ),
                SizedBox(height: bandGap),
                Expanded(
                  child: Align(
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: contentWidth,
                      height: deckHeight,
                      child: _FocusDeck(
                        focusIndex: focusIndex,
                        focusCardWidth: math.max(
                          0.0,
                          contentWidth - peekWidth - 14,
                        ),
                        peekWidth: peekWidth,
                        onSelect: _selectFocus,
                        onDragUpdate: _handleDragUpdate,
                        onDragEnd: _handleDragEnd,
                        onOpenDetail: _openDetailSheet,
                        onOpenProcess: _openProcessSheet,
                      ),
                    ),
                  ),
                ),
                SizedBox(height: bottomGap),
                SizedBox(
                  height: bottomBarHeight,
                  child: _BottomBar(
                    focusIndex: focusIndex,
                    compact: compactWidth,
                    onOpenDetail: () => _openDetailSheet(focusIndex),
                    onGoToConfig: widget.onGoToConfig,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HeaderBar extends ConsumerWidget {
  const _HeaderBar({required this.onGoToConfig, required this.compact});

  final VoidCallback onGoToConfig;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeDeviceProvider);
    final phase = ref.watch(
      connectionStatusProvider.select((status) => status.phase),
    );
    final lastUpdatedAt = ref.watch(
      connectionStatusProvider.select((status) => status.lastUpdatedAt),
    );
    final phaseText = _phaseLabel(phase);
    final name = active?.name.trim();
    final subtitleParts = <String>[
      if (name != null && name.isNotEmpty) name,
      if (active != null) '${active.pollIntervalSeconds}s 采样',
      if (active == null) '未配置设备' else phaseText,
      if (lastUpdatedAt != null) formatClockTime(lastUpdatedAt),
    ];
    final subtitle = subtitleParts.join(' · ');

    return Row(
      children: <Widget>[
        Container(
          width: 4,
          height: 20,
          decoration: BoxDecoration(
            color: _S3.cpuBlue,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '硬件监测',
          maxLines: 1,
          style: _s3Style(size: 16, weight: FontWeight.w600, height: 1.1),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _s3Style(
              size: compact ? 11.5 : 12,
              color: _S3.textSecondary,
              height: 1.1,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: '配置',
          child: SizedBox(
            width: 88,
            height: 40,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onGoToConfig,
                child: Center(
                  child: Container(
                    width: 88,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _S3.bgCard,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _S3.border),
                    ),
                    child: Text(
                      '配置',
                      maxLines: 1,
                      style: _s3Style(size: 12, weight: FontWeight.w500),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusBand extends StatelessWidget {
  const _StatusBand({
    required this.focusIndex,
    required this.height,
    required this.onSelect,
  });

  final int focusIndex;
  final double height;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: _S3.bgCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _S3.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: _CpuStatusCell(
              selected: focusIndex == 0,
              onTap: () => onSelect(0),
            ),
          ),
          _BandDivider(height: height),
          Expanded(
            child: _GpuStatusCell(
              selected: focusIndex == 1,
              onTap: () => onSelect(1),
            ),
          ),
          _BandDivider(height: height),
          Expanded(
            child: _MemoryStatusCell(
              selected: focusIndex == 2,
              onTap: () => onSelect(2),
            ),
          ),
        ],
      ),
    );
  }
}

class _BandDivider extends StatelessWidget {
  const _BandDivider({required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(width: 1, height: height * 0.62, color: _S3.border),
    );
  }
}

class _StatusCell extends StatelessWidget {
  const _StatusCell({
    required this.label,
    required this.percentText,
    required this.secondary,
    required this.selected,
    required this.accent,
    required this.onTap,
    required this.semanticLabel,
  });

  final String label;
  final String percentText;
  final String secondary;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: semanticLabel,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  margin: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: selected ? _S3.bgMuted : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 3,
                height: 3,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  decoration: BoxDecoration(
                    color: selected ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _s3Style(
                              size: 12,
                              weight: FontWeight.w600,
                              height: 1.1,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          percentText,
                          maxLines: 1,
                          style: _s3Style(
                            size: 15,
                            weight: FontWeight.w600,
                            tabular: true,
                            height: 1.1,
                            color: percentText == _missing
                                ? _S3.textSecondary
                                : _S3.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        secondary,
                        maxLines: 1,
                        style: _s3Style(
                          size: 12,
                          color: _S3.textSecondary,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CpuStatusCell extends ConsumerWidget {
  const _CpuStatusCell({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cpu = ref.watch(cpuMetricProvider);
    final usage = cpu?.usagePercent;
    final temp = _tempOrDash(cpu?.temperatureC);
    final freq = _freqOrDash(cpu?.frequencyMhz);
    return _StatusCell(
      label: 'CPU',
      percentText: _pctOrDash(usage),
      secondary: _joinDot(temp, freq),
      selected: selected,
      accent: _S3.cpuBlue,
      onTap: onTap,
      semanticLabel: 'CPU ${_pctOrDash(usage)} $temp $freq',
    );
  }
}

class _GpuStatusCell extends ConsumerWidget {
  const _GpuStatusCell({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gpu = ref.watch(primaryGpuProvider);
    final usage = gpu?.usagePercent;
    final temp = _tempOrDash(gpu?.temperatureC);
    final vram = _gbRange(gpu?.vramUsedBytes, gpu?.vramTotalBytes);
    return _StatusCell(
      label: 'GPU',
      percentText: _pctOrDash(usage),
      secondary: _joinDot(temp, vram),
      selected: selected,
      accent: _S3.gpuTeal,
      onTap: onTap,
      semanticLabel: 'GPU ${_pctOrDash(usage)} $temp 显存 $vram',
    );
  }
}

class _MemoryStatusCell extends ConsumerWidget {
  const _MemoryStatusCell({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memory = ref.watch(memoryMetricProvider);
    final usage = memory?.usagePercent;
    final segment = _gbRange(memory?.usedBytes, memory?.totalBytes);
    return _StatusCell(
      label: '内存',
      percentText: _pctOrDash(usage),
      secondary: segment,
      selected: selected,
      accent: _S3.cpuBlue,
      onTap: onTap,
      semanticLabel: '内存 ${_pctOrDash(usage)} $segment',
    );
  }
}

class _FocusDeck extends StatelessWidget {
  const _FocusDeck({
    required this.focusIndex,
    required this.focusCardWidth,
    required this.peekWidth,
    required this.onSelect,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onOpenDetail,
    required this.onOpenProcess,
  });

  final int focusIndex;
  final double focusCardWidth;
  final double peekWidth;
  final ValueChanged<int> onSelect;
  final ValueChanged<DragUpdateDetails> onDragUpdate;
  final ValueChanged<DragEndDetails> onDragEnd;
  final ValueChanged<int> onOpenDetail;
  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context) {
    final nextIndex = (focusIndex + 1) % _channelNames.length;
    return GestureDetector(
      key: const ValueKey<String>('landscape_focus_deck'),
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: onDragUpdate,
      onHorizontalDragEnd: onDragEnd,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: focusCardWidth,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onOpenDetail(focusIndex),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                layoutBuilder: (currentChild, previousChildren) {
                  return Stack(
                    fit: StackFit.expand,
                    children: <Widget>[...previousChildren, ?currentChild],
                  );
                },
                transitionBuilder: (child, animation) {
                  final slide = Tween<Offset>(
                    begin: const Offset(0.08, 0),
                    end: Offset.zero,
                  ).animate(animation);
                  return ClipRect(
                    child: FadeTransition(
                      opacity: animation,
                      child: SlideTransition(position: slide, child: child),
                    ),
                  );
                },
                child: KeyedSubtree(
                  key: ValueKey<int>(focusIndex),
                  child: _FocusCardForIndex(
                    index: focusIndex,
                    onOpenProcess: onOpenProcess,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          SizedBox(
            width: peekWidth,
            child: _PeekCard(
              targetIndex: nextIndex,
              onTap: () => onSelect(nextIndex),
            ),
          ),
        ],
      ),
    );
  }
}

class _FocusCardForIndex extends StatelessWidget {
  const _FocusCardForIndex({required this.index, required this.onOpenProcess});

  final int index;
  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context) {
    return switch (index) {
      0 => _CpuFocusCard(onOpenProcess: onOpenProcess),
      1 => _GpuFocusCard(onOpenProcess: onOpenProcess),
      _ => _MemoryFocusCard(onOpenProcess: onOpenProcess),
    };
  }
}

class _MetricSpec {
  const _MetricSpec({
    required this.label,
    required this.value,
    this.hero = false,
  });

  final String label;
  final String value;
  final bool hero;
}

class _TrackSpec {
  const _TrackSpec({
    required this.label,
    required this.stat,
    required this.points,
    required this.minY,
    required this.maxY,
    required this.color,
    this.enabled = true,
  });

  final String label;
  final String stat;
  final List<MetricPoint> points;
  final double minY;
  final double maxY;
  final Color color;
  final bool enabled;
}

class _CpuFocusCard extends ConsumerWidget {
  const _CpuFocusCard({required this.onOpenProcess});

  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cpu = ref.watch(cpuMetricProvider);
    final usageHistory = ref.watch(cpuHistoryProvider);
    final tempHistory = ref.watch(
      metricHistoryProvider(MetricKind.cpuTemperature),
    );
    final averageTemp = _averageOf(tempHistory);
    final maxCore = _maxCorePercent(cpu?.perCoreUsagePercent);
    return _FocusCardShell(
      channelIndex: 0,
      title: 'CPU 详情',
      subtitle: '负载与温度分轨显示',
      accent: _S3.cpuBlue,
      metrics: <_MetricSpec>[
        _MetricSpec(
          label: '使用率',
          value: _pctOrDash(cpu?.usagePercent),
          hero: true,
        ),
        _MetricSpec(label: '核心温度', value: _tempOrDash(cpu?.temperatureC)),
        _MetricSpec(label: '平均温度', value: _tempOrDash(averageTemp)),
        _MetricSpec(label: '当前频率', value: _freqOrDash(cpu?.frequencyMhz)),
        _MetricSpec(label: '最高核心', value: _pctOrDash(maxCore)),
      ],
      upperTrack: _TrackSpec(
        label: '负载',
        stat: _percentAvgPeakStat(usageHistory),
        points: usageHistory,
        minY: 0,
        maxY: 100,
        color: _S3.cpuBlue,
      ),
      lowerTrack: _TrackSpec(
        label: '温度',
        stat: _tempAverageStat(tempHistory),
        points: tempHistory,
        minY: 40,
        maxY: 100,
        color: _S3.cpuBlue,
      ),
      onOpenProcess: onOpenProcess,
    );
  }
}

class _GpuFocusCard extends ConsumerWidget {
  const _GpuFocusCard({required this.onOpenProcess});

  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gpu = ref.watch(primaryGpuProvider);
    final usageHistory = ref.watch(gpuUsageHistoryProvider);
    final tempHistory = ref.watch(
      metricHistoryProvider(MetricKind.gpuTemperature),
    );
    final ratio = _vramRatio(gpu);
    return _FocusCardShell(
      channelIndex: 1,
      title: 'GPU 详情',
      subtitle: '负载与温度分轨显示',
      accent: _S3.gpuTeal,
      metrics: <_MetricSpec>[
        _MetricSpec(
          label: '使用率',
          value: _pctOrDash(gpu?.usagePercent),
          hero: true,
        ),
        _MetricSpec(label: '核心温度', value: _tempOrDash(gpu?.temperatureC)),
        _MetricSpec(label: '显存已用', value: _bytesShort(gpu?.vramUsedBytes)),
        _MetricSpec(label: '显存占比', value: _pctOrDash(ratio)),
        _MetricSpec(label: '显存总量', value: _bytesShort(gpu?.vramTotalBytes)),
      ],
      upperTrack: _TrackSpec(
        label: '负载',
        stat: _percentAvgPeakStat(usageHistory),
        points: usageHistory,
        minY: 0,
        maxY: 100,
        color: _S3.gpuTeal,
      ),
      lowerTrack: _TrackSpec(
        label: '温度',
        stat: _tempAverageStat(tempHistory),
        points: tempHistory,
        minY: 40,
        maxY: 100,
        color: _S3.gpuTeal,
      ),
      onOpenProcess: onOpenProcess,
    );
  }
}

class _MemoryFocusCard extends ConsumerWidget {
  const _MemoryFocusCard({required this.onOpenProcess});

  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memory = ref.watch(memoryMetricProvider);
    final usageHistory = ref.watch(
      metricHistoryProvider(MetricKind.memoryUsage),
    );
    final usedHistory = ref.watch(memoryUsedBytesHistoryProvider);
    final totalBytes = memory?.totalBytes;
    final capacityEnabled = totalBytes != null && totalBytes > 0;
    return _FocusCardShell(
      channelIndex: 2,
      title: '内存详情',
      subtitle: '占用趋势分轨显示',
      accent: _S3.cpuBlue,
      metrics: <_MetricSpec>[
        _MetricSpec(
          label: '占用率',
          value: _pctOrDash(memory?.usagePercent),
          hero: true,
        ),
        _MetricSpec(label: '已用容量', value: _bytesShort(memory?.usedBytes)),
        _MetricSpec(label: '可用容量', value: _bytesShort(memory?.availableBytes)),
        const _MetricSpec(label: '内存速率', value: _missing),
        _MetricSpec(label: '总容量', value: _bytesShort(memory?.totalBytes)),
      ],
      upperTrack: _TrackSpec(
        label: '占用',
        stat: _percentAvgPeakStat(usageHistory),
        points: usageHistory,
        minY: 0,
        maxY: 100,
        color: _S3.cpuBlue,
      ),
      lowerTrack: _TrackSpec(
        label: '容量',
        stat: _capacityAverageStat(usedHistory, enabled: capacityEnabled),
        points: usedHistory,
        minY: 0,
        maxY: capacityEnabled ? totalBytes.toDouble() : 1,
        color: _S3.cpuBlue,
        enabled: capacityEnabled,
      ),
      onOpenProcess: onOpenProcess,
    );
  }
}

class _FocusCardShell extends StatelessWidget {
  const _FocusCardShell({
    required this.channelIndex,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.metrics,
    required this.upperTrack,
    required this.lowerTrack,
    required this.onOpenProcess,
  });

  final int channelIndex;
  final String title;
  final String subtitle;
  final Color accent;
  final List<_MetricSpec> metrics;
  final _TrackSpec upperTrack;
  final _TrackSpec lowerTrack;
  final VoidCallback onOpenProcess;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final tight = height < 190;
        final leftPad = width < 500 ? 18.0 : 24.0;
        const rightPad = 12.0;
        final innerWidth = math.max(0.0, width - leftPad - rightPad);
        final processWidth = innerWidth < 330
            ? 104.0
            : (innerWidth * 0.29).clamp(112.0, 166.0).toDouble();
        final verticalPad = tight ? 6.0 : 8.0;
        final headerHeight = tight ? 17.0 : 19.0;
        final metricsHeight = tight ? 42.0 : 50.0;
        final gap = tight ? 3.0 : 5.0;

        return Container(
          decoration: BoxDecoration(
            color: _S3.bgCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _S3.border),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: _S3.textPrimary.withValues(alpha: 0.03),
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Stack(
            children: <Widget>[
              Positioned(
                left: 0,
                top: tight ? 10 : 14,
                bottom: tight ? 10 : 14,
                width: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  leftPad,
                  verticalPad,
                  rightPad,
                  verticalPad,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(
                      height: headerHeight,
                      child: Row(
                        children: <Widget>[
                          Text(
                            title,
                            maxLines: 1,
                            style: _s3Style(
                              size: 15,
                              weight: FontWeight.w600,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _s3Style(
                                size: 12,
                                color: _S3.textSecondary,
                                height: 1.1,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _PaginationDots(index: channelIndex, accent: accent),
                        ],
                      ),
                    ),
                    SizedBox(height: gap),
                    SizedBox(
                      height: metricsHeight,
                      child: _MetricColumns(
                        metrics: metrics,
                        width: innerWidth,
                      ),
                    ),
                    SizedBox(height: gap),
                    Container(height: 1, color: _S3.border),
                    SizedBox(height: gap),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              children: <Widget>[
                                Expanded(child: _TrendTrack(spec: upperTrack)),
                                const SizedBox(height: 3),
                                Expanded(child: _TrendTrack(spec: lowerTrack)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(width: 1, color: _S3.border),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: processWidth,
                            child: _ProcessPanel(onOpen: onOpenProcess),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PaginationDots extends StatelessWidget {
  const _PaginationDots({required this.index, required this.accent});

  final int index;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (var position = 0; position < _channelNames.length; position += 1)
          Padding(
            padding: EdgeInsets.only(left: position == 0 ? 0 : 4),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              width: position == index ? 14 : 6,
              height: position == index ? 5 : 6,
              decoration: BoxDecoration(
                color: position == index ? accent : _S3.dotInactive,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
      ],
    );
  }
}

class _MetricColumns extends StatelessWidget {
  const _MetricColumns({required this.metrics, required this.width});

  final List<_MetricSpec> metrics;
  final double width;

  @override
  Widget build(BuildContext context) {
    final bigSize = width < 440
        ? 24.0
        : width < 520
        ? 28.0
        : 32.0;
    final otherSize = width < 440
        ? 16.0
        : width < 520
        ? 18.0
        : 20.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var index = 0; index < metrics.length; index += 1)
          Expanded(
            flex: index == metrics.length - 1 ? 11 : 10,
            child: Padding(
              padding: EdgeInsets.only(
                right: index == metrics.length - 1 ? 0 : 4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    metrics[index].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _s3Style(
                      size: 11.5,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.bottomLeft,
                        child: Text(
                          metrics[index].value,
                          maxLines: 1,
                          style: _s3Style(
                            size: metrics[index].hero ? bigSize : otherSize,
                            weight: FontWeight.w600,
                            height: 1.0,
                            tabular: true,
                            color: metrics[index].value == _missing
                                ? _S3.textSecondary
                                : _S3.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _TrendTrack extends StatelessWidget {
  const _TrendTrack({required this.spec});

  final _TrackSpec spec;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final statsWidth = constraints.maxWidth < 300 ? 84.0 : 98.0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    width: 26,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: Text(
                        spec.label,
                        maxLines: 1,
                        style: _s3Style(
                          size: 11,
                          color: _S3.textSecondary,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2, bottom: 1),
                      child: _MiniTrendChart(spec: spec),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: statsWidth,
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.bottomRight,
                        child: Text(
                          spec.stat,
                          maxLines: 1,
                          style: _s3Style(
                            size: 10.5,
                            color: _S3.textSecondary,
                            height: 1.1,
                            tabular: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Container(
              height: 1,
              margin: const EdgeInsets.only(left: 32),
              color: _S3.border,
            ),
          ],
        );
      },
    );
  }
}

class _MiniTrendChart extends StatelessWidget {
  const _MiniTrendChart({required this.spec});

  final _TrackSpec spec;

  @override
  Widget build(BuildContext context) {
    if (!spec.enabled) {
      return const _DashedPlaceholder();
    }
    final spots = _buildSpots(spec.points, minY: spec.minY, maxY: spec.maxY);
    if (spots == null) {
      return const _DashedPlaceholder();
    }
    return _RealSparkline(
      spots: spots,
      minY: spec.minY,
      maxY: spec.maxY,
      color: spec.color,
    );
  }
}

class _MiniSparkline extends StatelessWidget {
  const _MiniSparkline({required this.points, required this.color});

  final List<MetricPoint> points;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final spots = _buildSpots(points, minY: 0, maxY: 100);
    if (spots == null) {
      return const _DashedPlaceholder();
    }
    return _RealSparkline(spots: spots, minY: 0, maxY: 100, color: color);
  }
}

class _RealSparkline extends StatelessWidget {
  const _RealSparkline({
    required this.spots,
    required this.minY,
    required this.maxY,
    required this.color,
  });

  final List<FlSpot> spots;
  final double minY;
  final double maxY;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return LineChart(
      LineChartData(
        minX: 0,
        maxX: 60,
        minY: minY,
        maxY: maxY,
        clipData: const FlClipData.all(),
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        titlesData: const FlTitlesData(
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        lineTouchData: const LineTouchData(enabled: false),
        lineBarsData: <LineChartBarData>[
          LineChartBarData(
            spots: spots,
            isCurved: false,
            barWidth: 2,
            color: color,
            isStrokeCapRound: true,
            isStrokeJoinRound: true,
            dotData: FlDotData(show: spots.length == 1),
            belowBarData: BarAreaData(show: false),
          ),
        ],
      ),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }
}

class _DashedPlaceholder extends StatelessWidget {
  const _DashedPlaceholder();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          alignment: Alignment.center,
          children: <Widget>[
            CustomPaint(
              size: Size(constraints.maxWidth, constraints.maxHeight),
              painter: _DashedLinePainter(),
            ),
            DecoratedBox(
              decoration: const BoxDecoration(color: _S3.bgCard),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '暂无传感器数据',
                  maxLines: 1,
                  style: _s3Style(size: 10, color: _S3.textSecondary),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _S3.border
      ..strokeWidth = 1;
    final y = size.height * 0.55;
    const dash = 5.0;
    const gap = 4.0;
    var x = 0.0;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + dash, size.width), y),
        paint,
      );
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ProcessPanel extends StatelessWidget {
  const _ProcessPanel({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '进程归因',
                maxLines: 1,
                style: _s3Style(
                  size: 12,
                  color: _S3.textSecondary,
                  height: 1.1,
                ),
              ),
            ),
            Tooltip(
              message: '查看 Top 进程',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 3,
                  ),
                  child: Text(
                    '全部 ›',
                    maxLines: 1,
                    style: _s3Style(
                      size: 11,
                      weight: FontWeight.w500,
                      color: _S3.cpuBlue,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        Expanded(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '暂无进程数据',
                    maxLines: 1,
                    style: _s3Style(
                      size: 11,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '后端未提供',
                    maxLines: 1,
                    style: _s3Style(
                      size: 9.5,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _PeekCard extends ConsumerWidget {
  const _PeekCard({required this.targetIndex, required this.onTap});

  final int targetIndex;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (targetIndex) {
      case 0:
        final cpu = ref.watch(cpuMetricProvider);
        final points = ref.watch(cpuHistoryProvider);
        return _PeekCardFrame(
          title: 'CPU',
          subtitle: 'CPU 负载',
          value: _pctOrDash(cpu?.usagePercent),
          secondary: _joinDot(
            _tempOrDash(cpu?.temperatureC),
            _freqOrDash(cpu?.frequencyMhz),
          ),
          points: points,
          color: _S3.cpuBlue,
          onTap: onTap,
        );
      case 1:
        final gpu = ref.watch(primaryGpuProvider);
        final points = ref.watch(gpuUsageHistoryProvider);
        return _PeekCardFrame(
          title: 'GPU',
          subtitle: 'GPU 负载',
          value: _pctOrDash(gpu?.usagePercent),
          secondary: _joinDot(
            _tempOrDash(gpu?.temperatureC),
            _bytesShort(gpu?.vramUsedBytes),
          ),
          points: points,
          color: _S3.gpuTeal,
          onTap: onTap,
        );
      default:
        final memory = ref.watch(memoryMetricProvider);
        final points = ref.watch(metricHistoryProvider(MetricKind.memoryUsage));
        return _PeekCardFrame(
          title: '内存',
          subtitle: '内存占用',
          value: _pctOrDash(memory?.usagePercent),
          secondary: _gbRange(memory?.usedBytes, memory?.totalBytes),
          points: points,
          color: _S3.cpuBlue,
          onTap: onTap,
        );
    }
  }
}

class _PeekCardFrame extends StatelessWidget {
  const _PeekCardFrame({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.secondary,
    required this.points,
    required this.color,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final String value;
  final String secondary;
  final List<MetricPoint> points;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 150;
        final valueSize = compact ? 26.0 : 30.0;
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Container(
              decoration: BoxDecoration(
                color: _S3.bgCard,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _S3.border),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: _S3.textPrimary.withValues(alpha: 0.03),
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              padding: EdgeInsets.fromLTRB(
                compact ? 10 : 14,
                compact ? 9 : 12,
                compact ? 8 : 12,
                compact ? 9 : 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _s3Style(
                            size: 14,
                            weight: FontWeight.w600,
                            height: 1.1,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: _S3.textSecondary,
                      ),
                    ],
                  ),
                  SizedBox(height: compact ? 4 : 8),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _s3Style(
                      size: 11,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                  SizedBox(height: compact ? 2 : 4),
                  Text(
                    value,
                    maxLines: 1,
                    style: _s3Style(
                      size: valueSize,
                      weight: FontWeight.w600,
                      tabular: true,
                      height: 1.05,
                      color: value == _missing
                          ? _S3.textSecondary
                          : _S3.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      secondary,
                      maxLines: 1,
                      style: _s3Style(
                        size: 12,
                        color: _S3.textSecondary,
                        tabular: true,
                        height: 1.1,
                      ),
                    ),
                  ),
                  SizedBox(height: compact ? 6 : 10),
                  Container(height: 1, color: _S3.border),
                  SizedBox(height: compact ? 5 : 8),
                  Text(
                    '占用趋势',
                    maxLines: 1,
                    style: _s3Style(
                      size: 11,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: _MiniSparkline(points: points, color: color),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BottomBar extends ConsumerWidget {
  const _BottomBar({
    required this.focusIndex,
    required this.compact,
    required this.onOpenDetail,
    required this.onGoToConfig,
  });

  final int focusIndex;
  final bool compact;
  final VoidCallback onOpenDetail;
  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeDeviceProvider);
    final isFetching = ref.watch(
      connectionStatusProvider.select((status) => status.isFetching),
    );
    return Row(
      children: <Widget>[
        Tooltip(
          message: '最近 60 秒缓存',
          child: Container(
            height: 36,
            padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
            decoration: BoxDecoration(
              color: _S3.bgCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _S3.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (!compact) ...<Widget>[
                  Text(
                    '实时窗口',
                    maxLines: 1,
                    style: _s3Style(
                      size: 11.5,
                      color: _S3.textSecondary,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: _S3.bgBlueTint,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    '1 分钟',
                    maxLines: 1,
                    style: _s3Style(
                      size: 12,
                      weight: FontWeight.w600,
                      color: _S3.cpuBlue,
                      height: 1.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const Spacer(),
        SizedBox(
          width: compact ? 78 : 84,
          child: _BarButton(
            label: isFetching ? '刷新中' : '刷新',
            tooltip: '立即刷新',
            icon: isFetching ? null : Icons.refresh_rounded,
            onTap: active == null
                ? null
                : () => unawaited(
                    ref.read(sessionControllerProvider.notifier).refreshNow(),
                  ),
            background: _S3.bgControl,
            borderColor: null,
            textColor: active == null ? _S3.textSecondary : _S3.textPrimary,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: compact ? 70 : 76,
          child: _BarButton(
            label: '详情',
            tooltip: '详情',
            onTap: onOpenDetail,
            background: _S3.bgControl,
            borderColor: null,
            textColor: _S3.textPrimary,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: compact ? 70 : 76,
          child: _BarButton(
            label: '设置',
            tooltip: '设置',
            onTap: onGoToConfig,
            background: _S3.bgControl,
            borderColor: null,
            textColor: _S3.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
    required this.background,
    required this.borderColor,
    required this.textColor,
    this.icon,
  });

  final String label;
  final String tooltip;
  final VoidCallback? onTap;
  final Color background;
  final Color? borderColor;
  final Color textColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        height: 40,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Center(
              child: Container(
                height: 36,
                width: double.infinity,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(10),
                  border: borderColor == null
                      ? null
                      : Border.all(color: borderColor!),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    if (icon != null) ...<Widget>[
                      Icon(icon, size: 15, color: textColor),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: _s3Style(
                            size: 12.5,
                            weight: FontWeight.w500,
                            color: textColor,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailSheetContent extends ConsumerWidget {
  const _DetailSheetContent({required this.channelIndex});

  final int channelIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<({String label, String value})> current;
    final List<({String label, String value})> stats;
    const notProvided = '当前后端快照未提供功率、GPU 频率、内存速率与进程列表。';
    switch (channelIndex) {
      case 0:
        final cpu = ref.watch(cpuMetricProvider);
        final usageHistory = ref.watch(cpuHistoryProvider);
        final tempHistory = ref.watch(
          metricHistoryProvider(MetricKind.cpuTemperature),
        );
        current = <({String label, String value})>[
          (label: '使用率', value: _pctOrDash(cpu?.usagePercent)),
          (label: '核心温度', value: _tempOrDash(cpu?.temperatureC)),
          (label: '平均温度', value: _tempOrDash(_averageOf(tempHistory))),
          (label: '当前频率', value: _freqOrDash(cpu?.frequencyMhz)),
          (
            label: '最高核心',
            value: _pctOrDash(_maxCorePercent(cpu?.perCoreUsagePercent)),
          ),
        ];
        stats = <({String label, String value})>[
          (label: '负载', value: _triplePercentStat(usageHistory)),
          (label: '温度', value: _tripleTempStat(tempHistory)),
        ];
      case 1:
        final gpu = ref.watch(primaryGpuProvider);
        final usageHistory = ref.watch(gpuUsageHistoryProvider);
        final tempHistory = ref.watch(
          metricHistoryProvider(MetricKind.gpuTemperature),
        );
        current = <({String label, String value})>[
          (label: '使用率', value: _pctOrDash(gpu?.usagePercent)),
          (label: '核心温度', value: _tempOrDash(gpu?.temperatureC)),
          (label: '显存已用', value: _bytesShort(gpu?.vramUsedBytes)),
          (label: '显存占比', value: _pctOrDash(_vramRatio(gpu))),
          (label: '显存总量', value: _bytesShort(gpu?.vramTotalBytes)),
        ];
        stats = <({String label, String value})>[
          (label: '负载', value: _triplePercentStat(usageHistory)),
          (label: '温度', value: _tripleTempStat(tempHistory)),
        ];
      default:
        final memory = ref.watch(memoryMetricProvider);
        final usageHistory = ref.watch(
          metricHistoryProvider(MetricKind.memoryUsage),
        );
        final usedHistory = ref.watch(memoryUsedBytesHistoryProvider);
        final capacityEnabled = memory != null && memory.totalBytes > 0;
        current = <({String label, String value})>[
          (label: '占用率', value: _pctOrDash(memory?.usagePercent)),
          (label: '已用容量', value: _bytesShort(memory?.usedBytes)),
          (label: '可用容量', value: _bytesShort(memory?.availableBytes)),
          (label: '内存速率', value: _missing),
          (label: '总容量', value: _bytesShort(memory?.totalBytes)),
        ];
        stats = <({String label, String value})>[
          (label: '占用', value: _triplePercentStat(usageHistory)),
          (
            label: '容量',
            value: _tripleCapacityStat(usedHistory, enabled: capacityEnabled),
          ),
        ];
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '当前值',
          style: _s3Style(size: 12, color: _S3.textSecondary, height: 1.1),
        ),
        const SizedBox(height: 8),
        for (final item in current) ...<Widget>[
          _DetailRow(label: item.label, value: item.value),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 6),
        Text(
          '最近 60 秒',
          style: _s3Style(size: 12, color: _S3.textSecondary, height: 1.1),
        ),
        const SizedBox(height: 8),
        for (final item in stats) ...<Widget>[
          _DetailRow(label: item.label, value: item.value),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 8),
        Text(
          notProvided,
          style: _s3Style(size: 11, color: _S3.textSecondary, height: 1.3),
        ),
      ],
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 76,
          child: Text(
            label,
            style: _s3Style(size: 12, color: _S3.textSecondary, height: 1.2),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: _s3Style(
              size: 12,
              weight: FontWeight.w500,
              height: 1.2,
              tabular: true,
            ),
          ),
        ),
      ],
    );
  }
}
