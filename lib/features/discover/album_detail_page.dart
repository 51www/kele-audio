import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/di.dart';
import '../../app/layout.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/common.dart';
import '../../core/api/discover_source.dart';
import '../../core/api/podcast_source.dart';
import '../../core/domain/album.dart';
import '../../core/domain/records.dart';
import '../../core/services/offline/offline_cache_service.dart';
import '../../core/services/player/player_service.dart';
import '../../core/services/shelf_controller.dart';
import '../player/mini_player.dart';
import '../reader/reader_tts_mini_bar.dart';
import '../player/player_page.dart';
import 'album_card.dart';

/// 专辑详情页（PRD §5.2，M3，二级页）：
/// 播放全部 + 章节目录（长列表懒加载）+ 进度标记（读 `play_history`：
/// 未听 / 在听 x% / 已听完 ✓）+ 简介展开。
///
/// 交互（PRD §4.1）：点「播放全部」跳转播放页；点某一集只显示播放条并开始
/// 播放，留在本页继续挑选。底部挂 [MiniPlayerSlot]（点播放条可进播放页）。
///
/// 数据来源（按优先级）：
/// 1. 本地 `album` / `chapter` 表（播放过/发现页卡片落库即有缓存，秒开）；
/// 2. [DiscoverSource.upNameOf] 补齐合集缺失的 UP 名（card 接口，KV 缓存）；
/// 3. [AlbumCatalog] 现取（B 站多 P 用 `view.pages`、合集用 archives 列表；
///    播客走 iTunes lookup 取单集）。
///
/// 播客（[ContentSource.apple]）的形态差异：单集默认倒序、显示更新频率与
/// 「更新 N 集」提示、不提供整本缓存（v1 播客不做离线）。
class AlbumDetailPage extends StatefulWidget {
  const AlbumDetailPage({super.key, required this.albumId});

  final String albumId;

  @override
  State<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

class _AlbumDetailPageState extends State<AlbumDetailPage> {
  Album? _album;
  List<Chapter> _chapters = const [];
  List<PlayHistory> _history = const [];
  bool _loading = true;
  bool _introExpanded = false;
  bool _descending = false;
  String? _error;

  /// 播客：本次进页测得的新集数（用上次水位算，展示后把水位推到当下）。
  int _newEpisodes = 0;

  /// 章节展示/播放顺序：倒序时整体反转（影响目录显示与播放队列）。
  List<Chapter> get _orderedChapters =>
      _descending ? _chapters.reversed.toList() : _chapters;

  @override
  void initState() {
    super.initState();
    _load();
  }

  SourceType get _sourceType =>
      widget.albumId.startsWith('series:') ||
              widget.albumId.startsWith('season:')
          ? SourceType.series
          : SourceType.multiPart;

  /// 来源判定：本地已有记录看 [Album.source]，否则看 id 前缀。
  ContentSource _sourceOf(Album? album) =>
      album?.source ?? ContentSourceX.fromAlbumId(widget.albumId);

