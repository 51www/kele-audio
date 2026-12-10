import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/reader_book.dart';
import '../player/audio_focus.dart';
import '../player/media_bridge.dart';
import '../player/playback_arbiter.dart';
import '../reader/book_store.dart';
import '../reader/epub_chapter_text.dart';
import '../reader/reader_activity_store.dart';
import '../reader/reader_bridge.dart';
import 'tts_engine.dart';
import 'tts_settings_store.dart';
import 'tts_text_splitter.dart';

/// 阅读页提供给 TTS 的端口：取段落、高亮、读取当前位置。
abstract class TtsReaderPort {
  /// 当前渲染章节索引。
  Future<int> currentChapter();

  /// 确保指定章节已渲染并提取正文段落（纯文本）。
  Future<List<String>> paragraphsOf(int chapterIndex);

  /// 只读「已经就绪」的章节正文，未就绪返回 null；实现**不得触发章节导航**。
  /// 供后台预热使用：预热是锦上添花，绝不能把用户正在读/正在翻的那一页拽走。
  Future<List<String>?> readyParagraphs(int chapterIndex) async => null;

  /// 高亮指定段落；给定 [startChar]/[endChar] 时只高亮段内这一区间（一两句）。
  /// [scroll] 为 true 时同时滚动到该段。
  Future<void> highlight(
    int paragraphIndex, {
    bool scroll = true,
    int? startChar,
    int? endChar,
  });

  Future<void> clearHighlight();

  /// 当前可见区域内的段落序号（取不到返回 0）。
  Future<int> visibleParagraph();

  /// 当前可见段落；判定不出来返回 null，避免调用方误当成「章首第 0 段」。
  /// 默认沿用旧接口，阅读页会覆盖为 strict 实现。
  Future<int?> visibleParagraphStrict() async => visibleParagraph();

  /// 当前页第一句的锚点（段落 + 段内字符起点）；默认不支持，阅读页覆盖。
  Future<ReaderSentenceAnchor?> firstVisibleSentence({
    int? expectedChapter,
  }) async =>
      null;
}

/// 阅读页 WebView 暂时不可用（锁屏期间渲染被冻结 / 渲染进程被杀 / 书未就绪）。
///
/// 必须与「本章确实是空章」区分开：WebView 不可用时应暂停等待恢复，
/// 绝不能按空章连跳——否则断点会在没有朗读的情况下一路爬到几十章之外。
class TtsReaderUnavailableException implements Exception {
  const TtsReaderUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'TtsReaderUnavailableException: $message';
}

/// 句间静默计算器：按片段末尾标点给出停顿，[paragraphEnd] 表示该片段是段落末句。
typedef TtsSegmentGap = Duration Function(
  String segmentText, {
  required bool paragraphEnd,
});

/// 句末强停顿（句号/问号/叹号/省略号）。
const Duration ttsGapStrong = Duration(milliseconds: 340);

/// 分号级停顿。
const Duration ttsGapMedium = Duration(milliseconds: 220);

/// 逗号级停顿（超长句在逗号处硬切时的补偿）。
const Duration ttsGapWeak = Duration(milliseconds: 120);

/// 段落之间的额外留白。
const Duration ttsGapParagraphExtra = Duration(milliseconds: 160);

/// 收尾引号/括号等「跟随在句末标点之后」的字符。
const String _ttsClosingMarks = '”’"》）)]】』」》';

/// 逐句合成时，上一句播完会立刻 open 下一段音频，两次合成请求的接缝
/// 是硬接的，听感上常出现「上一句尾音还没落，下一句就起来了」。
///
/// 这里按片段末尾标点补一小段静默，让句子之间、段落之间都有自然的落点：
/// 只在有句读标点时才停，超长句在逗号处硬切的片段给一个小停顿，
/// 无标点的续接片段保持连续（否则会把一句话切碎）。
Duration defaultTtsSegmentGap(
  String segmentText, {
  required bool paragraphEnd,
}) {
  final tail = segmentText.trimRight();
  var i = tail.length - 1;
  while (i >= 0 && _ttsClosingMarks.contains(tail[i])) {
    i--;
  }
  if (i < 0) return Duration.zero;
  final base = switch (tail[i]) {
    '。' || '！' || '？' || '!' || '?' || '…' => ttsGapStrong,
    '；' || ';' => ttsGapMedium,
    '，' || ',' || '、' || '：' || ':' => ttsGapWeak,
    _ => Duration.zero,
  };
  if (base == Duration.zero || !paragraphEnd) return base;
  return base + ttsGapParagraphExtra;
}

/// 听书会话（docs/reader-design.md §5.2）：
/// 段落队列 → 逐段朗读 → 高亮跟随 → 跨章续读 → 断点落盘 → 后台媒体会话。
class TtsSession extends ChangeNotifier {
  TtsSession({
    required this.settings,
    required this.books,
    required this.activity,
    required this.arbiter,
    required this.engineFactory,
    this.focus,
    this.fallbackText,
    this.portFetchTimeout = const Duration(seconds: 5),
    this.portCallTimeout = const Duration(seconds: 3),
    this.segmentGap = defaultTtsSegmentGap,
  }) {
    arbiter.registerTts(
      bind: _bindMediaControls,
      bindFocus: _bindFocus,
      stop: stop,
    );
  }

  final TtsSettingsStore settings;
  final ReaderBookStore books;
  final ReaderActivityStore activity;
  final PlaybackArbiter arbiter;
  final TtsEngine Function(TtsEngineKind kind) engineFactory;

  /// 可注入用于单测；默认使用全局原生焦点通道。
  final AudioFocus? focus;

  /// 离线章节正文兜底：WebView 冻结/关闭时跨章续读的关键（缺省 null = 无兜底）。
  final TtsChapterTextSource? fallbackText;

