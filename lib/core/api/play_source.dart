/// 播放源解析（M11.1）：把「章节 → 可播地址」从播放核心里抽出来，
/// 让不同内容源（B 站 / 苹果播客 / 后续其他）各自实现，播放链路不感知来源。
///
/// 设计约束（沿用 AGENT.md 既有硬约束）：
/// 1. **地址永不落库**：本类只在播放时实时产出，调用方拿到即用，不写持久化；
/// 2. 候选地址可以有多个，播放器按顺序尝试，全部失败才判定不可播；
/// 3. 每个候选自带请求头（B 站 CDN 必须带 UA + Referer，苹果播客通常为空）；
/// 4. 解析失败抛异常，由 [PlayerService] 统一转成用户可见的错误文案。
library;

import '../domain/album.dart';
import '../domain/playback.dart';

/// 一条可直接交给播放内核打开的地址。
class PlayCandidate {
  const PlayCandidate({
    required this.url,
    this.headers,
    this.expiresAt,
  });

  final String url;

  /// 取流请求头。B 站 CDN 校验 UA + Referer，缺一即 403/412；
  /// 苹果播客的出版方 CDN 一般不校验，保持 null 即可。
  final Map<String, String>? headers;

  /// 本地缓存口径的过期时间；null 表示不主动过期（仍可能被 CDN 撤销）。
  final DateTime? expiresAt;

  @override
  String toString() => 'PlayCandidate(${Uri.tryParse(url)?.host})';
}

/// 一次解析的完整结果。
class PlayPlan {
  const PlayPlan({required this.candidates, this.cid = 0});

  /// 按优先级排序的候选地址，至少一条。
  final List<PlayCandidate> candidates;

  /// 源侧章节 id（B 站 = cid，苹果播客 = trackId）。
  /// 首次解析出来的值用于回写 [Chapter.cid]，避免每次播放都重新解析。
  final int cid;

  bool get isEmpty => candidates.isEmpty;
}

/// 内容源侧的取址能力。
abstract class PlaySource {
  /// 解析某章节的可播地址。实现方负责补齐缺失的源侧 id。
  Future<PlayPlan> resolve({
    required Album album,
    required Chapter chapter,
    AudioQuality quality,
    bool forceRefresh = false,
  });

  /// 作废某章节的本地地址缓存（P-05 自愈第一步）。
  /// 无本地缓存的实现可以是空操作。
  void invalidate({required Album album, required Chapter chapter});

  /// 清空全部本地地址缓存（退出登录 / 调试入口）。
  void invalidateAll() {}
}