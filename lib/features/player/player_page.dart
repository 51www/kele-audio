import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/theme/app_tokens.dart';
import '../../app/widgets/glass_panel.dart';
import '../../core/api/subtitle_source.dart';
import '../../core/domain/album.dart';
import '../../core/services/offline/offline_cache_service.dart';
import '../../core/services/player/player_service.dart';
import '../../core/services/shelf_controller.dart';
import 'transcript_body.dart';

/// 播放页（PRD §5.4）—— M2：真实播放控制。
///
/// 布局（拇指区重构）：上区「封面（默认）⇄ 文稿」二态切换（弹性高度，
/// 短屏自动压缩封面）；页面下部拇指区自上而下为——功能图标带
/// （收藏/定时/文稿/缓存/更多，无背景图标-only，语义进 tooltip，
/// 非默认状态用主色 + 状态点提示）→ 进度条 → 传输控件
/// （倍速文字居左、章节目录居右，参考同类产品播放页）。
/// 状态一律来自 [PlayerService]（唯一事实源）。
/// 播放模式不再提供页内切换，由设置页「默认播放模式」决定。
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  /// 上区视图开关：false=封面，true=文稿
  bool _showTranscript = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final player = context.watch<PlayerService>();
    final album = player.album;

    // 播客（苹果源）没有可拉取的文稿，也没有离线缓存：
    // 上区强制封面，底部工具栏里「文稿 / 缓存」两个入口整体不渲染。
    final isPodcast = album?.source == ContentSource.apple;
    final showTranscript = _showTranscript && !isPodcast;

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 液态玻璃的底：封面大幅模糊 + 主题色薄纱，玻璃才有东西可折射
          _LiquidBackdrop(
            coverUrl: album?.coverUrl,
            showArtwork: player.hasSession && !showTranscript,
          ),
          SafeArea(
            child: Column(
              children: [
                // ── 顶部极简栏：收起 + 章节进度（无标题栏，注意力留给封面） ──
                _PlayerTopBar(player: player),
                Expanded(
                  child: !player.hasSession
                      // 「播放全部」先跳转后装载：装载完成前会话尚未提交，
                      // 此时呈现装载态而非空闲态，避免页面跳转后闪过空态
                      ? (player.loading
                            ? const _LoadingView()
                            : const _IdleView())
                      : Column(
                          children: [
                            // ── 睡眠定时：开启后顶部居中显示剩余时间 ────────
                            if (player.hasSleepTimer || player.stopAtChapterEnd)
                              _SleepCountdown(player: player),

                            // ── 上区：封面（默认）⇄ 文稿 ──────────────────
                            Expanded(
                              child: showTranscript
                                  ? _TranscriptView(player: player)
                                  : _TrackPane(player: player, album: album),
                            ),

                            // ── 进度 + 传输：一块玻璃面板（进度上、控制下） ──
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.spaceMd,
                              ),
                              child: GlassPanel(
                                radius: 24,
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  8,
                                  14,
                                  12,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _ProgressBar(player: player),
                                    SizedBox(height: tokens.spaceXs),
                                    _TransportBar(player: player),
                                  ],
                                ),
                              ),
                            ),
                            SizedBox(height: tokens.spaceMd),

                            // ── 底部工具栏：一块雾面玻璃浮层，图标 + 小字 ──
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                tokens.spaceMd,
                                0,
                                tokens.spaceMd,
                                tokens.spaceSm,
                              ),
                              child: _ActionDock(
                                player: player,
                                album: album,
                                isPodcast: isPodcast,
                                showTranscript: showTranscript,
                                onToggleTranscript: () => setState(
                                  () => _showTranscript = !_showTranscript,
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _sleepLabel(PlayerService p) {
    if (p.stopAtChapterEnd) return '本章结束';
    if (!p.hasSleepTimer) return '定时';
    final m = p.sleepRemaining.inMinutes;
    final s = p.sleepRemaining.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  // ------------------------------------------------------------------ 面板

  static void _showSpeedSheet(BuildContext context, PlayerService player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // 根节点必须撑满：Wrap 只按「最宽的一行」定宽，直接当根会用内容宽度
      // 收窄整张面板（手机上看就是两侧缺一条）。竖排用 Column + 无限宽兜底。
      builder: (context) => SafeArea(
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('倍速', style: AppTokens.of(context).sectionStyle),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final v in PlayerService.speedSteps)
                      ChoiceChip(
                        label: Text('${_rateText(v)}x'),
                        selected: (v - player.rate).abs() < 0.001,
                        onSelected: (_) async {
                          await player.setRate(v);
                          if (context.mounted) Navigator.of(context).pop();
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }

  static String _rateText(double v) => v == v.roundToDouble()
      ? '${v.toInt()}'
      : v
            .toStringAsFixed(2)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');

  /// 定时关闭面板（PRD §5.4）：时长 / 本章结束 / 取消 三组语义分层——
  /// 6 个时长按 3×2 等宽网格排布（比列表更紧凑、对齐可比），
  /// 「本章结束」与「关闭定时」作为两个停止条件并排在底部。
  static void _showSleepSheet(BuildContext context, PlayerService player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final tokens = AppTokens.of(sheetContext);
        final none = !player.hasSleepTimer && !player.stopAtChapterEnd;

        Future<void> apply(Future<void> Function() task) async {
          await task();
          if (sheetContext.mounted) Navigator.of(sheetContext).pop();
        }

        return SafeArea(
          top: false,
          // 底部安全距离：避开手势条/圆角屏，内容不贴边
          minimum: const EdgeInsets.only(bottom: 12),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text('定时关闭', style: tokens.sectionStyle),
                      const Spacer(),
                      _SleepStatusPill(player: player),
                    ],
                  ),
                  const SizedBox(height: 14),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 8.0;
                      final w = (constraints.maxWidth - gap * 2) / 3;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final m in const [5, 10, 15, 30, 45, 60])
                            SizedBox(
                              width: w,
                              child: _SleepOption(
                                label: '$m 分钟',
                                selected: _sel(player, m, none),
                                onTap: () => apply(
                                  () => player.setSleepTimer(minutes: m),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _SleepOption(
                          label: '本章结束',
                          selected: player.stopAtChapterEnd,
                          onTap: () =>
                              apply(() => player.setSleepTimer(minutes: 0)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _SleepOption(
                          label: '关闭定时',
                          selected: false,
                          enabled: !none,
                          onTap: () => apply(player.cancelSleepTimer),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static bool _sel(PlayerService p, int minutes, bool none) {
    if (none || !p.hasSleepTimer || p.stopAtChapterEnd) return false;
    final diff = p.sleepRemaining.inMinutes - minutes;
    return diff == 0 || diff == -1;
  }

  /// 缓存面板：缓存本章 / 整本缓存（PRD §5.8；下载图标即入口语义）。
  static void _showCacheSheet(
    BuildContext context,
    PlayerService player,
    OfflineCacheService offline,
  ) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final tokens = AppTokens.of(sheetContext);
        final album = player.album;
        final chapter = player.currentChapter;
        final done = chapter != null && offline.isDone(chapter.id);
        final remaining = player.chapters
            .where((c) => !offline.isDone(c.id))
            .length;

        Future<void> run(Future<bool> Function() task, String toast) async {
          final ok = await task();
          if (sheetContext.mounted) Navigator.of(sheetContext).pop();
          if (!context.mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  ok ? toast : OfflineCacheService.wifiOnlyBlockedMessage,
                ),
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 240),
              ),
            );
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('缓存', style: tokens.sectionStyle),
                ),
              ),
              ListTile(
                dense: true,
                leading: Icon(
                  done ? Icons.download_done_rounded : Icons.download_rounded,
                  color: done
                      ? Theme.of(sheetContext).colorScheme.primary
                      : null,
                ),
                title: Text(done ? '本章已缓存' : '缓存本章', style: tokens.bodyStyle),
                subtitle: chapter == null
                    ? null
                    : Text(
                        chapter.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.captionStyle,
                      ),
                onTap: done || album == null || chapter == null
                    ? null
                    : () => run(
                        () => offline.cacheChapter(album, chapter),
                        '已加入缓存队列：${chapter.title}',
                      ),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.download_for_offline_outlined),
                title: Text(
                  remaining > 0 ? '整本缓存（$remaining 章待缓存）' : '整本已缓存',
                  style: tokens.bodyStyle,
                ),
                onTap: album == null || remaining == 0
                    ? null
                    : () => run(
                        () => offline.cacheAlbum(album, player.chapters),
                        '已加入缓存队列：${album.title}（$remaining 章）',
                      ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  static void _showChapterSheet(BuildContext context, PlayerService player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        builder: (context, controller) {
          final tokens = AppTokens.of(context);
          final scheme = Theme.of(context).colorScheme;
          final chapters = player.chapters;
          return ListView.builder(
            controller: controller,
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: chapters.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    '章节目录（${chapters.length}）',
                    style: tokens.sectionStyle,
                  ),
                );
              }
              final c = chapters[i - 1];
              final current = i - 1 == player.index;
              return ListTile(
                dense: true,
                selected: current,
                selectedTileColor: scheme.primary.withValues(alpha: 0.08),
                leading: Text(
                  current && player.playing
                      ? '▶'
                      : i.toString().padLeft(2, '0'),
                  style: tokens.numStyle.copyWith(
                    color: current ? scheme.primary : null,
                  ),
                ),
                title: Text(
                  c.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.bodyStyle.copyWith(
                    color: current ? scheme.primary : null,
                    fontWeight: current ? FontWeight.w700 : null,
                  ),
                ),
                trailing: Text(
                  _fmtDur(c.durationSec),
                  style: tokens.captionStyle,
                ),
                onTap: () {
                  player.playChapterAt(i - 1);
                  Navigator.of(context).pop();
                },
              );
            },
          );
        },
      ),
    );
  }

  static String _fmtDur(int sec) {
    if (sec <= 0) return '--:--';
    return fmtClock(Duration(seconds: sec));
  }
}

// ─────────────────────────────────────────────────────────────── 子部件

class _IdleView extends StatelessWidget {
  const _IdleView();

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerService>();

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: tokens.spaceLg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.headphones_rounded,
              size: 56,
              color: scheme.onSurfaceVariant,
            ),
            SizedBox(height: tokens.spaceMd),
            Text('未选择内容', style: tokens.titleStyle),
            const SizedBox(height: 6),
            Text(
              player.error ?? '在发现页点开专辑选一章开始收听；听过的专辑会在这里续播',
              textAlign: TextAlign.center,
              style: tokens.bodyStyle,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => context.go('/discover'),
              icon: const Icon(Icons.explore_outlined, size: 18),
              label: const Text('去发现页'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 装载态：会话尚未提交（取址/打开引擎中）时替代空闲态，
/// 消除「播放全部」先跳转后装载路径上的空态闪烁。
class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(strokeWidth: 2.6),
          ),
          SizedBox(height: tokens.spaceMd),
          Text(
            '正在准备播放…',
            style: tokens.bodyStyle.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 睡眠定时状态文案：「本章结束」/「剩余 m:ss」/「未开启」。
String _sleepStatusText(PlayerService p) {
  if (p.stopAtChapterEnd) return '本章结束';
  if (!p.hasSleepTimer) return '未开启';
  final r = p.sleepRemaining;
  return '剩余 ${r.inMinutes}:${(r.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// 睡眠定时剩余时间徽标（播放页顶部居中）：定时关闭开启倒计时停止时，
/// 显示「剩余 m:ss」随秒递减（数据源 [PlayerService.sleepRemaining]，每秒
/// notifyListeners 自动刷新）；「本章结束」模式显示模式文案。
class _SleepCountdown extends StatelessWidget {
  const _SleepCountdown({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final label = _sleepStatusText(player);
    return Padding(
      padding: EdgeInsets.only(top: tokens.spaceXs, bottom: tokens.spaceXs),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.alarm_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 5),
              Text(
                label,
                style: tokens.numStyle.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 定时面板头部的当前状态徽标（未开启 / 剩余 m:ss / 本章结束），
/// 与播放页顶部 [_SleepCountdown] 同一视觉语言（主色淡染胶囊 + 数字等宽）。
class _SleepStatusPill extends StatelessWidget {
  const _SleepStatusPill({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final on = player.hasSleepTimer || player.stopAtChapterEnd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: on
            ? scheme.primary.withValues(alpha: 0.12)
            : scheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        _sleepStatusText(player),
        style: tokens.numStyle.copyWith(
          color: on ? scheme.primary : scheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 定时面板选项按钮：胶囊形、高度 40、圆角/配色沿用主题 token——
/// 选中态主色淡染底 + 主色描边与文字 + 对勾，未选中态纸面淡底 + 发丝描边；
/// 禁用态（已关闭定时时点「关闭定时」）降透明度且不响应点击。
class _SleepOption extends StatelessWidget {
  const _SleepOption({
    required this.label,
    required this.selected,
    required this.onTap,
    this.enabled = true,
  });

  static const double height = 40;

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final Color fg = !enabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
        : selected
        ? scheme.primary
        : scheme.onSurface;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.14)
          : scheme.onSurface.withValues(alpha: 0.05),
      shape: StadiumBorder(
        side: BorderSide(
          color: selected
              ? scheme.primary.withValues(alpha: 0.45)
              : tokens.hairlineColor,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: SizedBox(
          height: height,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (selected) ...[
                Icon(Icons.check_rounded, size: 14, color: fg),
                SizedBox(width: tokens.spaceXs),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.bodyStyle.copyWith(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 播放页底：封面大幅模糊 + 主题色薄纱。
///
/// 液态玻璃成立的前提是「背后有内容」：拿专辑封面做全屏虚化，
/// 再盖一层 surface 薄纱压住花哨度，保证墨色文字在任何封面上都读得清。
/// 封面缺失/拉取失败（Web 常见）时只剩主题渐变，不影响可读性。
class _LiquidBackdrop extends StatelessWidget {
  const _LiquidBackdrop({required this.coverUrl, required this.showArtwork});

  final String? coverUrl;

  /// 只看封面时铺图片；切到文稿视图就退回纯渐变，避免文字压花纹
  final bool showArtwork;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final url = coverUrl ?? '';
    final withArt = showArtwork && url.isNotEmpty;
    // 深色主题下薄纱要更厚：黑色压亮色封面容易发浊，压深反而更干净
    final dark = scheme.brightness == Brightness.dark;
    final veil = dark ? [0.74, 0.82, 0.90] : [0.52, 0.62, 0.78];

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(gradient: tokens.cardGradient),
        ),
        if (withArt)
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 32, sigmaY: 32),
            child: Builder(
              builder: (context) {
                final art = Image.network(
                  url,
                  fit: BoxFit.cover,
                  // 失败即静默退回渐变（不抛错、不占位）
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                );
                if (!dark) return art;
                // 深色底上去饱和：亮色封面在近黑背景里会发灰绿，抽掉饱和度才干净
                return ColorFiltered(
                  colorFilter: const ColorFilter.mode(
                    Color(0xFF808080),
                    BlendMode.saturation,
                  ),
                  child: art,
                );
              },
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                scheme.surface.withValues(alpha: withArt ? veil[0] : 1.0),
                scheme.surface.withValues(alpha: withArt ? veil[1] : 1.0),
                scheme.surface.withValues(alpha: withArt ? veil[2] : 1.0),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 顶部极简栏：左侧收起、中间「第 x / y 章」，右侧只有 debug 构建的演练菜单。
class _PlayerTopBar extends StatelessWidget {
  const _PlayerTopBar({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final total = player.chapters.length;
    final meta = player.hasSession && total > 1
        ? '第 ${player.index + 1} / $total 章'
        : '正在播放';

    return SizedBox(
      height: 52,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            tooltip: '收起',
            onPressed: () {
              // go_router 栈：push 进入时弹回来源页；直达 /player 无栈可弹时兜底回发现页
              if (context.canPop()) {
                context.pop();
              } else {
                context.go('/discover');
              }
            },
          ),
          Expanded(
            child: Text(
              meta,
              textAlign: TextAlign.center,
              style: tokens.captionStyle.copyWith(
                letterSpacing: 0.6,
                fontSize: 11.5,
              ),
            ),
          ),
          // 演练菜单：debug/profile 构建可见（release 不出现）
          if (!kReleaseMode)
            PopupMenuButton<String>(
              tooltip: '验收演练',
              iconSize: 20,
              icon: const Icon(Icons.bug_report_outlined),
              onSelected: (v) {
                if (v != 'expire') return;
                player.debugExpireCurrentUrl();
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    const SnackBar(content: Text('P-05 演练：已作废当前地址，观察自动重取续播')),
                  );
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'expire', child: Text('模拟地址失效（P-05 演练）')),
              ],
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }
}

/// 上区：大封面 + 专辑/章节标题（章节行右侧是「目录」入口）。
///
/// 封面按可用高度弹性收缩（短屏不挤压下方控件），宽度上限由页面边距决定。
class _TrackPane extends StatelessWidget {
  const _TrackPane({required this.player, required this.album});

  final PlayerService player;
  final Album? album;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final chapter = player.currentChapter;
    final total = player.chapters.length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final coverSize = math
            .min(constraints.maxWidth * 0.82, constraints.maxHeight * 0.60)
            .clamp(140.0, 300.0)
            .toDouble();
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.spaceLg),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _Cover(
                    coverUrl: album?.coverUrl ?? '',
                    size: coverSize,
                  ),
                  SizedBox(height: tokens.spaceLg),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              album?.title ?? '未选择内容',
                              style: tokens.titleStyle.copyWith(fontSize: 19),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              chapter?.title ?? '准备播放',
                              style: tokens.captionStyle.copyWith(
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (total > 1)
                        IconButton(
                          onPressed: () => _PlayerPageState._showChapterSheet(
                            context,
                            player,
                          ),
                          tooltip: '章节目录（$total）',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.queue_music_rounded,
                            size: 22,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  if (player.error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      player.error!,
                      style: tokens.captionStyle.copyWith(color: scheme.error),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 上区文稿视图：顶端固定「专辑 + 章节」标题，下方整段滚动展示本章文稿。
///
/// **跟随播放进度高亮**：当前句高亮 + 自动滚动跟随，逻辑见
/// [TranscriptBody]（`transcript_body.dart`）；仍保持仅浏览的 PRD 收口：
/// 点击句子不 seek。
/// 数据源 [SubtitleSource]（按 `bvid:cid` 内存缓存）；加载中转圈，
/// 无字幕 / 拉取失败统一显示「本章暂无文稿」空态，不影响播放主链路。
class _TranscriptView extends StatefulWidget {
  const _TranscriptView({required this.player});

  final PlayerService player;

  @override
  State<_TranscriptView> createState() => _TranscriptViewState();
}

class _TranscriptViewState extends State<_TranscriptView> {
  /// null = 加载中；空列表 = 本章无文稿
  List<SubtitleCue>? _cues;

  /// 已完成加载的章节键（`bvid:cid`），用于切章重载与丢弃过期响应
  String? _loadedKey;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切章后重新拉取（同章命中内存缓存，直接返回）
    if (_chapterKey != _loadedKey) _load();
  }

  String? get _chapterKey {
    final c = widget.player.currentChapter;
    if (c == null || c.bvid.isEmpty || c.cid <= 0) return null;
    return '${c.bvid}:${c.cid}';
  }

  Future<void> _load() async {
    final chapter = widget.player.currentChapter;
    final key = _chapterKey;
    _loadedKey = key;
    if (chapter == null || key == null) {
      setState(() => _cues = const []);
      return;
    }
    setState(() => _cues = null);
    try {
      final cues = await context.read<SubtitleSource>().fetch(
            bvid: chapter.bvid,
            cid: chapter.cid,
          );
      // 已切章 / 页面已销毁：丢弃过期响应
      if (!mounted || _chapterKey != key) return;
      setState(() => _cues = cues);
    } catch (_) {
      if (!mounted || _chapterKey != key) return;
      setState(() => _cues = const []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final album = widget.player.album;
    final chapter = widget.player.currentChapter;

    return Column(
      children: [
        // ── 顶端固定标题（不随文稿滚动） ──
        Padding(
          padding: EdgeInsets.only(top: tokens.spaceXs, bottom: tokens.spaceSm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                album?.title ?? '未选择内容',
                style: tokens.titleStyle,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                chapter?.title ?? '准备播放',
                style: tokens.captionStyle,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        // ── 文稿正文（可滚动） ──
        Expanded(child: _buildBody(tokens, Theme.of(context).colorScheme)),
      ],
    );
  }

  Widget _buildBody(AppTokens tokens, ColorScheme scheme) {
    final cues = _cues;
    if (cues == null) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (cues.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_rounded,
              size: 40,
              color: scheme.onSurfaceVariant,
            ),
            SizedBox(height: tokens.spaceSm),
            Text('本章暂无文稿', style: tokens.bodyStyle),
            const SizedBox(height: 4),
            Text('该章节没有可用的字幕内容', style: tokens.captionStyle),
          ],
        ),
      );
    }
    // 跟随播放进度高亮 + 自动滚动（key 含章节：切章时走全新 State，
    // 高亮/滚动/测高缓存一并重建）
    return TranscriptBody(
      key: ValueKey(_loadedKey),
      cues: cues,
      positionTick: widget.player.positionTick,
    );
  }
}

/// 播放页封面。
///
/// 视觉语言（沿用当前主题配色，仅移植提示词的光影/质感/构图/氛围）：
/// 米白大圆角卡片承载核心视觉（封面图），柔光弥漫无硬阴影、边缘柔和不割裂；
/// 封面缺失时以「纸感卡片 + 琥珀→焦糖渐变插画（羽毛意象）+ 同色系虚化书本」
/// 营造纵深与治愈纸质人文氛围，渐变插画为全画面唯一高饱和焦点。
class _Cover extends StatelessWidget {
  const _Cover({required this.coverUrl, this.size = 230});

  final String coverUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = AppTokens.of(context);
    final radius = tokens.radiusLg; // 大圆角

    // 柔光弥漫：无硬偏移、低浓度暖色弥散投影
    final softGlow = BoxShadow(
      color: scheme.primary.withValues(alpha: 0.20),
      blurRadius: 40,
      spreadRadius: -8,
      offset: Offset.zero,
    );

    // 核心视觉：封面图或纸感插画占位
    // 地址归一兜底：历史/系列专辑可能是 `//` 协议相对或明文 HTTP（Android 会拒绝加载）
    final url = Album.normalizeCover(coverUrl);
    final Widget visual;
    if (url.isEmpty) {
      visual = _CoverPlaceholder(size: size, scheme: scheme, tokens: tokens);
    } else {
      final decodeWidth = (size * MediaQuery.devicePixelRatioOf(context))
          .round();
      visual = Stack(
        fit: StackFit.expand,
        children: [
          Image.network(
            url,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: decodeWidth,
            errorBuilder: (_, _, _) =>
                _CoverPlaceholder(size: size, scheme: scheme, tokens: tokens),
          ),
          // 底部同色系虚化书本：纵深与场景沉浸
          Align(
            alignment: const Alignment(0.92, 0.96),
            child: Transform.rotate(
              angle: 0.1,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 9, sigmaY: 9),
                child: _buildBookStack(size, radius, scheme, tokens),
              ),
            ),
          ),
          // 卡片微微泛暖光：顶光 + 底晕，边缘柔和不割裂
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  scheme.primary.withValues(alpha: 0.12),
                  Colors.transparent,
                  scheme.secondary.withValues(alpha: 0.14),
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
            ),
          ),
        ],
      );
    }

    // 米白大圆角卡片承载核心视觉
    return SizedBox(
      width: size,
      height: size,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [softGlow],
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          // 极浅暖光描边，避免边缘割裂
          border: Border.all(
            color: scheme.primary.withValues(alpha: 0.14),
            width: 1.5,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: visual,
        ),
      ),
    );
  }
}

/// 封面缺失时的纸感插画占位：暖奶油米白卡片 + 琥珀→焦糖渐变羽毛意象 +
/// 同色系虚化书本，营造温暖沉静的纸质人文氛围。
class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder({
    required this.size,
    required this.scheme,
    required this.tokens,
  });

  final double size;
  final ColorScheme scheme;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) {
    final radius = tokens.radiusLg;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: tokens.cardGradient, // 米白纸感微渐变
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 纸感暖光：柔和顶光，无硬阴影
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.2, -0.35),
                radius: 1.15,
                colors: [
                  scheme.primary.withValues(alpha: 0.10),
                  Colors.transparent,
                ],
              ),
            ),
          ),
          // 虚化衬托物：堆叠书本（同色系），营造纵深
          Align(
            alignment: const Alignment(0.95, 0.98),
            child: Transform.rotate(
              angle: 0.12,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                child: _buildBookStack(size, radius, scheme, tokens),
              ),
            ),
          ),
          // 核心元素：琥珀橙/焦糖棕渐变插画（羽毛意象）唯一的焦点
          Center(child: _buildFeather(size, scheme, tokens)),
          // 顶部柔光弥漫，画面干净通透
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: 0.20),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 同色系虚化「堆叠书本」衬托物，低浓度营造纵深。
Widget _buildBookStack(
  double size,
  double radius,
  ColorScheme scheme,
  AppTokens tokens,
) {
  final book = (double w, double h, Color c) => Container(
    width: w,
    height: h,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius * 0.4),
      color: c,
    ),
  );
  return SizedBox(
    width: size * 0.52,
    height: size * 0.52,
    child: Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Positioned(
          bottom: 0,
          left: size * 0.03,
          child: book(
            size * 0.44,
            size * 0.11,
            scheme.secondary.withValues(alpha: 0.16),
          ),
        ),
        Positioned(
          bottom: size * 0.06,
          left: size * 0.07,
          child: book(
            size * 0.38,
            size * 0.10,
            scheme.primary.withValues(alpha: 0.14),
          ),
        ),
      ],
    ),
  );
}

/// 核心插画：琥珀→焦糖渐变「羽毛」意象（羽片 + 羽轴 + 顶部柔光高光），
/// 为全画面唯一高饱和焦点；羽轴用深棕炭灰细线点缀，克制不抢戏。
Widget _buildFeather(double size, ColorScheme scheme, AppTokens tokens) {
  final h = size * 0.52;
  final w = size * 0.17;
  return SizedBox(
    height: h,
    width: w,
    child: Stack(
      alignment: Alignment.center,
      children: [
        // 羽片：渐变胶囊，微微倾斜
        Transform.rotate(
          angle: -0.16,
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(w),
              gradient: tokens.accentGradient, // 琥珀橙 → 焦糖棕
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.28),
                  blurRadius: 20,
                  spreadRadius: -4,
                ),
              ],
            ),
          ),
        ),
        // 羽轴：深棕炭灰细线
        Container(
          width: 2,
          height: h * 0.9,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(2),
            color: scheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
        // 顶部柔光高光
        Positioned(
          top: h * 0.07,
          child: Container(
            width: w * 0.5,
            height: h * 0.28,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(w),
              color: Colors.white.withValues(alpha: 0.4),
            ),
          ),
        ),
      ],
    ),
  );
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final busy = player.loading || player.recovering;
    final IconData icon;
    if (busy) {
      icon = Icons.hourglass_top_rounded;
    } else if (player.buffering) {
      icon = Icons.wifi_tethering_rounded;
    } else {
      icon = player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded;
    }
    return FilledButton(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.all(0),
        minimumSize: const Size(72, 72),
        // 雾面极简：主按钮用 22 圆角的圆角方形，不用正圆
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
        ),
      ),
      onPressed: busy ? null : player.toggle,
      child: busy
          ? const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            )
          : Icon(icon, size: 42),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            activeTrackColor: scheme.primary,
            inactiveTrackColor: tokens.hairlineColor,
            thumbColor: scheme.primary,
            overlayColor: scheme.primary.withValues(alpha: 0.12),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            trackShape: const RoundedRectSliderTrackShape(),
          ),
          child: ValueListenableBuilder<Duration>(
            valueListenable: player.positionTick,
            builder: (context, pos, _) {
              final total = player.duration.inMilliseconds;
              final value = total <= 0
                  ? 0.0
                  : (pos.inMilliseconds / total).clamp(0.0, 1.0);
              return Slider(
                value: value,
                onChanged: total <= 0
                    ? null
                    : (v) {
                        player.seek(
                          Duration(milliseconds: (v * total).round()),
                        );
                      },
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ValueListenableBuilder<Duration>(
                valueListenable: player.positionTick,
                builder: (context, pos, _) =>
                    Text(fmtClock(pos), style: tokens.numStyle),
              ),
              Text(fmtClock(player.duration), style: tokens.numStyle),
            ],
          ),
        ),
      ],
    );
  }
}

