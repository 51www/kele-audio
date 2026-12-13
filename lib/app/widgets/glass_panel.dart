import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// 雾面极简皮肤的通用容器：**圆角矩形**毛玻璃面板。
///
/// 设计口径（与 UI 改版方案 A 对齐）：
/// - 背景做真实模糊（[AppTokens.glassBlur]，默认 24），只模糊面板内部；
/// - 填充为低透明度白色（深色主题 6% / 浅色主题 62%），不叠彩色；
/// - 1px 描边用 [AppTokens.glassBorder]，让面板边缘在深底上「亮一线」；
/// - 圆角统一 20（[AppTokens.radiusGlass]），**不使用正圆或胶囊**，
///   与页面里所有按钮/卡片保持同一种几何语言。
///
/// 用法：把需要「浮在内容之上」的元素（搜索条、迷你播放条、底部导航、
/// 播放页控制带）包进本组件即可；面板背后的滚动内容会自然透出。
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius,
    this.padding,
    this.tint,
    this.blur,
    this.shadow = true,
  });

  final Widget child;

  /// 圆角，默认取 [AppTokens.radiusGlass]
  final double? radius;

  /// 内边距（不传则由子组件自己控制）
  final EdgeInsetsGeometry? padding;

  /// 额外叠色（如主色浅染），默认不叠
  final Color? tint;

  /// 覆盖模糊强度（小面板可减小，避免性能浪费）
  final double? blur;

  /// 是否投一层极淡阴影把面板从背景上「抬起来」
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final r = radius ?? tokens.radiusGlass;
    final borderRadius = BorderRadius.circular(r);
    final fill = tint == null
        ? tokens.glassFill
        : Color.alphaBlend(tint!, tokens.glassFill);

    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: blur ?? tokens.glassBlur,
          sigmaY: blur ?? tokens.glassBlur,
        ),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: borderRadius,
            border: Border.all(color: tokens.glassBorder),
            boxShadow: shadow
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}