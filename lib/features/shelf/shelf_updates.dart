import 'package:flutter/material.dart';

import '../../app/theme/app_tokens.dart';
import '../../core/services/podcast_updates.dart';
import '../discover/album_card.dart';

/// 书架顶部「最近更新」：把订阅节目里**没听过的新集**按发布时间倒序排开。
///
/// 为什么要有这一区（B 方案）：
/// - 播客的节目一直在更新，而书架网格里的卡片是「节目」不是「一集」，
///   从书架点进去永远只能看到上次同步的那一版；
/// - 于是把「节目」和「新的一集」拆开：网格继续管节目，这一条管「今天有什么
///   可听的」，点一行就直接播这一集，不用先进节目页再找。
///
/// 只显示「收藏之后发布、还没听过、也没在清单里点掉」的集，点过即消失，
/// 像一份待办清单。进度口径与封面角标分开：角标回答「节目页之后更新了几集」，
/// 这条清单回答「我还有哪些没听」，所以进节目页浏览不会清空它。
class ShelfUpdatesSection extends StatelessWidget {
  const ShelfUpdatesSection({
    super.key,
    required this.entries,
    required this.total,
    required this.syncing,
    required this.expanded,
    required this.onToggleExpand,
    required this.onRefresh,
    required this.onPlay,
    required this.onOpenShow,
  });

  /// 本次要渲染的条目（已按时间倒序）。
  final List<PodcastUpdateEntry> entries;

  /// 新集总数（展开/收起与计数用）。
  final int total;

  final bool syncing;
  final bool expanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onRefresh;
  final ValueChanged<PodcastUpdateEntry> onPlay;
  final ValueChanged<PodcastUpdateEntry> onOpenShow;

  /// 收起时最多显示几条（再多就折叠，避免把书架网格挤到首屏之外）。
  static const int collapsedCount = 3;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final shown = expanded
        ? entries
        : entries.take(collapsedCount).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spaceMd,
            tokens.spaceMd,
            tokens.spaceSm,
            tokens.spaceXs,
          ),
          child: Row(
            children: [
              Text('最近更新', style: tokens.sectionStyle),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(tokens.radiusPill),
                ),
                child: Text(
                  '$total 集',
                  style: tokens.captionStyle.copyWith(
                    fontSize: 10.5,
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              if (syncing)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  tooltip: '检查更新',
                  visualDensity: VisualDensity.compact,
                  onPressed: onRefresh,
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        for (final entry in shown)
          _UpdateRow(
            entry: entry,
            onPlay: () => onPlay(entry),
            onOpenShow: () => onOpenShow(entry),
          ),
        if (total > collapsedCount)
          Padding(
            padding: EdgeInsets.only(left: tokens.spaceMd),
            child: TextButton(
              onPressed: onToggleExpand,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              child: Text(
                expanded ? '收起' : '展开全部 $total 集',
                style: tokens.captionStyle.copyWith(color: scheme.primary),
              ),
            ),
          ),
        Divider(height: 0.5, thickness: 0.5, color: tokens.hairlineColor),
      ],
    );
  }
}

class _UpdateRow extends StatelessWidget {
  const _UpdateRow({
    required this.entry,
    required this.onPlay,
    required this.onOpenShow,
  });

  final PodcastUpdateEntry entry;
  final VoidCallback onPlay;
  final VoidCallback onOpenShow;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPlay,
        child: SizedBox(
          height: 62,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  child: AspectRatio(
                    aspectRatio: 3 / 4,
                    child: CoverImage(
                      url: entry.album.coverUrl,
                      title: entry.album.title,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.episode.title.isEmpty
                            ? entry.album.title
                            : entry.episode.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.bodyStyle.copyWith(
                          fontSize: 13.5,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${entry.album.title} · ${relativeTimeLabel(entry.at)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.captionStyle.copyWith(fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: '进入节目',
                  visualDensity: VisualDensity.compact,
                  onPressed: onOpenShow,
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Icon(
                  Icons.play_circle_fill_rounded,
                  size: 30,
                  color: scheme.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 相对时间：刚刚 / N 分钟前 / N 小时前 / 昨天 / N 天前 / MM-DD。
String relativeTimeLabel(DateTime at) {
  final now = DateTime.now();
  final diff = now.difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  if (days <= 1) return '昨天';
  if (days < 7) return '$days 天前';
  final month = at.month.toString().padLeft(2, '0');
  final date = at.day.toString().padLeft(2, '0');
  return '$month-$date';
}
