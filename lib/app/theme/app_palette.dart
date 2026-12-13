import 'package:flutter/material.dart';

/// 调色板 —— 全项目唯一允许出现色值的地方（widget 内禁止硬编码颜色，见 M1 约束）。
///
/// 三个保留主题皮肤（主题 1、5、6）；主题 2/3/4/7 已移除，
/// 对应 id 不再定义，旧数据读到这些 id 时由 [fromId] 返回 null，调用方回退默认主题。
///
/// 主题色只换**颜色**，圆角/间距/字阶等结构 token 全主题共用（见 `app_tokens.dart`），
/// 保证配色、字体、间距、组件样式在各页面/状态间一致。
///
/// 每套 [ThemePalette] 的文字与「底色上的文字」均按 WCAG AA（≥4.5:1）校验，
/// 由 `test/theme_contrast_test.dart` 断言守卫；亮色/深色主题均可读。
enum AppThemePreset {
  warmPaper(1, '暖纸书卷'),
  mintSpring(5, '薄荷春芽'),
  inkNight(6, '静夜墨灰');

  const AppThemePreset(this.id, this.label);

  /// 预设序号（持久化用，勿改）
  final int id;

  /// 短名（选择器用）
  final String label;

  /// 完整名（如「主题1 · 暖纸书卷」）
  String get title => '主题$id · $label';

  /// 主题6 为深色预设
  bool get isDark => this == AppThemePreset.inkNight;

  /// 自检卡片按顺序循环
  AppThemePreset get next => values[(index + 1) % values.length];

  ThemePalette get palette => switch (this) {
        AppThemePreset.warmPaper => ThemePalette.warmPaper,
        AppThemePreset.mintSpring => ThemePalette.mintSpring,
        AppThemePreset.inkNight => ThemePalette.inkNight,
      };

  static AppThemePreset? fromId(int? id) {
    for (final p in values) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// 一套完整主题配色（角色化，不暴露具体用途以外的色值）。
///
/// 角色约束（由对比度测试守卫）：
/// - `ink` / `inkSoft` / `inkWeak` 在 `page` 与卡片底上 ≥4.5:1；
/// - `onPrimary` 在 `primary` 上、`onSecondary` 在 `secondary` 上 ≥4.5:1；
/// - `onAccent` 在 `accentTop`/`accentBottom` 上 ≥4.5:1；
/// - `primary` / `secondary` / `error` 作为文字出现在 `page` 上 ≥4.5:1。
class ThemePalette {
  const ThemePalette({
    required this.isDark,
    required this.page,
    required this.cardTop,
    required this.cardBottom,
    required this.hairline,
    required this.ink,
    required this.inkSoft,
    required this.inkWeak,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.onSecondary,
    required this.accentTop,
    required this.accentBottom,
    required this.onAccent,
    required this.error,
    required this.onError,
  });

  final bool isDark;

  // 背景层
  final Color page; // 页面背景
  final Color cardTop; // 卡片亮面（微渐变起）
  final Color cardBottom; // 卡片暗面（微渐变止）
  final Color hairline; // 分隔细线/描边

  // 文字层（主 / 次 / 弱）
  final Color ink;
  final Color inkSoft;
  final Color inkWeak;

  // 行为层（实心底 + 其上的文字）
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color onSecondary;

  // 品牌点缀（渐变填充 + 其上的文字，如「可」字 Logo 徽标）
  final Color accentTop;
  final Color accentBottom;
  final Color onAccent;

  // 语义
  final Color error;
  final Color onError;

  // ── 主题1：暖纸书卷（Warm Paper / Vintage Book）────────────────────
  // 暖奶油纸感、低饱和、琥珀点缀；文字比 theme.md 参考值加深以满足 AA。
  static const ThemePalette warmPaper = ThemePalette(
    isDark: false,
    page: Color(0xFFF7F1E7), // 奶油米白
    cardTop: Color(0xFFFBF7EF),
    cardBottom: Color(0xFFF3E9D8),
    hairline: Color(0xFFE6DBC7),
    ink: Color(0xFF3D362C), // 深棕炭
    inkSoft: Color(0xFF5B5344),
    inkWeak: Color(0xFF6B6252),
    primary: Color(0xFF8A5D14), // 深琥珀（可作文字/白字按钮底）
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF3F6B4E), // 辅助绿
    onSecondary: Color(0xFFFFFFFF),
    accentTop: Color(0xFFE8B04B), // 琥珀金渐变
    accentBottom: Color(0xFFD98E28),
    onAccent: Color(0xFF2E2109),
    error: Color(0xFFC62B1F),
    onError: Color(0xFFFFFFFF),
  );

  // ── 主题5：薄荷春芽·清新教育（Mint Spring）────────────────────────
  // 薄荷浅底 + 纯白卡片，墨绿标题，樱花粉点缀（收深成文字可用的玫红）。
  static const ThemePalette mintSpring = ThemePalette(
    isDark: false,
    page: Color(0xFFE8F5EA), // 薄荷浅底
    cardTop: Color(0xFFFFFFFF),
    cardBottom: Color(0xFFF3FAF4),
    hairline: Color(0xFFD5EBD9),
    ink: Color(0xFF1B5E4B), // 墨绿
    inkSoft: Color(0xFF35655A),
    inkWeak: Color(0xFF4E6B5E),
    primary: Color(0xFF1F7A63), // 深青绿
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFFA84865), // 樱粉（收深成文字可用的玫红）
    onSecondary: Color(0xFFFFFFFF),
    accentTop: Color(0xFFCDE9C8), // 薄荷绿渐变
    accentBottom: Color(0xFF9FD4A6),
    onAccent: Color(0xFF14523F),
    error: Color(0xFFB3261E),
    onError: Color(0xFFFFFFFF),
  );

  // ── 主题6：静夜墨灰·雾面极简夜用（Frosted Night）──────────────────
  // 近黑炭底（#0F1113）+ 中性灰面板：层与层之间只靠 3~4% 的明度和
  // 毛玻璃描边区分，饱和色只留给状态（薄荷绿），克制、安静、夜里不刺眼。
  static const ThemePalette inkNight = ThemePalette(
    isDark: true,
    page: Color(0xFF0F1113), // 近黑炭底
    cardTop: Color(0xFF181B1D), // 中性灰面板（比底色亮一档即可）
    cardBottom: Color(0xFF141618),
    hairline: Color(0xFF2A2E31), // 发丝线
    ink: Color(0xFFF2F4F5), // 冷白
    inkSoft: Color(0xFFC0C6CA),
    inkWeak: Color(0xFF98A1A6),
    primary: Color(0xFF9ED8B4), // 薄荷绿：只作状态色/强调色
    onPrimary: Color(0xFF0E2118),
    secondary: Color(0xFFD3A6AE), // 藕粉（次级状态）
    onSecondary: Color(0xFF2B1518),
    accentTop: Color(0xFFA8D0B8), // 薄荷渐变
    accentBottom: Color(0xFF7FAE93),
    onAccent: Color(0xFF0E2118),
    error: Color(0xFFFF8C82), // 深底上的珊瑚红（提亮保可读）
    onError: Color(0xFF2A0F0C),
  );
}
