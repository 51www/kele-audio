/// 苹果播客内容源（M11.2）。
///
/// 只用苹果官方免费接口，**不需要 key、不需要自建后端**：
/// - 榜单：`https://rss.applemarketingtools.com/api/v2/{cn|us}/podcasts/top/{n}/podcasts.json`
///   （会 301 跳到 `rss.marketingtools.apple.com`，Dio 默认跟随）；
/// - 搜索：`https://itunes.apple.com/search?media=podcast&entity=podcast&term=...`
/// - 节目 + 单集：`https://itunes.apple.com/lookup?id={collectionId}&entity=podcastEpisode&limit=200`
///
/// 实测口径（见 `docs/apple-podcast-probe.md`）：
/// 1. 中文内容主要在 `cn` 区，`us` 区补「英语学习」类；两区合并去重；
/// 2. `lookup` 的 `country` 只认两字母（`cn` / `us`），传 `CHN` 返回 0 条单集；
/// 3. 单集直链字段是 `episodeUrl`（不是 `audioUrl`），可播性取决于托管商
///    （xmcdn / 荔枝 / libsyn / megaphone 可用；blubrry / omny 不可用）；
/// 4. `limit` 上限 200：节目集数超过 200 时只能拿到最近 200 集。
///
/// 纪律：**播放地址永不落库**。`episodeUrl` 只在播放时经 [episodeUrlOf]
/// 现取（内存缓存 6 小时），离线缓存与持久化层只存 trackId。
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../domain/album.dart';
import 'album_source.dart';
import 'key_value_store.dart';

/// 播客频道（发现页「播客」模式的一级分类）。
///
/// 与 B 站分类（`content_config.json`）相互独立：B 站靠 `search/up/series`
/// 组合查询，播客只有「榜单 + 关键词」两种手段，最适合按频道配一组关键词。
class PodcastChannel {
  const PodcastChannel({
    required this.id,
    required this.name,
    this.keywords = const [],
    this.chart = false,
    this.genre = 0,
  });

  final String id;
  final String name;

  /// 关键词（cn 区搜索，多词结果合并去重）。
  final List<String> keywords;

  /// 是否用苹果官方榜单（「热门」频道）。
  final bool chart;

  /// 苹果类型榜单的 genre id（如商业 1321、科技 1318）。
  /// >0 时该频道改用「类型榜单 top100」，内容比关键词搜索全得多。
  final int genre;

  /// 内置频道列表。
  ///
  /// 口径：`热门` 用榜单保证「一进来就有真内容」；类型频道必须使用苹果官方
  /// 「类型榜单」支持的 genre id（`itunes.apple.com/cn/rss/toppodcasts/limit=100/genre={id}/json`，
  /// 名称可在 `podcasts.apple.com/cn/genre/{id}` 核对），再叠加 1~4 个关键词搜索补充。
  /// 新增频道前先实测该 id 在 cn 区有真实返回，不得自造分类。
  /// 「英语学习」保留 cn 区（实测国内出品的英语节目多数托管在国内 CDN，
  /// 可播率 20/20；境外大台 blubrry/omny 不可用，按托管商而非语言判断）。
  static const List<PodcastChannel> builtIn = [
    PodcastChannel(id: 'pod_hot', name: '热门', chart: true),
    PodcastChannel(
      id: 'pod_business',
      name: '商业财经',
      genre: 1321, // Apple 商务（Business）
      keywords: ['商业', '财经', '投资', '创业'],
    ),
    PodcastChannel(
      id: 'pod_story',
      name: '故事人文',
      genre: 1324, // Apple 社会与文化（Society & Culture）
      keywords: ['故事', '人文', '历史', '读书'],
    ),
    PodcastChannel(
      id: 'pod_crime',
      name: '犯罪纪实',
      genre: 1488, // Apple 犯罪纪实（True Crime）
      keywords: ['刑侦', '悬疑故事'],
    ),
    PodcastChannel(
      id: 'pod_comedy',
      name: '喜剧',
      genre: 1303, // Apple 喜剧（Comedy）
      keywords: ['脱口秀', '搞笑'],
    ),
    PodcastChannel(
      id: 'pod_tech',
      name: '科技',
      genre: 1318, // Apple 科技（Technology）
      keywords: ['科技', '互联网', '编程', '人工智能'],
    ),
    PodcastChannel(
      id: 'pod_health',
      name: '健康与健身',
      genre: 1512, // Apple 健康与健身（Health & Fitness）
      keywords: ['健身', '健康'],
    ),
    PodcastChannel(
      id: 'pod_news',
      name: '新闻',
      genre: 1489, // Apple 新闻（News）
      keywords: ['新闻', '早报'],
    ),
    PodcastChannel(
      id: 'pod_english',
      name: '英语学习',
      genre: 1304, // Apple 教育（Education，国内英语节目多落在这个榜单里）
      keywords: ['英语听力', '英语口语', '雅思', 'English learning'],
    ),
  ];
}

