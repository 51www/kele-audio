import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/player/mini_player.dart';
import 'theme/app_tokens.dart';
import '../features/reader/reader_tts_mini_bar.dart';

/// 三 Tab 壳：Bottom Navigation（PRD §4.1）。
/// 播放条（[MiniPlayerSlot]）浮于底栏之上，无播放内容/已关闭时自动塌缩。
///
/// `StatefulNavigationShell` 由 [StatefulShellRoute.indexedStack] 提供，
/// 每个分支用 IndexedStack 保持状态 —— 三 Tab 切换**保留滚动位置**。
class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const _destinations = [
    (icon: Icons.explore_outlined, active: Icons.explore_rounded, label: '发现'),
    (icon: Icons.menu_book_outlined, active: Icons.menu_book_rounded, label: '书架'),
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
    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.glassFill,
          border: Border(top: BorderSide(color: tokens.glassBorder)),
        ),
        child: Theme(
          data: Theme.of(context).copyWith(
            navigationBarTheme: Theme.of(context).navigationBarTheme.copyWith(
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
  }
}
