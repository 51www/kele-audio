import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/key_value_store.dart';
import '../api/podcast_source.dart';
import '../data/daos.dart';
import '../domain/album.dart';
import '../domain/records.dart';

/// 书架「最近更新」的一条：某档订阅节目的一集新内容。
class PodcastUpdateEntry {
  const PodcastUpdateEntry({required this.album, required this.episode});

  final Album album;
  final PodcastEpisodeInfo episode;

  DateTime get at => DateTime.fromMillisecondsSinceEpoch(episode.releaseAt);

  String get albumId => album.id;
}

/// 书架的播客更新流（B 方案：书架顶部「最近更新」聚合区）。
///
/// 为什么要独立一层，而不是继续读 `chapter` 表：
/// - 章节表是「进过节目页」才有的全量快照，书架刷新它要拉 200 集（1~3s），
///   而且会按「最新在前」重算 index；
/// - 书架只需要「有没有新集 / 最新一集是什么」，用 [PodcastSource
///   .fetchLatestEpisodes] 的小请求（默认 5 条）就能回答；
/// - 结果存在 KV（`podcast_latest:{albumId}`），冷启动零网络也有内容可看。
///
/// 口径：
/// - **清单（「最近更新」）** 只认两个动作：「听过」和「手动点掉」。
///   起点固定为收藏时间（收藏之前的历史集不算新），不读节目页的已读水位——
///   进节目页随便翻不会把待听清空；
/// - **封面角标** 仍按已读水位（`podcast_checked_at`）算：进节目页看一眼
///   就清零，这是角标「我看过了」的语义，和清单互不干扰；
/// - **节流** = 每档节目 6 小时问一次苹果，每轮最多 8 档（按最久没查的优先），
///   串行 + 250ms 间隔，避免苹果侧限流；失败保留上次快照，不清空。
class ShelfPodcastUpdates extends ChangeNotifier {
  ShelfPodcastUpdates({
    required this.daos,
    required this.podcasts,
    required this.kv,
  });

  final Daos daos;
  final PodcastSource podcasts;
  final KeyValueStore kv;

  /// 同一档节目两次更新检查的最小间隔。
  static const Duration syncTtl = Duration(hours: 6);

  /// 一轮同步最多查多少档节目（书架订阅可能很多，分轮慢慢补齐）。
  static const int maxShowsPerRound = 8;

  /// 每档节目保留/展示的最新集数。
  static const int latestPerShow = 5;

  /// 每档节目记住多少条「已点掉」，防止 KV 无限增长。
  static const int seenCap = 100;

  static String _key(String albumId) => 'podcast_latest:$albumId';

  static String _seenKey(String albumId) => 'podcast_seen_ep:$albumId';

  final Map<String, List<PodcastEpisodeInfo>> _latest = {};

  /// 在「最近更新」里点过的单集 id：只影响这一条清单。
  final Map<String, Set<String>> _seen = {};

  bool _hydrated = false;
  bool _syncing = false;

  /// 是否正在跑更新检查（书架顶部转圈用）。
  bool get syncing => _syncing;

  /// 某档节目最近一次拿到的最新集快照（可能为空）。
  List<PodcastEpisodeInfo> latestOf(String albumId) {
    _hydrate();
    return _latest[albumId] ?? const [];
  }

  /// KV 快照装载（幂等；只在第一次访问时扫一遍书架里的播客）。
  void _hydrate() {
    if (_hydrated) return;
    _hydrated = true;
    for (final item in daos.shelf.list()) {
      final raw = kv.getString(_key(item.albumId));
      if (raw != null && raw.isNotEmpty) {
        final items = _decode(raw);
        if (items.isNotEmpty) _latest[item.albumId] = items;
      }
      final seenRaw = kv.getString(_seenKey(item.albumId));
      if (seenRaw != null && seenRaw.isNotEmpty) {
        final ids = _decodeIds(seenRaw);
        if (ids.isNotEmpty) _seen[item.albumId] = ids;
      }
    }
  }

