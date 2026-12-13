import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api/album_catalog.dart';
import '../core/api/album_source.dart';
import '../core/api/api_config.dart';
import '../core/api/bili_client.dart';
import '../core/api/content_config.dart';
import '../core/api/discover_source.dart';
import '../core/api/play_url_service.dart';
import '../core/api/podcast_source.dart';
import '../core/api/subtitle_source.dart';
import '../core/data/daos.dart';
import '../core/data/discover_cache.dart';
import '../core/data/local_database.dart';
import '../core/services/bili_account_service.dart';
import '../core/services/backup/backup_service.dart';
import '../core/services/dictionary/dictionary_service.dart';
import '../core/services/dictionary/dictionary_state_store.dart';
import '../core/services/mini_player_controller.dart';
import '../core/services/offline/offline_cache_service.dart';
import '../core/services/player/player_service.dart';
import '../core/services/reader/book_store.dart';
import '../core/services/reader/reader_activity_store.dart';
import '../core/services/reader/reader_annotation_store.dart';
import '../core/services/reader/reader_import_service.dart';
import '../core/services/reader/reader_progress_store.dart';
import '../core/services/reader/reader_typography.dart';
import '../core/services/settings_store.dart';
import '../core/services/shelf_controller.dart';
import '../core/services/tts/tts_session.dart';
import '../core/services/tts/tts_settings_store.dart';
import 'di.dart';
import 'router.dart';
import 'theme/app_theme.dart';
import 'theme/theme_controller.dart';
import 'web_frame.dart';

/// 根组件：DI 装配 + 主题 + 路由。
class KeleApp extends StatelessWidget {
  const KeleApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeController>.value(value: services.theme),
        ChangeNotifierProvider<MiniPlayerController>.value(
          value: services.miniPlayer,
        ),
        ChangeNotifierProvider<PlayerService>.value(value: services.player),
        ChangeNotifierProvider<ShelfController>.value(value: services.shelf),
        ChangeNotifierProvider<SettingsStore>.value(value: services.settings),
        ChangeNotifierProvider<BiliAccountService>.value(
          value: services.account,
        ),
        ChangeNotifierProvider<BackupService>.value(
          value: services.backup,
        ),
        ChangeNotifierProvider<ReaderBookStore>.value(
          value: services.readerBooks,
        ),
        ChangeNotifierProvider<ReaderActivityStore>.value(
          value: services.readerActivity,
        ),
        ChangeNotifierProvider<ReaderAnnotationStore>.value(
          value: services.readerAnnotations,
        ),
        Provider<ReaderImportService>.value(value: services.readerImport),
        ChangeNotifierProvider<ReaderTypographyStore>.value(
          value: services.readerTypography,
        ),
        Provider<ReaderProgressStore>.value(value: services.readerProgress),
        ChangeNotifierProvider<DictionaryStateStore>.value(
          value: services.dictionaryState,
        ),
        ChangeNotifierProvider<DictionaryService>.value(
          value: services.dictionary,
        ),
        ChangeNotifierProvider<TtsSettingsStore>.value(
          value: services.ttsSettings,
        ),
        ChangeNotifierProvider<TtsSession>.value(value: services.ttsSession),
        Provider<AppServices>.value(value: services),
        Provider<BiliClient>.value(value: services.client),
        Provider<ApiConfig>.value(value: services.config),
        Provider<LocalDatabase>.value(value: services.db),
        Provider<Daos>.value(value: services.daos),
        Provider<PlayUrlService>.value(value: services.playUrl),
        Provider<AlbumSource>.value(value: services.albums),
        Provider<PodcastSource>.value(value: services.podcasts),
        Provider<AlbumCatalog>.value(value: services.catalog),
        Provider<SubtitleSource>.value(value: services.subtitle),
        Provider<ContentConfig>.value(value: services.content),
        ChangeNotifierProvider<OfflineCacheService>.value(
          value: services.offline,
        ),
        Provider<DiscoverSource>.value(value: services.discover),
        Provider<DiscoverPageCache>.value(value: services.discoverCache),
      ],
      child: Consumer<ThemeController>(
        builder: (context, themeController, _) {
          // 单一主题槽位：用户可自由切换任意预设（默认主题1「暖纸书卷」）；
          // 进入儿童模式时自动套用主题5「薄荷春芽」（见 ThemeController.setChildren）。
          // 三个预设都是完整皮肤（含深色的主题6），切换即换肤（无重启）。
          return MaterialApp.router(
            title: '可乐听书',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.of(themeController.preset),
            themeMode: ThemeMode.light,
            routerConfig: AppRouter.router,
            // Web / 宽屏：把手机版式收成居中窄栏（见 WebFrame）。
            builder: (context, child) =>
                WebFrame(child: child ?? const SizedBox.shrink()),
          );
        },
      ),
    );
  }
}
