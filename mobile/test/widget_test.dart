import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    show Scrollable, Size, SizedBox, TextField;
import 'package:pulselink_mobile/main.dart';
import 'package:pulselink_mobile/repository/key_value_store.dart';
import 'package:pulselink_mobile/state/providers.dart';

import 'test_support.dart';

void main() {
  testWidgets('首页展示设备配置、连接状态与指标占位（缺失显示未获取）', (tester) async {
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
    expect(find.text('设备配置'), findsOneWidget);
    expect(find.text('保存设备'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('立即刷新'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('连接状态：未连接'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('连接状态：未连接'), findsOneWidget);
    expect(find.textContaining('当前设备：未配置'), findsOneWidget);
    expect(find.text('未获取'), findsWidgets);

    await tester.scrollUntilVisible(
      find.text('CPU 使用率（最近 60 秒）'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('CPU 使用率（最近 60 秒）'), findsOneWidget);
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