  Future<void> _load() async {
    final services = context.read<AppServices>();

    // 1) 本地缓存优先（发现页卡片已入库 / 播放过）
    var album = services.daos.albums.get(widget.albumId);
    var chapters = services.daos.chapters.byAlbum(widget.albumId);
    final source = _sourceOf(album);
    final isPodcast = source == ContentSource.apple;

    // 播客每次都刷新：单集是持续更新的，缓存只作弱网兜底，
    // 否则「新集」永远发现不了。
    if (album == null || chapters.isEmpty || isPodcast) {
      // 2) 现取
      try {
        final bundle = await services.catalog.load(
          id: widget.albumId,
          sourceType: _sourceType,
          source: source,
          categoryId: album?.categoryId ?? '',
          upMid: album?.upMid ?? 0,
          cached: album,
        );
        album = bundle.album;
        chapters = bundle.chapters;
        await services.daos.albums.upsert(bundle.album);
        await services.daos.chapters.upsertAll(bundle.chapters);
      } catch (e) {
        // 播客有旧缓存就先用着（列表照常可播已缓存的集），不整页报错
        if (isPodcast && album != null && chapters.isNotEmpty) {
          // 弱网兜底：保留缓存内容，用户仍可播放已解析过的单集
        } else {
          if (!mounted) return;
          setState(() {
            _error = '$e';
            _loading = false;
          });
          return;
        }
      }
    }

    // 3) 合集接口的 meta 没有 UP 名：card 接口补齐（KV 缓存，失败静默）
    if (album.upName.isEmpty && album.upMid > 0) {
      final name = await services.discover.upNameOf(album.upMid);
      if (name.isNotEmpty) {
        album = album.copyWith(upName: name);
        await services.daos.albums.upsert(album);
      }
    }

    if (!mounted) return;
    var newEpisodes = 0;
    if (isPodcast) {
      // 新集 = 发布时间晚于「上次进详情页」的水位；算完立刻推水位，
      // 所以书架上的数字角标只在「进页之前」出现。
      final podcasts = services.podcasts;
      newEpisodes = PodcastSource.newEpisodeCount(
        chapters,
        podcasts.lastCheckedAt(widget.albumId),
      );
      await podcasts.markChecked(widget.albumId);
    }

    if (!mounted) return;
    setState(() {
      _album = album;
      _chapters = chapters;
      _history = services.daos.playHistory.forAlbum(widget.albumId);
      _newEpisodes = newEpisodes;
      // 播客默认倒序：最新一集在最上面，符合播客的收听习惯
      if (isPodcast) _descending = true;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);

    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('专辑详情')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final album = _album;
    if (album == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('专辑详情')),
        body: EmptyState(
          icon: Icons.error_outline_rounded,
          title: '专辑加载失败',
          message: _error ?? '没有找到这张专辑',
          actionLabel: '重试',
          onAction: () => setState(() {
            _loading = true;
            _error = null;
            _load();
          }),
        ),
      );
    }

    return _detailView(context, tokens, album);
  }

