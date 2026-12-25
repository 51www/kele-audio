import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/discover/album_detail_page.dart';
import '../features/discover/discover_page.dart';
import '../features/discover/search_page.dart';
import '../features/discover/up_profile_page.dart';
import '../features/profile/pages/dictionary_page.dart';
import '../features/profile/pages/downloads_page.dart';
import '../features/profile/pages/settings_page.dart';
import '../features/profile/pages/stats_page.dart';
import '../features/home/home_page.dart';
import '../features/profile/pages/webdav_page.dart';
import '../features/profile/profile_page.dart';
import '../features/player/player_page.dart';
import '../features/reader/annotations_page.dart';
import '../features/reader/reader_page.dart';
import '../features/reader/reader_tts_page.dart';
import '../features/shelf/shelf_page.dart';
import 'home_shell.dart';
import 'route_observer.dart';

/// 路由表（PRD §4.2 十条路由）。
///
/// - 三个 Tab 走 [StatefulShellRoute.indexedStack]：**状态与滚动位置不销毁**；
/// - 二级页挂在 `/profile` 分支内，返回后 MiniPlayer 不丢（PRD §5.6 准出）；
/// - `/player`、`/album/:id` 是全屏路由，自带 Scaffold（无底栏）。
class AppRouter {
  AppRouter._();

  static final GoRouter router = GoRouter(
    initialLocation: '/home',
    debugLogDiagnostics: false,
    // 页面用 RouteAware 感知被覆盖/重新露出（阅读计时等），信号统一走路由。
    observers: [appRouteObserver],
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            HomeShell(navigationShell: navigationShell),
        branches: [
          // 1. 首页（方案 2：场景化收听台）
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/home',
              name: 'home',
              builder: (context, state) => const HomePage(),
              routes: [
                // 全部收藏：完整收藏 / 订阅 / 本地书列表，支持类型筛选与搜索
                GoRoute(
                  path: 'collection',
                  name: 'home-collection',
                  builder: (context, state) => ShelfPage(
                    initialFilter: state.uri.queryParameters['filter'],
                  ),
                ),
              ],
            ),
          ]),
          // 2. 发现
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/discover',
              name: 'discover',
              builder: (context, state) => const DiscoverPage(),
            ),
          ]),
          // 3. 我的（含 5 个二级页）
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/profile',
              name: 'profile',
              builder: (context, state) => const ProfilePage(),
              routes: [
                // 7. 离线缓存管理
                GoRoute(
                  path: 'downloads',
                  name: 'profile-downloads',
                  builder: (context, state) => const DownloadsPage(),
                ),
                // 我的划线：全量查看 + 导出
                GoRoute(
                  path: 'annotations',
                  name: 'profile-annotations',
                  builder: (context, state) => const AnnotationsPage(),
                ),
                // 离线词库：按需下载与卸载
                GoRoute(
                  path: 'dictionary',
                  name: 'profile-dictionary',
                  builder: (context, state) => const DictionaryPage(),
                ),
                // 8. 设置
                GoRoute(
                  path: 'settings',
                  name: 'profile-settings',
                  builder: (context, state) => const SettingsPage(),
                ),
                // 12. WebDAV 同步（设置 → WebDAV 同步）
                GoRoute(
                  path: 'webdav',
                  name: 'profile-webdav',
                  builder: (context, state) => const WebdavPage(),
                ),
                // 10. 听书统计
                GoRoute(
                  path: 'stats',
                  name: 'profile-stats',
                  builder: (context, state) => const StatsPage(),
                ),
              ],
            ),
          ]),
        ],
      ),
      // 4. 播放页（全屏，全局唯一）
      GoRoute(
        path: '/player',
        name: 'player',
        pageBuilder: (context, state) => MaterialPage(
          key: state.pageKey,
          fullscreenDialog: false,
          child: const PlayerPage(),
        ),
      ),
      // 5. 专辑详情
      GoRoute(
        path: '/album/:id',
        name: 'album',
        builder: (context, state) => AlbumDetailPage(
          albumId: state.pathParameters['id'] ?? '',
        ),
      ),
      // 15. 主播主页（M11）：mid 来自专辑 upMid
      GoRoute(
        path: '/up/:mid',
        name: 'up-profile',
        builder: (context, state) => UpProfilePage(
          mid: int.tryParse(state.pathParameters['mid'] ?? '') ?? 0,
        ),
      ),
      // 11. 搜索（M8）：`?q=` 支持编辑精选专题卡预置关键词
      GoRoute(
        path: '/search',
        name: 'search',
        builder: (context, state) => SearchPage(
          initialKeyword: state.uri.queryParameters['q'] ?? '',
          // 发现页在播客形态时带 `?src=apple`：同页面换数据源
          podcast: state.uri.queryParameters['src'] == 'apple',
        ),
      ),
      // 13. 本地书阅读页（M9.1 占位，M9.2 接入 foliate-js）
      GoRoute(
        path: '/reader/:id',
        name: 'reader',
        builder: (context, state) => ReaderPage(
          bookId: state.pathParameters['id'] ?? '',
          // 书架卡片的「朗读」按钮带 `?tts=1`：进正文后直接起播。
          autoListen: state.uri.queryParameters['tts'] == '1',
        ),
      ),
      // 14. 本地书听书播放页（M9.4）：播放条点条身进入，状态与阅读页同一会话
      GoRoute(
        path: '/listen/:id',
        name: 'listen',
        builder: (context, state) =>
            ReaderTtsPage(bookId: state.pathParameters['id'] ?? ''),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.explore_off_rounded, size: 40),
            const SizedBox(height: 12),
            Text('页面不存在：${state.uri}'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => context.go('/discover'),
              child: const Text('回到发现页'),
            ),
          ],
        ),
      ),
    ),
  );
}