  /// 阅读页取段超时（测试可注入缩短）：超时即转离线兜底，
  /// 不再空等 WebView 内部 10s 抽取 deadline（息屏冻结时 eval 可能永不返回）。
  final Duration portFetchTimeout;

  /// 阅读页高亮/清高亮调用超时（测试可注入缩短）：冻结时跳过高亮，不拖住朗读。
  final Duration portCallTimeout;

  /// 句间静默（测试可注入零延迟）：补齐逐句合成时两次音频请求之间的硬接缝。
  final TtsSegmentGap segmentGap;

  TtsReaderPort? _port;
  ReaderBook? _book;
  String? _bookId;
  String Function(int index)? _chapterTitleOf;

  TtsEngine? _engine;
  TtsEngineKind _engineKind = TtsEngineKind.edge;

  List<String> _paragraphs = const [];

  /// 当前 [_paragraphs] 所属章节（-1 = 无缓存）。
  int _paragraphsChapter = -1;
  int _chapterIndex = 0;
  int _paraIndex = 0;

  /// 当前朗读句在 [_paraIndex] 段内的起始字符下标。
  /// 切音色/引擎、暂停恢复等「原地续读」都从这一句重开，而不是退回段落开头。
  int _startChar = 0;

  /// 引擎是否已在后台预热（每次换书重置一次）。
  bool _warmDone = false;

  /// 阅读页最近一次下发的章节目录文案（离线时播放页仍能显示目录）。
  List<String> _chapterLabels = const [];

  bool _active = false;

  /// 切章取段落与高亮可能并发，必须用计数而不是单个 bool，
  /// 否则先完成的一方会把另一方还在进行中的导航标志清掉。
  int _navigating = 0;

  bool _playing = false;
  bool _paused = false;
  bool _abortedByPause = false;
  bool _stopAfterChapter = false;
  bool _interrupted = false;
  String? _error;

  int _runId = 0;
  Completer<void>? _pauseGate;
  DateTime? _playStartedAt;
  int _pendingLogSec = 0;

  Duration _sleepRemaining = Duration.zero;
  Timer? _sleepTimer;

  /// 与阅读页解绑后待续的章节（页面不存在时无法提取新章节段落）。
  int? _pendingChapter;

  /// 进度条拖动中的会话状态：拖动开始先暂停，拖动只预览位置，
  /// 松手才一次性落盘并重启朗读，避免旧循环与预览位置互相抢。
  bool _seeking = false;
  int? _seekOriginalPara;
  bool _seekResumeAfter = false;

  /// 估算朗读时长的基准：1.0x 约每秒 4.5 个汉字，段间留 0.15 秒停顿。
  /// TTS 没有真实音频时间轴，进度/时长按本章正文字符数估算。
  static const double _baseCharsPerSecond = 4.5;
  static const double _paragraphPauseSeconds = 0.15;

  // ---------------------------------------------------------------- 只读状态
  bool get active => _active;

  /// 正在为 TTS 切章/取段落（阅读页据此忽略自动定位事件，避免抢回位置）。
  bool get navigating => _navigating > 0;
  bool get playing => _playing && !_paused && _active;
  bool get paused => _paused && _active;
  String? get error => _error;
  String? get bookId => _bookId;
  int get chapterIndex => _chapterIndex;
  int get paragraphIndex => _paraIndex;

  /// 当前朗读句在段内的起始字符下标（调试/测试用）。
  int get startChar => _startChar;

  int get paragraphCount => _paragraphs.length;
  TtsEngineKind get engineKind => _engineKind;
  Duration get sleepRemaining => _sleepRemaining;
  bool get seeking => _seeking;
  bool get hasSleepTimer => _sleepTimer != null || _stopAfterChapter;
  bool get stopAfterChapter => _stopAfterChapter;

  /// 阅读页是否仍挂载（关闭阅读页后无法抽取新章节正文）。
  bool get readerBound => _port != null;

  /// 是否有离线正文兜底：有则息屏冻结/关闭阅读页时也能跨章续读。
  bool get offlineTextAvailable => fallbackText != null && _bookId != null;

  /// 章节目录文案（缺省时调用方回退「第 N 章」）。
  List<String> get chapterLabels => _chapterLabels;

  String get chapterTitle {
    final custom = _chapterTitleOf?.call(_chapterIndex);
    if (custom != null && custom.isNotEmpty) return custom;
    if (_chapterIndex >= 0 && _chapterIndex < _chapterLabels.length) {
      return _chapterLabels[_chapterIndex];
    }
    return '第${_chapterIndex + 1}章';
  }

  String get bookTitle => _book?.title ?? '';

  /// 本章从开头读到指定段的预计用时（按当前语速）。
  Duration estimatedTimeAtParagraph(int paragraphIndex) {
    if (_paragraphs.isEmpty) return Duration.zero;
    final end = paragraphIndex.clamp(0, _paragraphs.length);
    var chars = 0;
    for (var i = 0; i < end; i++) {
      chars += _paragraphs[i].replaceAll(RegExp(r'\s'), '').length;
    }
    final rate = settings.rate > 0 ? settings.rate : 1.0;
    final seconds = chars / (_baseCharsPerSecond * rate) +
        end * _paragraphPauseSeconds;
    return Duration(milliseconds: (seconds * 1000).round());
  }

  Duration get estimatedChapterPosition =>
      estimatedTimeAtParagraph(_paraIndex);

  Duration get estimatedChapterTotal =>
      estimatedTimeAtParagraph(_paragraphs.length);

