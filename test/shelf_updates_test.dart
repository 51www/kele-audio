import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/api/key_value_store.dart';
import 'package:kele_audio/core/api/podcast_source.dart';
import 'package:kele_audio/core/data/daos.dart';
import 'package:kele_audio/core/data/local_database.dart';
import 'package:kele_audio/core/domain/album.dart';
import 'package:kele_audio/core/domain/records.dart';
import 'package:kele_audio/core/services/podcast_updates.dart';
import 'package:kele_audio/features/shelf/shelf_updates.dart';

/// 书架「最近更新」（B 方案）的单测：
/// 1. 清单起点 = 收藏时间；只由「听过 / 手动点掉」收缩，与节目页浏览无关；
/// 2. 在清单里点掉某一集后它消失，但不动已读水位（封面角标照常）；
/// 3. 本机播过的集不再算「没听过的新集」；
/// 4. 封面角标仍按水位：进节目页即清零。
void main() {
  late LocalDatabase db;
  late Daos daos;
  late MemoryKeyValueStore kv;
  late PodcastSource podcasts;
  late ShelfPodcastUpdates updates;

  const albumId = 'apple:show:1';
  const collectedAt = 1000;

  setUp(() async {
    kv = MemoryKeyValueStore();
    db = LocalDatabase(MemoryKeyValueStore());
    daos = Daos(db);
    podcasts = PodcastSource(kv: kv);
    updates = ShelfPodcastUpdates(daos: daos, podcasts: podcasts, kv: kv);
    await db.ensureCreated();
  });

  Future<void> seed({List<int> releaseAts = const [500, 2000, 3000]}) async {
    await daos.albums.upsert(
      const Album(
        id: albumId,
        sourceType: SourceType.multiPart,
        title: '声动早咖啡',
        coverUrl: '',
        upName: '声动活泼',
        chapterCount: 3,
        categoryId: 'pod_hot',
        source: ContentSource.apple,
        region: 'cn',
      ),
    );
    await daos.shelf.upsertItem(
      ShelfItem(albumId: albumId, createdAt: collectedAt),
    );
    // 快照就是书架同步拿到的「最新几集」，直接写 KV 模拟一轮检查结果。
    final snapshot = [
      for (final at in releaseAts)
        PodcastEpisodeInfo(
          albumId: albumId,
          episodeId: '$albumId:$at',
          trackId: at,
          title: '第 $at 期',
          releaseAt: at,
          durationSec: 600,
        ).toJson(),
    ];
    await kv.setString('podcast_latest:$albumId', jsonEncode(snapshot));
  }

  test('从未看过：水位退化到收藏时间，只有收藏之后发的才算新集', () async {
    await seed();
    final entries = updates.entries();
    expect(entries.length, 2);
    expect(entries.map((e) => e.episode.releaseAt), [3000, 2000]);
    expect(updates.newCount(albumId), 2);
  });

  test('点过最新一集：从清单里消失，但水位不动（角标仍按水位算）', () async {
    await seed();
    await updates.markSeen(updates.entries().first);
    final left = updates.entries();
    expect(left.length, 1);
    expect(left.single.episode.releaseAt, 2000);
    expect(podcasts.lastCheckedAt(albumId), 0);
    expect(updates.newCount(albumId), 2);
  });

  test('点过中间一集：只撤掉这一集，更晚的仍留在清单里', () async {
    await seed();
    final middle = updates.entries().firstWhere((e) => e.episode.releaseAt == 2000);
    await updates.markSeen(middle);
    final left = updates.entries();
    expect(left.length, 1);
    expect(left.single.episode.releaseAt, 3000);
  });

  test('进节目页（水位推到现在）：只清角标，清单照旧留着', () async {
    await seed();
    await podcasts.markChecked(albumId);
    // 清单只认「听过 / 手动点掉」，浏览节目页不该把待听抹掉。
    expect(updates.entries().length, 2);
    expect(updates.newCount(albumId), 0);
  });

  test('本机播过的集不算新集（点开即消失，不等水位）', () async {
    await seed();
    await daos.playHistory.put(
      const PlayHistory(
        albumId: albumId,
        chapterId: '$albumId:3000',
        positionSec: 10,
        durationSec: 600,
        playedAt: 5000,
      ),
    );
    final entries = updates.entries();
    expect(entries.length, 1);
    expect(entries.single.episode.releaseAt, 2000);
  });

  test('非播客条目（B 站听书）不进入更新流', () async {
    await daos.albums.upsert(
      const Album(
        id: 'BV1xx',
        sourceType: SourceType.multiPart,
        title: '有声书',
        coverUrl: '',
        upName: 'UP',
        chapterCount: 1,
        categoryId: 'rec',
      ),
    );
    await daos.shelf.upsertItem(
      const ShelfItem(albumId: 'BV1xx', createdAt: collectedAt),
    );
    expect(updates.entries(), isEmpty);
  });

  group('相对时间文案', () {
    test('分钟 / 小时 / 昨天 / 天 / 日期', () {
      final now = DateTime.now();
      expect(relativeTimeLabel(now.subtract(const Duration(seconds: 20))), '刚刚');
      expect(relativeTimeLabel(now.subtract(const Duration(minutes: 5))), '5 分钟前');
      expect(relativeTimeLabel(now.subtract(const Duration(hours: 3))), '3 小时前');
      expect(
        relativeTimeLabel(now.subtract(const Duration(days: 1))),
        anyOf('昨天', '1 天前'),
      );
      expect(relativeTimeLabel(now.subtract(const Duration(days: 3))), '3 天前');
      expect(
        relativeTimeLabel(now.subtract(const Duration(days: 40))),
        matches(RegExp(r'^\d{2}-\d{2}$')),
      );
    });
  });
}