/// 传输控件：上一章 / 播放 / 下一章，居中一条，不做两侧夹带。
class _TransportBar extends StatelessWidget {
  const _TransportBar({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          onPressed: player.hasPrev ? player.previous : null,
          tooltip: '上一章',
          iconSize: 32,
          color: scheme.onSurfaceVariant,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        const SizedBox(width: 24),
        _PlayButton(player: player),
        const SizedBox(width: 24),
        IconButton(
          onPressed: player.hasNext ? player.next : null,
          tooltip: '下一章',
          iconSize: 32,
          color: scheme.onSurfaceVariant,
          icon: const Icon(Icons.skip_next_rounded),
        ),
      ],
    );
  }
}

/// 底部工具栏：一块雾面玻璃浮层，图标在上、小字在下（收藏 / 定时 /
/// 倍速 / 文稿 / 缓存 / 更多）。
///
/// 播客没有文稿与离线缓存，两个入口整体不渲染，其余按剩余宽度均分。
/// 非默认状态（已收藏 / 定时中 / 非 1 倍速 / 文稿视图 / 已缓存）图标着主色。
class _ActionDock extends StatelessWidget {
  const _ActionDock({
    required this.player,
    required this.album,
    required this.isPodcast,
    required this.showTranscript,
    required this.onToggleTranscript,
  });

