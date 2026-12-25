import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/player/mini_player.dart';
import 'layout.dart';
import 'theme/app_tokens.dart';
import '../features/reader/reader_tts_mini_bar.dart';

/// 三 Tab 壳：手机用 Bottom Navigation（PRD §4.1），宽屏（≥ 900）换成左侧竖栏。
/// 播放条（[MiniPlayerSlot]）浮于底栏之上，无播放内容/已关闭时自动塌缩。
///
/// `StatefulNavigationShell` 由 [StatefulShellRoute.indexedStack] 提供，
/// 每个分支用 IndexedStack 保持状态 —— 三 Tab 切换**保留滚动位置**。
class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const _destinations = [
    (icon: Icons.home_outlined, active: Icons.home_rounded, label: '首页'),
    (icon: Icons.explore_outlined, active: Icons.explore_rounded, label: '发现'),
    (icon: Icons.person_outline_rounded, active: Icons.person_rounded, label: '我的'),
  ];

  void _go(BuildContext context, int index) {
    navigationShell.goBranch(
      index,
      // 再次点当前 Tab：回到该 Tab 的根路由（常见交互）
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);

    // 雾面极简：底栏是一条半透明玻璃带（白 6% + 顶部 1px 亮边），
    // 导航栏自身背景设透明，让玻璃带成为唯一的底色来源；
    // 播放条/朗读条仍是浮在这条带子上的独立玻璃块。
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= kWideBreakpoint;
        return Scaffold(
          body: wide
              ? Row(
                  children: [
                    _SideRail(
                      destinations: _destinations,
                      currentIndex: navigationShell.currentIndex,
                      onSelect: (i) => _go(context, i),
                    ),
                    Expanded(child: navigationShell),
                  ],
                )
              : navigationShell,
          bottomNavigationBar: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(top: BorderSide(color: tokens.hairlineColor)),
            ),
            child: Theme(
              data: Theme.of(context).copyWith(
                navigationBarTheme:
                    Theme.of(context).navigationBarTheme.copyWith(
                          backgroundColor: Colors.transparent,
                          surfaceTintColor: Colors.transparent,
                        ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 本地书朗读进行时，朗读控制条常驻底栏之上（停止后自动消失）。
                  const TtsMiniPlayerSlot(),
                  // 播放条浮于底栏之上；无内容/已关闭时塌缩为 0 高度。
                  const MiniPlayerSlot(),
                  // 宽屏用左侧竖栏导航，底栏只留播放条。
                  if (!wide)
                    NavigationBar(
                      selectedIndex: navigationShell.currentIndex,
                      onDestinationSelected: (i) => _go(context, i),
                      destinations: [
                        for (final d in _destinations)
                          NavigationDestination(
                            icon: Icon(d.icon),
                            selectedIcon: Icon(d.active),
                            label: d.label,
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 宽屏左侧导航竖栏：玻璃底 + 描边，与底栏同一套材质语言。
class _SideRail extends StatelessWidget {
  const _SideRail({
    required this.destinations,
    required this.currentIndex,
    required this.onSelect,
  });

  final List<({IconData icon, IconData active, String label})> destinations;
  final int currentIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 96,
      decoration: BoxDecoration(
        color: tokens.glassFill,
        border: Border(right: BorderSide(color: tokens.glassBorder)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 18),
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.headphones_rounded,
                size: 19,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 20),
            for (var i = 0; i < destinations.length; i++)
              _RailItem(
                icon: i == currentIndex
                    ? destinations[i].active
                    : destinations[i].icon,
                label: destinations[i].label,
                selected: i == currentIndex,
                onTap: () => onSelect(i),
              ),
          ],
        ),
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.10)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              children: [
                Icon(icon, size: 22, color: color),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: color,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}