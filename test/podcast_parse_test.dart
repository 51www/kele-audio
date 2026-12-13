import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/api/key_value_store.dart';
import 'package:kele_audio/core/api/podcast_source.dart';
import 'package:kele_audio/core/domain/album.dart';

/// 用固定 JSON 打桩，验证「苹果返回 → 本地模型」这一段：
/// 榜单 / 搜索 / lookup 三种响应各自的字段映射，以及单集直链只进内存。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final ResponseBody Function(Uri uri) handler;
  final List<Uri> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    calls.add(uri);
    return handler(uri);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body) => ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

PodcastSource _source(_FakeAdapter adapter) => PodcastSource(
      dio: Dio()..httpClientAdapter = adapter,
      kv: MemoryKeyValueStore(),
    );

void main() {
  group('榜单 → Album', () {
    test('解析 name / artistName / artwork 升清 / id 规则 / region', () async {
      final adapter = _FakeAdapter((_) => _json({
            'feed': {
              'results': [
                {
                  'id': '1573189055',
                  'name': '声动早咖啡',
                  'artistName': '声动活泼',
                  'artworkUrl100':
                      'https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg',
                  'releaseDate': '2026-12-01T00:00:00Z',
                },
              ],
            },
          }));
      final page = await _source(adapter).browse(PodcastChannel.builtIn.first, 1);

      expect(page.items, hasLength(1));
      final a = page.items.first;
      expect(a.id, 'apple:show:1573189055');
      expect(a.title, '声动早咖啡');
      expect(a.upName, '声动活泼');
      expect(a.source, ContentSource.apple);
      expect(a.region, 'cn');
      // 榜单只给 100x100，取 400x400 更清晰
      expect(a.coverUrl, contains('400x400bb'));
      expect(a.createdAt, greaterThan(0));
    });
  });

  group('榜单兜底', () {
    test('主接口 503 时改用旧版 RSS，字段照常映射', () async {
      final adapter = _FakeAdapter((uri) {
        if (uri.toString().contains('marketingtools')) {
          return ResponseBody.fromString('upstream unavailable', 503);
        }
        // 旧版 RSS：im: 命名空间 + id.attributes.im:id
        return _json({
          'feed': {
            'entry': [
              {
                'im:name': {'label': '忽左忽右'},
                'im:image': [
                  {'label': 'https://x/55x55bb.png'},
                  {'label': 'https://x/170x170bb.png'},
                ],
                'im:artist': {'label': 'JustPod'},
                'id': {
                  'label': 'https://podcasts.apple.com/cn/podcast/id1',
                  'attributes': {'im:id': '1532976263'},
                },
              },
            ],
          },
        });
      });

      final page = await _source(adapter).browse(PodcastChannel.builtIn.first, 1);

      expect(adapter.calls.length, 2, reason: '主接口失败后应再打一次旧版 RSS');
      expect(page.items, hasLength(1));
      expect(page.items.first.id, 'apple:show:1532976263');
      expect(page.items.first.title, '忽左忽右');
      expect(page.items.first.upName, 'JustPod');
      expect(page.items.first.coverUrl, contains('400x400bb'));
    });

    test('两个接口都失败时抛错（不再静默返回空列表）', () async {
      final adapter = _FakeAdapter(
        (_) => ResponseBody.fromString('down', 503),
      );
      await expectLater(
        _source(adapter).browse(PodcastChannel.builtIn.first, 1),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('搜索 → Album', () {
    test('中文关键词走 URL 编码；两区合并去重，保留 cn 优先', () async {
      final adapter = _FakeAdapter((uri) {
        final country = uri.queryParameters['country'];
        return _json({
          'results': [
            {
              'collectionId': '111',
              'collectionName': '测试播客',
              'artistName': '主播',
              'artworkUrl600': 'https://x/600x600bb.jpg',
              'trackCount': 42,
              'country': country == 'cn' ? 'CHN' : 'USA',
              'releaseDate': '2026-12-01T00:00:00Z',
            },
          ],
        });
      });

      final page = await _source(adapter).search('商业');
      expect(adapter.calls, hasLength(2)); // cn + us
      expect(page.items, hasLength(1)); // 去重
      expect(page.items.first.region, 'cn'); // cn 那条优先
      expect(page.items.first.chapterCount, 42);
      // 关键词必须编码，否则苹果返回 400
      expect(adapter.calls.first.toString(), contains('%E5%95%86%E4%B8%9A'));
    });
  });

  group('lookup → 节目 + 单集', () {
    Object lookupBody() => {
          'results': [
            {
              'wrapperType': 'track',
              'collectionId': 111,
              'collectionName': '测试播客',
              'artistName': '主播',
              'artworkUrl600': 'https://x/600x600bb.jpg',
              'trackCount': 3,
            },
            // 苹果返回「最新在前」
            {
              'wrapperType': 'podcastEpisode',
              'trackId': 903,
              'trackName': '第 3 集',
              'trackTimeMillis': 600000,
              'releaseDate': '2026-12-03T00:00:00Z',
              'episodeUrl': 'https://cdn/ep3.m4a',
            },
            {
              'wrapperType': 'podcastEpisode',
              'trackId': 902,
              'trackName': '第 2 集',
              'trackTimeMillis': 900000,
              'releaseDate': '2026-12-02T00:00:00Z',
              'episodeUrl': 'https://cdn/ep2.m4a',
            },
            {
              'wrapperType': 'podcastEpisode',
              'trackId': 901,
              'trackName': '第 1 集',
              'trackTimeMillis': 1200000,
              'releaseDate': '2026-12-01T00:00:00Z',
              'episodeUrl': 'https://cdn/ep1.m4a',
            },
          ],
        };

    test('单集翻成时间正序，index 0 最老；时长/发布时间解析正确', () async {
      final adapter = _FakeAdapter((_) => _json(lookupBody()));
      final bundle = await _source(adapter).loadShow(null, 'apple:show:111');

      expect(bundle.album.source, ContentSource.apple);
      expect(bundle.album.region, 'cn'); // 默认先试 cn
      expect(bundle.album.chapterCount, 3);
      expect(bundle.chapters.map((c) => c.cid), [901, 902, 903]);
      expect(bundle.chapters.first.index, 0);
      expect(bundle.chapters.last.index, 2);
      expect(bundle.chapters.first.durationSec, 1200);
      expect(bundle.chapters.last.releaseAt, greaterThan(bundle.chapters.first.releaseAt));
    });

    test('直链只进内存：能取到，且不会出现在章节 JSON 里', () async {
      final adapter = _FakeAdapter((_) => _json(lookupBody()));
      final source = _source(adapter);
      final bundle = await source.loadShow(null, 'apple:show:111');

      final url = await source.episodeUrlOf(bundle.album, bundle.chapters.first);
      expect(url, 'https://cdn/ep1.m4a');
      // 硬约束 R5：地址不落库
      expect(bundle.chapters.first.toJson().values.join('|'), isNot(contains('m4a')));

      // 再次请求命中内存缓存（不再打网络）
      final callsBefore = adapter.calls.length;
      await source.episodeUrlOf(bundle.album, bundle.chapters.first);
      expect(adapter.calls.length, callsBefore);
    });
  });

  group('已读水位', () {
    test('markChecked 后 lastCheckedAt 有值；新集数随之清零', () async {
      final source = _source(_FakeAdapter((_) => _json({'results': []})));
      const albumId = 'apple:show:111';
      expect(source.lastCheckedAt(albumId), 0);

      final before = DateTime.now().millisecondsSinceEpoch;
      await source.markChecked(albumId);
      final at = source.lastCheckedAt(albumId);
      expect(at, greaterThanOrEqualTo(before));

      final chapter = Chapter(
        id: '$albumId:1',
        albumId: albumId,
        index: 0,
        title: '旧集',
        durationSec: 60,
        cid: 1,
        releaseAt: at - 1000,
      );
      expect(PodcastSource.newEpisodeCount([chapter], at), 0);
    });
  });
}