  /// 阅读页打开时绑定端口（退出页面只解绑，不中断朗读）。
  void bindReader({
    required ReaderBook book,
    required TtsReaderPort port,
    required String Function(int index) chapterTitleOf,
    List<String>? chapterTitles,
  }) {
    // 换书：清掉上一本的目录与段落缓存，避免断点/文案串书。
    if (_bookId != book.id) {
      _chapterLabels = const [];
      _paragraphs = const [];
      _paragraphsChapter = -1;
      _warmDone = false;
    }
    if (chapterTitles != null && chapterTitles.isNotEmpty) {
      _chapterLabels = List<String>.unmodifiable(chapterTitles);
    }
    _book = book;
    _bookId = book.id;
    _port = port;
    _chapterTitleOf = chapterTitleOf;
    if (_active) {
      // 回到阅读页：补上高亮；若因离页停在章末，续读下一章。
      unawaited(_syncHighlight());
      final pending = _pendingChapter;
      if (pending != null && _paused) {
        _pendingChapter = null;
        unawaited(resume(chapterOverride: pending));
      }
    }
  }

  void unbindReader() {
    _port = null;
    _chapterTitleOf = null;
  }

  /// 阅读页解析出目录后同步给会话：关掉阅读页后播放页/播放条仍显示章节名。
  void updateChapterTitles(String bookId, List<String> labels) {
    if (bookId != _bookId || labels.isEmpty) return;
    final next = List<String>.unmodifiable(labels);
    if (listEquals(next, _chapterLabels)) return;
    _chapterLabels = next;
    notifyListeners();
  }

  // ---------------------------------------------------------------- 播放控制

  /// 开始听书：优先从断点续听；未指定则从当前可见段落。
  /// [charIndex] 为起播段内第一句的字符起点（0 表示整段从头）。
  Future<void> start({
    int? chapterIndex,
    int? paraIndex,
    int charIndex = 0,
    bool fromBookmark = true,
  }) async {
    final book = _book;
    final port = _port;
    if (book == null || port == null) return;
    if (_active && _bookId == book.id) {
      if (_paused) await resume();
      return;
    }
    if (_active) await stop();

    _error = null;
    _engineKind = settings.engine;
    var chapter = chapterIndex;
    var para = paraIndex;
    if (chapter == null && fromBookmark && book.lastTtsParaIndex != null) {
      chapter = book.lastChapterIndex;
      para = book.lastTtsParaIndex;
      charIndex = 0;
    }
    chapter ??= await port.currentChapter();
    para ??= await port.visibleParagraphStrict();
    para ??= await port.visibleParagraph();
    if (charIndex < 0) charIndex = 0;

    await arbiter.claimTts();
    _active = true;
    _paused = false;
    _playing = false;
    _chapterIndex = chapter;
    _paraIndex = para;
    _startChar = charIndex;
    _stopAfterChapter = false;
    _playStartedAt = DateTime.now();
    notifyListeners();

    try {
      await _ensureEngine();
    } catch (e) {
      // 引擎不可用（如设备缺少系统语音引擎）：落到可读错误态，而不是抛未捕获异常。
      _error = e is TtsException ? e.message : '$e';
      _playing = false;
      _paused = true;
      _playStartedAt = null;
      notifyListeners();
      return;
    }
    _runId++;
    unawaited(_run(_runId, _chapterIndex, _paraIndex, _startChar));
  }

  Future<void> resume({int? chapterOverride}) async {
    if (!_active) return;
    if (!_paused && _playing) return;
    if (_port == null &&
        !offlineTextAvailable &&
        (_paragraphsChapter != _chapterIndex || _paragraphs.isEmpty)) {
      // 没有阅读页、没有离线兜底、也没有本章正文缓存：无法抽取新章，保持暂停，
      // 由播放页提示「回到阅读页继续」（bindReader 会从 pendingChapter 续读）。
      _pendingChapter = _chapterIndex;
      _paused = true;
      _playing = false;
      _publishMedia();
      notifyListeners();
      return;
    }
    _paused = false;
    _error = null;
    if (chapterOverride != null) _chapterIndex = chapterOverride;
    _pendingChapter = null;
    _pauseGate?.complete();
    _pauseGate = null;
    _playStartedAt = DateTime.now();
    notifyListeners();
    _runId++;
    unawaited(_run(_runId, _chapterIndex, _paraIndex, _startChar));
  }

  Future<void> pause() async {
    if (!_active) return;
    // 任何状态（含错误态/已暂停）都必须能暂停并清除错误提示。
    _paused = true;
    _error = null;
    _abortedByPause = true;
    await _engine?.stop();
    await _accumulate();
    _playStartedAt = null;
    _playing = false;
    _publishMedia();
    notifyListeners();
  }

  /// 控制条 / mini 条 / 听书播放页的播放键：先对齐阅读页当前可见段落，再恢复。
  /// 否则暂停后翻页，resume() 会沿用旧 [_paraIndex]，表现为「从章节开头重念」。
  Future<void> resumeFromView() async {
    if (!_active) return;
    final port = _port;
    if (port == null) {
      await resume();
      return;
    }
    int chapter;
    try {
      chapter = await port.currentChapter();
    } catch (_) {
      await resume();
      return;
    }
    // 播放键同样对齐到当前页首句：暂停后翻页/换段，不应退回段落开头重念。
    final anchor = await port.firstVisibleSentence(expectedChapter: chapter);
    // 暂停态只更新断点，由 resume() 统一开一轮循环，避免重复起播。
    if (_paused) {
      if (anchor != null) {
        await repositionTo(
          chapter,
          anchor.paragraph,
          charIndex: anchor.charIndex,
        );
      } else {
        final para = await port.visibleParagraphStrict();
        if (para != null && para >= 0) await repositionTo(chapter, para);
      }
    }
    await resume();
  }

