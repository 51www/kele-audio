import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/layout.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/glass_panel.dart';
import '../../core/api/subtitle_source.dart';
import '../../core/domain/album.dart';
import '../../core/domain/playback.dart';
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
/// （面板内左右对称：左侧播放模式、右侧章节目录，中间三颗传输键）。
/// 状态一律来自 [PlayerService]（唯一事实源）。
/// 播放模式在播放页手动轮换（顺序 / 列表循环 / 单曲循环），随会话持久化。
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
          // 宽屏下把播放器主体收窄居中，避免进度条/工具栏被拉成通栏。
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: sideInsetFor(MediaQuery.sizeOf(context).width, 680),
            ),
            child: SafeArea(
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
          ),
        ],
      ),
    );
  }

  static String _sleepLabel(PlayerService p) {
    if (p.stopAtChapterEnd) return '本章结束';
    if (!p.hasSleepTimer) return '定时';
    return _sleepClock(p.sleepRemaining);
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

  /// 定时关闭面板（PRD §5.4）：预设 / 自定义 / 本章结束 / 关闭 四组语义——
  /// 预设 5·10·15·30·60 排成 3×2 网格（第六格是「自定义」入口），
  /// 「本章结束」与「关闭定时」作为两个停止条件并排在底部。
  static void _showSleepSheet(BuildContext context, PlayerService player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // 展开「自定义」后内容高于默认的 9/16 上限，需要自己控高（见下）
      isScrollControlled: true,
      builder: (_) => _SleepSheet(player: player),
    );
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
      builder: (context) => _ChapterSheet(player: player),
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
            style: tokens.bodyStyle.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 睡眠定时状态文案：「本章结束」/「剩余 m:ss」/「未开启」。
/// 倒计时文案：≥1 小时用 h:mm:ss，否则 m:ss。
///
/// 自定义时长上限放到 180 分钟后，`179:57` 这种写法读起来像分钟数爆表，
/// 超过一小时就该带上小时位。
String _sleepClock(Duration r) {
  final s = (r.inSeconds % 60).toString().padLeft(2, '0');
  if (r.inHours >= 1) {
    final m = (r.inMinutes % 60).toString().padLeft(2, '0');
    return '${r.inHours}:$m:$s';
  }
  return '${r.inMinutes}:$s';
}

String _sleepStatusText(PlayerService p) {
  if (p.stopAtChapterEnd) return '本章结束';
  if (!p.hasSleepTimer) return '未开启';
  return '剩余 ${_sleepClock(p.sleepRemaining)}';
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

/// 定时关闭面板主体（独立 StatefulWidget 只为保存「自定义时长」这一个状态）。
///
/// 交互设计：
/// 1. 预设时长仍是点击即生效（3×2 网格，省一次确认）；
/// 2. 第六格「自定义」展开成**一行**输入条：数字框（1–180）+「开始」，
///    只占 48 px 高，预设网格和底部两个停止条件都留在首屏内；
/// 3. 展开即聚焦并全选，直接敲数字、回车（或点「开始」）就生效；
/// 4. 已经用自定义时长计时中再次打开，面板默认展开并回填剩余分钟；
/// 5. 只有输入合法才点亮「开始」，越界不静默夹值，避免「以为设了 300」。
class _SleepSheet extends StatefulWidget {
  const _SleepSheet({required this.player});

  final PlayerService player;

  /// 预设档位（45 分钟已按用户要求移除，改由自定义承载，且作为自定义默认值）。
  static const List<int> presets = [5, 10, 15, 30, 60];

  static const int customMin = 1;
  static const int customMax = 180;
  static const int customDefault = 45;

  @override
  State<_SleepSheet> createState() => _SleepSheetState();
}

class _SleepSheetState extends State<_SleepSheet> {
  bool _customOpen = false;
  late final TextEditingController _input;
  final FocusNode _inputFocus = FocusNode();

  PlayerService get _player => widget.player;

  @override
  void initState() {
    super.initState();
    final running = _player.hasSleepTimer && !_player.stopAtChapterEnd;
    final minutes = _player.sleepRemaining.inMinutes;
    final isCustom =
        running && !_SleepSheet.presets.any((m) => (m - minutes).abs() <= 1);
    if (isCustom) _customOpen = true;
    _input = TextEditingController(
      text: '${isCustom ? _clamp(minutes) : _SleepSheet.customDefault}',
    );
    if (isCustom) {
      // 已经用自定义时长计时中：展开即全选，直接输入就能改
      _input.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _input.text.length,
      );
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  static int _clamp(int minutes) =>
      minutes.clamp(_SleepSheet.customMin, _SleepSheet.customMax);

  /// 输入框当前值（空/非法时返回 null，用于禁用「开始」）。
  int? get _typed {
    final value = int.tryParse(_input.text.trim());
    if (value == null) return null;
    return value >= _SleepSheet.customMin && value <= _SleepSheet.customMax
        ? value
        : null;
  }

  void _openCustom() {
    setState(() => _customOpen = true);
    // 展开后立刻聚焦：手输数字是最短路径，不必再点一次输入框
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
      _input.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _input.text.length,
      );
    });
  }

  /// 「自定义」是否正在计时（剩余时长不等于任何预设档位）。
  bool get _customRunning {
    if (!_player.hasSleepTimer || _player.stopAtChapterEnd) return false;
    final minutes = _player.sleepRemaining.inMinutes;
    return !_SleepSheet.presets.any((m) => (m - minutes).abs() <= 1);
  }

  Future<void> _apply(Future<void> Function() task) async {
    await task();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final player = _player;
    final none = !player.hasSleepTimer && !player.stopAtChapterEnd;

    return SafeArea(
      top: false,
      // 底部安全距离：避开手势条/圆角屏，内容不贴边
      minimum: const EdgeInsets.only(bottom: 12),
      child: ConstrainedBox(
        // 最高 86% 屏高：自定义面板展开也能一屏看完，再高才滚动
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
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
                        for (final m in _SleepSheet.presets)
                          SizedBox(
                            width: w,
                            child: _SleepOption(
                              label: '$m 分钟',
                              selected: _isPreset(player, m, none),
                              onTap: () => _apply(
                                () => player.setSleepTimer(minutes: m),
                              ),
                            ),
                          ),
                        SizedBox(
                          width: w,
                          child: _SleepOption(
                            label: '自定义',
                            selected: _customRunning,
                            trailingIcon: _customOpen
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            onTap: () => _customOpen
                                ? setState(() => _customOpen = false)
                                : _openCustom(),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                if (_customOpen) ...[
                  const SizedBox(height: 10),
                  _buildCustomPanel(tokens),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _SleepOption(
                        label: '本章结束',
                        selected: player.stopAtChapterEnd,
                        onTap: () =>
                            _apply(() => player.setSleepTimer(minutes: 0)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _SleepOption(
                        label: '关闭定时',
                        selected: false,
                        enabled: !none,
                        onTap: () => _apply(player.cancelSleepTimer),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 自定义时长面板：一行搞定——标签 + 数字输入 + 「开始」。
  ///
  /// 交互取舍：滚轮虽然「像电子钟」，但占掉 200+ px。改成手输后整块只有
  /// 44 px 高，预设网格与「本章结束 / 关闭定时」都在首屏内，不用滚动。
  /// 输入限制在 1–180 分钟纯数字；为空或越界时「开始」置灰，不会静默夹值。
  Widget _buildCustomPanel(AppTokens tokens) {
    final scheme = Theme.of(context).colorScheme;
    final minutes = _typed;
    // 输空或越界：边框转成 error 色、单位位置换成范围提示，比只置灰按钮更明确
    final invalid = minutes == null;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.hairlineColor),
      ),
      child: Row(
        children: [
          Text(
            '自定义',
            style: tokens.captionStyle.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 62,
            height: 34,
            child: TextField(
              controller: _input,
              focusNode: _inputFocus,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              textInputAction: TextInputAction.done,
              maxLength: 3,
              // 只留数字：中文输入法/粘贴带单位也不会污染
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(3),
              ],
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submitCustom(),
              style: tokens.numStyle.copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
              cursorHeight: 18,
              decoration: InputDecoration(
                counterText: '',
                isDense: true,
                contentPadding: EdgeInsets.zero,
                filled: true,
                fillColor: scheme.surface.withValues(alpha: 0.7),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(
                    color: invalid
                        ? scheme.error.withValues(alpha: 0.45)
                        : tokens.hairlineColor,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(
                    color: scheme.primary.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            invalid ? '1–180 分钟' : '分钟',
            style: tokens.captionStyle.copyWith(
              fontSize: invalid ? 11 : null,
              color: invalid ? scheme.error.withValues(alpha: 0.85) : null,
            ),
          ),
          const Spacer(),
          SizedBox(
            height: 34,
            child: FilledButton(
              onPressed: minutes == null ? null : _submitCustom,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('开始'),
            ),
          ),
        ],
      ),
    );
  }

  void _submitCustom() {
    final minutes = _typed;
    if (minutes == null) return;
    _apply(() => _player.setSleepTimer(minutes: minutes));
  }

  /// 预设档位选中判定：倒计时每秒在减，允许 1 分钟误差。
  static bool _isPreset(PlayerService p, int minutes, bool none) {
    if (none || !p.hasSleepTimer || p.stopAtChapterEnd) return false;
    final diff = p.sleepRemaining.inMinutes - minutes;
    return diff == 0 || diff == -1;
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
    this.trailingIcon,
  });

  static const double height = 40;

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  /// 尾部小图标（仅「自定义」用：展开/收起提示；选中对勾优先级更高）。
  final IconData? trailingIcon;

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
              if (trailingIcon != null) ...[
                const SizedBox(width: 2),
                Icon(trailingIcon, size: 16, color: fg.withValues(alpha: 0.7)),
              ],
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
        DecoratedBox(decoration: BoxDecoration(gradient: tokens.cardGradient)),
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

/// 上区：大封面 + 专辑/章节标题（「目录」入口已移到下方传输面板右侧）。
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
                  _Cover(coverUrl: album?.coverUrl ?? '', size: coverSize),
                  SizedBox(height: tokens.spaceLg),
                  Column(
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

/// 章节目录面板：排序口径与专辑页一致（按章节自然序），并支持正序 / 倒序切换。
///
/// 播客默认倒序（最新一集在最上面，与专辑页默认一致），听书默认正序。
/// **只影响目录的展示顺序，不动播放队列**：点哪集播哪集，上一章 / 下一章
/// 仍按入队时的顺序走，避免中途改序把「下一章」语义悄悄改掉。
class _ChapterSheet extends StatefulWidget {
  const _ChapterSheet({required this.player});

  final PlayerService player;

  @override
  State<_ChapterSheet> createState() => _ChapterSheetState();
}

class _ChapterSheetState extends State<_ChapterSheet> {
  /// 单集列表的默认朝向：播客按发布时间倒序听，听书按章节正序听
  late bool _descending =
      widget.player.album?.source == ContentSource.apple;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final session = widget.player.chapters;
    // 自然序（章节号从小到大）；会话可能本来就是倒序入队的，这里统一口径
    final natural = [...session]..sort((a, b) => a.index.compareTo(b.index));
    final list = _descending ? natural.reversed.toList() : natural;
    final currentId = widget.player.currentChapter?.id;
    final playing = widget.player.playing;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      builder: (context, controller) => ListView.builder(
        controller: controller,
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: list.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '章节目录（${list.length}）',
                      style: tokens.sectionStyle,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => setState(() => _descending = !_descending),
                    icon: const Icon(Icons.swap_vert_rounded, size: 18),
                    label: Text(_descending ? '倒序' : '正序'),
                  ),
                ],
              ),
            );
          }
          final c = list[i - 1];
          final current = c.id == currentId;
          return ListTile(
            dense: true,
            selected: current,
            selectedTileColor: scheme.primary.withValues(alpha: 0.08),
            leading: Text(
              current && playing
                  ? '▶'
                  : (c.index + 1).toString().padLeft(2, '0'),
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
              _PlayerPageState._fmtDur(c.durationSec),
              style: tokens.captionStyle,
            ),
            onTap: () {
              // 按 id 回查会话下标：目录可能被反转，不能拿显示序号当队列下标
              final at = session.indexWhere((e) => e.id == c.id);
              if (at >= 0) widget.player.playChapterAt(at);
              Navigator.of(context).pop();
            },
          );
        },
      ),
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

    // 核心视觉：封面图；缺失/失败时用同一张纸感占位（assets 里的耳机扉页）
    // 地址归一兜底：历史/系列专辑可能是 `//` 协议相对或明文 HTTP（Android 会拒绝加载）
    final url = Album.normalizeCover(coverUrl);
    final Widget placeholder = const Image(
      image: AssetImage('assets/images/cover_placeholder.png'),
      fit: BoxFit.cover,
    );
    final Widget visual;
    if (url.isEmpty) {
      visual = placeholder;
    } else {
      final decodeWidth = (size * MediaQuery.devicePixelRatioOf(context))
          .round();
      visual = Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: decodeWidth,
        errorBuilder: (_, _, _) => placeholder,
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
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

/// 传输控件：播放模式（左）/ 上一章 / 播放 / 下一章 / 目录（右）。
///
/// 两侧用等分的 Expanded 承载，模式与目录两颗图标在面板里左右对称，
/// 中间三颗传输键始终落在面板正中。
class _TransportBar extends StatelessWidget {
  const _TransportBar({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = player.chapters.length;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _ModeButton(player: player),
          ),
        ),
        IconButton(
          onPressed: player.hasPrev ? player.previous : null,
          tooltip: '上一章',
          iconSize: 32,
          color: scheme.onSurfaceVariant,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        const SizedBox(width: 16),
        _PlayButton(player: player),
        const SizedBox(width: 16),
        IconButton(
          onPressed: player.hasNext ? player.next : null,
          tooltip: '下一章',
          iconSize: 32,
          color: scheme.onSurfaceVariant,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: total > 1
                ? IconButton(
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
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}

/// 播放模式：点一下在「顺序播放 → 列表循环 → 单曲循环」间轮换。
///
/// 非顺序播放时图标着主色，并叠一个小状态点，避免用户忘记当前模式。
class _ModeButton extends StatelessWidget {
  const _ModeButton({required this.player});

  final PlayerService player;

  static const List<PlayMode> _order = [
    PlayMode.sequential,
    PlayMode.loopAll,
    PlayMode.loopOne,
  ];

  static IconData _iconOf(PlayMode mode) => switch (mode) {
        PlayMode.sequential => Icons.playlist_play_rounded,
        PlayMode.loopAll => Icons.repeat_rounded,
        PlayMode.loopOne => Icons.repeat_one_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mode = player.mode;
    final active = mode != PlayMode.sequential;

    Future<void> cycle() async {
      final next = _order[(_order.indexOf(mode) + 1) % _order.length];
      await player.setMode(next);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('播放模式：${next.label}'),
            duration: const Duration(milliseconds: 1200),
            behavior: SnackBarBehavior.floating,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 220),
          ),
        );
    }

    return IconButton(
      onPressed: cycle,
      tooltip: '播放模式：${mode.label}',
      visualDensity: VisualDensity.compact,
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            _iconOf(mode),
            size: 22,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
          ),
          if (active)
            Positioned(
              right: -2,
              top: -1,
              child: Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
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
            icon: inShelf
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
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
        child: const _DockContent(icon: Icons.more_horiz_rounded, label: '更多'),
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
