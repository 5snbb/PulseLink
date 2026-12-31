import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    show
        AppBar,
        Brightness,
        FilledButton,
        ListView,
        NavigationBar,
        NavigationDestination,
        Scrollable,
        SingleChildScrollView,
        Size,
        SizedBox,
        Text,
        TextField,
        Theme,
        Tooltip;
import 'package:pulselink_mobile/main.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';
import 'package:pulselink_mobile/state/providers.dart';
import 'package:pulselink_mobile/ui/pages/data_page.dart';
import 'package:pulselink_mobile/ui/ui_spacing.dart';
import 'package:pulselink_mobile/ui/widgets/data_landscape_dashboard.dart';

import 'test_support.dart';

void main() {
  testWidgets('默认显示“数据”页，底部顺序严格为数据、参数、配置，去配置跳到 index 2', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('PulseLink'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('数据'), findsOneWidget);
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('配置'), findsOneWidget);
    expect(find.byType(NavigationDestination), findsNWidgets(3));
    expect(find.text('硬件快照'), findsNothing);

    final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navBar.selectedIndex, 0);
    expect(navBar.height, UiSpacing.navBarHeight);
    expect(
      tester.getSize(find.byType(NavigationBar)).height,
      UiSpacing.navBarHeight,
    );
    final destinations = navBar.destinations
        .cast<NavigationDestination>()
        .toList(growable: false);
    expect(
      destinations.map((destination) => destination.label).toList(),
      <String>['数据', '参数', '配置'],
    );
    expect(
      tester.getCenter(find.text('数据')).dx,
      lessThan(tester.getCenter(find.text('参数')).dx),
    );
    expect(
      tester.getCenter(find.text('参数')).dx,
      lessThan(tester.getCenter(find.text('配置')).dx),
    );

    // 默认数据页在无设备、无快照时显示空状态与“去配置”按钮。
    expect(find.text('未配置设备'), findsOneWidget);
    expect(find.text('尚未配置设备'), findsOneWidget);
    expect(find.text('去配置'), findsOneWidget);
    expect(find.textContaining('自动请求：'), findsOneWidget);
    expect(find.text('设备配置'), findsNothing);
    expect(find.byType(TextField), findsNothing);

    // 参数页在无快照时显示参数空状态。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(find.text('暂无硬件参数'), findsOneWidget);
    expect(find.text('去配置'), findsOneWidget);

    // 回到数据页后点“去配置”应跳到 index 2 配置页。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去配置'));
    await tester.pumpAndSettle();
    expect(find.text('设备配置'), findsOneWidget);
    expect(find.text('保存设备'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('断开'), findsOneWidget);
    expect(find.text('立即刷新'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(4));
    expect(find.text('CPU'), findsNothing);
    expect(find.text('GPU'), findsNothing);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );

    await tester.scrollUntilVisible(
      find.text('连接状态：未连接'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('连接状态：未连接'), findsOneWidget);

    // 点“数据”返回默认数据页。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.text('尚未配置设备'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );
  });

  testWidgets('数据页仅动态指标，参数页展示固定规格，配置页保留表单与连接', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 默认数据页 -> 配置页填写并连接。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '测试电脑');
    await tester.enterText(fields.at(1), '127.0.0.1');
    await tester.enterText(fields.at(2), '8766');
    await tester.enterText(fields.at(3), 'secret-token');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();

    expect(client.fetchCount, 1);
    expect(find.text('连接状态：在线'), findsOneWidget);

    // 数据页：仅实时动态指标。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );

    expect(find.text('测试电脑'), findsOneWidget);
    expect(find.text('http://127.0.0.1:8766'), findsOneWidget);
    expect(find.text('状态：在线'), findsOneWidget);
    expect(find.textContaining('最近更新：'), findsOneWidget);
    expect(find.text('自动请求：已开启'), findsOneWidget);
    expect(find.byTooltip('立即刷新'), findsOneWidget);

    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('总使用率'), findsOneWidget);
    expect(find.text('12.5%'), findsOneWidget);
    expect(find.text('当前频率'), findsOneWidget);
    expect(find.text('3600 MHz'), findsOneWidget);
    expect(find.text('温度'), findsWidgets);
    expect(find.text('未获取'), findsWidgets);
    expect(find.text('正常'), findsWidgets);
    expect(find.text('每核心使用率'), findsOneWidget);
    expect(find.text('10.0%'), findsOneWidget);
    expect(find.text('15.0%'), findsOneWidget);

    // 数据页不展示固定规格字段。
    expect(find.text('型号：Test CPU'), findsNothing);
    expect(find.text('Test CPU'), findsNothing);
    expect(find.text('核心'), findsNothing);
    expect(find.text('物理核心'), findsNothing);
    expect(find.text('逻辑线程'), findsNothing);
    expect(find.textContaining('显存总量'), findsNothing);
    expect(find.textContaining('总容量'), findsNothing);

    // 曲线卡片标题分区与单点友好提示。
    expect(find.text('CPU 使用率'), findsOneWidget);
    expect(find.text('最近 60 秒'), findsOneWidget);
    expect(find.text('已收到 1 个采样点'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('GPU'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('GPU'), findsOneWidget);
    expect(find.text('显存已用'), findsOneWidget);
    expect(find.text('显存占用率'), findsOneWidget);
    expect(find.textContaining('Test GPU'), findsNothing);
    expect(find.textContaining('NVIDIA'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('内存'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('内存'), findsOneWidget);
    expect(find.text('已用'), findsWidgets);
    expect(find.text('可用'), findsOneWidget);
    expect(find.text('Swap 已用'), findsOneWidget);
    expect(find.text('Swap 占用率'), findsOneWidget);
    expect(find.textContaining('16.0 GB'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('磁盘'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('磁盘'), findsOneWidget);
    expect(find.text('C:\\'), findsOneWidget);
    expect(find.text('剩余'), findsOneWidget);
    expect(find.text('400 B'), findsOneWidget);
    expect(find.textContaining('1000 B'), findsNothing);
    expect(find.textContaining('NTFS'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('系统运行时长'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('系统运行时长'), findsOneWidget);
    expect(find.text('运行时长'), findsOneWidget);
    expect(find.text('1 分 40 秒'), findsOneWidget);
    expect(find.textContaining('系统版本'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('提示（1）'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('提示（1）'), findsOneWidget);

    // 参数页：只展示固定规格与总容量。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(find.textContaining('使用率'), findsNothing);
    expect(find.text('12.5%'), findsNothing);
    expect(find.text('Test CPU'), findsOneWidget);
    expect(find.text('物理核心'), findsOneWidget);
    expect(find.text('4 核'), findsOneWidget);
    expect(find.text('逻辑线程'), findsOneWidget);
    expect(find.text('8 线程'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('GPU'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Test GPU'), findsOneWidget);
    expect(find.text('厂商'), findsOneWidget);
    expect(find.text('Test'), findsOneWidget);
    expect(find.text('显存总量'), findsOneWidget);
    expect(find.text('驱动版本'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('内存'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('物理内存总量'), findsOneWidget);
    expect(find.text('16.0 GB'), findsOneWidget);
    expect(find.text('Swap 总容量'), findsOneWidget);
    expect(find.text('条数 / 频率'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('存储'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('存储'), findsOneWidget);
    expect(find.text('挂载点'), findsOneWidget);
    expect(find.text('C:\\'), findsOneWidget);
    expect(find.text('文件系统'), findsOneWidget);
    expect(find.text('NTFS'), findsOneWidget);
    expect(find.text('总容量'), findsOneWidget);
    expect(find.text('1000 B'), findsOneWidget);
    expect(find.text('剩余'), findsNothing);
    expect(find.text('600 B'), findsNothing);

    await tester.scrollUntilVisible(
      find.textContaining('当前快照模型未提供'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('未提供'), findsWidgets);

    // 配置页：表单输入保留、连接保持、未再次发起请求或重建会话。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();

    final restoredFields = find.byType(TextField);
    expect(restoredFields, findsNWidgets(4));
    expect(
      tester.widget<TextField>(restoredFields.at(0)).controller!.text,
      '测试电脑',
    );
    expect(
      tester.widget<TextField>(restoredFields.at(1)).controller!.text,
      '127.0.0.1',
    );
    expect(
      tester.widget<TextField>(restoredFields.at(2)).controller!.text,
      '8766',
    );
    expect(
      tester.widget<TextField>(restoredFields.at(3)).controller!.text,
      'secret-token',
    );
    expect(find.text('连接状态：在线'), findsOneWidget);
    expect(client.fetchCount, 1);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );

    // 再次回到数据页，连接状态保持且没有重新请求。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.text('提示（1）'), findsOneWidget);
    expect(client.fetchCount, 1);
  });

  testWidgets('小屏下数据页与参数页可滚动且无溢出，缺失温度/显存显示未获取', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 1.15;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '小屏测试');
    await tester.enterText(fields.at(1), '10.0.2.2');
    await tester.enterText(fields.at(2), '8766');
    await tester.enterText(fields.at(3), 'token');

    await tester.scrollUntilVisible(
      find.text('连接'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('连接'));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.widgetWithText(FilledButton, '连接')).height,
      greaterThanOrEqualTo(UiSpacing.minTouchHeight),
    );
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();

    // 一路滚动到底部，若布局溢出测试会失败。
    expect(
      Theme.of(tester.element(find.text('数据').first)).brightness,
      Brightness.dark,
    );
    await tester.scrollUntilVisible(
      find.text('CPU 使用率'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('CPU 使用率'), findsOneWidget);
    expect(find.text('最近 60 秒'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('提示（1）'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('提示（1）'));
    await tester.pumpAndSettle();
    expect(find.text('提示（1）'), findsOneWidget);
    await tester.tap(find.text('提示（1）'));
    await tester.pumpAndSettle();
    expect(find.text('• 温度采集后端默认关闭'), findsOneWidget);

    // 参数页在同样窄屏/深色/放大字号下滚动到底且无溢出。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('当前快照模型未提供'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('未提供'), findsWidgets);

    // 配置页底部连接反馈在窄屏下同样无溢出。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('连接状态：在线'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('连接状态：在线'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('数据页横屏全屏仪表盘无导航壳，三种尺寸不溢出，旋转与返回恢复 Tab', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 先建立连接与快照，再验证横竖屏切换不重置会话。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '横屏测试');
    await tester.enterText(fields.at(1), '127.0.0.1');
    await tester.enterText(fields.at(2), '8766');
    await tester.enterText(fields.at(3), 'token');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(client.fetchCount, 1);

    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.byType(DataPortraitView), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);

    void expectInsideViewport(Finder finder, Size size) {
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$finder 左边越界');
      expect(rect.top, greaterThanOrEqualTo(0), reason: '$finder 顶部越界');
      expect(rect.right, lessThanOrEqualTo(size.width), reason: '$finder 右边越界');
      expect(
        rect.bottom,
        lessThanOrEqualTo(size.height),
        reason: '$finder 底部越界',
      );
    }

    for (final size in const <Size>[
      Size(844, 390),
      Size(800, 360),
      Size(740, 360),
      Size(640, 360),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();

      expect(find.byType(DataLandscapeDashboard), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(find.byType(ListView), findsNothing);
      expect(find.byType(Tooltip), findsWidgets);

      expect(find.text('硬件监测'), findsOneWidget);
      expect(find.text('CPU 详情'), findsOneWidget);
      expect(find.text('负载与温度分轨显示'), findsOneWidget);
      expect(find.text('配置'), findsOneWidget);
      expect(find.text('1 分钟'), findsOneWidget);
      expect(find.text('进程归因'), findsOneWidget);
      expect(find.text('暂无进程数据'), findsOneWidget);
      expect(find.text('全部 ›'), findsOneWidget);
      expect(find.textContaining('磁盘'), findsNothing);
      expect(find.textContaining('错误：'), findsNothing);
      expect(find.textContaining('SocketException'), findsNothing);
      expect(find.byTooltip('立即刷新'), findsOneWidget);
      expect(find.byTooltip('配置'), findsOneWidget);

      for (final text in const <String>[
        '硬件监测',
        'CPU 详情',
        '进程归因',
        '1 分钟',
        '刷新',
        '详情',
        '设置',
      ]) {
        expectInsideViewport(find.text(text).first, size);
      }

      expect(tester.takeException(), isNull, reason: '尺寸 $size 出现布局异常');
      expect(client.fetchCount, 1);
    }

    // 旋转回竖屏：恢复 AppBar、TabBar 与普通竖屏列表，连接仍保持。
    tester.view.physicalSize = const Size(1080, 2400);
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.byType(DataPortraitView), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('状态：在线'), findsOneWidget);
    expect(client.fetchCount, 1);

    // 再次横屏后点配置入口：切到配置页并恢复导航壳，表单输入保留。
    tester.view.physicalSize = const Size(740, 360);
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsOneWidget);
    await tester.tap(find.byTooltip('配置'));
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );
    expect(find.text('设备配置'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      '横屏测试',
    );
    expect(client.fetchCount, 1);

    // 横屏下通过配置页进入参数页，也保持 TabBar 与普通壳层。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(find.text('Test CPU'), findsOneWidget);

    // 横屏回数据页触发系统返回：应优先切到配置页而非退出应用。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DataLandscapeDashboard), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('设备配置'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );
    expect(client.fetchCount, 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('重连错误只在配置页展示，数据页状态卡不显示错误详情', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = InMemoryKeyValueStore();
    var shouldFail = false;
    final client = FakeSnapshotClient((config, timeout, token) async {
      if (shouldFail) {
        throw SocketException('Connection refused: ${'detail ' * 120}');
      }
      return sampleSnapshot();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 先在配置页连接成功，获取一次快照后切到数据页。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '测试电脑');
    await tester.enterText(fields.at(1), '127.0.0.1');
    await tester.enterText(fields.at(2), '8766');
    await tester.enterText(fields.at(3), 'token');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.text('状态：在线'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);

    // 下一次定时请求抛出 SocketException，进入重连中并保留最近快照。
    shouldFail = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('状态：重连中'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('总使用率'), findsOneWidget);
    expect(find.text('12.5%'), findsOneWidget);
    expect(find.textContaining('错误：'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);

    // 参数页离线快照标注非实时且不显示报错文本。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(find.textContaining('离线快照'), findsOneWidget);
    expect(find.textContaining('非实时数据'), findsOneWidget);
    expect(find.text('Test CPU'), findsOneWidget);
    expect(find.textContaining('错误：'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);

    // 切到配置页仍能看到连接错误原因，默认折叠为 3 行并可展开。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();
    expect(find.text('连接状态：重连中'), findsOneWidget);
    expect(find.textContaining('错误：'), findsOneWidget);
    expect(find.textContaining('SocketException'), findsOneWidget);
    expect(find.text('展开全部'), findsOneWidget);
    expect(tester.widget<Text>(find.textContaining('错误：')).maxLines, 3);

    await tester.tap(find.text('展开全部'));
    await tester.pump();
    expect(find.text('收起'), findsOneWidget);
    expect(tester.widget<Text>(find.textContaining('错误：')).maxLines, isNull);

    // 回到数据页仍不出现报错文本。
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    expect(find.text('状态：重连中'), findsOneWidget);
    expect(find.textContaining('错误：'), findsNothing);
    expect(find.textContaining('SocketException'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('页面销毁时断开连接并取消定时请求', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = InMemoryKeyValueStore();
    final client = FakeSnapshotClient(
      (config, timeout, token) async => sampleSnapshot(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          snapshotClientProvider.overrideWithValue(client),
        ],
        child: const PulseLinkApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(4));
    await tester.enterText(fields.at(0), '测试电脑');
    await tester.enterText(fields.at(1), '127.0.0.1');
    await tester.enterText(fields.at(2), '8765');
    await tester.enterText(fields.at(3), 'token');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();

    expect(client.fetchCount, 1);
    expect(find.text('连接状态：在线'), findsOneWidget);

    // 替换整棵树触发 HomePage.dispose，应主动断开并取消 5 秒定时器；
    // 若未取消，testWidgets 会在结束时报 pending timer。
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