  Future<void> toggle() => playing ? pause() : resumeFromView();

  /// 手动跳段（通知栏上一段/下一段、控制条）。
  Future<void> skipParagraph(int delta) async {
    if (!_active) return;
    final target = _paraIndex + delta;
    if (target < 0) {
      if (_chapterIndex <= 0) return;
      _chapterIndex--;
      _paraIndex = 9999; // 交给 _run 取章末
    } else if (target >= _paragraphs.length) {
      if (_chapterIndex >= (_book?.chapterCount ?? 1) - 1) return;
      _chapterIndex++;
      _paraIndex = 0;
    } else {
      _paraIndex = target;
    }
    _startChar = 0;
    await _restartLoop();
  }

  /// 章级跳转（播放页「上一章 / 下一章」与目录点选）。
  ///
  /// 阅读页挂载时直接换章续读；阅读页已关闭时无法抽取新章正文，
  /// 这里只记录目标章并暂停，回到阅读页后由 [bindReader] 从该章续读。
  Future<void> jumpChapter(int target) async {
    final book = _book;
    if (!_active || book == null) return;
    final maxIndex = book.chapterCount > 0 ? book.chapterCount - 1 : 0;
    final index = target.clamp(0, maxIndex);
    if (index == _chapterIndex) return;
    _chapterIndex = index;
    _paraIndex = 0;
    _startChar = 0;
    _pendingChapter = null;
    _paragraphs = const [];
    _paragraphsChapter = -1;
    _engine?.resetCache();
    if (_port == null && !offlineTextAvailable) {
      _pendingChapter = index;
      if (!_paused) await pause();
      await _saveBookmark(book: book, chapter: index, para: 0, chapterCount: 0);
      _publishMedia();
      notifyListeners();
      return;
    }
    await _restartLoop();
  }

  /// 相对跳章（-1 上一章 / +1 下一章）。
  Future<void> stepChapter(int delta) async {
    if (delta == 0) return;
    await jumpChapter(_chapterIndex + delta);
  }

  /// 用户手动翻页/跳章：TTS 位置同步（先停再取新章段落）。
  ///
  /// 暂停中只更新断点位置、不开讲，等用户恢复时从新位置开始。
  Future<void> repositionTo(
    int chapterIndex,
    int paragraphIndex, {
    int? charIndex,
  }) async {
    if (!_active) return;
    final sameSpot =
        chapterIndex == _chapterIndex && paragraphIndex == _paraIndex;
    if (sameSpot && (charIndex == null || charIndex == _startChar)) return;
    _chapterIndex = chapterIndex;
    _paraIndex = paragraphIndex;
    if (sameSpot) {
      // 同一段落内只做「向前对齐」：暂停时阅读页上报的可见句几乎总是本段
      // 第一句（charIndex=0），若直接采用会把已经读到一半的句锚点覆盖成段首，
      // 表现为「暂停后再点播放从整段开头重念」。只有锚点确实在当前句之后
      // （用户往下翻到了同段后面的句子）才前移。
      if (charIndex != null && charIndex > _startChar) _startChar = charIndex;
    } else {
      // 换段：没有句锚点则从段首读。
      _startChar = charIndex ?? 0;
    }
    _pendingChapter = null;
    notifyListeners();
    if (_paused) {
      // 暂停中不开口，但高亮必须跟到新的真值段落；否则阅读页高亮
      // 会停在旧段，而播放页段数已变，两边看起来「对不上」。
      // 不滚动：翻页是用户在浏览，只在已可见的段落上换高亮。
      await _syncHighlight(scroll: false);
      return;
    }
    await _restartLoop();
  }

  /// 对齐到阅读页当前可见段落：播放中立即换段续讲，暂停中只记断点。
  Future<void> alignToView(int chapterIndex) async {
    final port = _port;
    if (!_active || port == null) return;
    int? para;
    try {
      para = await port.visibleParagraphStrict();
      para ??= await port.visibleParagraph();
    } catch (_) {
      return;
    }
    await repositionTo(chapterIndex, para);
  }

  // ---------------------------------------------------------------- 进度拖动

  /// 开始拖动进度条：先暂停正在进行的朗读，记录松手后是否要继续。
  Future<void> beginSeek() async {
    if (!_active || _seeking) return;
    _seeking = true;
    _seekOriginalPara = _paraIndex;
    _seekResumeAfter = playing;
    if (_seekResumeAfter) await pause();
    notifyListeners();
  }

  /// 拖动中预览目标段：只改断点与高亮，不启动引擎、不重启朗读循环。
  Future<void> previewSeekToParagraph(int paragraphIndex) async {
    if (!_active || !_seeking || _paragraphs.isEmpty) return;
    final target = paragraphIndex.clamp(0, _paragraphs.length - 1);
    if (target == _paraIndex) return;
    _paraIndex = target;
    _startChar = 0;
    _pendingChapter = null;
    notifyListeners();
    await _syncHighlight(scroll: true);
  }

  /// 松手提交：落盘断点；原本在播则只从目标段重启一轮朗读。
  Future<void> commitSeek() async {
    if (!_active || !_seeking) return;
    _seeking = false;
    final resume = _seekResumeAfter;
    _seekResumeAfter = false;
    _seekOriginalPara = null;
    final book = _book;
    if (book != null) {
      await _saveBookmark(
        book: book,
        chapter: _chapterIndex,
        para: _paraIndex,
        chapterCount: _paragraphs.length,
      );
    }
    if (resume) {
      await _restartLoop();
    } else {
      notifyListeners();
    }
  }

