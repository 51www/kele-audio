/// 苹果播客取址实现（M11.2）。
///
/// 与 [BiliPlaySource] 同一接口，但链路短得多：播客是「出版方托管好的
/// 成品音频」，没有分片、没有 WBI、也没有 CDN 校验头，一次 lookup 拿到
/// `episodeUrl` 就能直接喂给播放内核。
///
/// 仍然遵守同一条硬约束：**直链只在内存**（[PodcastSource] 里 6 小时），
/// 不写任何持久化表；自愈时先 [invalidate] 再重新解析。
library;

import '../domain/album.dart';
import '../domain/playback.dart';
import 'play_source.dart';
import 'podcast_source.dart';

class ApplePlaySource implements PlaySource {
  ApplePlaySource({required this.podcasts, this.log});

  final PodcastSource podcasts;
  final void Function(String message)? log;

  @override
  Future<PlayPlan> resolve({
    required Album album,
    required Chapter chapter,
    AudioQuality quality = AudioQuality.q132k,
    bool forceRefresh = false,
  }) async {
    // 音质档位对播客无意义（源只有一档 m4a），忽略 quality；
    // trackId 在列表解析时已回写到 cid，正常不会为 0。
    if (chapter.cid == 0) throw StateError('播客单集缺少 trackId');
    final url = await podcasts.episodeUrlOf(
      album,
      chapter,
      forceRefresh: forceRefresh,
    );
    // 播客 CDN 不校验 Referer/UA：保持空头，避免把 B 站的头带过去
    return PlayPlan(
      cid: chapter.cid,
      candidates: [PlayCandidate(url: url)],
    );
  }

  @override
  void invalidate({required Album album, required Chapter chapter}) {
    podcasts.invalidateEpisode(chapter.id);
    log?.call('[play-source] 作废播客直链 ${chapter.id}');
  }

  @override
  void invalidateAll() => podcasts.invalidateAll();
}