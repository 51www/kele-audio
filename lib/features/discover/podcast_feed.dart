import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/theme/app_tokens.dart';
import '../../app/widgets/common.dart';
import '../../core/api/podcast_source.dart';
import '../../core/data/daos.dart';
import '../../core/domain/album.dart';
import 'album_card.dart';

/// 播客频道信息流（M11.2）：与 [CategoryFeed] 同一套双列卡片，
/// 只是数据来自苹果播客（榜单 / 关键词）。
///
/// 保活策略与 B 站分类一致：发现页用 `IndexedStack` 挂载，
/// 访问过才创建、创建后保留滚动位置与已加载内容，来回切「听书/播客」
/// 不会重新请求。
class PodcastFeed extends StatefulWidget {
  const PodcastFeed({super.key, required this.channel});

  final PodcastChannel channel;

  @override
  State<PodcastFeed> createState() => _PodcastFeedState();
}

class _PodcastFeedState extends State<PodcastFeed> {
  final ScrollController _scroll = ScrollController();

  final List<Album> _items = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await context
          .read<PodcastSource>()
          .browse(widget.channel, 1);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(data.items);
        _loading = false;
      });
      // 卡片落库：详情页秒开头部信息（与 B 站分类同口径）
      if (data.items.isNotEmpty) {
        await context.read<Daos>().albums.upsertAll(data.items);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);

    if (_items.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty && _error != null) {
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        title: '加载失败',
        message: '苹果播客接口暂时没响应，稍后重试试试。\n($_error)',
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(
        icon: Icons.podcasts_rounded,
        title: '这个频道暂时没有内容',
        message: '换个频道看看，或下拉刷新重试。',
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final colW = (constraints.maxWidth - tokens.spaceMd * 3) / 2;
          final childAspect = colW / albumCardExtent(tokens, colW);
          return GridView.builder(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(
              tokens.spaceMd,
              tokens.spaceSm,
              tokens.spaceMd,
              tokens.spaceLg,
            ),
            physics: const AlwaysScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: tokens.spaceMd,
              crossAxisSpacing: tokens.spaceMd,
              childAspectRatio: childAspect,
            ),
            itemCount: _items.length,
            itemBuilder: (context, i) => AlbumCard(
              album: _items[i],
              onTap: () => context.push('/album/${_items[i].id}'),
            ),
          );
        },
      ),
    );
  }
}