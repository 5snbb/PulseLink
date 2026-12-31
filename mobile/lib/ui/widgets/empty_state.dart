import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../state/providers.dart';
import '../ui_spacing.dart';

/// 未配置设备、或离线且无快照时的空状态。
class DataEmptyState extends ConsumerWidget {
  const DataEmptyState({super.key, required this.onGoToConfig});

  final VoidCallback onGoToConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeDeviceProvider);
    final phase = ref.watch(
      connectionStatusProvider.select((status) => status.phase),
    );
    final theme = Theme.of(context);

    final String title;
    final String message;
    if (active == null) {
      title = '尚未配置设备';
      message = '请先在“配置”页填写电脑地址、端口与令牌，保存并连接后查看 CPU、GPU、内存与磁盘监测数据。';
    } else if (phase == ConnectionPhase.disconnected ||
        phase == ConnectionPhase.paused) {
      title = '暂无监测数据';
      message = '当前设备离线且没有可用快照，请前往“配置”页检查配置并重新连接。';
    } else {
      title = '等待监测数据';
      message = '正在等待设备返回首个硬件快照，也可以稍后点击右上角刷新按钮。';
    }

    return Card(
      margin: UiSpacing.cardMargin,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.monitor_heart_outlined,
                size: 42,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 10),
              Text(title, style: theme.textTheme.titleMedium),
              const SizedBox(height: UiSpacing.itemGap),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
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
