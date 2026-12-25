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
/// 听书是主形态（默认），播客是附加内容源：两者共用同一个发现页骨架，
/// 靠搜索框右侧的小图标整页切换，各自保留分类、滚动位置与已加载内容。
enum _BrowseMode { audio, podcast }

/// Tab 1 发现页（PRD §5.1，M3 接入真实内容源；M6 儿童模式联动；
/// M11.2 接入苹果播客，双形态切换）。
///
/// 结构：搜索入口（右侧一个切换按钮）→ 横向分类 Tab → [IndexedStack] 信息流。
/// 每个分类一个 feed：**访问过才创建，创建后保留滚动位置**；
/// 听书分类来自 `assets/api/content_config.json`（儿童五类来自
/// `assets/api/children_config.json`），播客频道来自 [PodcastChannel.builtIn]。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  /// 当前形态：冷启动默认听书，会话内切换后记住。
  _BrowseMode _mode = _BrowseMode.audio;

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
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('发现', style: tokens.displayStyle),
            ),
          ),
          _buildSearchEntry(context, tokens, scheme),
          if (!kids) _buildModePills(tokens, scheme),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spaceMd,
              tokens.spaceMd,
              tokens.spaceMd,
              tokens.spaceSm,
            ),
            child: Text(
              _isPodcast ? '按节目类型找' : '按类型找内容',
              style: tokens.sectionStyle.copyWith(
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          if (_isPodcast)
            _buildPodcastChips(tokens, scheme, podcastChannels)
          else
            _buildChips(tokens, scheme, categories),
          SizedBox(height: tokens.spaceSm),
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

  /// 显式形态切换胶囊：听书 / 播客（参考图选中态：紫色浅底 + 紫色文字）。
  ///
  /// 「听书」不与下方内容分类「有声书」重名（书架筛选同一术语）。
  Widget _buildModePills(AppTokens tokens, ColorScheme scheme) {
    Widget pill(String label, bool selected, VoidCallback onTap) {
      return Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.18)
            : scheme.surfaceContainer,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
            child: Text(
              label,
              style: tokens.captionStyle.copyWith(
                color: selected ? scheme.primary : scheme.onSurface,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spaceMd,
        tokens.spaceSm,
        tokens.spaceMd,
        0,
      ),
      child: Row(
        children: [
          pill('听书', !_isPodcast, () {
            if (_isPodcast) setState(() => _mode = _BrowseMode.audio);
          }),
          const SizedBox(width: 8),
          pill('播客', _isPodcast, () {
            if (!_isPodcast) setState(() => _mode = _BrowseMode.podcast);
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
    return _ChipRow(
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
    return _ChipRow(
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

/// 横向分类条：听书分类与播客频道共用同一套视觉。
class _ChipRow extends StatelessWidget {
  const _ChipRow({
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
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
        itemCount: labels.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final selected = i == selectedIndex;
          return InkWell(
            borderRadius: BorderRadius.circular(tokens.radiusPill),
            onTap: () => onSelect(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
              decoration: BoxDecoration(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.18)
                    : scheme.surfaceContainer,
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                border: Border.all(
                  color: selected
                      ? scheme.primary.withValues(alpha: 0.35)
                      : Colors.transparent,
                ),
              ),
              child: Text(
                labels[i],
                style: tokens.captionStyle.copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                  color: selected ? scheme.primary : scheme.onSurface,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