  Set<String> _decodeIds(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const {};
      return {for (final e in decoded) '$e'};
    } catch (e) {
      debugPrint('[shelf-updates] 已点掉记录解析失败：$e');
      return const {};
    }
  }

  List<PodcastEpisodeInfo> _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final e in decoded)
          if (e is Map)
            PodcastEpisodeInfo.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (e) {
      debugPrint('[shelf-updates] 快照解析失败：$e');
      return const [];
    }
  }

  /// 书架上所有的播客节目。
  List<Album> _shows() {
    final out = <Album>[];
    for (final item in daos.shelf.list()) {
      final album = daos.albums.get(item.albumId);
      if (album == null || album.source != ContentSource.apple) continue;
      out.add(album);
    }
    return out;
  }

  /// 跑一轮更新检查。
  ///
  /// [force] 忽略 6 小时节流（下拉刷新 / 手动点刷新时用）。
  /// 反复调用是安全的：已有一轮在跑时直接返回。
  Future<void> sync({bool force = false}) async {
    if (_syncing) return;
    _hydrate();
    final shows = _shows();
    if (shows.isEmpty) return;

    _syncing = true;
    notifyListeners();
    try {
      // 最久没查过的先查：订阅多的时候两轮之间也能公平轮转。
      shows.sort(
        (a, b) => podcasts.lastSyncedAt(a.id).compareTo(
              podcasts.lastSyncedAt(b.id),
            ),
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      var checked = 0;
      for (final show in shows) {
        if (checked >= maxShowsPerRound) break;
        if (!force &&
            now - podcasts.lastSyncedAt(show.id) < syncTtl.inMilliseconds) {
          continue;
        }
        checked++;
        try {
          final items = await podcasts.fetchLatestEpisodes(
            show,
            limit: latestPerShow,
          );
          if (items.isNotEmpty) {
            _latest[show.id] = items;
            await kv.setString(
              _key(show.id),
              jsonEncode([for (final e in items) e.toJson()]),
            );
            await podcasts.markSynced(show.id);
          }
        } catch (e) {
          // 单档失败不影响其他节目；保留旧快照，下一轮再试。
          debugPrint('[shelf-updates] ${show.id} 同步失败：$e');
        }
        notifyListeners();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// 聚合「没听过的新集」，按发布时间倒序，最多 [limit] 条。
  ///
  /// 起点是收藏时间而不是已读水位：这条清单只由「听过 / 手动点掉」两个动作
  /// 收缩，进节目页浏览不再把整档从清单里抹掉。
  List<PodcastUpdateEntry> entries({int limit = 30}) {
    _hydrate();
    final out = <PodcastUpdateEntry>[];
    for (final item in daos.shelf.list()) {
      final album = daos.albums.get(item.albumId);
      if (album == null || album.source != ContentSource.apple) continue;
      final latest = _latest[album.id];
      if (latest == null || latest.isEmpty) continue;
      final since = item.createdAt;
      for (final ep in latest) {
        if (ep.releaseAt <= since) continue;
        // 播过的不再算「没听过」。
        if (daos.playHistory.forChapter(album.id, ep.episodeId) != null) {
          continue;
        }
        // 在清单里点过的，下一条进来就撤掉（只影响清单，不动水位）。
        if (_seen[album.id]?.contains(ep.episodeId) ?? false) continue;
        out.add(PodcastUpdateEntry(album: album, episode: ep));
      }
    }
    out.sort((a, b) => b.episode.releaseAt.compareTo(a.episode.releaseAt));
    return out.take(limit).toList();
  }

  /// 某档节目的新集数（书架封面角标）。
  ///
  /// 角标与清单不同口径：它回答「我上次看节目页之后又更新了几集」，
  /// 所以跟已读水位走，进节目页即清零；清单回答「我还有哪些没听」。
  int newCount(String albumId) {
    _hydrate();
    final latest = _latest[albumId];
    if (latest == null || latest.isEmpty) return 0;
    ShelfItem? item;
    for (final s in daos.shelf.list()) {
      if (s.albumId == albumId) {
        item = s;
        break;
      }
    }
    if (item == null) return 0;
    final since = _badgeSince(item);
    var n = 0;
    for (final ep in latest) {
      if (ep.releaseAt <= since) continue;
      if (daos.playHistory.forChapter(albumId, ep.episodeId) != null) continue;
      n++;
    }
    return n;
  }

  /// 角标的判定起点：已读水位；从未看过时退化为「收藏时间」，
  /// 避免刚收藏就把整档历史都标成新集。
  int _badgeSince(ShelfItem item) {
    final checked = podcasts.lastCheckedAt(item.albumId);
    return checked > 0 ? checked : item.createdAt;
  }

  /// 把这一集从清单里划掉（点过就消失）。
  ///
  /// 只记这一集的 id，不动已读水位：水位是「角标什么时候清零」的凭据，
  /// 归节目页管，两者混用会让刷新把新集角标刷没。
  Future<void> markSeen(PodcastUpdateEntry entry) async {
    final set = _seen.putIfAbsent(entry.albumId, () => <String>{});
    set.add(entry.episode.episodeId);
    var stored = set;
    if (stored.length > seenCap) {
      // 按插入顺序裁掉最早的，只留最近 [seenCap] 条。
      final keep = stored.toList(growable: false);
      stored = keep.sublist(keep.length - seenCap).toSet();
      _seen[entry.albumId] = stored;
    }
    await kv.setString(_seenKey(entry.albumId), jsonEncode(stored.toList()));
    notifyListeners();
  }

  /// 从书架移走某档节目后清掉它的快照（避免 KV 越攒越多）。
  Future<void> forget(String albumId) async {
    _latest.remove(albumId);
    _seen.remove(albumId);
    await kv.remove(_key(albumId));
    await kv.remove(_seenKey(albumId));
    notifyListeners();
  }
}
