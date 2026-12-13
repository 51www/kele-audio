/// B 站取址实现（M11.1）：把原先散落在播放核心里的三件事收拢到一处——
/// 补 cid（`view` / `pagelist`）、DASH 取址（含 90 分钟内存缓存与风控退避）、
/// 以及 CDN 需要的 UA + Referer 请求头。
///
/// 行为与 M11.1 之前的 `PlayerService` 内联逻辑**逐行一致**，只是搬了位置，
/// 便于其余内容源按同一接口接入。
library;

import '../domain/album.dart';
import '../domain/playback.dart';
import 'album_source.dart';
import 'play_source.dart';
import 'play_url_service.dart';

class BiliPlaySource implements PlaySource {
  BiliPlaySource({
    required this.albumSource,
    required this.playUrl,
    this.log,
  });

  final AlbumSource albumSource;
  final PlayUrlService playUrl;
  final void Function(String message)? log;

  @override
  Future<PlayPlan> resolve({
    required Album album,
    required Chapter chapter,
    AudioQuality quality = AudioQuality.q132k,
    bool forceRefresh = false,
  }) async {
    // 1) 合集/系列章节的列表里没有 cid，播放前补齐（多 P 视频本来就有）
    var cid = chapter.cid;
    if (cid == 0) {
      cid = await albumSource.resolveCid(chapter);
      if (cid == 0) throw StateError('章节地址解析失败（cid 为空）');
    }

    // 2) 取流地址必须带 bvid，否则 CDN 无从校验
    final bvid = chapter.bvid.isEmpty ? album.bvid : chapter.bvid;
    if (bvid.isEmpty) throw StateError('章节缺少 bvid，无法取址');

    // 3) DASH 取址（内含 450ms 节流、阶梯退避与 90 分钟内存缓存）
    final urls = await playUrl.resolve(
      bvid: bvid,
      cid: cid,
      quality: quality,
      forceRefresh: forceRefresh,
    );
    if (urls.isEmpty) throw StateError('接口未返回可用音轨');

    final headers = playUrl.headersFor(bvid);
    return PlayPlan(
      cid: cid,
      candidates: [
        for (final u in urls) PlayCandidate(url: u, headers: headers),
      ],
    );
  }

  @override
  void invalidate({required Album album, required Chapter chapter}) {
    // 与旧实现同口径：cid 未知时不作废（没缓存过，也无需作废）
    if (chapter.cid == 0) return;
    final bvid = chapter.bvid.isEmpty ? album.bvid : chapter.bvid;
    if (bvid.isEmpty) return;
    playUrl.invalidate(bvid, chapter.cid);
    log?.call('[play-source] 作废地址 $bvid/${chapter.cid}');
  }

  @override
  void invalidateAll() => playUrl.invalidateAll();
}