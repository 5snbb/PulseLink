import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../repository/device_config.dart';
import '../../state/providers.dart';
import '../ui_spacing.dart';

/// “配置”页：设备配置表单与连接操作，仅保留紧凑的连接结果反馈。
///
/// 该页面常驻在 [IndexedStack] 中，切换 Tab 不会销毁表单状态，
/// 也不会触发重连或重置定时器。
class ConfigPage extends ConsumerStatefulWidget {
  const ConfigPage({super.key});

  @override
  ConsumerState<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends ConsumerState<ConfigPage> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _portController = TextEditingController(
    text: '8765',
  );
  final TextEditingController _tokenController = TextEditingController();

  String _protocol = 'http';
  int _intervalSeconds = 5;
  bool _obscureToken = true;
  String? _formDeviceId;
  bool _saving = false;

  @override
  void dispose() {
    _nameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  void _fillForm(DeviceConfig config) {
    _formDeviceId = config.id;
    _nameController.text = config.name;
    _hostController.text = config.host;
    _portController.text = config.port.toString();
    _tokenController.text = config.token;
    _protocol = config.protocol;
    _intervalSeconds = config.pollIntervalSeconds;
  }

  Future<DeviceConfig> _saveForm({bool showMessage = true}) async {
    final port = int.tryParse(_portController.text.trim());
    if (port == null) {
      throw const FormatException('端口必须是数字');
    }
    final saved = await ref
        .read(sessionControllerProvider.notifier)
        .saveDevice(
          id: _formDeviceId,
          name: _nameController.text,
          host: _hostController.text,
          port: port,
          protocol: _protocol,
          token: _tokenController.text,
          pollIntervalSeconds: _intervalSeconds,
        );
    if (mounted) {
      setState(() => _formDeviceId = saved.id);
      if (showMessage) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已保存设备：${saved.name}')));
      }
    }
    return saved;
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      await action();
      if (successMessage != null && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(successMessage)));
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('操作失败：${_friendlyError(error)}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String _friendlyError(Object error) {
    if (error is ArgumentError) {
      return '${error.message}';
    }
    if (error is FormatException) {
      return error.message;
    }
    if (error is StateError) {
      return error.message;
    }
    return '$error';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<DeviceConfig?>(activeDeviceProvider, (previous, next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        if (next != null && next.id != _formDeviceId) {
          setState(() => _fillForm(next));
        } else if (next == null && _formDeviceId != null) {
          setState(() => _formDeviceId = null);
        }
      });
    });

    return ListView(
      padding: UiSpacing.pagePadding,
      children: <Widget>[
        _buildDeviceForm(context),
        const SizedBox(height: UiSpacing.cardGap),
        const _CompactConnectionFeedback(),
      ],
    );
  }

  Widget _buildDeviceForm(BuildContext context) {
    return Card(
      child: Padding(
        padding: UiSpacing.cardPaddingAll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('设备配置', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: UiSpacing.sectionGap),
            Consumer(
              builder: (context, ref, _) {
                final devices = ref.watch(devicesProvider);
                final active = ref.watch(activeDeviceProvider);
                final selectedId =
                    devices.any((item) => item.id == _formDeviceId)
                    ? _formDeviceId
                    : (devices.any((item) => item.id == active?.id)
                          ? active?.id
                          : null);
                return Row(
                  children: <Widget>[
                    Expanded(
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: '已保存设备',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            isExpanded: true,
                            value: selectedId,
                            hint: const Text('新建设备'),
                            items: devices
                                .map(
                                  (device) => DropdownMenuItem<String>(
                                    value: device.id,
                                    child: Text(
                                      '${device.name} (${device.host}:${device.port})',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(growable: false),
                            onChanged: devices.isEmpty
                                ? null
                                : (id) {
                                    if (id == null) {
                                      return;
                                    }
                                    final device = devices.firstWhere(
                                      (item) => item.id == id,
                                    );
                                    _runAction(() async {
                                      await ref
                                          .read(
                                            sessionControllerProvider.notifier,
                                          )
                                          .selectDevice(id);
                                      if (mounted) {
                                        setState(() => _fillForm(device));
                                      }
                                    });
                                  },
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '删除当前设备',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: active == null
                          ? null
                          : () => _runAction(() async {
                              final deletedId = active.id;
                              await ref
                                  .read(sessionControllerProvider.notifier)
                                  .deleteDevice(deletedId);
                              if (mounted && _formDeviceId == deletedId) {
                                setState(() {
                                  _formDeviceId = null;
                                  _nameController.clear();
                                  _hostController.clear();
                                  _portController.text = '8765';
                                  _tokenController.clear();
                                });
                              }
                            }, successMessage: '设备已删除'),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: UiSpacing.fieldGap),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: '设备名称',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: UiSpacing.fieldGap),
            TextField(
              controller: _hostController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '电脑地址（主机或 IP）',
                helperText:
                    '模拟器访问宿主机请填 10.0.2.2；真机请填电脑局域网 IP；'
                    '127.0.0.1 仅表示手机自身。',
                helperMaxLines: 3,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: UiSpacing.fieldGap),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '端口',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: UiSpacing.fieldGap),
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: '协议',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: _protocol,
                        items: const <DropdownMenuItem<String>>[
                          DropdownMenuItem(value: 'http', child: Text('HTTP')),
                          DropdownMenuItem(
                            value: 'https',
                            child: Text('HTTPS'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            setState(() => _protocol = value);
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: UiSpacing.fieldGap),
            TextField(
              controller: _tokenController,
              obscureText: _obscureToken,
              decoration: InputDecoration(
                labelText: '访问令牌（局域网访问必填）',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _obscureToken ? '显示令牌' : '隐藏令牌',
                  icon: Icon(
                    _obscureToken ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () =>
                      setState(() => _obscureToken = !_obscureToken),
                ),
              ),
            ),
            const SizedBox(height: UiSpacing.fieldGap),
            Row(
              children: <Widget>[
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: '定时请求周期',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        isExpanded: true,
                        value: _intervalSeconds,
                        items: DeviceConfig.allowedPollIntervals
                            .map(
                              (seconds) => DropdownMenuItem<int>(
                                value: seconds,
                                child: Text('$seconds 秒'),
                              ),
                            )
                            .toList(growable: false),
                        onChanged: (value) {
                          if (value == null) {
                            return;
                          }
                          setState(() => _intervalSeconds = value);
                          if (_formDeviceId != null) {
                            _runAction(() async {
                              await ref
                                  .read(sessionControllerProvider.notifier)
                                  .setPollInterval(value);
                            });
                          }
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: UiSpacing.itemGap),
                Consumer(
                  builder: (context, ref, _) {
                    final enabled = ref.watch(autoRefreshEnabledProvider);
                    return Row(
                      children: <Widget>[
                        const Text('定时'),
                        Switch(
                          value: enabled,
                          onChanged: (value) {
                            ref
                                .read(sessionControllerProvider.notifier)
                                .setAutoRefresh(value);
                          },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: UiSpacing.smallGap),
            Text(
              '提示：debug 包允许局域网明文 HTTP；release 包要求 HTTPS，'
              '且需要电脑端 Agent 显式开启局域网监听并配置令牌。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: UiSpacing.sectionGap),
            Wrap(
              spacing: UiSpacing.buttonGap,
              runSpacing: UiSpacing.buttonGap,
              children: <Widget>[
                FilledButton(
                  onPressed: _saving
                      ? null
                      : () => _runAction(() => _saveForm()),
                  child: const Text('保存设备'),
                ),
                FilledButton(
                  onPressed: _saving
                      ? null
                      : () => _runAction(() async {
                          await _saveForm(showMessage: false);
                          if (!mounted) {
                            return;
                          }
                          ref
                              .read(sessionControllerProvider.notifier)
                              .connect();
                        }, successMessage: '已开始连接并启用定时请求'),
                  child: const Text('连接'),
                ),
                OutlinedButton(
                  onPressed: _saving
                      ? null
                      : () => _runAction(() async {
                          ref
                              .read(sessionControllerProvider.notifier)
                              .disconnect();
                        }, successMessage: '已断开并取消定时请求'),
                  child: const Text('断开'),
                ),
                OutlinedButton(
                  onPressed: _saving
                      ? null
                      : () => _runAction(() async {
                          await _saveForm(showMessage: false);
                          if (!mounted) {
                            return;
                          }
                          await ref
                              .read(sessionControllerProvider.notifier)
                              .refreshNow();
                        }),
                  child: const Text('立即刷新'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 只展示当前连接阶段与简短错误提示；详细状态与快照移到“数据”页。
class _CompactConnectionFeedback extends ConsumerWidget {
  const _CompactConnectionFeedback();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      connectionStatusProvider.select(
        (status) => (
          phase: status.phase,
          errorMessage: status.errorMessage,
          retryAttempt: status.retryAttempt,
          isFetching: status.isFetching,
        ),
      ),
    );
    final theme = Theme.of(context);
    final phaseText = switch (state.phase) {
      ConnectionPhase.disconnected => '未连接',
      ConnectionPhase.connecting => '连接中',
      ConnectionPhase.online => '在线',
      ConnectionPhase.retrying => '重连中',
      ConnectionPhase.paused => '已暂停',
    };
    final phaseColor = switch (state.phase) {
      ConnectionPhase.online => Colors.green,
      ConnectionPhase.retrying => Colors.orange,
      ConnectionPhase.connecting => Colors.blue,
      ConnectionPhase.paused => Colors.grey,
      ConnectionPhase.disconnected => theme.colorScheme.outline,
    };

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.circle, size: 10, color: phaseColor),
                const SizedBox(width: UiSpacing.itemGap),
                Text('连接状态：$phaseText', style: theme.textTheme.titleSmall),
                if (state.isFetching) ...<Widget>[
                  const SizedBox(width: UiSpacing.itemGap),
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ],
                if (state.retryAttempt > 0) ...<Widget>[
                  const SizedBox(width: UiSpacing.itemGap),
                  Text(
                    '重试 ${state.retryAttempt} 次',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
            if (state.errorMessage != null) ...<Widget>[
              const SizedBox(height: UiSpacing.smallGap),
              _ExpandableErrorText(message: state.errorMessage!),
            ],
          ],
        ),
      ),
    );
  }
}

/// 错误详情默认限制 3 行，超出时提供展开/收起，避免长异常撑破布局。
class _ExpandableErrorText extends StatefulWidget {
  const _ExpandableErrorText({required this.message});

  final String message;

  @override
  State<_ExpandableErrorText> createState() => _ExpandableErrorTextState();
}

class _ExpandableErrorTextState extends State<_ExpandableErrorText> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _ExpandableErrorText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message && _expanded) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = '错误：${widget.message}';
    final style = DefaultTextStyle.of(context).style
        .merge(TextStyle(color: theme.colorScheme.error));
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final exceedsMaxLines = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              text,
              style: style,
              maxLines: _expanded ? null : 3,
              overflow: _expanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
            ),
            if (exceedsMaxLines)
              TextButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(_expanded ? '收起' : '展开全部'),
              ),
          ],
        );
      },
    );
  }
}
