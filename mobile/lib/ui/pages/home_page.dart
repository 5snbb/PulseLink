import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../ui_spacing.dart';
import '../widgets/data_landscape_dashboard.dart';
import 'config_page.dart';
import 'data_page.dart';
import 'parameters_page.dart';

/// 应用外壳：底部三个固定 Tab（“数据”“参数”“配置”），默认选中“数据”。
/// 通过 [IndexedStack] 保留三个页面的 State，切换 Tab 不会断开连接、
/// 重置定时器或清空表单输入。
///
/// 当且仅当选中“数据”Tab 且可用区域为横屏（width > height）时，隐藏 AppBar
/// 与底部导航，用全屏横屏仪表盘覆盖；页面栈仍保留在 Offstage 中以保留状态。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
  int _selectedIndex = 0;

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

  void _selectTab(int index) {
    if (_selectedIndex == index) {
      return;
    }
    setState(() => _selectedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final showDashboard = _selectedIndex == 0 && size.width > size.height;
    final pageStack = IndexedStack(
      index: _selectedIndex,
      children: <Widget>[
        DataPortraitView(onGoToConfig: () => _selectTab(2)),
        ParametersPage(onGoToConfig: () => _selectTab(2)),
        const ConfigPage(),
      ],
    );

    return PopScope(
      canPop: !showDashboard,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && showDashboard) {
          _selectTab(2);
        }
      },
      child: Scaffold(
        appBar: showDashboard ? null : AppBar(title: const Text('PulseLink')),
        body: Stack(
          children: <Widget>[
            Positioned.fill(
              child: Offstage(offstage: showDashboard, child: pageStack),
            ),
            if (showDashboard)
              Positioned.fill(
                child: DataLandscapeDashboard(
                  onGoToConfig: () => _selectTab(2),
                ),
              ),
          ],
        ),
        bottomNavigationBar: showDashboard
            ? null
            : NavigationBar(
                height: UiSpacing.navBarHeight,
                selectedIndex: _selectedIndex,
                onDestinationSelected: _selectTab,
                destinations: const <NavigationDestination>[
                  NavigationDestination(
                    icon: Icon(Icons.bar_chart_outlined),
                    selectedIcon: Icon(Icons.bar_chart),
                    label: '数据',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.tune_outlined),
                    selectedIcon: Icon(Icons.tune_rounded),
                    label: '参数',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: '配置',
                  ),
                ],
              ),
      ),
    );
  }
}
