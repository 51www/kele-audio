/// 取址路由（M11.2）：按 [Album.source] 把解析请求分给对应内容源。
///
/// 播放核心（[PlayerService]）只认一个 [PlaySource]，新增内容源时
/// 只需在这里加一条分支，播放链路零改动。
library;

import '../domain/album.dart';
import '../domain/playback.dart';
import 'play_source.dart';

class PlaySourceRouter implements PlaySource {
  PlaySourceRouter({required this.bili, required this.apple, this.log});

  final PlaySource bili;
  final PlaySource apple;
  final void Function(String message)? log;

  PlaySource _of(Album album) => switch (album.source) {
        ContentSource.bili => bili,
        ContentSource.apple => apple,
      };

  @override
  Future<PlayPlan> resolve({
    required Album album,
    required Chapter chapter,
    AudioQuality quality = AudioQuality.q132k,
    bool forceRefresh = false,
  }) =>
      _of(album).resolve(
        album: album,
        chapter: chapter,
        quality: quality,
        forceRefresh: forceRefresh,
      );

  @override
  void invalidate({required Album album, required Chapter chapter}) =>
      _of(album).invalidate(album: album, chapter: chapter);

  @override
  void invalidateAll() {
    bili.invalidateAll();
    apple.invalidateAll();
  }
}