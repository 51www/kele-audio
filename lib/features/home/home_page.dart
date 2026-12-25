import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/di.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/recent_records.dart';
import '../../core/data/daos.dart';
import '../../core/domain/album.dart';
import '../../core/domain/reader_book.dart';
import '../../core/services/listen_stats.dart';
import '../../core/services/player/player_service.dart';
import '../../core/services/podcast_updates.dart';
import '../../core/services/reader/book_store.dart';
import '../../core/services/reader/reader_progress_store.dart';
import '../../core/services/recent_records.dart';
import '../../core/services/shelf_controller.dart';
import '../discover/album_card.dart';
import '../shelf/shelf_updates.dart' show relativeTimeLabel;

/// Tab 1 首页（方案 2 · 场景化收听台）。
///
/// 只回答「现在听什么」，不把全部收藏铺在首页：
/// 1. 继续收听：最近一条未听完的有声书 / 播客 / 本地书；
/// 2. 订阅更新：播客订阅的新集（最多 2 条），点一行直接播最新一集；
/// 3. 收藏待听：最近的有声书收藏（最多 2 张），完整列表进「全部收藏」；
/// 4. 本地书：最近在读 1 本，完整列表进「全部收藏 · 本地书」。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  late final ShelfPodcastUpdates _updates;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updates = ShelfPodcastUpdates(
      daos: context.read<Daos>(),
      podcasts: context.read<AppServices>().podcasts,
      kv: context.read<AppServices>().kv,
    )..addListener(_onUpdatesChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncUpdates());
  }

  void _onUpdatesChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _syncUpdates({bool force = false}) async {
    await _updates.sync(force: force);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_syncUpdates());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates
      ..removeListener(_onUpdatesChanged)
      ..dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _playUpdate(PodcastUpdateEntry entry) async {
    final daos = context.read<Daos>();
    final player = context.read<PlayerService>();
    final chapter = Chapter(
      id: entry.episode.episodeId,
      albumId: entry.album.id,
      index: daos.chapters.countFor(entry.album.id),
      title: entry.episode.title,
      durationSec: entry.episode.durationSec,
      cid: entry.episode.trackId,
      releaseAt: entry.episode.releaseAt,
    );
    context.push('/player');
    final ok = await player.playAlbum(
      entry.album,
      chapters: [chapter],
      startIndex: 0,
    );
    if (ok) await _updates.markSeen(entry);
  }

  Future<void> _playAlbum(Album album) async {
    final player = context.read<PlayerService>();
    final ok = await player.playAlbum(album);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('暂时无法播放，稍后再试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final daos = context.read<Daos>();
    final services = context.read<AppServices>();
    final shelf = context.watch<ShelfController>();
    final bookStore = context.watch<ReaderBookStore>();

    final stats = ListenStats.fromEntries(daos.playLogs.all());
    final continueRecord = RecentRecordsService(
      books: bookStore,
      progress: context.read<ReaderProgressStore>(),
      daos: daos,
      kv: services.kv,
    ).latestUnfinished();

    final updates = _updates.entries();
    final shownUpdates = updates.take(2).toList(growable: false);

    final views = shelf.buildViews();
    final audiobooks = [
      for (final v in views)
        if (v.album != null && v.album!.source != ContentSource.apple) v,
    ]..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
    final shownAlbums = audiobooks.take(2).toList(growable: false);

    final localBooks = bookStore.sorted(ReaderSortMode.recent);
    final latestBook = localBooks.isEmpty ? null : localBooks.first;

    final hasPodcastSubs = views.any(
      (v) => v.album?.source == ContentSource.apple,
    );
    final nothingToShow =
        continueRecord == null &&
        shownUpdates.isEmpty &&
        shownAlbums.isEmpty &&
        latestBook == null;

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: () => _syncUpdates(force: true),
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(bottom: tokens.spaceLg),
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spaceMd,
                tokens.spaceMd,
                tokens.spaceMd,
                tokens.spaceXs,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_greeting(), style: tokens.displayStyle),
                        const SizedBox(height: 4),
                        Text(
                          stats.todaySec > 0
                              ? '今天已听 ${ListenStats.formatDuration(stats.todaySec)} · 继续上次的进度'
                              : '收藏、订阅与本地书，打开就能听',
                          style: tokens.captionStyle,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  _RoundIconButton(
                    icon: Icons.search_rounded,
                    tooltip: '搜索',
                    onTap: () => context.push('/search'),
                  ),
                ],
              ),
            ),

            if (nothingToShow)
              Padding(
                padding: EdgeInsets.all(tokens.spaceMd),
                child: _surface(
                  context,
                  padding: EdgeInsets.symmetric(vertical: 28, horizontal: 20),
                  child: Column(
                    children: [
                      Icon(
                        Icons.headphones_rounded,
                        size: 36,
                        color: scheme.primary,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '还没有收藏或订阅内容',
                        style: tokens.titleStyle.copyWith(fontSize: 17),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '去发现页搜索有声书或播客，收藏后就会出现在这里。',
                        style: tokens.captionStyle,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: () => context.go('/discover'),
                        child: const Text('去发现页看看'),
                      ),
                    ],
                  ),
                ),
              ),

            if (continueRecord != null) ...[
              _sectionHeader(context, '继续收听'),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
                child: _ContinueCard(
                  record: continueRecord,
                  progress: _progressOf(continueRecord, daos, bookStore),
                ),
              ),
            ],

            if (shownUpdates.isNotEmpty || hasPodcastSubs) ...[
              _sectionHeader(
                context,
                '订阅更新',
                actionLabel: hasPodcastSubs ? '全部订阅 ›' : null,
                onAction: () => context.push('/home/collection?filter=podcast'),
              ),
              if (shownUpdates.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
                  child: _surface(
                    context,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.podcasts_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '订阅的播客有新一期时会出现在这里',
                            style: tokens.captionStyle,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
                  child: Column(
                    children: [
                      for (var i = 0; i < shownUpdates.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        _UpdateCard(
                          entry: shownUpdates[i],
                          onPlay: () => _playUpdate(shownUpdates[i]),
                        ),
                      ],
                    ],
                  ),
                ),
            ],

            if (shownAlbums.isNotEmpty) ...[
              _sectionHeader(
                context,
                '收藏待听',
                actionLabel: '全部收藏 ›',
                onAction: () => context.push('/home/collection'),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < shownAlbums.length; i++) ...[
                      if (i > 0) const SizedBox(width: 12),
                      Expanded(
                        child: _CollectionCard(
                          view: shownAlbums[i],
                          onOpen: () =>
                              context.push('/album/${shownAlbums[i].item.albumId}'),
                          onPlay: () => _playAlbum(shownAlbums[i].album!),
                        ),
                      ),
                    ],
                    if (shownAlbums.length == 1)
                      const Expanded(child: SizedBox()),
                  ],
                ),
              ),
            ],

            if (latestBook != null) ...[
              _sectionHeader(
                context,
                '本地书',
                actionLabel: localBooks.length > 1 ? '全部本地书 ›' : null,
                onAction: () => context.push('/home/collection?filter=books'),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
                child: _LocalBookStrip(
                  book: latestBook,
                  onTap: () => context.push('/reader/${latestBook.id}'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  double _progressOf(
    RecentRecord record,
    Daos daos,
    ReaderBookStore books,
  ) {
    if (record.kind == RecentRecordKind.reading) {
      final book = books.byId(record.id);
      return (book?.overallProgress ?? 0).clamp(0.0, 1.0);
    }
    final album = daos.albums.get(record.id);
    final total = daos.chapters.countFor(record.id) > 0
        ? daos.chapters.countFor(record.id)
        : (album?.chapterCount ?? 0);
    if (total <= 0 || record.chapterNumber <= 0) return 0;
    return (record.chapterNumber / total).clamp(0.0, 1.0);
  }

  Widget _sectionHeader(
    BuildContext context,
    String title, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spaceMd,
        tokens.spaceLg,
        tokens.spaceMd,
        tokens.spaceSm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              title,
              style: tokens.sectionStyle.copyWith(
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          if (actionLabel != null)
            InkWell(
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Text(
                  actionLabel,
                  style: tokens.captionStyle.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _greeting() {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 12) return '早上好';
    if (h < 18) return '下午好';
    return '晚上好';
  }
}

Widget _surface(
  BuildContext context, {
  required Widget child,
  EdgeInsetsGeometry padding = const EdgeInsets.all(14),
}) {
  final tokens = AppTokens.of(context);
  return Container(
    padding: padding,
    decoration: BoxDecoration(
      gradient: tokens.cardGradient,
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      border: Border.all(color: tokens.hairlineColor),
    ),
    child: child,
  );
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final button = Material(
      color: scheme.surfaceContainer,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, size: 20, color: scheme.onSurface),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.record, required this.progress});

  final RecentRecord record;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isReading = record.kind == RecentRecordKind.reading;
    final action = isReading ? '继续阅读' : '继续听';
    final meta = record.progressLabel.isEmpty
        ? (isReading ? '本地书' : '有声书')
        : '${record.kind.label} · ${record.progressLabel}';

    return _surface(
      context,
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RecentRecordCover(record: record, width: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      meta,
                      style: tokens.captionStyle.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      record.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.bodyStyle.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${record.atLabel} · ${record.chapterNumber > 0 ? '第 ${record.chapterNumber} ${isReading ? '章' : '集'}' : '上次进度'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.captionStyle.copyWith(fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(tokens.radiusPill),
                  child: LinearProgressIndicator(
                    value: progress <= 0 ? null : progress,
                    minHeight: 5,
                    backgroundColor: scheme.surfaceContainerHigh,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: () => openRecentRecord(context, record),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const StadiumBorder(),
                  textStyle: tokens.captionStyle.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimary,
                    fontSize: 12.5,
                  ),
                ),
                icon: Icon(
                  isReading ? Icons.menu_book_rounded : Icons.play_arrow_rounded,
                  size: 16,
                  color: scheme.onPrimary,
                ),
                label: Text(action),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UpdateCard extends StatelessWidget {
  const _UpdateCard({required this.entry, required this.onPlay});

  final PodcastUpdateEntry entry;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final title = entry.episode.title.isEmpty
        ? entry.album.title
        : entry.episode.title;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        onTap: onPlay,
        child: _surface(
          context,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: CoverImage(
                    url: entry.album.coverUrl,
                    title: entry.album.title,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            entry.album.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.bodyStyle.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5,
                              height: 1.25,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.16),
                            borderRadius:
                                BorderRadius.circular(tokens.radiusPill),
                          ),
                          child: Text(
                            '新一期',
                            style: tokens.captionStyle.copyWith(
                              color: scheme.primary,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.captionStyle.copyWith(fontSize: 11.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      relativeTimeLabel(entry.at),
                      style: tokens.captionStyle.copyWith(
                        fontSize: 10,
                        color: tokens.onHairline,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: scheme.primary,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onPlay,
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      Icons.play_arrow_rounded,
                      size: 18,
                      color: scheme.onPrimary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.view,
    required this.onOpen,
    required this.onPlay,
  });

  final ShelfView view;
  final VoidCallback onOpen;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final album = view.album!;
    final progress = view.finishedRatio > 0
        ? view.finishedRatio
        : (view.lastChapterPercent / 100).clamp(0.0, 1.0);
    final meta = view.totalChapters > 0
        ? '有声书 · ${view.totalChapters} 集'
        : '有声书';
    return InkWell(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      onTap: onOpen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: AspectRatio(
                  aspectRatio: 1.32,
                  child: CoverImage(url: album.coverUrl, title: album.title),
                ),
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: Material(
                  color: scheme.surface.withValues(alpha: 0.78),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onPlay,
                    child: SizedBox(
                      width: 30,
                      height: 30,
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 18,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            album.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.bodyStyle.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.captionStyle.copyWith(fontSize: 10.5),
          ),
          if (progress > 0) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusPill),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4,
                backgroundColor: scheme.surfaceContainerHigh,
                color: scheme.primary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LocalBookStrip extends StatelessWidget {
  const _LocalBookStrip({required this.book, required this.onTap});

  final ReaderBook book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        onTap: onTap,
        child: _surface(
          context,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: tokens.hairlineColor),
                ),
                child: Text(
                  book.source.label,
                  style: tokens.captionStyle.copyWith(
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.bodyStyle.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      book.lastReadAt == null
                          ? '未开始阅读 · ${book.chapterCount} 章'
                          : '${book.progressBrief} · 上次阅读 ${_dayLabel(book.lastReadAt!)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.captionStyle.copyWith(fontSize: 10.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: scheme.surfaceContainerHigh,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onTap,
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      Icons.menu_book_rounded,
                      size: 16,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _dayLabel(DateTime at) {
    final now = DateTime.now();
    final day = DateTime(at.year, at.month, at.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(day).inDays;
    if (diff <= 0) return '今天';
    if (diff == 1) return '昨天';
    return '${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
  }
}