  final PlayerService player;
  final Album? album;
  final bool isPodcast;
  final bool showTranscript;
  final VoidCallback onToggleTranscript;

  @override
  Widget build(BuildContext context) {
    final shelf = context.watch<ShelfController>();
    final offline = context.watch<OfflineCacheService>();
    final a = album;
    final inShelf = a != null && shelf.has(a.id);
    final sleepOn = player.hasSleepTimer || player.stopAtChapterEnd;
    final chapter = player.currentChapter;
    final cached = chapter != null && offline.isDone(chapter.id);

    return GlassPanel(
      radius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        children: [
          _DockButton(
            icon: inShelf ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            label: inShelf ? '已收藏' : '收藏',
            active: inShelf,
            onTap: () async {
              if (a == null) return;
              final wasIn = shelf.has(a.id);
              await shelf.toggle(a.id);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text(
                      wasIn ? '已移出书架：${a.title}' : '已加入书架：${a.title}',
                    ),
                    // 避让底部工具栏，不遮挡进度条/传输控件
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 140),
                  ),
                );
            },
          ),
          _DockButton(
            icon: Icons.alarm_rounded,
            label: _PlayerPageState._sleepLabel(player),
            active: sleepOn,
            onTap: () => _PlayerPageState._showSleepSheet(context, player),
          ),
          _DockButton(
            icon: Icons.speed_rounded,
            label: '${_PlayerPageState._rateText(player.rate)}x',
            active: (player.rate - 1.0).abs() > 0.001,
            onTap: () => _PlayerPageState._showSpeedSheet(context, player),
          ),
          if (!isPodcast)
            _DockButton(
              icon: Icons.menu_book_rounded,
              label: showTranscript ? '封面' : '文稿',
              active: showTranscript,
              onTap: onToggleTranscript,
            ),
          if (!isPodcast)
            _DockButton(
              icon: cached
                  ? Icons.download_done_rounded
                  : Icons.download_rounded,
              label: cached ? '已缓存' : '缓存',
              active: cached,
              onTap: () =>
                  _PlayerPageState._showCacheSheet(context, player, offline),
            ),
          _DockMenu(album: album),
        ],
      ),
    );
  }
}

