import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../state/providers.dart';
import '../formatters.dart';
import '../ui_spacing.dart';
import 'metric_components.dart';

/// “数据”页顶部状态条：设备名/地址、在线/离线、最近更新时间、自动请求开关。
/// 使用 select 精确监听，避免表单状态变化引起重建；不展示连接错误详情。
class DeviceStatusBar extends ConsumerWidget {
  const DeviceStatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeDeviceProvider);
    final phase = ref.watch(
      connectionStatusProvider.select((status) => status.phase),
    );
    final lastUpdatedAt = ref.watch(
      connectionStatusProvider.select((status) => status.lastUpdatedAt),
    );
    final autoRefreshEnabled = ref.watch(
      connectionStatusProvider.select((status) => status.autoRefreshEnabled),
    );
    final isFetching = ref.watch(
      connectionStatusProvider.select((status) => status.isFetching),
    );
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final phaseText = switch (phase) {
      ConnectionPhase.disconnected => '离线',
      ConnectionPhase.connecting => '连接中',
      ConnectionPhase.online => '在线',
      ConnectionPhase.retrying => '重连中',
      ConnectionPhase.paused => '已暂停',
    };
    final phaseColor = switch (phase) {
      ConnectionPhase.online => scheme.primary,
      ConnectionPhase.retrying => scheme.tertiary,
      ConnectionPhase.connecting => scheme.secondary,
      ConnectionPhase.paused => scheme.outline,
      ConnectionPhase.disconnected => scheme.outline,
    };
    final address = active == null
        ? '未配置地址'
        : '${active.protocol}://${active.host}:${active.port}';

    return Card(
      margin: UiSpacing.cardMargin,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiSpacing.cardRadius),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: UiSpacing.iconBox,
                  height: UiSpacing.iconBox,
                  decoration: BoxDecoration(
                    color: phaseColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.computer_rounded,
                    size: 18,
                    color: phaseColor,
                  ),
                ),
                const SizedBox(width: UiSpacing.smallGap + 2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        active?.name ?? '未配置设备',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: UiSpacing.smallGap),
                IconButton(
                  tooltip: '立即刷新',
                  style: IconButton.styleFrom(
                    backgroundColor: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.65,
                    ),
                    foregroundColor: scheme.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: active == null
                      ? null
                      : () => ref
                            .read(sessionControllerProvider.notifier)
                            .refreshNow(),
                  icon: isFetching
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.primary,
                          ),
                        )
                      : const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: UiSpacing.sectionGap),
            Wrap(
              spacing: UiSpacing.smallGap,
              runSpacing: UiSpacing.smallGap,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                MetricStatusBadge(
                  label: '状态：$phaseText',
                  color: phaseColor,
                  showDot: true,
                ),
                MetricStatusBadge(
                  label: '最近更新：${formatDateTime(lastUpdatedAt)}',
                  color: scheme.onSurfaceVariant,
                ),
                MetricStatusBadge(
                  label: '自动请求：${autoRefreshEnabled ? '已开启' : '已暂停'}',
                  color: autoRefreshEnabled
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