/// 一页播客结果（与 [DiscoverPageData] 同构，便于发现页复用同一套渲染）。
class PodcastPageData {
  const PodcastPageData({
    required this.items,
    required this.hasMore,
    required this.page,
  });

  final List<Album> items;
  final bool hasMore;
  final int page;
}

/// 一条「最新单集」快照（书架「最近更新」用）。
///
/// 刻意**不进 `chapter` 表**：`loadShow` 会按「最新在前」重算整档节目的
/// 章节 index，用 200 集的大请求只为了知道「有没有新集」既慢又会打乱索引。
/// 书架只需要「哪一集、什么时候发的、多长」这三件事，走 [PodcastSource
/// .fetchLatestEpisodes] 的小请求即可。
class PodcastEpisodeInfo {
  const PodcastEpisodeInfo({
    required this.albumId,
    required this.episodeId,
    required this.trackId,
    required this.title,
    required this.releaseAt,
    required this.durationSec,
  });

  final String albumId;

  /// 与 `Chapter.id` 同口径（`{albumId}:{trackId}`），可直接播。
  final String episodeId;

  /// 苹果 trackId（播放地址按它取）。
  final int trackId;

  final String title;

  /// 发布时间（毫秒时间戳），「新集」判定与倒序都用它。
  final int releaseAt;

  final int durationSec;

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'episode_id': episodeId,
        'track_id': trackId,
        'title': title,
        'release_at': releaseAt,
        'duration_sec': durationSec,
      };

  factory PodcastEpisodeInfo.fromJson(Map<String, dynamic> j) =>
      PodcastEpisodeInfo(
        albumId: '${j['album_id'] ?? ''}',
        episodeId: '${j['episode_id'] ?? ''}',
        trackId: (j['track_id'] as num?)?.toInt() ?? 0,
        title: '${j['title'] ?? ''}',
        releaseAt: (j['release_at'] as num?)?.toInt() ?? 0,
        durationSec: (j['duration_sec'] as num?)?.toInt() ?? 0,
      );
}

/// 苹果播客数据源：榜单 / 搜索 / 节目详情 / 单集直链 / 已读水位。
class PodcastSource {
  PodcastSource({
    Dio? dio,
    required this.kv,
    this.log,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                // 苹果榜单偶发首包很慢（实测一次 26s），给到 30s 再判失败
                receiveTimeout: const Duration(seconds: 30),
                // 榜单域名 301 → rss.marketingtools.apple.com
                followRedirects: true,
                maxRedirects: 3,
              ),
            );

  final Dio _dio;
  final KeyValueStore kv;
  final void Function(String message)? log;

  /// 浏览器里 `itunes.apple.com` / 榜单域名都不返回 CORS 头，直连会被拦。
  /// Web 预览（仅调试用）改走 `tool/dev_proxy.mjs` 的 `/json?u=` 同源反代；
  /// Android 端直连，不受影响。
  static String _endpoint(String base, [Map<String, dynamic>? query]) {
    // 注意：Uri.replace 的 queryParameters 只接受 String / Iterable<String>，
    // 直接塞 int（limit、id）会抛「type 'int' is not a subtype of ...」，
    // 一律先转字符串；空 query 传 null，避免拼出多余的 `?`。
    final q = (query == null || query.isEmpty)
        ? null
        : {for (final e in query.entries) e.key: '${e.value}'};
    final full = Uri.parse(base).replace(queryParameters: q).toString();
    if (!kIsWeb) return full;
    return Uri.base.resolve('/json?u=${Uri.encodeComponent(full)}').toString();
  }

