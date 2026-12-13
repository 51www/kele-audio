import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../player/mini_player.dart';
import '../reader/reader_tts_mini_bar.dart';

import '../../app/di.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/common.dart';
import '../../core/api/discover_source.dart';
import '../../core/api/podcast_source.dart';
import '../../core/domain/album.dart';
import 'album_list_row.dart';

/// 搜索页（M8 / PRD §5.1）：WBI 关键词搜索 + 本地历史 + 分页加载。
///
/// - `filterSearch` 口径：仅噪音词 + 60s 地板（用户主动意图优先，M8 决策）；
/// - 支持外部预置关键词（`/search?q=...`，自动执行搜索）；
/// - 支持播客检索（`/search?src=apple`，M11.2）：同一页面、同一套历史记录，
///   只把数据源换成苹果播客（cn + us 两区合并）。
class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.initialKeyword = '', this.podcast = false});

  /// 预置关键词（非空则自动搜索）。
  final String initialKeyword;

  /// 是否检索播客（发现页处于播客形态时进入本页）。
  final bool podcast;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scroll = ScrollController();

  final List<Album> _items = [];
  String _keyword = '';
  int _page = 0;
  bool _hasMore = false;
  bool _loading = false;
  String? _error;

  static const String _historyKey = 'search_history';
  static const int _historyMax = 10;
  List<String> _history = [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
    if (widget.initialKeyword.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _controller.text = widget.initialKeyword;
        _search(widget.initialKeyword.trim());
      });
    }
    _scroll.addListener(() {
      if (!_hasMore ||
          _loading ||
          _scroll.position.extentAfter > 400) {
        return;
      }
      _loadMore();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _loadHistory() {
    final kv = context.read<AppServices>().kv;
    final raw = kv.getString(_historyKey);
    setState(() {
      _history = raw == null || raw.isEmpty
          ? []
          : raw.split('\u{1}').where((e) => e.isNotEmpty).toList();
    });
  }

  Future<void> _saveHistory(String keyword) async {
    final kv = context.read<AppServices>().kv;
    _history
      ..remove(keyword)
      ..insert(0, keyword);
    if (_history.length > _historyMax) {
      _history = _history.sublist(0, _historyMax);
    }
    await kv.setString(_historyKey, _history.join('\u{1}'));
    if (mounted) setState(() {});
  }

  Future<void> _clearHistory() async {
    final kv = context.read<AppServices>().kv;
    await kv.remove(_historyKey);
    if (mounted) setState(() => _history = []);
  }

  Future<void> _search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _keyword = kw;
      _items.clear();
      _page = 0;
      _hasMore = false;
      _loading = true;
      _error = null;
    });
    await _saveHistory(kw);
    await _fetch(reset: true);
  }

  Future<void> _loadMore() async {
    if (_keyword.isEmpty || _loading) return;
    setState(() => _loading = true);
    await _fetch(reset: false);
  }

  Future<void> _fetch({required bool reset}) async {
    try {
      final res = await _query(reset: reset);
      if (!mounted) return;
      setState(() {
        if (reset) _items.clear();
        final seen = _items.map((a) => a.id).toSet();
        _items.addAll(res.items.where((a) => seen.add(a.id)));
        _page = res.page;
        _hasMore = res.hasMore;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  /// 取一页结果：播客走苹果接口（cn+us 合并，无分页），听书走 B 站搜索。
  Future<DiscoverPageData> _query({required bool reset}) async {
    if (widget.podcast) {
      final p = await context.read<PodcastSource>().search(_keyword);
      // 播客没有翻页（一次给够），统一成同一结构避免上层分叉
      return DiscoverPageData(items: p.items, hasMore: false, page: 1);
    }
    return context.read<DiscoverSource>().searchAlbums(
      keyword: _keyword,
      page: reset ? 1 : _page + 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.search,
            onSubmitted: _search,
            decoration: InputDecoration(
              hintText: widget.podcast ? '搜播客节目 / 主播' : '搜专辑 / 关键词',
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                borderSide: BorderSide.none,
              ),
              filled: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
      // 与首页（含底部导航栏）对齐：播放条距屏幕底部高度一致；
      // 本地书朗读时改为显示朗读控制条（两者互斥）。
      bottomNavigationBar: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TtsMiniPlayerSlot(alignToHomeBar: true),
          MiniPlayerSlot(alignToHomeBar: true),
        ],
      ),
      body: _keyword.isEmpty ? _buildIdle(tokens, scheme) : _buildResults(tokens),
    );
  }

  // ------------------------------------------------------------ 空闲态：历史

  Widget _buildIdle(AppTokens tokens, ColorScheme scheme) {
    if (_history.isEmpty) {
      return EmptyState(
        icon: Icons.search_rounded,
        title: '搜点什么吧',
        message: widget.podcast
            ? '输入关键词找播客节目，中英区一起搜（科技 / 商业 / 英语学习等）。'
            : '输入关键词找想听的专辑，支持有声书 / 相声 / 评书 / 音乐等。',
      );
    }
    return ListView(
      padding: EdgeInsets.all(tokens.spaceMd),
      children: [
        Row(
          children: [
            Expanded(child: Text('搜索历史', style: tokens.sectionStyle)),
            TextButton(
              onPressed: _clearHistory,
              child: const Text('清空'),
            ),
          ],
        ),
        Wrap(
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceSm,
          children: [
            for (final h in _history)
              ActionChip(
                label: Text(h, style: tokens.captionStyle),
                onPressed: () {
                  _controller.text = h;
                  _search(h);
                },
              ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 结果态

  Widget _buildResults(AppTokens tokens) {
    if (_items.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty && _error != null) {
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        title: '搜索失败',
        message: _error ?? '网络不太给力，稍后再试',
        actionLabel: '重试',
        onAction: () {
          setState(() => _error = null);
          _fetch(reset: true);
        },
      );
    }
    if (_items.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到相关内容',
        message: widget.podcast
            ? '换个关键词试试，比如「商业」「英语听力」「故事」。'
            : '换个关键词试试，比如「三体有声书」「单田芳」。',
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(
        tokens.spaceMd,
        tokens.spaceSm,
        tokens.spaceMd,
        tokens.spaceLg,
      ),
      itemCount: _items.length + (_hasMore || _loading ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= _items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final album = _items[i];
        return Padding(
          padding: EdgeInsets.only(bottom: tokens.spaceSm),
          child: AlbumListRow(album: album),
        );
      },
    );
  }
}
