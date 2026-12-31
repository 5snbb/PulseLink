import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    show
        AppBar,
        Color,
        ListView,
        NavigationBar,
        SingleChildScrollView,
        Size,
        SizedBox,
        TextField,
        Tooltip,
        ValueKey;
import 'package:pulselink_mobile/connection/snapshot_models.dart';
import 'package:pulselink_mobile/main.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';
import 'package:pulselink_mobile/repository/snapshot_cache.dart';
import 'package:pulselink_mobile/state/providers.dart';
import 'package:pulselink_mobile/ui/pages/data_page.dart';
import 'package:pulselink_mobile/ui/widgets/data_landscape_dashboard.dart';

import 'test_support.dart';

Future<FakeSnapshotClient> _pumpConnectedLandscape(
  WidgetTester tester, {
  required FakeSnapshotClient client,
  SnapshotRepository? snapshots,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final store = InMemoryKeyValueStore();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        snapshotClientProvider.overrideWithValue(client),
        if (snapshots != null)
          snapshotRepositoryProvider.overrideWithValue(snapshots),
      ],
      child: const PulseLinkApp(),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.text('配置'));
  await tester.pumpAndSettle();
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), '横屏测试');
  await tester.enterText(fields.at(1), '127.0.0.1');
  await tester.enterText(fields.at(2), '8766');
  await tester.enterText(fields.at(3), 'secret-token');
  await tester.tap(find.text('连接'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('数据'));
  await tester.pumpAndSettle();
  return client;
}

void _expectInsideViewport(WidgetTester tester, Finder finder, Size size) {
  final rect = tester.getRect(finder);
  expect(rect.left, greaterThanOrEqualTo(0), reason: '$finder 左边越界');
  expect(rect.top, greaterThanOrEqualTo(0), reason: '$finder 顶部越界');
  expect(rect.right, lessThanOrEqualTo(size.width), reason: '$finder 右边越界');
  expect(rect.bottom, lessThanOrEqualTo(size.height), reason: '$finder 底部越界');
}

