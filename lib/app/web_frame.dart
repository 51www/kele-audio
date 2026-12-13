import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Web / 宽屏适配：把手机版式收成一列居中显示。
///
/// 这个 App 的每屏都是按 400–460 的窄栏排的（列表、卡片、播放器都是单列），
/// 直接在桌面上铺满 1440 会得到两列巨大卡片 + 通栏底栏，比例完全失控。
/// 最省事的做法就是给宽屏套一层「纸底 + 居中窄栏」，同时把 MediaQuery 的
/// size 改成窄栏尺寸，保证对话框、底部弹层、栅格断点都按手机宽度计算。
///
/// 只在 Web 且宽度 ≥ 720 时生效，手机 / 平板竖屏完全不受影响。
class WebFrame extends StatelessWidget {
  const WebFrame({super.key, required this.child});

  final Widget child;

  /// 窄栏宽度：和设计稿一致（Pixel 7 的 412 略放大一点）。
  static const double maxWidth = 460;

  /// 视口宽于这个值才套框，竖屏手机不触发。
  static const double breakpoint = 720;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    final mq = MediaQuery.of(context);
    if (mq.size.width < breakpoint) return child;

    return ColoredBox(
      color: const Color(0xFFE9E1D3),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              boxShadow: [
                BoxShadow(
                  color: Color(0x22000000),
                  blurRadius: 36,
                  spreadRadius: 4,
                ),
              ],
            ),
            child: ClipRect(
              child: MediaQuery(
                data: mq.copyWith(
                  size: Size(maxWidth, mq.size.height),
                  padding: EdgeInsets.zero,
                  viewPadding: EdgeInsets.zero,
                  viewInsets: EdgeInsets.zero,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}