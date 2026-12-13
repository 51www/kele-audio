/// 宽屏（PC 浏览器 / 横屏平板）断点：≥ 这里换成侧栏导航 + 多列网格。
const double kWideBreakpoint = 900;

/// 内容区最大宽度：屏幕再宽也不继续拉伸，两侧留白居中。
const double kMaxContentWidth = 1180;

/// 按可用宽度决定网格列数（手机 2 列，PC 最多 5 列）。
int gridColumnsFor(double width) {
  if (width >= 1080) return 5;
  if (width >= 860) return 4;
  if (width >= 620) return 3;
  return 2;
}

/// 给定容器宽度与列数、页边距，算单列宽度（边距 = 沟槽 = gap）。
double columnWidthFor(double width, int columns, double gap) =>
    (width - gap * (columns + 1)) / columns;

/// 宽屏下把内容收窄居中时，左右各需要留出的空白。
/// 手机宽度不足时返回 0，保持原版式。
double sideInsetFor(double width, double contentWidth) {
  final inset = (width - contentWidth) / 2;
  return inset > 0 ? inset : 0;
}