Future<void> _disposeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  testWidgets('真实后端 JSON 夹具：横屏三通道字段、格式化与曲线来自真实快照', (tester) async {
    final parsed = HardwareSnapshot.fromJson(backendSnapshotJson());
    expect(parsed.cpu.usagePercent, 42.5);
    expect(parsed.cpu.frequencyMhz, 4850);
    expect(parsed.cpu.temperatureC, 55.0);
    expect(parsed.gpus.single.usagePercent, 63.2);
    expect(parsed.gpus.single.vramUsedBytes, 8 * 1024 * 1024 * 1024);
    expect(parsed.memory.usedBytes, 20 * 1024 * 1024 * 1024);

    final client = FakeSnapshotClient(
      (config, timeout, token) async =>
          HardwareSnapshot.fromJson(backendSnapshotJson()),
    );
    await _pumpConnectedLandscape(
      tester,
      client: client,
      snapshots: ControlledSnapshotRepository(),
    );
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();

    expect(find.byType(DataLandscapeDashboard), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.byType(ListView), findsNothing);

    expect(find.text('硬件监测'), findsOneWidget);
    expect(find.textContaining('5s 采样 · 在线'), findsOneWidget);
    expect(find.text('配置'), findsOneWidget);
    expect(find.text('1 分钟'), findsOneWidget);
    expect(find.byTooltip('立即刷新'), findsOneWidget);
    expect(find.byTooltip('配置'), findsOneWidget);

    // 只展示 CPU / GPU / 内存三类，不展示磁盘、报错或示例进程。
    expect(find.text('磁盘'), findsNothing);
    expect(find.textContaining('C:\\'), findsNothing);
    expect(find.textContaining('错误：'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);
    expect(find.textContaining('Game'), findsNothing);
    expect(find.textContaining('Browser'), findsNothing);
    expect(find.textContaining('18/20'), findsNothing);
    expect(find.text('进程归因'), findsOneWidget);
    expect(find.text('暂无进程数据'), findsOneWidget);
    expect(find.text('后端未提供'), findsOneWidget);

    // 默认焦点 CPU：状态带、焦点卡、Peek（GPU）都读取真实字段。
    expect(find.text('CPU 详情'), findsOneWidget);
    expect(find.text('负载与温度分轨显示'), findsOneWidget);
    expect(find.text('使用率'), findsOneWidget);
    expect(find.text('核心温度'), findsOneWidget);
    expect(find.text('平均温度'), findsOneWidget);
    expect(find.text('当前频率'), findsOneWidget);
    expect(find.text('最高核心'), findsOneWidget);
    expect(find.text('42.5%'), findsWidgets);
    expect(find.text('55°C'), findsNWidgets(2));
    expect(find.text('4.85GHz'), findsOneWidget);
    expect(find.text('80.0%'), findsOneWidget);
    expect(find.text('均 42.5% · 峰 42.5%'), findsOneWidget);
    expect(find.text('温均 55°C'), findsOneWidget);
    expect(find.text('55°C · 4.85GHz'), findsOneWidget);

    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('GPU'), findsNWidgets(2));
    expect(find.text('内存'), findsOneWidget);
    expect(find.text('GPU 负载'), findsOneWidget);
    expect(find.text('63.2%'), findsWidgets);
    expect(find.text('68°C · 8.0 / 12.0GB'), findsOneWidget);
    expect(find.text('占用趋势'), findsOneWidget);
    expect(find.byType(LineChart), findsNWidgets(3));

    // 状态带直接切到 GPU。
    await tester.tap(find.text('GPU').first);
    await tester.pumpAndSettle();
    expect(find.text('GPU 详情'), findsOneWidget);
    expect(find.text('显存已用'), findsOneWidget);
    expect(find.text('显存占比'), findsOneWidget);
    expect(find.text('显存总量'), findsOneWidget);
    expect(find.text('68°C'), findsOneWidget);
    expect(find.text('8.0GB'), findsOneWidget);
    expect(find.text('66.7%'), findsOneWidget);
    expect(find.text('12.0GB'), findsOneWidget);
    expect(find.text('均 63.2% · 峰 63.2%'), findsOneWidget);
    expect(find.text('温均 68°C'), findsOneWidget);
    expect(find.text('内存占用'), findsOneWidget);
    expect(find.text('20.0 / 32.0GB'), findsWidgets);

    // 状态带直接切到内存：静态规格不在横屏数据页出现，缺失的内存速率显示 —。
    await tester.tap(find.text('内存').first);
    await tester.pumpAndSettle();
    expect(find.text('内存详情'), findsOneWidget);
    expect(find.text('占用率'), findsOneWidget);
    expect(find.text('已用容量'), findsOneWidget);
    expect(find.text('可用容量'), findsOneWidget);
    expect(find.text('内存速率'), findsOneWidget);
    expect(find.text('总容量'), findsOneWidget);
    expect(find.text('62.5%'), findsWidgets);
    expect(find.text('20.0GB'), findsOneWidget);
    expect(find.text('12.0GB'), findsOneWidget);
    expect(find.text('32.0GB'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('均 62.5% · 峰 62.5%'), findsOneWidget);
    expect(find.text('均 20.0GB'), findsOneWidget);
    expect(find.text('占用'), findsOneWidget);
    expect(find.text('容量'), findsOneWidget);
    expect(find.text('CPU 负载'), findsOneWidget);

    for (final text in const <String>[
      '硬件监测',
      'CPU',
      'GPU',
      '内存',
      '内存详情',
      '进程归因',
      '1 分钟',
    ]) {
      _expectInsideViewport(
        tester,
        find.text(text).first,
        const Size(844, 390),
      );
    }
    expect(tester.takeException(), isNull);
    expect(client.fetchCount, 1);
    await _disposeApp(tester);
  });

  testWidgets('null 夹具：缺失温度/显存/GPU 使用率显示 — 与占位虚线，不伪造 0 或曲线', (tester) async {
    final client = FakeSnapshotClient(
      (config, timeout, token) async => HardwareSnapshot.fromJson(
        backendSnapshotJson(
          cpuTemperature: null,
          gpuUsage: null,
          gpuTemperature: null,
          vramTotalBytes: null,
          vramUsedBytes: null,
        ),
      ),
    );
    await _pumpConnectedLandscape(
      tester,
      client: client,
      snapshots: ControlledSnapshotRepository(),
    );
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();

    expect(find.text('CPU 详情'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
    expect(find.text('— · 4.85GHz'), findsOneWidget);
    // CPU 负载有真实数据：1 条 LineChart；CPU 温度轨与 Peek GPU 使用率轨均为占位虚线。
    expect(find.byType(LineChart), findsOneWidget);
    expect(find.text('暂无传感器数据'), findsNWidgets(2));
    expect(find.text('0.0%'), findsNothing);
    expect(find.text('0B'), findsNothing);
    expect(find.text('0°C'), findsNothing);
    expect(find.text('0.0GB'), findsNothing);
    expect(find.textContaining('错误'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);

    await tester.tap(find.text('GPU').first);
    await tester.pumpAndSettle();
    expect(find.text('GPU 详情'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
    expect(find.text('暂无传感器数据'), findsNWidgets(2));
    // 焦点 GPU 两轨均无数据，不生成假曲线；Peek 内存有真实占用曲线。
    expect(find.byType(LineChart), findsOneWidget);
    expect(find.text('0.0%'), findsNothing);
    expect(find.text('0B'), findsNothing);
    expect(find.text('0°C'), findsNothing);
    expect(find.text('0.0GB'), findsNothing);
    expect(find.textContaining('错误'), findsNothing);
    expect(tester.takeException(), isNull);
    await _disposeApp(tester);
  });

  testWidgets('多轮真实缓存曲线、统计、旋转状态保持与三种切卡/弹层交互', (tester) async {
    final repo = ControlledSnapshotRepository();
    var fetchIndex = 0;
    final client = FakeSnapshotClient((config, timeout, token) async {
      final index = fetchIndex.clamp(0, 3);
      fetchIndex += 1;
      return HardwareSnapshot.fromJson(
        backendSnapshotJson(
          cpuUsage: <double>[20.0, 40.0, 60.0, 70.0][index],
          cpuTemperature: <double>[50.0, 55.0, 60.0, 65.0][index],
          gpuUsage: <double>[30.0, 45.0, 50.0, 55.0][index],
          gpuTemperature: <double>[60.0, 62.0, 64.0, 66.0][index],
        ),
      );
    });
    await _pumpConnectedLandscape(tester, client: client, snapshots: repo);
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(client.fetchCount, 1);

    // 再经历两轮真实定时轮询（默认 5 秒），写入同一每设备 60 秒缓存。
    for (var round = 0; round < 2; round += 1) {
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }
    expect(client.fetchCount, 3);
    expect(repo.sampleCount, 3);

    expect(find.text('CPU 详情'), findsOneWidget);
    expect(find.text('60.0%'), findsWidgets);
    expect(find.text('60°C'), findsOneWidget);
    expect(find.text('55°C'), findsOneWidget);
    expect(find.text('均 40.0% · 峰 60.0%'), findsOneWidget);
    expect(find.text('温均 55°C'), findsOneWidget);

    final charts = tester
        .widgetList<LineChart>(find.byType(LineChart))
        .toList(growable: false);
    expect(charts, hasLength(3));
    final loadSpots = charts[0].data.lineBarsData.first.spots;
    final tempSpots = charts[1].data.lineBarsData.first.spots;
    expect(loadSpots.map((spot) => spot.x).toList(), <double>[50, 55, 60]);
    expect(loadSpots.map((spot) => spot.y).toList(), <double>[20, 40, 60]);
    expect(charts[0].data.minX, 0);
    expect(charts[0].data.maxX, 60);
    expect(charts[0].data.minY, 0);
    expect(charts[0].data.maxY, 100);
    expect(tempSpots.map((spot) => spot.x).toList(), <double>[50, 55, 60]);
    expect(charts[1].data.minY, 40);
    expect(charts[1].data.maxY, 100);
    expect(charts[1].data.lineBarsData.first.color, const Color(0xFF2563EB));
    expect(charts[2].data.lineBarsData.first.color, const Color(0xFF0D9488));
    expect(loadSpots.length, 3);
    expect(charts.every((chart) => chart.data.gridData.show == false), isTrue);
    expect(
      charts.every(
        (chart) => chart.data.lineBarsData.first.belowBarData.show == false,
      ),
      isTrue,
    );

    // 切到 GPU 后旋转竖屏再回横屏：焦点、连接与轮询定时器保持，不重新请求。
    await tester.tap(find.text('GPU').first);
    await tester.pumpAndSettle();
    expect(find.text('GPU 详情'), findsOneWidget);
    final fetchBeforeRotate = client.fetchCount;

    tester.view.physicalSize = const Size(1080, 2400);
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.byType(DataPortraitView), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(client.fetchCount, fetchBeforeRotate);

    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsOneWidget);
    expect(find.text('GPU 详情'), findsOneWidget);
    expect(client.fetchCount, fetchBeforeRotate);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(client.fetchCount, fetchBeforeRotate + 1);
    expect(repo.sampleCount, 4);

    // 左滑到下一张（GPU → 内存），右滑回上一张（内存 → GPU）。
    final deck = find.byKey(const ValueKey<String>('landscape_focus_deck'));
    await tester.drag(deck, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(find.text('内存详情'), findsOneWidget);

    await tester.drag(deck, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(find.text('GPU 详情'), findsOneWidget);

    // 点击 Peek 卡切换到下一项（GPU → 内存）。
    expect(find.text('内存占用'), findsOneWidget);
    await tester.tap(find.text('内存占用'));
    await tester.pumpAndSettle();
    expect(find.text('内存详情'), findsOneWidget);

    // 状态带直接点 CPU。
    await tester.tap(find.text('CPU').first);
    await tester.pumpAndSettle();
    expect(find.text('CPU 详情'), findsOneWidget);

    // 详情底部弹层：内容来自真实当前值与 60 秒缓存统计，内部可滚动，关闭返回原卡。
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(find.text('当前值'), findsOneWidget);
    expect(find.text('最近 60 秒'), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.textContaining('最小 20.0%'), findsOneWidget);
    expect(find.textContaining('最大 70.0%'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('当前值'), findsNothing);
    expect(find.byType(SingleChildScrollView), findsNothing);

    // 进程归因空态面板，不生成假进程。
    await tester.tap(find.text('全部 ›'));
    await tester.pumpAndSettle();
    expect(find.text('Top 进程'), findsOneWidget);
    expect(find.textContaining('未提供进程列表'), findsWidgets);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('Top 进程'), findsNothing);

    expect(find.textContaining('错误'), findsNothing);
    expect(tester.takeException(), isNull);
    await _disposeApp(tester);
  });

  testWidgets('横屏多种尺寸下三张焦点卡与导航区均在视口内且无溢出', (tester) async {
    final client = FakeSnapshotClient(
      (config, timeout, token) async =>
          HardwareSnapshot.fromJson(backendSnapshotJson()),
    );
    await _pumpConnectedLandscape(
      tester,
      client: client,
      snapshots: ControlledSnapshotRepository(),
    );

    const sizes = <Size>[
      Size(844, 390),
      Size(896, 414),
      Size(800, 360),
      Size(740, 360),
      Size(640, 360),
    ];
    for (final size in sizes) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.byType(DataLandscapeDashboard), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(find.byType(ListView), findsNothing);
      expect(find.byType(Tooltip), findsWidgets);

      for (final channel in const <String>['CPU', 'GPU', '内存']) {
        await tester.tap(find.text(channel).first);
        await tester.pumpAndSettle();
        final title = channel == '内存' ? '内存详情' : '$channel 详情';
        expect(find.text(title), findsOneWidget);
        for (final text in <String>[title, '进程归因', '1 分钟', '刷新', '详情', '设置']) {
          _expectInsideViewport(tester, find.text(text).first, size);
        }
        expect(
          tester.takeException(),
          isNull,
          reason: '尺寸 $size / $channel 出现布局异常',
        );
      }
    }

    await _disposeApp(tester);
  });

  testWidgets('无设备横屏显示占位 —，顶部配置与底部设置均可退出到配置页并返回', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(InMemoryKeyValueStore()),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DataLandscapeDashboard), findsOneWidget);
    expect(find.textContaining('未配置设备'), findsWidgets);
    expect(find.text('—'), findsWidgets);
    expect(find.text('暂无传感器数据'), findsWidgets);
    expect(find.byType(LineChart), findsNothing);
    expect(find.textContaining('错误'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);

    await tester.tap(find.byTooltip('配置'));
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('设备配置'), findsOneWidget);

    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsOneWidget);

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.text('设备配置'), findsOneWidget);

    expect(tester.takeException(), isNull);
    await _disposeApp(tester);
  });
}