  Future<dynamic> _get(
    String base,
    Map<String, dynamic> query, {
    Duration? receiveTimeout,
  }) async {
    final res = await _dio.get<dynamic>(
      _endpoint(base, query),
      options: receiveTimeout == null
          ? null
          : Options(receiveTimeout: receiveTimeout),
    );
    return res.data;
  }

  static const String searchBase = 'https://itunes.apple.com/search';
  static const String lookupBase = 'https://itunes.apple.com/lookup';
  static const String chartBase =
      'https://rss.applemarketingtools.com/api/v2';

  /// 节目详情内存缓存（10 分钟内重复进详情页不重复请求）。
  static const Duration _showTtl = Duration(minutes: 10);

  /// 单集直链内存缓存（6 小时；**只在内存**，不落库）。
  static const Duration _urlTtl = Duration(hours: 6);

  final Map<String, _ShowCache> _shows = {};
  final Map<String, _UrlCache> _urls = {};

  /// 已读水位（KV）：`podcast_checked_at:{albumId}` → 毫秒时间戳。
  static String _checkedKey(String albumId) => 'podcast_checked_at:$albumId';

  // ------------------------------------------------------------- 发现页取数

  /// 取频道第 [page] 页。
  ///
  /// 榜单频道只有一页；关键词频道把该频道所有关键词并成「一页」返回
  /// （每组 25 条，去重后通常 40~80 条），不提供翻页。
  Future<PodcastPageData> browse(PodcastChannel channel, int page) async {
    if (page > 1) {
      return PodcastPageData(items: const [], hasMore: false, page: page);
    }
    if (channel.chart) {
      final items = await _chart('cn', 100, channel.id);
      return PodcastPageData(items: items, hasMore: false, page: 1);
    }
    // 有基因的频道：先取官方类型榜单 top100（权威、量大），
    // 再补一轮关键词搜索（榜单漏掉的垂类节目），合并去重。
    if (channel.genre > 0) {
      List<Album> chart = const [];
      try {
        chart = await _genreChart('cn', 100, channel.id, channel.genre);
      } catch (e) {
        _log('[podcast] genre chart ${channel.genre} failed: $e');
      }
      final lists = await Future.wait([
        for (final kw in channel.keywords) _searchOne(kw, 'cn', channel.id),
      ]);
      final items = _dedupe([...chart, ...lists.expand((e) => e)]);
      if (items.isNotEmpty) {
        return PodcastPageData(items: items, hasMore: false, page: 1);
      }
    }
    final lists = await Future.wait([
      for (final kw in channel.keywords) _searchOne(kw, 'cn', channel.id),
    ]);
    return PodcastPageData(
      items: _dedupe(lists.expand((e) => e).toList()),
      hasMore: false,
      page: 1,
    );
  }

