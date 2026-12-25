import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/di.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/theme/theme_controller.dart';
import '../../core/api/content_config.dart';
import '../../core/api/podcast_source.dart';
import '../../core/services/settings_store.dart';
import 'category_feed.dart';
import 'podcast_feed.dart';

/// 发现页的内容形态（M11.2）。
///
/// 播客是默认形态（苹果播客目录），听书是第二内容源：两者共用同一个发现页骨架，
/// 靠标题行的分段控件整页切换，各自保留频道、滚动位置与已加载内容。儿童模式固定听书。
enum _BrowseMode { audio, podcast }

/// 发现页（PRD §5.1，M3 接入真实内容源；M6 儿童模式联动；
/// M11.2 接入苹果播客，双形态切换）。
///
/// 结构：标题行（大标题 + 形态分段控件）→ 搜索入口 → 频道文字页签（自动换行）
/// → [IndexedStack] 信息流。
/// 每个分类一个 feed：**访问过才创建，创建后保留滚动位置**；
/// 听书分类来自 `assets/api/content_config.json`（儿童五类来自
/// `assets/api/children_config.json`），播客频道来自 [PodcastChannel.builtIn]。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  /// 当前形态：冷启动默认播客（推荐内容源），会话内切换后记住；儿童模式强制听书。
  _BrowseMode _mode = _BrowseMode.podcast;

  /// 已访问过的听书分类（保持 feed 实例与滚动位置）。
  final List<CategoryConfig> _visited = [];
  String _categoryId = '';

  /// 已访问过的播客频道（同上）。
  final List<PodcastChannel> _visitedPodcasts = [];
  String _podcastId = '';

  /// 是否已切到过播客：只听书的人不该为播客付一次请求/内存。
  /// 第一次切换时才把播客 feed 挂进 IndexedStack。
  bool _podcastStarted = false;

  bool _kidsAtBuild = false;

  bool get _isPodcast => _mode == _BrowseMode.podcast;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_visited.isEmpty) {
      final cats = _categoriesOf(context);
      if (cats.isNotEmpty) {
        _categoryId = cats.first.id;
        _visited.add(cats.first);
      }
    }
    if (_visitedPodcasts.isEmpty) {
      _podcastId = PodcastChannel.builtIn.first.id;
      _visitedPodcasts.add(PodcastChannel.builtIn.first);
    }
  }

  /// 当前模式下的分类：儿童模式 → 儿童白名单五类，否则成人 7 类。
  /// 再按「高级设置」显隐过滤（「推荐」类固定显示，见 [SettingsStore.isCategoryVisible]）。
  List<CategoryConfig> _categoriesOf(BuildContext context) {
    final services = context.read<AppServices>();
    final kids = context.read<ThemeController>().children;
    final settings = context.read<SettingsStore>();
    final all = kids
        ? services.childrenContent.childrenCategories
        : services.content.adultCategories;
    return all.where((c) => settings.isCategoryVisible(c.id)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final kids = context.watch<ThemeController>().children;
    final services = context.read<AppServices>();
    final activeConfig = kids ? services.childrenContent : services.content;
    final cacheTtl = Duration(minutes: activeConfig.cacheTtlMinutes);
    final categories = _categoriesOf(context);

    // 儿童模式没有播客（白名单内容域，不混入外部播客）
    if (kids && _isPodcast) _mode = _BrowseMode.audio;
    if (_isPodcast) _podcastStarted = true;

    // 模式切换（M6）：分类集合整体替换，feed 实例与滚动位置重建，
    // 避免成人/儿童 feed 串内容。
    if (kids != _kidsAtBuild) {
      _kidsAtBuild = kids;
      _visited
        ..clear()
        ..addAll(categories);
      _categoryId = categories.isNotEmpty ? categories.first.id : '';
    }

    // 显隐变化兜底：当前分类被隐藏 → 切回第一个可见分类（保活的 feed 不清）。
    if (categories.isNotEmpty && !categories.any((c) => c.id == _categoryId)) {
      _categoryId = categories.first.id;
      if (!_visited.any((c) => c.id == _categoryId)) {
        _visited.add(categories.first);
      }
    }

    if (categories.isEmpty) {
      return const Center(child: Text('内容配置为空，请重启应用重试'));
    }

    // 两种形态的 feed 全部挂在同一个 IndexedStack 下：
    // 切形态不销毁、不重建、不重新请求，滚动位置各自保留。
    final podcastChannels = PodcastChannel.builtIn;
    final index = _isPodcast
        ? _visited.length +
            _visitedPodcasts.indexWhere((c) => c.id == _podcastId)
        : _visited.indexWhere((c) => c.id == _categoryId);

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spaceMd,
              tokens.spaceSm,
              tokens.spaceMd,
              0,
            ),
            child: Row(
              children: [
                Expanded(child: Text('发现', style: tokens.displayStyle)),
                if (!kids) _buildModeSegment(tokens, scheme),
              ],
            ),
          ),
          _buildSearchEntry(context, tokens, scheme),
          Padding(
            padding: EdgeInsets.only(top: tokens.spaceSm),
            child: SizedBox(
              height: 48,
              child: Stack(
                children: [
                  // 两套频道条都保持挂载（隐藏的一侧 Offstage）：各自记住滚动位置，
                  // 切形态回来不跳回开头；标题行分段控件切换时不重建。
                  Positioned.fill(
                    child: Offstage(
                      offstage: !_isPodcast,
                      child: TickerMode(
                        enabled: _isPodcast,
                        child: _buildPodcastChips(
                          tokens,
                          scheme,
                          podcastChannels,
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: Offstage(
                      offstage: _isPodcast,
                      child: TickerMode(
                        enabled: !_isPodcast,
                        child: _buildChips(tokens, scheme, categories),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: index < 0 ? 0 : index,
              children: [
                for (final cat in _visited)
                  CategoryFeed(key: ValueKey(cat.id), category: cat, ttl: cacheTtl),
                if (_podcastStarted)
                  for (final ch in _visitedPodcasts)
                    PodcastFeed(key: ValueKey(ch.id), channel: ch),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 一级内容形态切换：分段控件（外轨 + 选中段实心主色）。
  ///
  /// 与下方轻量的「文字频道页签」拉开层级：一级有轨道与实心填充，二级只有文字
  /// 与选中短下划线；每段时间高 48dp，满足 Android 触控目标。儿童模式不显示。
  Widget _buildModeSegment(AppTokens tokens, ColorScheme scheme) {
    Widget segment(String label, bool selected, VoidCallback onTap) {
      return Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  decoration: ShapeDecoration(
                    color: selected ? scheme.primary : Colors.transparent,
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    label,
                    style: tokens.captionStyle.copyWith(
                      color: selected
                          ? scheme.onPrimary
                          : scheme.onSurfaceVariant,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: scheme.surfaceContainer,
      shape: StadiumBorder(side: BorderSide(color: tokens.hairlineColor)),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment('播客', _isPodcast, () {
            if (!_isPodcast) setState(() => _mode = _BrowseMode.podcast);
          }),
          segment('听书', !_isPodcast, () {
            if (_isPodcast) setState(() => _mode = _BrowseMode.audio);
          }),
        ],
      ),
    );
  }

  /// 搜索入口（大圆角深色搜索条，对齐参考图）。
  Widget _buildSearchEntry(
    BuildContext context,
    AppTokens tokens,
    ColorScheme scheme,
  ) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spaceMd,
        tokens.spaceSm,
        tokens.spaceMd,
        0,
      ),
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          onTap: () =>
              context.push(_isPodcast ? '/search?src=apple' : '/search'),
          child: SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _isPodcast
                          ? '搜索播客节目、主播…'
                          : '搜索有声书、相声、播单…',
                      style: tokens.captionStyle.copyWith(fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChips(
    AppTokens tokens,
    ColorScheme scheme,
    List<CategoryConfig> categories,
  ) {
    return _ChannelTabs(
      key: const ValueKey('audio-channels'),
      tokens: tokens,
      scheme: scheme,
      labels: [for (final c in categories) c.name],
      selectedIndex: categories.indexWhere((c) => c.id == _categoryId),
      onSelect: (i) {
        final cat = categories[i];
        if (cat.id == _categoryId) return;
        setState(() {
          _categoryId = cat.id;
          if (!_visited.any((c) => c.id == cat.id)) _visited.add(cat);
        });
      },
    );
  }

  Widget _buildPodcastChips(
    AppTokens tokens,
    ColorScheme scheme,
    List<PodcastChannel> channels,
  ) {
    return _ChannelTabs(
      key: const ValueKey('podcast-channels'),
      tokens: tokens,
      scheme: scheme,
      labels: [for (final c in channels) c.name],
      selectedIndex: channels.indexWhere((c) => c.id == _podcastId),
      onSelect: (i) {
        final ch = channels[i];
        if (ch.id == _podcastId) return;
        setState(() {
          _podcastId = ch.id;
          if (!_visitedPodcasts.any((c) => c.id == ch.id)) {
            _visitedPodcasts.add(ch);
          }
        });
      },
    );
  }
}

/// 二级频道页签：听书分类与播客频道共用。
///
/// 无胶囊底色，只保留文字 + 选中短下划线（视觉上明显弱于一级分段控件）；
/// 单行横向滚动、不换行，左右边缘用渐隐提示还能滑（滑到头自动收起），
/// 选中项若在视口外会自动滚到中间。两套频道各有自己的 State，滚动位置互不影响。
class _ChannelTabs extends StatefulWidget {
  const _ChannelTabs({
    super.key,
    required this.tokens,
    required this.scheme,
    required this.labels,
    required this.selectedIndex,
    required this.onSelect,
  });

  final AppTokens tokens;
  final ColorScheme scheme;
  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  State<_ChannelTabs> createState() => _ChannelTabsState();
}

class _ChannelTabsState extends State<_ChannelTabs> {
  final ScrollController _scroll = ScrollController();
  final Map<String, GlobalKey> _itemKeys = {};
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateScrollHints);
    _revealSelected(animate: false);
  }

  @override
  void didUpdateWidget(covariant _ChannelTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        !listEquals(oldWidget.labels, widget.labels)) {
      _revealSelected(animate: true);
    }
  }

  @override
  void dispose() {
    _scroll
      ..removeListener(_updateScrollHints)
      ..dispose();
    super.dispose();
  }

  GlobalKey _keyFor(String label) =>
      _itemKeys.putIfAbsent(label, () => GlobalKey());

  void _updateScrollHints() {
    if (!mounted || !_scroll.hasClients) return;
    final p = _scroll.position;
    final left = p.pixels > p.minScrollExtent + 0.5;
    final right = p.pixels < p.maxScrollExtent - 0.5;
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _revealSelected({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final i = widget.selectedIndex;
      final label = i >= 0 && i < widget.labels.length
          ? widget.labels[i]
          : null;
      final ctx = label == null ? null : _itemKeys[label]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: animate
              ? const Duration(milliseconds: 220)
              : Duration.zero,
          curve: Curves.easeOutCubic,
        );
      }
      _updateScrollHints();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final content = SingleChildScrollView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.only(left: tokens.spaceSm, right: tokens.spaceMd),
      child: Row(
        children: [
          for (var i = 0; i < widget.labels.length; i++)
            _buildTab(context, i, widget.labels[i]),
        ],
      ),
    );
    final fadeLeft = _canScrollLeft;
    final fadeRight = _canScrollRight;
    if (!fadeLeft && !fadeRight) return content;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          fadeLeft ? Colors.transparent : Colors.white,
          Colors.white,
          Colors.white,
          fadeRight ? Colors.transparent : Colors.white,
        ],
        stops: [
          0.0,
          fadeLeft ? 0.07 : 0.0,
          fadeRight ? 0.93 : 1.0,
          1.0,
        ],
      ).createShader(rect),
      child: content,
    );
  }

  Widget _buildTab(BuildContext context, int index, String label) {
    final selected = index == widget.selectedIndex;
    final tokens = widget.tokens;
    final scheme = widget.scheme;
    return KeyedSubtree(
      key: _keyFor(label),
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: () => widget.onSelect(index),
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: tokens.captionStyle.copyWith(
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    fontSize: 13.5,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 3,
                  width: selected ? 16 : 0,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

