import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../state/providers.dart';
import '../formatters.dart';

/// “数据”页顶部状态条：设备名/地址、在线/离线、最近更新时间、自动请求开关。
/// 使用 select 精确监听，避免表单状态变化引起重建。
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
    final errorMessage = ref.watch(
      connectionStatusProvider.select((status) => status.errorMessage),
    );
    final theme = Theme.of(context);

    final phaseText = switch (phase) {
      ConnectionPhase.disconnected => '离线',
      ConnectionPhase.connecting => '连接中',
      ConnectionPhase.online => '在线',
      ConnectionPhase.retrying => '重连中',
      ConnectionPhase.paused => '已暂停',
    };
    final phaseColor = switch (phase) {
      ConnectionPhase.online => Colors.green,
      ConnectionPhase.retrying => Colors.orange,
      ConnectionPhase.connecting => Colors.blue,
      ConnectionPhase.paused => Colors.grey,
      ConnectionPhase.disconnected => theme.colorScheme.outline,
    };
    final address = active == null
        ? '未配置地址'
        : '${active.protocol}://${active.host}:${active.port}';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(Icons.circle, size: 12, color: phaseColor),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              active?.name ?? '未配置设备',
                              style: theme.textTheme.titleMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        address,
                        style: theme.textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '立即刷新',
                  onPressed: active == null
                      ? null
                      : () => ref
                            .read(sessionControllerProvider.notifier)
                            .refreshNow(),
                  icon: isFetching
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  '状态：$phaseText',
                  style: TextStyle(
                    color: phaseColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text('最近更新：${formatDateTime(lastUpdatedAt)}'),
                Text('自动请求：${autoRefreshEnabled ? '已开启' : '已暂停'}'),
              ],
            ),
            if (errorMessage != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '错误：$errorMessage',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
