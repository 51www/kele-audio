import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/api/podcast_source.dart';
import 'package:kele_audio/core/domain/album.dart';

/// M11.2 播客接入的纯逻辑单测：
/// 1. 「新集数」水位口径（书架数字角标的唯一来源）；
/// 2. 新旧数据模型的 JSON 兼容（旧数据零迁移，播客字段可往返）。
void main() {
  group('新集数：发布时间晚于上次水位才计数', () {
    Chapter ep(int index, int releaseAt) => Chapter(
          id: 'apple:show:1:$index',
          albumId: 'apple:show:1',
          index: index,
          title: '第 $index 集',
          durationSec: 600,
          cid: 1000 + index,
          releaseAt: releaseAt,
        );

    final chapters = [ep(0, 1000), ep(1, 2000), ep(2, 3000)];

    test('从未进过详情页（水位 0）：全部不算新集', () {
      expect(PodcastSource.newEpisodeCount(chapters, 0), 0);
    });

    test('水位在中间：只算更新的那几集', () {
      expect(PodcastSource.newEpisodeCount(chapters, 1000), 2);
      expect(PodcastSource.newEpisodeCount(chapters, 2500), 1);
    });

    test('水位在最新之后：0 集（书架只显示话筒图标）', () {
      expect(PodcastSource.newEpisodeCount(chapters, 3000), 0);
      expect(PodcastSource.newEpisodeCount(chapters, 9999), 0);
    });

    test('B 站章节 releaseAt 为 0，不会被误算成新集', () {
      const bili = Chapter(
        id: 'BV1xx:1',
        albumId: 'BV1xx',
        index: 0,
        title: '第一章',
        durationSec: 60,
        bvid: 'BV1xx',
        cid: 1,
      );
      expect(PodcastSource.newEpisodeCount([bili], 1), 0);
    });
  });

  group('数据模型兼容', () {
    test('旧 JSON 没有 source / region：读回默认 B 站源', () {
      final album = Album.fromJson({
        'id': 'season:123',
        'source_type': 'series',
        'title': '旧合集',
        'cover_url': '//i0.hdslb.com/a.jpg',
        'up_name': '某 UP',
        'chapter_count': 3,
      });
      expect(album.source, ContentSource.bili);
      expect(album.region, '');
      expect(album.coverUrl, 'https://i0.hdslb.com/a.jpg');
    });

    test('播客专辑 JSON 往返：source / region / id 规则保持不变', () {
      const album = Album(
        id: 'apple:show:1573189055',
        sourceType: SourceType.multiPart,
        title: '声动早咖啡',
        coverUrl: 'https://is1-ssl.mzstatic.com/a.jpg',
        upName: '声动活泼',
        chapterCount: 200,
        categoryId: 'pod_hot',
        source: ContentSource.apple,
        region: 'cn',
      );
      final back = Album.fromJson(album.toJson());
      expect(back.source, ContentSource.apple);
      expect(back.region, 'cn');
      expect(back.id, album.id);
      expect(ContentSourceX.fromAlbumId(back.id), ContentSource.apple);
    });

    test('章节 releaseAt 往返；为 0 时不写进 JSON（B 站数据不膨胀）', () {
      const chapter = Chapter(
        id: 'apple:show:1:1000806',
        albumId: 'apple:show:1',
        index: 7,
        title: '第 8 集',
        durationSec: 977,
        cid: 1000806,
        releaseAt: 1765000000000,
      );
      final back = Chapter.fromJson(chapter.toJson());
      expect(back.releaseAt, 1765000000000);
      expect(back.cid, 1000806);

      const bili = Chapter(
        id: 'BV1xx:1',
        albumId: 'BV1xx',
        index: 0,
        title: '第一章',
        durationSec: 60,
      );
      expect(bili.toJson().containsKey('release_at'), isFalse);
    });
  });
}