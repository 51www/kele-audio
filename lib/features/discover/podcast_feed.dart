import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/layout.dart';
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
      // 错误只留一行可读摘要（原始 DioException 太长，会把面板撑爆），
      // 完整堆栈走 log，不往界面上堆。
      final err = _error!.replaceFirst('Bad state: ', '');
      final brief = err.length > 90 ? '${err.substring(0, 90)}…' : err;
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        title: '加载失败',
        message: '苹果播客接口暂时没响应，稍后重试。\n$brief',
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_items.isEmpty) {
      // 空态也要给重试入口：这里不是可滚动列表，用户没法「下拉刷新」，
      // 只靠文案提示会卡死在空白页。
      return EmptyState(
        icon: Icons.podcasts_rounded,
        title: '这个频道暂时没有内容',
        message: '苹果接口这会儿没返回内容，换个频道或点下面重试。',
        actionLabel: '重新加载',
        onAction: _load,
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = gridColumnsFor(constraints.maxWidth);
          final colW =
              columnWidthFor(constraints.maxWidth, columns, tokens.spaceMd);
          // 标题行数按整屏标题量：都放得下一行就不为第二行留白
          final titleLines = albumTitleLinesFor(
            tokens,
            colW,
            _items.map((a) => a.title),
            textScaler: MediaQuery.textScalerOf(context),
          );
          final childAspect =
              colW / albumCardExtent(tokens, colW, titleLines: titleLines);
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
              crossAxisCount: columns,
              mainAxisSpacing: tokens.spaceMd,
              crossAxisSpacing: tokens.spaceMd,
              childAspectRatio: childAspect,
            ),
            itemCount: _items.length,
            itemBuilder: (context, i) => AlbumCard(
              album: _items[i],
              titleLines: titleLines,
              onTap: () => context.push('/album/${_items[i].id}'),
            ),
          );
        },
      ),
    );
  }
}