  /// 拖动被中断（如离开播放页）：回到拖动前位置，并恢复原播放状态。
  Future<void> cancelSeek() async {
    if (!_active || !_seeking) return;
    _seeking = false;
    final original = _seekOriginalPara;
    final resume = _seekResumeAfter;
    _seekOriginalPara = null;
    _seekResumeAfter = false;
    if (original != null && original != _paraIndex) {
      _paraIndex = original;
      _startChar = 0;
      await _syncHighlight(scroll: false);
      notifyListeners();
    }
    if (resume) await _restartLoop();
  }

  /// 设置页/控制条改了语速音调后即时重载当前段。
  ///
  /// 系统引擎参数设置失败（返回 0 / 平台拒绝）不代表引擎不可用，也不能中断
  /// 当前朗读或弹红字：这里静默降级沿用旧参数，真正不可用由初始化与合成报错。
  Future<void> reloadParams() async {
    final engine = _engine;
    if (engine == null) return;
    // 即使没有在朗读，也要把新参数推给已存在的引擎：warmUp() 可能已用旧
    // 音色/语速预合成了首句缓存，若此处因 inactive 直接返回，缓存不会被清，
    // 点播放时 speak() 命中旧音色的预取音频，表现为「切了音色但声音没变」。
    // start() 在参数变化时会 _invalidatePrefetch() 清掉这些缓存。
    try {
      await engine.start(settings.params);
    } catch (e) {
      if (_engineKind != TtsEngineKind.system) rethrow;
      debugPrint('[tts:session] 系统引擎更新参数失败，沿用旧参数：$e');
      return;
    }
    // 只有正在朗读时才从当前句重启；未朗读时清缓存已足够，下次起播用新参数。
    if (_active) await _restartLoop();
  }

  Future<void> switchEngine(TtsEngineKind kind) async {
    if (_engineKind == kind && _engine != null) return;
    // 等后台预热初始化结束再换引擎，避免两处同时创建 Player。
    await _engineInit;
    await settings.setEngine(kind);
    if (!_active) {
      _engineKind = kind;
      notifyListeners();
      return;
    }
    _engineKind = kind;
    await _engine?.stop();
    await _engine?.dispose();
    _engine = null;
    try {
      await _ensureEngine();
    } catch (e) {
      // 新引擎不可用（如系统语音缺失）：落到可读错误态，允许用户再切回其它引擎。
      _error = e is TtsException ? e.message : '$e';
      _playing = false;
      _paused = true;
      _playStartedAt = null;
      _publishMedia();
      notifyListeners();
      return;
    }
    await _restartLoop();
  }

  Future<void> stop() async {
    if (!_active) return;
    _runId++;
    _active = false;
    _playing = false;
    _paused = false;
    _pendingChapter = null;
    _stopAfterChapter = false;
    _pauseGate?.complete();
    _pauseGate = null;
    _cancelSleepTimer();
    await _engine?.stop();
    await _accumulate();
    _playStartedAt = null;
    await _clearHighlight();
    final book = _book;
    if (book != null) {
      await _saveBookmark(book: book, chapter: _chapterIndex, para: _paraIndex);
    }
    arbiter.releaseTts();
    _publishMedia(active: false);
    notifyListeners();
  }

  Future<void> _restartLoop() async {
    // 先作废旧循环，再 stop：否则 stop 让旧 speak 返回后，旧循环会在
    // _runId 递增前抢先读过下一段（切语速后出现重复/错段朗读）。
    final runId = ++_runId;
    _pauseGate?.complete();
    _pauseGate = null;
    _paused = false;
    _possibleResumeTime();
    await _engine?.stop();
    await _accumulate();
    _playStartedAt = DateTime.now();
    notifyListeners();
    unawaited(_run(runId, _chapterIndex, _paraIndex, _startChar));
  }

  void _possibleResumeTime() {
    // 暂停/跳段后继续时重新计时。
    _playStartedAt ??= DateTime.now();
  }

  /// 跨章续读：末章结束整轮，否则切到下一章并落盘断点。
  ///
  /// 返回下一章索引；返回 null 表示 [_run] 应结束（末章 / 阅读页已关闭）。
  /// 空章（抽取不到正文）也复用本方法，确保不会卡在当前章。
  Future<int?> _advanceChapter(int chapter, int chapterCount) async {
    final book = _book;
    if (book == null) return null;
    if (chapter + 1 >= book.chapterCount) {
      _active = false;
      _playing = false;
      await _accumulate();
      _playStartedAt = null;
      await _clearHighlight();
      arbiter.releaseTts();
      _publishMedia(active: false);
      notifyListeners();
      return null;
    }
    final next = chapter + 1;
    _chapterIndex = next;
    _paraIndex = 0;
    _startChar = 0;
    _engine?.resetCache();
    if (_port == null && !offlineTextAvailable) {
      // 阅读页已关闭且无离线兜底：无法抽取新章正文，等回到阅读页再续读。
      _pendingChapter = next;
      _paused = true;
      _playing = false;
      await _accumulate();
      _playStartedAt = null;
      notifyListeners();
      return null;
    }
    await _saveBookmark(
      book: book,
      chapter: next,
      para: 0,
      chapterCount: chapterCount,
    );
    return next;
  }

  /// 播放当前句时提前合成后续数句（含跨段首句），把网络往返与播放重叠起来。
  /// 只预取「下几句」，当前句仍走 speak，避免缓存命中顺序错乱。
  void _prefetchAhead({
    required List<String> paragraphs,
    required int paragraphIndex,
    required List<TtsTextSegment> segments,
    required int segmentIndex,
    required TtsTextSplitter splitter,
    int depth = 2,
  }) {
    final engine = _engine;
    if (engine == null) return;
    var remaining = depth;
    for (var s = segmentIndex + 1;
        s < segments.length && remaining > 0;
        s++, remaining--) {
      engine.prefetch(segments[s].text);
    }
    for (var i = paragraphIndex + 1;
        i < paragraphs.length && remaining > 0;
        i++) {
      for (final segment in splitter.split(paragraphs[i])) {
        if (remaining <= 0) break;
        engine.prefetch(segment.text);
        remaining--;
      }
    }
  }

