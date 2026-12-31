import 'package:material_ui/material_ui.dart';

import '../ui_spacing.dart';

/// 指标占用程度对应的强调色：正常主色、偏高暖色、过高错误色。
Color metricUsageColor(ColorScheme scheme, double? percent) {
  if (percent == null || percent.isNaN) {
    return scheme.outline;
  }
  if (percent >= 85) {
    return scheme.error;
  }
  if (percent >= 70) {
    return scheme.tertiary;
  }
  return scheme.primary;
}

/// 指标占用程度对应的状态标签。
({String label, Color color}) metricUsageStatus(
  ColorScheme scheme,
  double? percent,
) {
  if (percent == null || percent.isNaN) {
    return (label: '未获取', color: scheme.outline);
  }
  if (percent >= 85) {
    return (label: '高负载', color: scheme.error);
  }
  if (percent >= 70) {
    return (label: '偏高', color: scheme.tertiary);
  }
  return (label: '正常', color: scheme.primary);
}

/// 紧凑胶囊标签，用于卡片标题右侧状态或比例。
class MetricStatusBadge extends StatelessWidget {
  const MetricStatusBadge({
    super.key,
    required this.label,
    this.color,
    this.showDot = false,
  });

  final String label;
  final Color? color;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolved = color ?? scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: UiSpacing.pillHorizontal,
        vertical: UiSpacing.pillVertical,
      ),
      decoration: BoxDecoration(
        color: resolved.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: resolved.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showDot) ...<Widget>[
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                color: resolved,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: UiSpacing.smallGap),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: resolved,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
                fontSize: 10.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 统一圆角、柔和表面色与浅边界的指标卡片容器。
class MetricCard extends StatelessWidget {
  const MetricCard({
    super.key,
    required this.title,
    required this.icon,
    this.badge,
    this.badgeColor,
    this.child,
    this.padding = UiSpacing.cardPaddingAll,
    this.margin = UiSpacing.cardMargin,
  });

  final String title;
  final IconData icon;
  final String? badge;
  final Color? badgeColor;
  final Widget? child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = badgeColor ?? scheme.primary;
    return Card(
      margin: margin,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiSpacing.cardRadius),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: UiSpacing.iconBox,
                  height: UiSpacing.iconBox,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: accent),
                ),
                const SizedBox(width: UiSpacing.itemGap),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (badge != null) ...<Widget>[
                  const SizedBox(width: UiSpacing.smallGap),
                  Flexible(
                    child: MetricStatusBadge(
                      label: badge!,
                      color: badgeColor ?? scheme.primary,
                    ),
                  ),
                ],
              ],
            ),
            if (child != null) ...<Widget>[const SizedBox(height: 10), child!],
          ],
        ),
      ),
    );
  }
}

/// 放大的核心指标数值与说明标签。
class MetricHeroValue extends StatelessWidget {
  const MetricHeroValue({
    super.key,
    required this.label,
    required this.value,
    this.color,
  });

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 1),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontSize: 30,
              fontWeight: FontWeight.w800,
              height: 1.1,
              letterSpacing: -0.6,
              color: color ?? scheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}

/// 圆角占用比例进度条。
class MetricProgressBar extends StatelessWidget {
  const MetricProgressBar({
    super.key,
    required this.percent,
    this.color,
    this.thickness = 7,
  });

  final double? percent;
  final Color? color;
  final double thickness;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolved = color ?? metricUsageColor(scheme, percent);
    final ratio = percent == null || percent!.isNaN
        ? 0.0
        : (percent! / 100).clamp(0.0, 1.0).toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: LinearProgressIndicator(
        value: ratio,
        minHeight: thickness,
        color: resolved,
        backgroundColor: resolved.withValues(alpha: 0.14),
      ),
    );
  }
}

typedef MetricParameter = ({String label, String value});

/// 紧凑参数块：用于频率/核心/温度、显存、磁盘容量等次要信息。
class MetricParameterTile extends StatelessWidget {
  const MetricParameterTile({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// 等宽排列的紧凑参数块行。
class MetricParameterRow extends StatelessWidget {
  const MetricParameterRow({super.key, required this.parameters});

  final List<MetricParameter> parameters;

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (var index = 0; index < parameters.length; index++) ...<Widget>[
            if (index > 0) const SizedBox(width: UiSpacing.itemGap),
            Expanded(
              child: MetricParameterTile(
                label: parameters[index].label,
                value: parameters[index].value,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