/// 工具栏单项：48 高、图标 + 10.5px 标签，点击热区铺满等分格。
class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: _DockContent(icon: icon, label: label, active: active),
      ),
    );
  }
}

/// 更多入口：纵向三点 → 弹出菜单（暂含「查看专辑」），不打断播放。
class _DockMenu extends StatelessWidget {
  const _DockMenu({required this.album});

  final Album? album;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: PopupMenuButton<String>(
        tooltip: '更多',
        padding: EdgeInsets.zero,
        onSelected: (v) {
          if (v != 'album') return;
          final id = album?.id;
          if (id == null) return;
          // push 压栈：看完专辑可返回播放页，播放全程不断
          context.push('/album/$id');
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'album',
            enabled: album != null,
            child: const Text('查看专辑'),
          ),
        ],
        child: const _DockContent(
          icon: Icons.more_horiz_rounded,
          label: '更多',
        ),
      ),
    );
  }
}

class _DockContent extends StatelessWidget {
  const _DockContent({
    required this.icon,
    required this.label,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final color = active ? scheme.primary : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.captionStyle.copyWith(
              fontSize: 10.5,
              height: 1.1,
              color: color,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// 时长格式化（导出给 MiniPlayer / 详情页复用）
String fmtClock(Duration d) {
  if (d < Duration.zero) return '00:00';
  final total = d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}