  /// 按当前引擎选择切分粒度：风控引擎（实现 [BatchingTtsEngine]）用多句合并
  /// 降低请求数；其余保持逐句（首包快、高亮精确到句）。
  TtsTextSplitter _splitterForCurrentEngine() {
    final engine = _engine;
    if (engine is BatchingTtsEngine) {
      return TtsTextSplitter.batched(
        maxSentences: (engine as BatchingTtsEngine).maxSentencesPerSegment,
      );
    }
    return const TtsTextSplitter.perSentence();
  }

  // ---------------------------------------------------------------- 朗读主循环

  /// 取章节段落：阅读页 WebView 优先；冻结/挂死/超时/抽取失败时转离线 EPUB 兜底。
  ///
  /// 这是息屏跨章续读的关键路径：锁屏期间 WebView 渲染被冻结，章节抽取会
  /// 超时甚至挂死（eval 永不返回），只依赖 WebView 就会在章边界停住。
  /// 两者都拿不到时抛 [TtsReaderUnavailableException]，由 [_run] 暂停等待恢复，
  /// 绝不能返回空列表冒充「真空章」导致逐章连跳写坏断点。
  Future<List<String>> _fetchChapterParagraphs(int chapter) async {
    final port = _port;
    final fallback = fallbackText;
    final bookId = _bookId;
    var portEmpty = false;
    Object? portError;
    if (port != null) {
      try {
        final list =
            await port.paragraphsOf(chapter).timeout(portFetchTimeout);
        if (list.isNotEmpty) return list;
        // WebView 判定空章：再让离线抽取核对一次，防止换章过渡期误判
        // 空章把真章跳过；离线也为空才按真空章处理。
        portEmpty = true;
      } catch (e) {
        // WebView 冻结/挂死/抽取异常：落到离线兜底（息屏跨章续读）。
        portError = e;
      }
    }
    if (fallback != null && bookId != null) {
      try {
        return await fallback.paragraphsOf(bookId, chapter);
      } catch (e) {
        if (portEmpty) return const [];
        throw TtsReaderUnavailableException('离线章节正文不可用：$e');
      }
    }
    if (portEmpty) return const [];
    if (portError is TtsReaderUnavailableException) {
      throw portError;
    }
    if (portError != null) {
      throw TtsReaderUnavailableException('章节正文抽取失败：$portError');
    }
    throw const TtsReaderUnavailableException('无法获取章节正文');
  }

