import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    show
        NavigationBar,
        NavigationDestination,
        Scrollable,
        Size,
        SizedBox,
        TextField;
import 'package:pulselink_mobile/main.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';
import 'package:pulselink_mobile/state/providers.dart';

import 'test_support.dart';

void main() {
  testWidgets('默认显示“数据”页，底部顺序为数据、配置且无顶部跳转按钮', (tester) async {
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
    expect(find.text('配置'), findsOneWidget);
    expect(find.byType(NavigationDestination), findsNWidgets(2));
    expect(find.text('硬件快照'), findsNothing);

    final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navBar.selectedIndex, 0);
    final destinations = navBar.destinations
        .cast<NavigationDestination>()
        .toList(growable: false);
    expect(
      destinations.map((destination) => destination.label).toList(),
      <String>['数据', '配置'],
    );
    expect(
      tester.getCenter(find.text('数据')).dx,
      lessThan(tester.getCenter(find.text('配置')).dx),
    );

    // 默认数据页在无设备、无快照时显示空状态与“去配置”按钮。
    expect(find.text('未配置设备'), findsOneWidget);
    expect(find.text('尚未配置设备'), findsOneWidget);
    expect(find.text('去配置'), findsOneWidget);
    expect(find.textContaining('自动请求：'), findsOneWidget);
    expect(find.text('设备配置'), findsNothing);
    expect(find.byType(TextField), findsNothing);

    // “去配置”跳转到 index 1 配置页，展示表单与操作按钮。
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
      1,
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

  testWidgets('点击“配置”连接后切到“数据”显示 CPU/GPU，返回配置页保留表单输入与连接', (tester) async {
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

    // 默认在数据页，先切换到配置页填写表单。
    await tester.tap(find.text('配置'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '测试电脑');
    await tester.enterText(fields.at(1), '127.0.0.1');
    await tester.enterText(fields.at(2), '8766');
    await tester.enterText(fields.at(3), 'secret-token');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();

    expect(client.fetchCount, 1);
    expect(find.text('连接状态：在线'), findsOneWidget);

    // 点击“数据”显示指标页。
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
    expect(find.text('型号：Test CPU'), findsOneWidget);
    expect(find.text('总使用率：12.5%'), findsOneWidget);
    expect(find.text('频率：3600 MHz'), findsOneWidget);
    expect(find.text('核心：4 物理核 / 8 逻辑核'), findsOneWidget);
    expect(find.text('温度：未获取'), findsWidgets);

    await tester.scrollUntilVisible(
      find.text('GPU'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('GPU'), findsOneWidget);
    expect(find.text('型号：Test GPU'), findsOneWidget);
    expect(find.text('显存：未获取'), findsOneWidget);
    expect(find.text('温度：未获取'), findsWidgets);

    await tester.scrollUntilVisible(
      find.text('内存'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('内存'), findsOneWidget);
    expect(find.textContaining('已用 / 总量：'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('磁盘'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('磁盘'), findsOneWidget);
    expect(find.textContaining('剩余：'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('系统信息'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('系统信息'), findsOneWidget);
    expect(find.textContaining('运行时长：'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('提示（1）'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('提示（1）'), findsOneWidget);

    // 切回配置页：表单输入保留、连接保持、未再次发起请求或重建会话。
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
      1,
    );
  });

  testWidgets('小屏下数据页可滚动且无溢出，缺失温度/显存显示未获取', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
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
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();

    // 一路滚动到底部，若布局溢出测试会失败。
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
    expect(tester.takeException(), isNull);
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
