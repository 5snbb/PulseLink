import 'package:material_ui/material_ui.dart';

/// 全局紧凑间距常量：三个 Tab 与公共卡片统一使用，避免各文件散落随机数字。
abstract final class UiSpacing {
  static const double pageHorizontal = 12;
  static const double pageTop = 10;
  static const double pageBottom = 20;

  static const double cardGap = 8;
  static const double cardPadding = 12;
  static const double cardRadius = 20;

  static const double sectionGap = 8;
  static const double itemGap = 6;
  static const double smallGap = 4;

  static const double pillHorizontal = 8;
  static const double pillVertical = 3;
  static const double iconBox = 32;

  static const double fieldGap = 8;
  static const double buttonGap = 6;
  static const double minTouchHeight = 44;
  static const double navBarHeight = 64;

  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(
    pageHorizontal,
    pageTop,
    pageHorizontal,
    pageBottom,
  );

  static const EdgeInsets cardMargin = EdgeInsets.only(bottom: cardGap);
  static const EdgeInsets cardPaddingAll = EdgeInsets.all(cardPadding);
}
