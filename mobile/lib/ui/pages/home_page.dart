import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../connection/connection_status.dart';
import '../../repository/device_config.dart';
import '../../state/providers.dart';
import '../charts/cpu_trend_chart.dart';
import '../formatters.dart';
import '../widgets/metric_cards.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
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
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      ref.read(sessionControllerProvider.notifier).load();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    try {
      ref.read(sessionControllerProvider.notifier).disconnect();
    } on Object {
      // Provider 已随页面销毁时无需重复断开。
    }
    _nameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = ref.read(sessionControllerProvider.notifier);
    if (state == AppLifecycleState.resumed) {
      controller.setAppActive(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      controller.setAppActive(false);
    }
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('PulseLink'),
        actions: const <Widget>[
          Padding(
            padding: EdgeInsets.only(right: 16),
            child: Center(child: Text('硬件快照')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: <Widget>[
          _buildDeviceForm(context),
          const SizedBox(height: 10),
          const _ConnectionStatusCard(),
          const SizedBox(height: 10),
          const CpuMetricCard(),
          const MemoryMetricCard(),
          const DiskMetricCard(),
          const GpuMetricCard(),
          const BatteryMetricCard(),
          const WarningsCard(),
          const MetricCard(title: 'CPU 使用率（最近 60 秒）', child: CpuTrendChart()),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _buildDeviceForm(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('设备配置', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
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
            const SizedBox(height: 10),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: '设备名称',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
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
            const SizedBox(height: 10),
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
                const SizedBox(width: 10),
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
            const SizedBox(height: 10),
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
            const SizedBox(height: 10),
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
                const SizedBox(width: 8),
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
            const SizedBox(height: 6),
            Text(
              '提示：debug 包允许局域网明文 HTTP；release 包要求 HTTPS，'
              '且需要电脑端 Agent 显式开启局域网监听并配置令牌。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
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

class _ConnectionStatusCard extends ConsumerWidget {
  const _ConnectionStatusCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(connectionStatusProvider);
    final active = ref.watch(activeDeviceProvider);
    final theme = Theme.of(context);
    final phaseText = switch (status.phase) {
      ConnectionPhase.disconnected => '未连接',
      ConnectionPhase.connecting => '连接中',
      ConnectionPhase.online => '在线',
      ConnectionPhase.retrying => '重连中',
      ConnectionPhase.paused => '已暂停',
    };
    final phaseColor = switch (status.phase) {
      ConnectionPhase.online => Colors.green,
      ConnectionPhase.retrying => Colors.orange,
      ConnectionPhase.connecting => Colors.blue,
      ConnectionPhase.paused => Colors.grey,
      ConnectionPhase.disconnected => theme.colorScheme.outline,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.circle, size: 12, color: phaseColor),
                const SizedBox(width: 8),
                Text('连接状态：$phaseText', style: theme.textTheme.titleMedium),
                if (status.isFetching) ...<Widget>[
                  const SizedBox(width: 10),
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Text(
              active == null
                  ? '当前设备：未配置'
                  : '当前设备：${active.name}（${active.protocol}://${active.host}:${active.port}）',
            ),
            Text('最近更新时间：${formatDateTime(status.lastUpdatedAt)}'),
            Text('自动定时请求：${status.autoRefreshEnabled ? '已开启' : '已暂停'}'),
            if (status.retryAttempt > 0) Text('重试次数：${status.retryAttempt}'),
            if (status.errorMessage != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '错误原因：${status.errorMessage}',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