  Widget _detailView(
    BuildContext context,
    AppTokens tokens,
    Album album,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final player = context.read<PlayerService>();
    // watch：收藏状态变化实时反映（加入/取消书架）
    final shelf = context.watch<ShelfController>();
    final isPodcast = album.source == ContentSource.apple;
    final frequency = isPodcast ? _updateFrequency() : null;
    // 宽屏封面放大，别让大屏上只有一张邮票大小的图。
    final wide = MediaQuery.sizeOf(context).width >= kWideBreakpoint;
    final coverWidth = wide ? 168.0 : 110.0;
    final coverHeight = wide ? 224.0 : 146.0;

    // 进度标记：chapterId → 历史；「在听」= 最近收听的章节
    final byChapter = {for (final h in _history) h.chapterId: h};
    final last = context.read<AppServices>().progress.lastOfAlbum(album.id);
    final playingChapterId = last?.chapterId ?? '';
    final totalSec = _chapters.fold<int>(0, (s, c) => s + c.durationSec);

    return Scaffold(
      appBar: AppBar(title: Text(album.title, maxLines: 1)),
      // 与首页（含底部导航栏）对齐：播放条距屏幕底部高度一致；
      // 本地书朗读时改为显示朗读控制条（两者互斥）。
      bottomNavigationBar: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TtsMiniPlayerSlot(alignToHomeBar: true),
          MiniPlayerSlot(alignToHomeBar: true),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              // 四周留白统一：左右 spaceMd，与章节列表行对齐
              padding: EdgeInsets.fromLTRB(
                tokens.spaceMd,
                tokens.spaceMd,
                tokens.spaceMd,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                        child: SizedBox(
                          width: coverWidth,
                          height: coverHeight,
                          child: CoverImage(
                            url: album.coverUrl,
                            title: album.title,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.spaceMd),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(album.title,
                                style: tokens.titleStyle,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis),
                            SizedBox(height: tokens.spaceSm),
                            // UP 主名可点击 → 主播主页（M11）：仅当持有 mid 时
                            // 才可点，避免合集 meta 缺 mid 时跳到空页。
                            // 播客没有 B 站主页，只展示主播名。
                            InkWell(
                              onTap: !isPodcast && album.upMid > 0
                                  ? () => context.push('/up/${album.upMid}')
                                  : null,
                              borderRadius:
                                  BorderRadius.circular(tokens.radiusSm),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      album.upName.isEmpty
                                          ? (isPodcast ? '主播未知' : 'UP 主未知')
                                          : (isPodcast
                                              ? '主播 · ${album.upName}'
                                              : album.upName),
                                      style: tokens.bodyStyle.copyWith(
                                        color: !isPodcast && album.upMid > 0
                                            ? scheme.primary
                                            : null,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (!isPodcast && album.upMid > 0) ...[
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: scheme.primary,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            SizedBox(height: tokens.spaceSm),
                            Text(
                              [
                                if (_chapters.isNotEmpty)
                                  isPodcast
                                      ? '共 ${_chapters.length} 集'
                                      : '${_chapters.length} 章',
                                if (totalSec > 0) '总时长 ${_fmtTotal(totalSec)}',
                                if (!isPodcast && album.playCount > 0)
                                  '播放 ${_fmtPlay(album.playCount)}',
                                ?frequency,
                              ].join(' · '),
                              style: tokens.captionStyle,
                            ),
                            if (isPodcast && _chapters.length >= 200) ...[
                              SizedBox(height: 4),
                              Text(
                                '仅展示最近 200 集（苹果接口上限），更早的单集暂不可播',
                                style: tokens.captionStyle.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (isPodcast && _newEpisodes > 0) ...[
                              SizedBox(height: tokens.spaceSm),
                              InfoChip(
                                '更新 $_newEpisodes 集',
                                tone: StageTone.accent,
                              ),
                            ],
                            if (last != null) ...[
                              SizedBox(height: tokens.spaceSm),
                              InfoChip(
                                '上次听到：${last.chapterTitle} '
                                '${fmtClock(Duration(seconds: last.positionSec))}',
                                tone: StageTone.accent,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (album.intro.isNotEmpty) ...[
                    SizedBox(height: tokens.spaceMd),
                    // 简介文本与「展开/收起简介」同属一个点击区域：
                    // 用户往往直接点这行文案，文案必须一起响应（此前只有正文可点）
                    InkWell(
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      onTap: () =>
                          setState(() => _introExpanded = !_introExpanded),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            album.intro,
                            maxLines: _introExpanded ? null : 3,
                            overflow:
                                _introExpanded ? null : TextOverflow.ellipsis,
                            style: tokens.captionStyle,
                          ),
                          SizedBox(height: tokens.spaceSm),
                          Center(
                            child: Text(
                              _introExpanded ? '收起简介' : '展开简介',
                              style: tokens.captionStyle.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  SizedBox(height: tokens.spaceMd),
// 操作区：**一个**主行动 + 至多两个圆形图标副行动。
                  //
                  // 原先「播放全部」通栏 + 收藏/整本缓存两个等宽通栏，三个
                  // 48 高大按钮并排互相抢戏，也把首屏内容压下去。现在主行动
                  // 吃满剩余宽度（播放是本页唯一必须显眼的事），收藏/缓存
                  // 收成 52×52 圆形图标按钮，层级一眼可辨，更像成品。
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: FilledButton.icon(
                            // 「播放全部」：立即进入播放页，装载/取址/开播与
                            // 页面转场并行进行（playAlbum 入口同步置 loading，
                            // 播放页第一帧即呈现装载态，不会闪过空态）。
                            // 播放逻辑不变：清空当前列表、导入本专辑并从第一集
                            // 开播（fromStart，不走断点续播），失败由播放页兜底。
                            onPressed: _orderedChapters.isEmpty
                                ? null
                                : () {
                                    context.push('/player');
                                    unawaited(player.playAlbum(album,
                                        chapters: _orderedChapters,
                                        fromStart: true));
                                  },
                            icon: const Icon(Icons.play_arrow_rounded, size: 20),
                            label: const Text('播放全部'),
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.spaceSm),
                      _RoundAction(
                        icon: shelf.has(album.id)
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        tooltip: shelf.has(album.id) ? '已收藏' : '收藏',
                        active: shelf.has(album.id),
                        onTap: () async {
                          final wasIn = shelf.has(album.id);
                          await shelf.toggle(album.id);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(SnackBar(
                              content: Text(wasIn
                                  ? '已移出书架：${album.title}'
                                  : '已加入书架：${album.title}'),
                              margin:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 96),
                            ));
                        },
                      ),
                      // v1 播客不做离线缓存：连图标都不出现
                      if (!isPodcast) ...[
                        SizedBox(width: tokens.spaceSm),
                        _RoundAction(
                          icon: Icons.download_for_offline_outlined,
                          tooltip: '缓存整本',
                          onTap: _chapters.isEmpty
                              ? null
                              : () async {
                                  // M8 离线缓存：整本入队（进度见 我的 → 离线缓存）
                                  final ok = await context
                                      .read<OfflineCacheService>()
                                      .cacheAlbum(album, _chapters);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context)
                                    ..hideCurrentSnackBar()
                                    ..showSnackBar(SnackBar(
                                      content: Text(ok
                                          ? '已加入缓存队列：${album.title}（${_chapters.length} 章）'
                                          : OfflineCacheService
                                              .wifiOnlyBlockedMessage),
                                      margin: const EdgeInsets.fromLTRB(
                                          16, 0, 16, 96),
                                    ));
                                },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            // 与页内其他区块同一条 16px 左右基准线，标题行不贴边
            child: SectionTitle(
              album.source == ContentSource.apple ? '单集列表' : '章节目录',
              padding: EdgeInsets.fromLTRB(
                tokens.spaceMd,
                tokens.spaceMd,
                tokens.spaceMd,
                tokens.spaceSm,
              ),
              trailing: InkWell(
                onTap: () => setState(() => _descending = !_descending),
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _descending
                          ? Icons.arrow_downward_rounded
                          : Icons.arrow_upward_rounded,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _descending ? '倒序' : '正序',
                      style: tokens.captionStyle.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 长列表懒加载：SliverList 按需构建（合集动辄 60+ 章不卡顿）
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => _chapterTile(
                context,
                tokens,
                album,
                i,
                byChapter[_orderedChapters[i].id],
                playingChapterId,
              ),
              childCount: _orderedChapters.length,
            ),
          ),
          // 列表尾部留白：与四周 spaceMd 边距一致
          SliverToBoxAdapter(child: SizedBox(height: tokens.spaceMd)),
        ],
      ),
    );
  }

  Widget _chapterTile(
    BuildContext context,
    AppTokens tokens,
    Album album,
    int i,
    PlayHistory? history,
    String playingChapterId,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final chapter = _orderedChapters[i];
    final playing = chapter.id == playingChapterId;
    final percent = history?.percent ?? 0;
    final done = percent >= 90;

    final (mark, markColor) = switch ((done, percent)) {
      (true, _) => ('✓ 已听完', scheme.secondary),
      (false, > 0) => ('在听 $percent%', scheme.primary),
      _ => ('未听', scheme.onSurfaceVariant),
    };
    // 播客更关心「哪天发的」，比「未听」更有信息量
    final date = chapter.releaseAt > 0 ? _fmtDate(chapter.releaseAt) : '';

    final (mark_, markColor_) = switch ((date.isNotEmpty, mark)) {
      (true, '未听') => (date, markColor),
      (true, _) => ('$mark · $date', markColor),
      _ => (mark, markColor),
    };

    return Column(
      children: [
        if (i > 0)
          Divider(
            indent: tokens.spaceMd,
            endIndent: tokens.spaceMd,
            color: tokens.hairlineColor,
          ),
        ListTile(
          dense: true,
          // 与页内其他区块同一条 spaceMd 左右基准线
          contentPadding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
          leading: Text(
            // 章节号取原始序号：倒序时显示 72,71,... 而非重新编号
            (chapter.index + 1).toString().padLeft(2, '0'),
            style: tokens.numStyle.copyWith(
              color: playing || done ? scheme.primary : null,
            ),
          ),
          title: Text(
            chapter.title,
            style: tokens.bodyStyle.copyWith(
              fontWeight: playing ? FontWeight.w700 : null,
              color: playing ? scheme.primary : null,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            mark_,
            style: tokens.captionStyle.copyWith(color: markColor_),
          ),
          trailing: Text(
            _fmtDur(chapter.durationSec),
            style: tokens.captionStyle,
          ),
          onTap: () {
            // 点某一集：就地开始播放并显示播放条，留在详情页继续浏览，
            // 不跳转播放页（跳播放页是「播放按钮」的语义）；
            // 按当前排序（正/倒序）作为播放队列起点。
            final player = context.read<PlayerService>();
            player.playAlbum(album,
                chapters: _orderedChapters, startIndex: i);
          },
        ),
      ],
    );
  }

  static String _fmtDur(int sec) {
    if (sec <= 0) return '--:--';
    return fmtClock(Duration(seconds: sec));
  }

  /// 更新频率：按最近单集间隔的中位数粗判（播客最常见的四种节奏）。
  ///
  /// 只在拿到 ≥3 集时判断；不足 3 集返回 null（不展示）。
  String? _updateFrequency() {
    final times = [
      for (final c in _chapters)
        if (c.releaseAt > 0) c.releaseAt,
    ]..sort();
    if (times.length < 3) return null;
    final gaps = <int>[
      for (var i = 1; i < times.length; i++) times[i] - times[i - 1],
    ]..sort();
    final days = gaps[gaps.length ~/ 2] / Duration.millisecondsPerDay;
    if (days <= 1.5) return '每日更新';
    if (days <= 4) return '每周多更';
    if (days <= 10) return '每周更新';
    if (days <= 20) return '隔周更新';
    if (days <= 45) return '每月更新';
    return '不定期更新';
  }

  /// `2026-12-10`
  static String _fmtDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  static String _fmtTotal(int sec) {
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    if (h <= 0) return '$m 分钟';
    return m <= 0 ? '$h 小时' : '$h 小时 $m 分';
  }

  static String _fmtPlay(int play) {
    if (play >= 10000) return '${(play / 10000).toStringAsFixed(1)} 万';
    return '$play';
  }
}

/// 副行动按钮：52×52 圆角方形（16 圆角）、图标 + tooltip，激活态用主色浅底。
///
/// 详情页只有「播放」值得做成通栏主按钮；收藏/整本缓存属于低频次动作，
/// 收成图标按钮既省首屏空间，也让页面的行动层级更清楚。
/// 形状用圆角方形而非正圆——雾面极简皮肤里所有控件共用同一套圆角语言。
class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(
        color: active
            ? scheme.primary.withValues(alpha: 0.32)
            : tokens.hairlineColor,
      ),
    );
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? scheme.primary.withValues(alpha: 0.14)
            : scheme.surfaceContainer,
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: onTap,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Icon(
              icon,
              size: 21,
              color: active
                  ? scheme.primary
                  : (enabled
                      ? scheme.onSurfaceVariant
                      : scheme.onSurfaceVariant.withValues(alpha: 0.4)),
            ),
          ),
        ),
      ),
    );
  }
}
