/// 专辑目录门面（M11.2）：按 [Album.source] 把「取专辑 + 章节列表」分给
/// B 站（[AlbumSource]）或苹果播客（[PodcastSource]）。
///
/// 详情页/播放核心/书架补数据都只调这里，不再各自判断来源，
/// 后续再加内容源（比如 RSS 直连）也只改这一处。
library;

import '../domain/album.dart';
import 'album_source.dart';
import 'podcast_source.dart';

class AlbumCatalog {
  AlbumCatalog({
    required this.bili,
    required this.podcast,
    this.log,
  });

  final AlbumSource bili;
  final PodcastSource podcast;
  final void Function(String message)? log;

  /// 取专辑 + 全部章节。
  ///
  /// [cached] 是本地已有的专辑记录（可能为 null）：播客需要它拿 `region`
  /// 与已入库的标题/封面兜底。来源判定优先看 [Album.source]，
  /// 没有本地记录时从 id 前缀推断（`apple:show:`）。
  Future<AlbumBundle> load({
    required String id,
    required SourceType sourceType,
    ContentSource source = ContentSource.bili,
    String categoryId = '',
    int upMid = 0,
    Album? cached,
    bool forceRefresh = false,
  }) async {
    final realSource = cached?.source ?? source;
    if (realSource == ContentSource.apple) {
      return podcast.loadShow(cached, id, forceRefresh: forceRefresh);
    }
    return bili.load(
      id: id,
      sourceType: sourceType,
      categoryId: categoryId,
      upMid: upMid,
    );
  }

  /// 只按 id 猜来源 + 取章节（书架补元数据等没有 [Album] 记录的场景）。
  Future<AlbumBundle> loadById(String id) => load(
        id: id,
        sourceType: id.startsWith('series:') || id.startsWith('season:')
            ? SourceType.series
            : SourceType.multiPart,
        source: ContentSourceX.fromAlbumId(id),
      );
}