  /// 搜索页：cn + us 两区合并去重（中文关键词在 cn 区才是主力，
  /// us 区补充英语节目）。
  Future<PodcastPageData> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const PodcastPageData(items: [], hasMore: false, page: 1);
    }
    final results = await Future.wait([
      _searchOne(kw, 'cn', ''),
      _searchOne(kw, 'us', ''),
    ]);
    // cn 在前：同一档节目两区都命中时保留 cn 那条（region 正确、中文内容优先）
    return PodcastPageData(
      items: _dedupe([...results[0], ...results[1]]),
      hasMore: false,
      page: 1,
    );
  }

  // ------------------------------------------------------------- 节目详情

  /// 节目 → 专辑 + 单集列表（按时间正序，index 0 是最老的一集）。
  ///
  /// 单集超过 200 集时只有最近 200 集（苹果 `limit` 上限），
  /// 调用方据此在详情页给出「仅提供最近 200 集」的说明。
  Future<AlbumBundle> loadShow(
    Album? ref,
    String albumId, {
    bool forceRefresh = false,
  }) async {
    final collectionId = _collectionIdOf(albumId);
    if (collectionId == 0) {
      throw StateError('播客节目 id 非法：$albumId');
    }
    final cached = _shows[albumId];
    if (!forceRefresh && cached != null && !cached.isExpired) return cached.bundle;

    final regions = <String>[
      if ((ref?.region ?? '').isNotEmpty) ref!.region,
      'cn',
      'us',
    ];
    Object? lastError;
    for (final region in regions.toSet()) {
      try {
        final bundle = await _lookup(collectionId, region, ref);
        if (bundle != null) {
          _shows[albumId] = _ShowCache(bundle, DateTime.now());
          return bundle;
        }
      } catch (e) {
        lastError = e;
        _log('[podcast] lookup $collectionId@$region failed: $e');
      }
    }
    throw StateError('播客节目加载失败${lastError == null ? '（无单集）' : '：$lastError'}');
  }

  /// 章节 → 单集直链（内存 6 小时缓存；`forceRefresh` 跳过缓存，供自愈用）。
  ///
  /// 单集没有独立可查的接口（`lookup?id={episodeId}` 实测返回 0 条），
  /// 直链只能来自节目级 lookup。所以 [loadShow] 在解析单集列表时会把
  /// 每集的 `episodeUrl` 顺手写进内存缓存，这里优先命中。
  Future<String> episodeUrlOf(
    Album album,
    Chapter chapter, {
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) _urls.remove(chapter.id);
    final hit = _urls[chapter.id];
    if (hit != null && !hit.isExpired) return hit.url;

    // 缓存没有（冷启动 / 超过 200 集的老单集 / 缓存过期）：重拉节目列表
    await loadShow(album, album.id, forceRefresh: forceRefresh);
    final again = _urls[chapter.id];
    if (again != null && !again.isExpired) return again.url;
    throw StateError('这一集暂时没有可播放地址（可能已下架或超出最近 200 集）');
  }

  /// 书架「最近更新」的轻量探测：只取最新 [limit] 集，**不落库、不动章节索引**。
  ///
  /// 与 [loadShow] 的分工：
  /// - [loadShow] 是「进节目页」用的完整快照（最多 200 集，会重算 index）；
  /// - 这里是「书架问一句有没有新集」的探针，1 次小请求、只认最新几集，
  ///   顺手把单集直链写进内存缓存，用户在书架直接播放也能立刻命中。
  ///
  /// 返回按苹果原始顺序（最新在前）；一个节目都拿不到时返回空列表而不抛错，
  /// 由调用方决定「保留上次快照」还是「显示同步失败」。
  Future<List<PodcastEpisodeInfo>> fetchLatestEpisodes(
    Album album, {
    int limit = 5,
  }) async {
    final collectionId = _collectionIdOf(album.id);
    if (collectionId == 0) return const [];
    final regions = <String>[
      if (album.region.isNotEmpty) album.region,
      'cn',
      'us',
    ];
    Object? lastError;
    for (final region in regions.toSet()) {
      try {
        final data = await _get(lookupBase, {
          'id': collectionId,
          'entity': 'podcastEpisode',
          'limit': limit,
          'country': region,
        });
        final results = _asMap(data)?['results'];
        if (results is! List || results.isEmpty) continue;
        final items = <PodcastEpisodeInfo>[];
        for (final raw in results) {
          final m = _asMap(raw);
          if (m == null) continue;
          // 同一次 lookup 里第一条是节目本身（wrapperType == track），跳过。
          if ('${m['wrapperType'] ?? ''}' != 'podcastEpisode') continue;
          final trackId = _toInt(m['trackId']);
          if (trackId == 0) continue;
          final chapterId = Chapter.keyOf(album.id, trackId);
          final url = '${m['episodeUrl'] ?? ''}';
          if (url.isNotEmpty) _urls[chapterId] = _UrlCache(url, DateTime.now());
          items.add(
            PodcastEpisodeInfo(
              albumId: album.id,
              episodeId: chapterId,
              trackId: trackId,
              title: '${m['trackName'] ?? ''}'.trim(),
              releaseAt: _parseDate(m['releaseDate']),
              durationSec: (_toInt(m['trackTimeMillis']) / 1000).round(),
            ),
          );
        }
        if (items.isNotEmpty) return items;
      } catch (e) {
        lastError = e;
        _log('[podcast] latest $collectionId@$region failed: $e');
      }
    }
    if (lastError != null) {
      _log('[podcast] latest $collectionId 全部失败：$lastError');
    }
    return const [];
  }

  /// 作废某集的内存直链（P-05 自愈第一步）。
  void invalidateEpisode(String chapterId) => _urls.remove(chapterId);

  void invalidateAll() {
    _urls.clear();
    _shows.clear();
  }

  // ------------------------------------------------------------- 已读水位

  /// 上次「看过新集」的时间（毫秒）；0 表示从未看过。
  int lastCheckedAt(String albumId) =>
      int.tryParse(kv.getString(_checkedKey(albumId)) ?? '') ?? 0;

  /// 进详情页后把水位推到「现在」。
  Future<void> markChecked(String albumId) =>
      kv.setString(_checkedKey(albumId), '${DateTime.now().millisecondsSinceEpoch}');

  /// 上次「更新检查」的时间（毫秒）；0 = 从未检查过。
  ///
  /// 与已读水位 [`lastCheckedAt`] 分开：这个只用于节流（多久问一次苹果），
  /// 与「用户看过没」无关，避免刷新把新集角标刷没。
  static String _syncedKey(String albumId) => 'podcast_sync_at:$albumId';

  int lastSyncedAt(String albumId) =>
      int.tryParse(kv.getString(_syncedKey(albumId)) ?? '') ?? 0;

  Future<void> markSynced(String albumId) => kv.setString(
        _syncedKey(albumId),
        '${DateTime.now().millisecondsSinceEpoch}',
      );

  /// 某节目的新集数：发布时间晚于上次水位。
  ///
  /// 水位从未记录过（刚收藏）时返回 0——首次进详情页即建档，
  /// 不会把整个历史都算成「新集」。
  static int newEpisodeCount(List<Chapter> chapters, int checkedAt) {
    if (checkedAt <= 0) return 0;
    var n = 0;
    for (final c in chapters) {
      if (c.releaseAt > checkedAt) n++;
    }
    return n;
  }

  // --------------------------------------------------------------- 请求实现

  /// 榜单：官方 marketingtools 接口为主，旧版 RSS 兜底。
  ///
  /// 背景（实测）：marketingtools 偶发首包 26~32s，甚至会直接回 504；
  /// 旧版 `itunes.apple.com/{country}/rss/toppodcasts` 走的是 itunes CDN，
  /// 通常 0.4s 内返回，字段更旧但足够列表使用。
  ///
  /// 两次都失败时**抛错**而不是返回空数组：静默返回空会让「接口故障」
  /// 伪装成「这个频道没有内容」，用户没有重试入口，也查不到原因。
  Future<List<Album>> _chart(String country, int limit, String channelId) async {
    Object? lastError;

    // ① 主接口：给 12s 上限，超时/504 立刻换兜底，不再干等 30s
    try {
      final data = await _get(
        '$chartBase/$country/podcasts/top/$limit/podcasts.json',
        const <String, dynamic>{},
        receiveTimeout: const Duration(seconds: 12),
      );
      final results = _asMap(_asMap(data)?['feed'])?['results'];
      final items = [
        if (results is List)
          for (final raw in results)
            if (_asMap(raw) != null)
              _albumFromChart(_asMap(raw)!, country, channelId),
      ];
      if (items.isNotEmpty) return items;
      lastError = StateError('主接口返回空榜单');
    } catch (e) {
      lastError = e;
      _log('[podcast] chart(marketingtools) $country failed: $e');
    }

    // ② 兜底：旧版 RSS 榜单
    try {
      final data = await _get(
        'https://itunes.apple.com/$country/rss/toppodcasts/limit=$limit/json',
        const <String, dynamic>{},
        receiveTimeout: const Duration(seconds: 15),
      );
      final rawEntry = _asMap(_asMap(data)?['feed'])?['entry'];
      final entries = rawEntry is List ? rawEntry : [rawEntry];
      final items = [
        for (final raw in entries)
          if (_asMap(raw) != null)
            _albumFromLegacyChart(_asMap(raw)!, country, channelId),
      ].where((a) => a.id != 'apple:show:0').toList();
      if (items.isNotEmpty) {
        _log('[podcast] chart $country 使用旧版 RSS 兜底（${items.length} 条）');
        return items;
      }
    } catch (e) {
      lastError = e;
      _log('[podcast] chart(legacy rss) $country failed: $e');
    }

    throw StateError('播客榜单加载失败：$lastError');
  }

  /// 类型榜单：`itunes.apple.com/{country}/rss/toppodcasts/limit=100/genre={id}/json`
  ///
  /// 实测比 marketingtools 稳（0.4~1s 返回，稳定 100 条），且支持 genre，
  /// 是「某个分类有多少节目」能拿到的最全口径——苹果没有提供全库列表接口。
  Future<List<Album>> _genreChart(
    String country,
    int limit,
    String channelId,
    int genre,
  ) async {
    final data = await _get(
      'https://itunes.apple.com/$country/rss/toppodcasts/limit=$limit/genre=$genre/json',
      const <String, dynamic>{},
      receiveTimeout: const Duration(seconds: 15),
    );
    final rawEntry = _asMap(_asMap(data)?['feed'])?['entry'];
    final entries = rawEntry is List ? rawEntry : [rawEntry];
    final items = [
      for (final raw in entries)
        if (_asMap(raw) != null)
          _albumFromLegacyChart(_asMap(raw)!, country, channelId),
    ].where((a) => a.id != 'apple:show:0').toList();
    if (items.isEmpty) {
      throw StateError('类型榜单 $genre 返回空');
    }
    return items;
  }

  /// 旧版 RSS 榜单条目 → [Album]（`im:` 前缀的命名空间字段）。
  Album _albumFromLegacyChart(
    Map<String, dynamic> m,
    String country,
    String channelId,
  ) {
    final idNode = _asMap(m['id']);
    final id = _toInt(_asMap(idNode?['attributes'])?['im:id'] ?? idNode?['label']);
    final images = m['im:image'];
    String cover = '';
    if (images is List && images.isNotEmpty) {
      cover = '${_asMap(images.last)?['label'] ?? ''}';
    }
    return Album(
      id: 'apple:show:$id',
      sourceType: SourceType.multiPart,
      title: '${_asMap(m['im:name'])?['label'] ?? ''}',
      coverUrl: Album.normalizeCover(_artwork(cover)),
      upName: '${_asMap(m['im:artist'])?['label'] ?? ''}',
      chapterCount: 0,
      categoryId: channelId,
      createdAt: _parseDate(_asMap(m['updated'])?['label']),
      source: ContentSource.apple,
      region: country,
    );
  }

  Future<List<Album>> _searchOne(
    String keyword,
    String country,
    String channelId,
  ) async {
    try {
      final data = await _get(searchBase, {
        'media': 'podcast',
        'entity': 'podcast',
        'term': keyword,
        'country': country,
        'limit': 100,
      });
      final results = _asMap(data)?['results'];
      if (results is! List) return const [];
      return [
        for (final raw in results)
          if (_asMap(raw) != null)
            _albumFromSearch(_asMap(raw)!, country, channelId),
      ];
    } catch (e) {
      _log('[podcast] search "$keyword"@$country failed: $e');
      return const [];
    }
  }

  /// 节目 + 单集。返回 null 表示该区没有这个节目（换下一个区再试）。
  Future<AlbumBundle?> _lookup(
    int collectionId,
    String region,
    Album? ref,
  ) async {
    final data = await _get(lookupBase, {
      'id': collectionId,
      'entity': 'podcastEpisode',
      'limit': 200,
      'country': region,
    });
    final results = _asMap(data)?['results'];
    if (results is! List || results.isEmpty) return null;

    Map<String, dynamic>? show;
    final episodes = <Map<String, dynamic>>[];
    for (final raw in results) {
      final m = _asMap(raw);
      if (m == null) continue;
      if ('${m['wrapperType'] ?? ''}' == 'track' && show == null) {
        show = m;
      } else if ('${m['wrapperType'] ?? ''}' == 'podcastEpisode') {
        episodes.add(m);
      }
    }
    if (show == null || episodes.isEmpty) return null;

    final albumId = 'apple:show:$collectionId';
    final trackCount = _toInt(show['trackCount']);
    // 苹果返回「最新在前」，翻成时间正序：index 0 = 最老的一集，
    // 详情页默认倒序展示时 index+1 就是「第 N 集」。
    final ordered = episodes.reversed.toList();
    final chapters = <Chapter>[];
    for (var i = 0; i < ordered.length; i++) {
      final e = ordered[i];
      final trackId = _toInt(e['trackId']);
      if (trackId == 0) continue;
      final chapterId = Chapter.keyOf(albumId, trackId);
      chapters.add(
        Chapter(
          id: chapterId,
          albumId: albumId,
          index: chapters.length,
          title: '${e['trackName'] ?? '第 ${i + 1} 集'}'.trim(),
          durationSec: (_toInt(e['trackTimeMillis']) / 1000).round(),
          cid: trackId,
          releaseAt: _parseDate(e['releaseDate']),
        ),
      );
      // 直链只在内存里顺手存一份（6 小时），**不落库**；
      // 播放时直接命中，避免又拉一次 200 集的节目列表。
      final url = '${e['episodeUrl'] ?? ''}';
      if (url.isNotEmpty) _urls[chapterId] = _UrlCache(url, DateTime.now());
    }
    if (chapters.isEmpty) return null;

    final album = Album(
      id: albumId,
      sourceType: SourceType.multiPart,
      title: '${show['collectionName'] ?? ref?.title ?? '播客节目'}',
      coverUrl: Album.normalizeCover(
        '${show['artworkUrl600'] ?? show['artworkUrl100'] ?? ref?.coverUrl ?? ''}',
      ),
      upName: '${show['artistName'] ?? ref?.upName ?? ''}',
      // 只统计真拿到的集数：超过 200 集的节目只有最近 200 集可播
      chapterCount: chapters.length,
      categoryId: ref?.categoryId ?? '',
      intro: ref?.intro ?? '',
      totalDurationSec: chapters.fold<int>(0, (s, c) => s + c.durationSec),
      createdAt: chapters.isEmpty ? 0 : chapters.last.releaseAt,
      source: ContentSource.apple,
      region: region,
    );
    _log('[podcast] show $collectionId@$region：${chapters.length}/$trackCount 集');
    return AlbumBundle(album: album, chapters: chapters);
  }

  // -------------------------------------------------------------- 映射工具

  Album _albumFromChart(Map<String, dynamic> m, String country, String channelId) {
    final id = _toInt(m['id']);
    return Album(
      id: 'apple:show:$id',
      sourceType: SourceType.multiPart,
      title: '${m['name'] ?? ''}',
      coverUrl: Album.normalizeCover(_artwork('${m['artworkUrl100'] ?? ''}')),
      upName: '${m['artistName'] ?? ''}',
      chapterCount: 0, // 榜单不给集数，进详情页再补
      categoryId: channelId,
      createdAt: _parseDate(m['releaseDate']),
      source: ContentSource.apple,
      region: country,
    );
  }

  Album _albumFromSearch(Map<String, dynamic> m, String country, String channelId) {
    final id = _toInt(m['collectionId']);
    return Album(
      id: 'apple:show:$id',
      sourceType: SourceType.multiPart,
      title: '${m['collectionName'] ?? ''}',
      coverUrl: Album.normalizeCover(
        _artwork('${m['artworkUrl600'] ?? m['artworkUrl100'] ?? ''}'),
      ),
      upName: '${m['artistName'] ?? ''}',
      chapterCount: _toInt(m['trackCount']),
      categoryId: channelId,
      intro: '', // 搜索接口不返回节目简介（苹果把它放在 RSS 里）
      createdAt: _parseDate(m['releaseDate']),
      source: ContentSource.apple,
      region: country,
    );
  }

  /// 同一档节目可能被多个关键词 / 两个区命中：按 collectionId 去重。
  static List<Album> _dedupe(List<Album> items) {
    final seen = <String>{};
    return [
      for (final a in items)
        if (a.id.length > 'apple:show:'.length && seen.add(a.id)) a,
    ];
  }

  /// `.../100x100bb.png` → `.../400x400bb.png`（榜单只给小图）。
  static String _artwork(String raw) {
    if (raw.isEmpty) return '';
    return raw.replaceFirst(RegExp(r'/\d+x\d+bb\.'), '/400x400bb.');
  }

  static int _collectionIdOf(String albumId) {
    const prefix = 'apple:show:';
    if (!albumId.startsWith(prefix)) return 0;
    return int.tryParse(albumId.substring(prefix.length)) ?? 0;
  }

  static int _toInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}') ?? 0;
  }

  static int _parseDate(Object? v) {
    if (v == null) return 0;
    return DateTime.tryParse('$v')?.millisecondsSinceEpoch ?? 0;
  }

  static Map<String, dynamic>? _asMap(Object? v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is String && v.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  void _log(String msg) => log?.call(msg);
}

class _ShowCache {
  _ShowCache(this.bundle, this.at);

  final AlbumBundle bundle;
  final DateTime at;

  bool get isExpired =>
      DateTime.now().difference(at) > PodcastSource._showTtl;
}

class _UrlCache {
  _UrlCache(this.url, this.at);

  final String url;
  final DateTime at;

  bool get isExpired => DateTime.now().difference(at) > PodcastSource._urlTtl;
}