  Future<void> _run(int runId, int chapter, int para, int startChar) async {
    final book = _book;
    if (book == null) return;
    // 空章连续跳过计数：真书里空章是零星几章，连续多章都抽不到正文
    // 几乎必然是 WebView 卡死，继续跳会把断点爬到几十章之外。
    var emptySkips = 0;
    try {
      while (_active && runId == _runId) {
        // 每章重新读取：朗读过程中阅读页可能挂载/关闭。
        final port = _port;
        List<String> list;
        if (port == null &&
            _paragraphsChapter == chapter &&
            _paragraphs.isNotEmpty) {
          // 阅读页关闭后优先沿用已缓存的当前章。
          list = _paragraphs;
        } else {
          _beginNavigate();
          try {
            list = await _fetchChapterParagraphs(chapter);
          } on TtsReaderUnavailableException {
            // WebView 与离线兜底都取不到正文（锁屏冻结且书文件缺失等）：
            // 留在当前章暂停等待恢复，等 bindReader/播放键回来续读。
            // 绝不能当「空章」往下跳，否则无朗读也连跳几十章并写坏断点。
            if (!_active || runId != _runId) return;
            _chapterIndex = chapter;
            _pendingChapter = chapter;
            _playing = false;
            _paused = true;
            await _accumulate();
            _playStartedAt = null;
            _publishMedia();
            notifyListeners();
            return;
          } finally {
            _endNavigate();
          }
          if (!_active || runId != _runId) return;
          if (list.isEmpty) {
            // 整章抽取不到正文（例如全章只有一个单行数字页码，被正文抽取
            // 的长度过滤丢弃）：不报错卡住，直接跳过本章续读下一章。
            if (++emptySkips >= 3) {
              _chapterIndex = chapter;
              _pendingChapter = chapter;
              _playing = false;
              _paused = true;
              await _accumulate();
              _playStartedAt = null;
              _publishMedia();
              notifyListeners();
              return;
            }
            final next = await _advanceChapter(chapter, 0);
            if (next == null) return;
            chapter = next;
            para = 0;
            // 句锚点只对起播章有效，跨章后必须从新章段首开始。
            startChar = 0;
            continue;
          }
          emptySkips = 0;
          _paragraphs = list;
          _paragraphsChapter = chapter;
        }
        var index = para;
        if (index == 9999) index = list.length - 1;
        if (index < 0) index = 0;
        if (index >= list.length) index = list.length - 1;
        _chapterIndex = chapter;
        _paraIndex = index;
        _publishMedia();
        notifyListeners();

        // 起播段按句锚点跳过之前已经读过的句子；后续段落从完整段首开始。
        var resumeChar = startChar < 0 ? 0 : startChar;
        // 默认一句一片段（首包快、高亮精确到句）；风控引擎（豆包）改用多句
        // 合并，显著降低请求次数，段落坐标/续读仍按原字符偏移计算。
        final splitter = _splitterForCurrentEngine();
        for (var i = index; i < list.length; i++) {
          if (!_active || runId != _runId) return;
          _paraIndex = i;
          // 朗读期间 _playing 保持 true：短句间不再逐句 rebuild 整页，
          // 也避免段间短暂 false 时点播放键被当成 resume 而重开一轮朗读。
          _playing = true;
          _publishMedia();
          notifyListeners();
          // 逐句送给引擎：首请求体量最小，高亮精确到句；段落下标仍是
          // 断点/进度/UI 的唯一坐标，句首偏移只用于续读定位。
          final segments = splitter.split(list[i]);
          if (segments.isEmpty) continue;
          var firstSegment = 0;
          if (i == index && resumeChar > 0) {
            final found = segments.indexWhere((seg) => seg.end > resumeChar);
            if (found > 0) firstSegment = found;
          }
          for (var s = firstSegment; s < segments.length; s++) {
            if (!_active || runId != _runId) return;
            while (_paused) {
              _pauseGate ??= Completer<void>();
              await _pauseGate!.future;
              if (!_active || runId != _runId) return;
            }
            final segment = segments[s];
            // 记住当前句首：切音色/引擎、暂停恢复时从这里续读而不是段落开头。
            _startChar = segment.start;
            // 立刻预取后续两句（首句也一样）：合成与 WebView 高亮、当前句播放
            // 重叠进行，避免播完才现场合成造成「念几句停一下」。
            _prefetchAhead(
              paragraphs: list,
              paragraphIndex: i,
              segments: segments,
              segmentIndex: s,
              splitter: splitter,
              depth: (_engine is BatchingTtsEngine)
                  ? (_engine as BatchingTtsEngine).prefetchDepth
                  : 2,
            );
            final highlight = _highlight(
              i,
              startChar: segment.start,
              endChar: segment.end,
            );
            final speaking = _engine?.speak(segment.text);
            try {
              // 高亮往返与出声并行：高亮慢时不会先空出一段再开始朗读。
              if (speaking != null) {
                await Future.wait<void>([highlight, speaking]);
              } else {
                await highlight;
              }
            } on TtsException catch (e) {
              if (!_active || runId != _runId) return;
              if (_abortedByPause) {
                _abortedByPause = false;
                s--;
                continue;
              }
              // 合成/临时占用失败：静默暂停并留在当前短句，不弹红字。
              if (e.code != 'speak_failed') _error = e.message;
              _playing = false;
              _paused = true;
              await _accumulate();
              _playStartedAt = null;
              notifyListeners();
              return;
            }
            if (!_active || runId != _runId) return;
            if (_abortedByPause) {
              _abortedByPause = false;
              s--;
              continue;
            }
            // 句间喘息：上一句音频播完会立即 open 下一句，两次合成请求的接缝
            // 是硬接的，常出现「上一句尾音还没落，下一句就起来了」。按句末
            // 标点补一小段静默；豆包已在音频尾部垫过静音，不重复叠加。
            final gap = _engine is BatchingTtsEngine
                ? Duration.zero
                : segmentGap(
                    segment.text,
                    paragraphEnd:
                        i == list.length - 1 && s == segments.length - 1,
                  );
            if (gap > Duration.zero) {
              await Future<void>.delayed(gap);
              if (!_active || runId != _runId) return;
            }
          }
          // 本段读完，下一段从头开始；句锚点只作用于起播段。
          resumeChar = 0;
          await _saveBookmark(
            book: book,
            chapter: chapter,
            para: i,
            chapterCount: list.length,
          );
          if (_stopAfterChapter) {
            await pause();
            _stopAfterChapter = false;
            _cancelSleepTimer();
            notifyListeners();
            return;
          }
        }
        // 章末：跨章续读。
        final next = await _advanceChapter(chapter, list.length);
        if (next == null) return;
        chapter = next;
        para = 0;
        // _advanceChapter 只重置了会话字段；循环参数里的旧章句锚点也必须清掉，
        // 否则会用上一章的字符偏移跳过新章开头（音字对不上、听起来像断了一截）。
        startChar = 0;
      }
    } catch (e) {
      if (!_active || runId != _runId) return;
      _error = e is TtsException ? e.message : '$e';
      _playing = false;
      _paused = true;
      await _accumulate();
      _playStartedAt = null;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------- 引擎/设置

  /// 阅读页就绪后后台预热：提前初始化播放内核、预合成当前页首句。
  /// 这样点耳机时 speak 常能直接命中缓存，省掉首次网络往返与本地初始化。
  /// 只做一次且仅在未开始听书时执行；任何失败都静默忽略，不影响正常起播。
  Future<void> warmUp() async {
    if (_warmDone || _active || _port == null) return;
    final book = _book;
    if (book == null || !book.ttsAllowed) return;
    _warmDone = true;
    if (_engineInit != null) return;
    try {
      await _ensureEngine();
    } catch (_) {
      return;
    }
    final port = _port;
    if (port == null || _active) return;
    try {
      final chapter = await port.currentChapter();
      var anchor = await port.firstVisibleSentence(expectedChapter: chapter);
      anchor ??= ReaderSentenceAnchor(
        paragraph: await port.visibleParagraphStrict() ?? 0,
        charIndex: 0,
      );
      // 只读已就绪的当前章：预热绝不能为取正文触发跳章，否则会把正在
      // 翻页的用户反复拽回原章（首次打开封面页时尤其明显）。
      final paragraphs = await port.readyParagraphs(chapter);
      if (paragraphs == null || paragraphs.isEmpty) return;
      if (anchor.paragraph < 0 || anchor.paragraph >= paragraphs.length) return;
      final splitter = _splitterForCurrentEngine();
      final segments = splitter.split(paragraphs[anchor.paragraph]);
      if (segments.isEmpty) return;
      final charIndex = anchor.charIndex;
      final index = segments.indexWhere((s) => s.end > charIndex);
      _engine?.prefetch(segments[index < 0 ? 0 : index].text);
    } catch (_) {
      // 预热失败不影响点耳机后的正常朗读。
    }
  }

  Future<void>? _engineInit;

  Future<void> _ensureEngine() {
    final pending = _engineInit;
    if (pending != null) return pending;
    final future = _initEngine().whenComplete(() => _engineInit = null);
    _engineInit = future;
    return future;
  }

  Future<void> _initEngine() async {
    if (_engine != null && _engineKind == settings.engine) {
      await _engine!.start(settings.params);
      return;
    }
    await _engine?.dispose();
    _engineKind = settings.engine;
    final engine = engineFactory(_engineKind);
    _engine = engine;
    await engine.start(settings.params);
  }

  // ---------------------------------------------------------------- 系统媒体
  void _bindMediaControls() {
    arbiter.media.bind(
      onPlay: resume,
      onPause: pause,
      onSeek: (position) async {},
      onNext: () => skipParagraph(1),
      onPrev: () => skipParagraph(-1),
      onStop: stop,
    );
    _publishMedia();
  }

  void _bindFocus() {
    final f = focus ?? AudioFocus.instance;
    f.onFocusInterrupted = () {
      if (!playing) return;
      _interrupted = true;
      unawaited(pause());
    };
    f.onFocusLost = () {
      _interrupted = false;
      unawaited(pause());
    };
    f.onFocusGained = () {
      if (!_interrupted) return;
      _interrupted = false;
      unawaited(resume());
    };
    f.onNoisy = () {
      _interrupted = false;
      unawaited(pause());
    };
    f.onFocusDucked = null;
  }

  void _publishMedia({bool? active}) {
    final book = _book;
    final isActive = active ?? _active;
    arbiter.media.publish(MediaSnapshot(
      active: isActive && book != null,
      playing: playing,
      position: Duration(seconds: 0),
      albumTitle: book?.title ?? '',
      chapterTitle: chapterTitle,
      hasNext: _chapterIndex < (_book?.chapterCount ?? 1) - 1,
      hasPrev: _chapterIndex > 0,
      speed: settings.rate,
      // 听书无连续进度（position 恒 0）：不让它参与「走表」外推判断，
      // 否则每切一段外推偏差就超阈值 → 反复重推 playbackState → 通知栏「叮」。
      trackPosition: false,
    ));
  }

  // ---------------------------------------------------------------- 高亮
  void _beginNavigate() => _navigating++;

  void _endNavigate() {
    if (_navigating > 0) _navigating--;
  }

  Future<void> _syncHighlight({bool scroll = true}) async {
    if (!_active) return;
    await _highlight(_paraIndex, scroll: scroll);
  }

  Future<void> _highlight(
    int index, {
    bool scroll = true,
    int? startChar,
    int? endChar,
  }) async {
    final port = _port;
    if (port == null) return;
    _beginNavigate();
    try {
      await port
          .highlight(
            index,
            scroll: scroll,
            startChar: startChar,
            endChar: endChar,
          )
          .timeout(portCallTimeout);
    } catch (e) {
      debugPrint('[tts] 高亮失败：$e');
    } finally {
      _endNavigate();
    }
  }

  Future<void> _clearHighlight() async {
    try {
      await _port?.clearHighlight().timeout(portCallTimeout);
    } catch (_) {}
  }

  // ---------------------------------------------------------------- 落盘/埋点
  Future<void> _saveBookmark({
    required ReaderBook book,
    required int chapter,
    required int para,
    int? chapterCount,
  }) async {
    final total = chapterCount ?? _paragraphs.length;
    final inChapter = total > 0 ? (para / total).clamp(0.0, 1.0) : 0.0;
    final chapters = book.chapterCount > 0 ? book.chapterCount : 1;
    final fraction =
        ((chapter + inChapter) / chapters).clamp(0.0, 1.0);
    await books.updateProgress(
      book.id,
      chapterIndex: chapter,
      fraction: fraction,
      ttsParaIndex: para,
    );
  }

  Future<void> _accumulate() async {
    final started = _playStartedAt;
    if (started == null) return;
    _pendingLogSec += DateTime.now().difference(started).inSeconds;
    _playStartedAt = null;
    await _flushLog();
  }

  Future<void> _flushLog() async {
    final seconds = _pendingLogSec;
    final book = _book;
    if (seconds <= 0 || book == null) return;
    _pendingLogSec = 0;
    await activity.logDuration(
      bookId: book.id,
      durationSec: seconds,
      mode: ReaderActivityMode.listening,
    );
  }

  // ---------------------------------------------------------------- 睡眠定时
  Future<void> setSleepTimer({int? minutes}) async {
    _cancelSleepTimer();
    if (minutes == null) {
      _stopAfterChapter = false;
      notifyListeners();
      return;
    }
    if (minutes == 0) {
      _stopAfterChapter = true;
      notifyListeners();
      return;
    }
    _stopAfterChapter = false;
    _sleepRemaining = Duration(minutes: minutes);
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      _sleepRemaining -= const Duration(seconds: 1);
      if (_sleepRemaining <= Duration.zero) {
        t.cancel();
        _sleepTimer = null;
        _sleepRemaining = Duration.zero;
        unawaited(stop());
      }
      notifyListeners();
    });
    notifyListeners();
  }

  void _cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepRemaining = Duration.zero;
  }

  @override
  void dispose() {
    _runId++;
    _cancelSleepTimer();
    _pauseGate?.complete();
    unawaited(_engine?.dispose());
    unawaited(_flushLog());
    super.dispose();
  }
}
