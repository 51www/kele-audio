import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'layout.dart';

/// Web / 宽屏适配：内容区限制最大宽度并居中，两侧留白。
///
/// 手机版式本身是单列窄栏，直接铺满 1440+ 会显得空旷；这里只在两端留白，
/// 中间交给各页面自己做宽屏排版（发现页多列网格、首页侧栏导航），
/// 而不是把整个 App 缩成一条手机长条。
///
/// 同时把 MediaQuery 的 size 收成内容区宽度，保证对话框、底部弹层、
/// 栅格断点都按内容区而不是整屏计算。手机 / 竖屏平板完全不受影响。
class WebFrame extends StatelessWidget {
  const WebFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    final mq = MediaQuery.of(context);
    if (mq.size.width < kWideBreakpoint) return child;

    final theme = Theme.of(context);
    return ColoredBox(
      // 两侧留白用比页面底色略深的纸色，让内容区边界一眼可见。
      color: Color.alphaBlend(
        theme.colorScheme.onSurface.withValues(alpha: 0.05),
        theme.scaffoldBackgroundColor,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kMaxContentWidth),
          child: ClipRect(
            child: MediaQuery(
              data: mq.copyWith(
                size: Size(
                  mq.size.width.clamp(0, kMaxContentWidth),
                  mq.size.height,
                ),
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                viewInsets: EdgeInsets.zero,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}