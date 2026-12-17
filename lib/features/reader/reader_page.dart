import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/route_observer.dart';
import '../../app/theme/app_tokens.dart';
import '../../core/domain/reader_annotation.dart';
import '../../core/domain/reader_book.dart';
import '../../core/services/reader/book_file_store.dart';
import '../../core/services/reader/book_store.dart';
import '../../core/services/reader/reader_activity_store.dart';
import '../../core/services/reader/reader_annotation_store.dart';
import '../../core/services/reader/reader_bridge.dart';
import '../../core/services/reader/reader_import_service.dart';
import '../../core/services/reader/reader_pointer_gate.dart';
import '../../core/services/reader/reader_progress_store.dart';
import '../../core/services/reader/reader_typography.dart';
import '../../core/services/reader/pdf_page_map.dart';
import '../../core/services/reader/reading_duration_clock.dart';
import '../../core/services/dictionary/dictionary_service.dart';
import '../../core/services/tts/tts_session.dart';
import 'dictionary_lookup_sheet.dart';
import 'reader_annotation_sheet.dart' show showReaderAnnotationEditorSheet;
import 'reader_selection_bar.dart';
import 'reader_settings_sheet.dart';
import 'reader_toc_sheet.dart';
import 'reader_tts_bar.dart';

/// 阅读页（M9.2）：foliate-js 渲染容器 + 工具栏 + 目录 + 排版 + 续读。
///
/// 页面只通过 [ReaderBridge] 与 WebView 通信（协议见 docs/reader-design.md §4.2）。
class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.bookId, this.autoListen = false});

  final String bookId;

  /// 打开后自动开始朗读（书架卡片上的「朗读」按钮用 `?tts=1` 传入）。
  ///
  /// 点击书籍卡片进来时为 false：**看正文就只是看正文**，
  /// 出声必须是用户的显式动作，否则在办公室/深夜点一下书架就会外放。
  final bool autoListen;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with RouteAware, WidgetsBindingObserver {
  /// WebViewAssetLoader 的 https 域名（androidx.webkit 默认域）。
  static const _assetDomain = 'appassets.androidplatform.net';

  /// Web 端顶/底栏的常驻高度。
  ///
  /// Web 上平台视图就是一张铺满区域的 iframe，Flutter 画在它上面的按钮只有
  /// 画面没有命中（画布层 pointer-events: none，点击直接落进 iframe），
  /// 所以正文区必须按这两条栏的高度内缩，按钮才点得到。
  static const double _webTopBarHeight = 64;
  static const double _webBottomBarHeight = 56;

  /// Web 端听书控制条的高度（叠在底栏上方，同样要让正文内缩）。
  static const double _webTtsBarHeight = 84;

  /// 阅读器资源版本号：改了 assets/reader 就 +1，逼浏览器/WebView 丢缓存。
  static const _readerAssetVersion = 2022;

  /// 阅读器入口地址。
  ///
  /// 原生端走 WebViewAssetLoader 把 flutter assets 映射到 https 域
  ///（`file://` 下 ES module 会被 CORS 拦）；
  /// Web 端没有 AssetLoader 这一层，但页面本身就由同一源提供，
  /// 直接按站点根解析到 `assets/assets/reader/index.html` 即可。
  static String get _readerUrl {
    if (kIsWeb) {
      return Uri.base
          .resolve('assets/assets/reader/index.html?rv=$_readerAssetVersion')
          .toString();
    }
    return 'https://$_assetDomain/assets/flutter_assets/assets/reader/index.html'
        '?rv=$_readerAssetVersion';
  }

  late final ReaderBridge _bridge;
  late final ReaderBookStore _books;
  late final ReaderActivityStore _activity;
  late final ReaderProgressStore _progress;
  late final ReaderAnnotationStore _annotations;
  late final ReaderTypographyStore _typography;
  late final TtsSession _tts;
  late final _BridgeTtsPort _ttsPort;

  final DateTime _openedAt = DateTime.now();
  final List<ReaderTocItem> _toc = [];
  ReaderLocation? _location;

  Uint8List? _bytes;
  bool _jsReady = false;
  bool _opening = false;
  bool _opened = false;
  bool _loading = true;
  bool _toolbarVisible = true;
  bool _refreshing = false;
  String? _error;
  ReaderSelection? _selection;
  String _styleKey = '';
  DateTime _lastSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  ReaderProgress? _resumeTarget;
  bool _resumeSettled = false;

  /// 待触发的「打开即朗读」（来自 [ReaderPage.autoListen]）。
  bool _pendingAutoListen = false;

  /// PDF 页码映射侧车（非 PDF 为 null）。
  PdfPageMap? _pdfPageMap;

  /// 已推给页脚渲染的页码文案，避免重复桥调用。
  String? _lastPageLabel;

  /// 阅读计时：只累加「当前路由可见 + 应用在前台 + 书籍已打开」的时长。
  /// 被听书播放页或任意二级页/弹层覆盖、退到后台都会暂停，重新露出后续算。
  final ReadingDurationClock _readingClock = ReadingDurationClock();
  ModalRoute<dynamic>? _route;
  bool _routeVisible = true;
  bool _appVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _books = context.read<ReaderBookStore>();
    _activity = context.read<ReaderActivityStore>();
    _progress = context.read<ReaderProgressStore>();
    _annotations = context.read<ReaderAnnotationStore>();
    _typography = context.read<ReaderTypographyStore>();
    _tts = context.read<TtsSession>();
    _pendingAutoListen = widget.autoListen;
    _bridge = ReaderBridge(
      onReady: () {
        _jsReady = true;
        _tryOpen();
      },
      onBookMeta: _onBookMeta,
      onRelocated: _onRelocated,
      onToc: (items) {
        if (!mounted) return;
        // 目录同步给听书会话：关掉阅读页后播放页/播放条仍能显示章节名。
        _tts.updateChapterTitles(widget.bookId, [
          for (final item in items) item.label,
        ]);
        setState(() {
          _toc
            ..clear()
            ..addAll(items);
        });
      },
      onTapCenter: () {
        if (!mounted) return;
        // Web 端顶/底栏常驻（正文区按栏高内缩），不做显隐切换：
        // 一旦隐藏就再也点不出来，等于把目录/朗读/排版全锁死。
        if (kIsWeb) return;
        setState(() => _toolbarVisible = !_toolbarVisible);
      },
      onSelection: (selection) {
        if (!mounted) return;
        // Web：划词条画在 iframe 上，弹着的时候要让 iframe 交出指针。
        if (kIsWeb) setReaderPointerPassthrough(true);
        setState(() => _selection = selection);
      },
      onSelectionCleared: () {
        if (!mounted || _selection == null) return;
        setState(() => _selection = null);
        if (kIsWeb) setReaderPointerPassthrough(false);
      },
      onAnnotationTap: _onAnnotationTap,
      onError: (message) {
        if (!mounted) return;
        setState(() {
          _error = '阅读引擎报错：$message';
          _loading = false;
        });
      },
      log: (message) => debugPrint('[reader] $message'),
    );
    _ttsPort = _BridgeTtsPort(_bridge);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == _route) return;
    if (_route != null) appRouteObserver.unsubscribe(this);
    _route = route;
    _routeVisible = route?.isCurrent ?? true;
    if (route != null) appRouteObserver.subscribe(this, route);
    _syncReadingClock();
  }

  /// 被任意页面（听书播放页、二级页、目录/排版弹层…）覆盖。
  @override
  void didPushNext() {
    _routeVisible = false;
    _syncReadingClock();
    // Web：目录/排版/听书页等 Flutter 路由盖上来时，正文 iframe 交出指针，
    // 否则弹层里的按钮同样点不到（事件全被下面的 iframe 吃掉）。
    if (kIsWeb) setReaderPointerPassthrough(true);
  }

  /// 覆盖页退出，阅读页重新露出。
  @override
  void didPopNext() {
    _routeVisible = true;
    _syncReadingClock();
    if (kIsWeb) setReaderPointerPassthrough(_selection != null);
    // 从播放页返回：以朗读段落为准重新锚定正文，避免停在用户浏览的旧页。
    if (_tts.active && _tts.bookId == widget.bookId) {
      unawaited(_anchorToTtsParagraph());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (visible == _appVisible) return;
    _appVisible = visible;
    _syncReadingClock();
  }

  /// 可见性统一判断：路由在前台且当前露出才计时，其余一律暂停。
  void _syncReadingClock() {
    if (_routeVisible && _appVisible) {
      _readingClock.resume();
      return;
    }
    _readingClock.pause();
    // 暂停即落盘：退到后台被系统回收时不丢已停留的部分。
    _flushReadingDuration();
  }

  /// 把尚未写入的可见时长追加到统计（增量写入，不会重复累加）。
  void _flushReadingDuration() {
    // 与既有口径一致：只有书籍真正打开过的会话才计入，打开失败不计。
    if (!_opened) return;
    final seconds = _readingClock.takeIncrement();
    if (seconds <= 0) return;
    unawaited(
      _activity.logDuration(
        bookId: widget.bookId,
        durationSec: seconds,
        mode: ReaderActivityMode.reading,
        // 口径不变：一次阅读会话仍归到打开当天。
        at: _openedAt,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    appRouteObserver.unsubscribe(this);
    // 退出阅读页只解绑高亮，不中断后台听书（M9.3）。
    _tts.unbindReader();
    final location = _location;
    if (_opened && location != null) {
      unawaited(
        _progress.save(
          widget.bookId,
          ReaderProgress(
            cfi: location.cfi,
            chapterIndex: location.chapterIndex,
            fraction: location.fraction,
            page: _recordPage(location),
            savedAt: DateTime.now(),
          ),
        ),
      );
      unawaited(
        _books.updateProgress(
          widget.bookId,
          chapterIndex: location.chapterIndex,
          fraction: location.fraction,
        ),
      );
    }
    // 结束计时并写入最后一段可见时长（被覆盖期间不计入）。
    _readingClock.stop();
    _flushReadingDuration();
    _bridge.dispose();
    super.dispose();
  }

  Future<void> _tryOpen() async {
    if (_opening || _opened || !_jsReady) return;
    final book = _books.byId(widget.bookId);
    if (book == null) {
      setState(() {
        _loading = false;
        _error = '书籍不存在或已删除';
      });
      return;
    }
    _opening = true;
    try {
      final bytes = _bytes ?? await readReaderBookFile(book.id, book.fileName);
      if (bytes == null || bytes.isEmpty) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = '书籍文件缺失，请回到书架重新导入';
        });
        return;
      }
      _bytes = bytes;
      // 换书时结束上一本的听书，避免高亮/断点串书。
      if (_tts.active && _tts.bookId != book.id) await _tts.stop();
      _tts.bindReader(
        book: book,
        port: _ttsPort,
        chapterTitleOf: (index) =>
            index < _toc.length ? _toc[index].label : '第${index + 1}章',
        chapterTitles: [for (final item in _toc) item.label],
      );
      if (!mounted) return;
      // 先读出上次进度再开始加载：WebView 首帧会先报 0 位置，
      // 若先加载再读进度，续读目标会被这次 0 位置覆盖。
      final saved = _progress.read(book.id);
      // 从播放条跳入：阅读位置对齐到正在朗读的章节，而不是旧阅读断点。
      final listening =
          _tts.active && _tts.bookId == book.id && _tts.chapterIndex >= 0;
      _resumeTarget = saved;
      _resumeSettled =
          listening || saved == null || saved.chapterIndex == 0;
      // PDF：读取页码侧车（缺失时退化为普通章节进度文案）。
      if (book.source == ReaderBookSource.localPdf) {
        final raw = await readReaderBookFile(book.id, PdfPageMap.fileName);
        if (raw != null) {
          _pdfPageMap = PdfPageMap.tryDecode(
            utf8.decode(raw, allowMalformed: true),
          );
        }
      }
      if (!mounted) return;
      final style = _buildStyle(context);
      _styleKey = _styleSignature(context);
      await _bridge.setStyle(style);
      await _bridge.openAt(
        chapterIndex: listening
            ? _tts.chapterIndex
            : (saved?.chapterIndex ?? book.lastChapterIndex),
        fraction: listening ? 0 : (saved?.fraction ?? book.lastFraction),
        cfi: listening ? null : saved?.cfi,
      );
      final ok = await _bridge.loadBook(
        fileName: book.fileName,
        bytes: bytes,
      );
      if (!ok) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = _loadErrorMessage();
        });
        return;
      }
      _opened = true;
      // 打开前的可见停留同样属于本次阅读（沿用原口径），这里只确保计时在跑。
      _syncReadingClock();
      // renderer 就绪后再注入一次样式（模式切换依赖 renderer 属性）。
      await _bridge.setStyle(style);
      await _applyAnnotations();
      // 再次绑定：若听书会话仍在后台，补挂高亮/续读下一章。
      _tts.bindReader(
        book: book,
        port: _ttsPort,
        chapterTitleOf: (index) =>
            index < _toc.length ? _toc[index].label : '第${index + 1}章',
        chapterTitles: [for (final item in _toc) item.label],
      );
      // 听书会话仍在后台：以朗读段落为锚点定位正文（未就绪时自动重试）。
      if (listening && mounted) {
        unawaited(_anchorToTtsParagraph());
      }
      _recordHistory(
        book,
        listening
            ? _tts.chapterIndex
            : (saved?.chapterIndex ?? book.lastChapterIndex),
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
      });
      // 自动朗读的兜底触发：个别文件（大 PDF）首帧 relocate 很晚，
      // 不能只等那一次回调；_pendingAutoListen 保证总共只跑一次。
      if (_pendingAutoListen) {
        unawaited(
          Future<void>.delayed(
            const Duration(milliseconds: 600),
            () {
              if (mounted) _consumeAutoListen();
            },
          ),
        );
      }
      // 后台预热：提前初始化播放内核并预合成当前页首句，缩短点耳机到出声的
      // 等待。稍作延时等排版稳定；预热失败静默，不影响阅读或后续起播。
      unawaited(Future<void>.delayed(
        const Duration(milliseconds: 600),
        () => _tts.warmUp(),
      ));
    } catch (e) {
      debugPrint('[reader] 打开书籍失败：$e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '打开书籍失败：$e';
      });
    } finally {
      _opening = false;
    }
  }

  /// 打开失败文案：保留 WebView 回传的原始原因，低版本内核/损坏文件能直接看出。
  String _loadErrorMessage() {
    const base = '书籍解析失败，文件可能已损坏';
    final detail = _bridge.lastLoadError?.trim();
    if (detail == null || detail.isEmpty) return base;
    final brief = detail.length > 160 ? '${detail.substring(0, 160)}…' : detail;
    return '$base\n$brief';
  }

  /// 页码文案：翻页模式给出「当前页 / 总页数」，滚动模式无静态分页返回 null。
  ///
  /// - PDF：用页码侧车（[PdfPageMap]）把章内进度换算成原始 PDF 页码，总页数精确；
  /// - EPUB/TXT：当前页是渲染器实测的屏页，总页数按当前章「字数/屏」密度折算。
  String? _pageLabel() {
    if (_typography.value.flow != ReaderFlow.paged) return null;
    final location = _location;
    if (location == null) return null;
    final map = _pdfPageMap;
    if (map != null && map.pageCount > 0) {
      final chapter = map.chapterAt(location.chapterIndex);
      if (chapter == null) return null;
      final span = chapter.endPage - chapter.startPage + 1;
      if (span <= 0) return null;
      final offset =
          (location.fraction.clamp(0.0, 1.0) * span).floor().clamp(0, span - 1);
      return '${chapter.startPage + offset} / ${map.pageCount}';
    }
    final page = location.page;
    final total = location.pageCount;
    if (page == null || total == null || total <= 0) return null;
    return '$page / $total';
  }

  /// 页码快照（「最近记录」展示用）：PDF 走侧车换算原始页码，其余取渲染器页码。
  int? _recordPage(ReaderLocation location) {
    final map = _pdfPageMap;
    if (map != null && map.pageCount > 0) {
      final chapter = map.chapterAt(location.chapterIndex);
      if (chapter == null) return null;
      final span = chapter.endPage - chapter.startPage + 1;
      if (span <= 0) return null;
      final offset =
          (location.fraction.clamp(0.0, 1.0) * span).floor().clamp(0, span - 1);
      return chapter.startPage + offset;
    }
    return location.page;
  }

  /// 页脚页码：只在文案变化时推给 WebView，避免每次翻页多一次桥调用。
  void _syncPageLabel() {
    final label = _pageLabel() ?? '';
    if (label == _lastPageLabel) return;
    _lastPageLabel = label;
    unawaited(_bridge.setPageLabel(label));
  }

  void _recordHistory(ReaderBook book, int chapterIndex) {
    _activity.recordHistory(
      ReaderHistoryEntry(
        bookId: book.id,
        bookTitle: book.title,
        chapterTitle: book.lastReadAt == null
            ? '开始阅读'
            : '第${chapterIndex + 1}章',
        mode: ReaderActivityMode.reading,
        at: DateTime.now(),
      ),
    );
  }

  void _onBookMeta(ReaderBookMeta meta) {
    final book = _books.byId(widget.bookId);
    if (book == null) return;
    final next = book.copyWith(
      title: book.title.trim().isEmpty ? meta.title : book.title,
      author: book.author.isEmpty ? meta.author : book.author,
      chapterCount: meta.chapterCount > 0 ? meta.chapterCount : book.chapterCount,
    );
    if (next.title != book.title ||
        next.author != book.author ||
        next.chapterCount != book.chapterCount) {
      _books.upsert(next);
    }
  }

  void _onRelocated(ReaderLocation location) {
    if (!mounted) return;
    setState(() => _location = location);
    _syncPageLabel();
    // 续读目标未到达前（首帧通常报第 0 章），不写进度，避免覆盖断点。
    if (!_resumeSettled) {
      final target = _resumeTarget;
      if (target != null &&
          target.chapterIndex > 0 &&
          location.chapterIndex < target.chapterIndex) {
        return;
      }
      _resumeSettled = true;
    }
    // 续读定位稳定后才允许自动起播（否则会从第 0 章开头念）。
    _consumeAutoListen();
    // 暂停时翻页必须每次都对齐断点：它被放在进度 2 秒节流之前，
    // 否则快速翻几页后最后一次 relocate 被吞，播放键仍从旧段落（章首）恢复。
    unawaited(_syncPausedTtsToView(location));
    final now = DateTime.now();
    if (now.difference(_lastSaveAt) < const Duration(seconds: 2)) return;
    _lastSaveAt = now;
    unawaited(
      _progress.save(
        widget.bookId,
        ReaderProgress(
          cfi: location.cfi,
          chapterIndex: location.chapterIndex,
          fraction: location.fraction,
          page: _recordPage(location),
          savedAt: now,
        ),
      ),
    );
    unawaited(
      _books.updateProgress(
        widget.bookId,
        chapterIndex: location.chapterIndex,
        fraction: location.fraction,
      ),
    );
  }

  /// 仅暂停态回写：播放中段落推进由 TTS 自己驱动，跨页/自动滚动产生的
  /// reloc 携带的是「页首段」，回写会触发 repositionTo → _restartLoop，
  /// 把朗读拉回本页第 1 段（读完页末段后回绕）。
  Future<void> _syncPausedTtsToView(ReaderLocation location) async {
    if (!_tts.active ||
        !_tts.paused ||
        _tts.bookId != widget.bookId ||
        _tts.navigating ||
        location.ttsScroll ||
        location.chapterIndex != _tts.chapterIndex) {
      return;
    }
    var paragraph = location.paragraphIndex;
    paragraph ??= await _bridge.visibleParagraphIndexOrNull();
    if (paragraph != null && paragraph >= 0) {
      await _tts.repositionTo(location.chapterIndex, paragraph);
    }
  }

  /// 以朗读段落为唯一坐标锚定正文：章节未渲染时重试，直到高亮命中。
  Future<void> _anchorToTtsParagraph() async {
    for (var attempt = 0; attempt < 12; attempt++) {
      if (!mounted || !_tts.active || _tts.bookId != widget.bookId) return;
      if (await _bridge.highlightParagraph(_tts.paragraphIndex)) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// 起播句锚点：优先 WebView 当前页「第一句」判定；换章/排版刚完成时
  /// 第一次查询可能拿不到，短退避重试。彻底判不出才用 fraction 估算段落，
  /// 并退回该段句首，绝不默认成章首第 0 段。
  Future<ReaderSentenceAnchor> _resolveStartAnchor(
    int chapter,
    ReaderBook book,
    ReaderLocation? location,
  ) async {
    for (var attempt = 0; attempt < 6; attempt++) {
      final anchor = await _bridge.firstVisibleSentence(
        expectedChapter: chapter,
      );
      if (anchor != null) return anchor;
      await Future<void>.delayed(
        Duration(milliseconds: attempt < 2 ? 80 : 160),
      );
    }
    return ReaderSentenceAnchor(
      paragraph: await _resolveStartParagraph(chapter, book, location),
      charIndex: 0,
    );
  }

  /// fraction 兜底：WebView 判不出当前页时用
  /// 「全书 fraction → 章内比例 → 段落序号」估算，绝不退回章首第 0 段。
  Future<int> _resolveStartParagraph(
    int chapter,
    ReaderBook book,
    ReaderLocation? location,
  ) async {
    final chapters = book.chapterCount > 0 ? book.chapterCount : 1;
    final global = (location?.fraction ?? book.overallProgress)
        .clamp(0.0, 1.0)
        .toDouble();
    final local = (global * chapters - chapter).clamp(0.0, 1.0).toDouble();
    final paras = await _bridge.extractParagraphs(expectedChapter: chapter);
    if (paras.isEmpty) return 0;
    final index = (local * paras.length).floor();
    return index.clamp(0, paras.length - 1);
  }

  /// 消费「打开即朗读」标记：正文定位完成后只触发一次。
  void _consumeAutoListen() {
    if (!_pendingAutoListen || !_opened) return;
    _pendingAutoListen = false;
    final book = _books.byId(widget.bookId);
    if (book == null) return;
    unawaited(_startAutoListen(book));
  }

  /// 自动起播：同一本已在播就什么都不做，暂停态则继续，其余走正常起播链路。
  Future<void> _startAutoListen(ReaderBook book) async {
    if (_tts.active && _tts.bookId == book.id) {
      if (_tts.paused) await _tts.resume();
      return;
    }
    await _toggleTts(book);
  }

  Future<void> _toggleTts(ReaderBook book) async {
    if (!book.ttsAllowed) {
      _showTtsDisabled(book);
      return;
    }
    // 起播位置以「当前可见页」为准：跳页/跳章后点听书从当前页第一句开始，而非旧书签。
    final location = _location;
    final chapter = location?.chapterIndex ?? book.lastChapterIndex;
    // 不信任 relocate 里的 paragraphIndex（可能来自旧段落缓存/几何误判），
    // 总是重新解析当前页首句；解析失败也有 fraction 兜底，不会退回章首。
    final anchor = await _resolveStartAnchor(chapter, book, location);
    if (_tts.active && _tts.bookId == book.id) {
      if (_tts.playing) {
        await _tts.pause();
        return;
      }
      // 暂停中：把断点对齐到当前页首句后恢复。同一段内不回退句锚点，
      // 否则页首句（段首）会覆盖已读到一半的位置，听起来像「从整段重念」。
      await _tts.repositionTo(
        chapter,
        anchor.paragraph,
        charIndex: anchor.charIndex,
      );
      await _tts.resume();
      return;
    }
    if (_tts.active) await _tts.stop();
    _tts.bindReader(
      book: book,
      port: _ttsPort,
      chapterTitleOf: (index) =>
          index < _toc.length ? _toc[index].label : '第${index + 1}章',
    );
    await _tts.start(
      chapterIndex: chapter,
      paraIndex: anchor.paragraph,
      charIndex: anchor.charIndex,
      fromBookmark: false,
    );
  }

  void _showTtsDisabled(ReaderBook book) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(book.ttsDisabledReason ?? '该书籍暂不支持朗读')),
      );
  }

  String _subtitleText(
    ReaderBook book,
    ReaderLocation? location,
    int percent,
  ) {
    final map = _pdfPageMap;
    if (book.source == ReaderBookSource.localPdf && map != null) {
      if (location == null) return book.progressText;
      return '${map.labelForChapter(location.chapterIndex)} · $percent%';
    }
    return location == null
        ? book.progressText
        : '第${location.chapterIndex + 1}/${book.chapterCount} 章 · $percent%';
  }

  /// 沉浸阅读左上角章节信息：优先目录里的真实章节名，缺失时退化为章序号；
  /// PDF 沿用页码侧车的「第 N 页」文案，与顶栏/页脚口径一致。
  String _chapterLabel(ReaderBook book, ReaderLocation? location) {
    final index = location?.chapterIndex ?? book.lastChapterIndex;
    final map = _pdfPageMap;
    if (book.source == ReaderBookSource.localPdf && map != null) {
      return map.labelForChapter(index);
    }
    if (index >= 0 && index < _toc.length) {
      final label = _toc[index].label.trim();
      if (label.isNotEmpty) return label;
    }
    return '第${index + 1}章';
  }

  /// PDF 页码跳转：页码 → 章节（每 20 页一章）→ 阅读器跳章。
  Future<void> _openPageJump(ReaderBook book) async {
    final map = _pdfPageMap;
    if (map == null || map.pageCount <= 0) return;
    final current = map.chapterAt(_location?.chapterIndex ?? 0);
    final controller = TextEditingController(
      text: '${current?.startPage ?? 1}',
    );
    final page = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        void submit() {
          final value = int.tryParse(controller.text.trim());
          if (value == null || value < 1 || value > map.pageCount) return;
          Navigator.of(dialogContext).pop(value);
        }

        return AlertDialog(
          title: const Text('跳转到页码'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '页码（1–${map.pageCount}）',
              helperText: 'PDF 按每 ${map.pagesPerChapter} 页一章重排，跳转定位到该页所在章',
            ),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('跳转')),
          ],
        );
      },
    );
    controller.dispose();
    if (page == null || !mounted) return;
    await _bridge.goToChapter(map.chapterForPage(page));
  }

  ReaderStylePayload _buildStyle(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ReaderStylePayload(
      typography: _typography.value,
      background: theme.scaffoldBackgroundColor,
      foreground: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      accent: scheme.primary,
      hairline: scheme.outline,
      isDark: theme.brightness == Brightness.dark,
    );
  }

  String _styleSignature(BuildContext context) {
    final theme = Theme.of(context);
    final t = _typography.value;
    return '${theme.scaffoldBackgroundColor.toARGB32()}|'
        '${theme.colorScheme.onSurface.toARGB32()}|'
        '${theme.colorScheme.primary.toARGB32()}|'
        '${t.fontSize}|${t.lineHeight}|${t.margin}|${t.weight}|${t.flow.storageValue}';
  }

  Future<void> _refreshWeb(ReaderBook book) async {
    final service = context.read<ReaderImportService>();
    setState(() => _refreshing = true);
    try {
      final outcome = await service.refreshWeb(book);
      final updated = outcome.book;
      if (!mounted) return;
      setState(() => _refreshing = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '已重新抓取「${updated.title}」'
              '${outcome.notice == null ? '' : '；${outcome.notice}'}',
            ),
          ),
        );
      // 重新抓取后重载书籍：先回到未打开态再走一次 open 流程。
      _opened = false;
      _bytes = null;
      _toc.clear();
      setState(() => _loading = true);
      await _tryOpen();
    } on ReaderImportException catch (e) {
      if (!mounted) return;
      setState(() => _refreshing = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('重新抓取失败：${e.message}')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _refreshing = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('重新抓取失败：$e')));
    }
  }

  /// Web 端：弹层期间让正文 iframe 停止接收指针，关闭后还给正文。
  ///
  /// 只改 iframe 的 `pointer-events`，不动渲染，所以不会触发重新分栏。
  Future<void> _withWebPassthrough(Future<void> Function() open) async {
    if (!kIsWeb) {
      await open();
      return;
    }
    setReaderPointerPassthrough(true);
    try {
      await open();
    } finally {
      if (_selection == null) setReaderPointerPassthrough(false);
    }
  }

  void _openToc() {
    unawaited(
      _withWebPassthrough(
        () => showReaderTocSheet(
          context,
          items: List<ReaderTocItem>.from(_toc),
          currentIndex: _location?.chapterIndex ?? 0,
          onSelect: (item) {
            if (item.href.isEmpty) {
              _bridge.goToChapter(item.index);
            } else {
              _bridge.goToHref(item.href);
            }
          },
        ),
      ),
    );
  }

  void _openSettings() {
    unawaited(
      _withWebPassthrough(
        () => showReaderSettingsSheet(context, store: _typography),
      ),
    );
  }

  void _dismissSelection() {
    _bridge.clearSelection();
    if (mounted) setState(() => _selection = null);
    if (kIsWeb) setReaderPointerPassthrough(false);
  }

  Future<void> _saveHighlight(ReaderAnnotationColor color) async {
    final selection = _selection;
    final book = _books.byId(widget.bookId);
    if (selection == null || book == null) return;
    final now = DateTime.now();
    final annotation = ReaderAnnotation(
      id: 'anno_${now.microsecondsSinceEpoch}',
      bookId: book.id,
      bookTitle: book.title,
      chapterIndex: selection.chapterIndex,
      chapterTitle: _chapterTitle(selection.chapterIndex),
      cfi: selection.cfi,
      text: selection.text,
      color: color,
      fraction: _location?.fraction,
      createdAt: now,
      updatedAt: now,
    );
    await _annotations.upsert(annotation);
    await _bridge.addAnnotation(annotation);
    _dismissSelection();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已加入划线')));
  }

  String _chapterTitle(int index) => index >= 0 && index < _toc.length
      ? _toc[index].label
      : '第${index + 1}章';

  Future<void> _copySelection() async {
    final text = _selection?.text;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    _dismissSelection();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已复制选中内容')));
  }

  void _lookupSelection() {
    final text = _selection?.text;
    if (text == null) return;
    final dictionary = context.read<DictionaryService>();
    if (!dictionary.isInstalled) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('请先下载离线词库'),
            action: SnackBarAction(
              label: '去下载',
              onPressed: () => context.push('/profile/dictionary'),
            ),
          ),
        );
      return;
    }
    _dismissSelection();
    showDictionaryLookupSheet(context, text: text, service: dictionary);
  }

  void _onAnnotationTap(String cfi) {
    final annotation = _annotations
        .byBook(widget.bookId)
        .where((e) => e.cfi == cfi)
        .toList();
    if (annotation.isEmpty || !mounted) return;
    showReaderAnnotationEditorSheet(
      context,
      annotation: annotation.first,
      onSave: (color) async {
        final updated = annotation.first.copyWith(
          color: color,
          updatedAt: DateTime.now(),
        );
        await _annotations.upsert(updated);
        await _bridge.removeAnnotation(cfi);
        await _bridge.addAnnotation(updated);
      },
      onDelete: () async {
        await _annotations.remove(widget.bookId, annotation.first.id);
        await _bridge.removeAnnotation(cfi);
      },
    );
  }

  Future<void> _applyAnnotations() =>
      _bridge.setAnnotations(_annotations.byBook(widget.bookId));

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final book = context.watch<ReaderBookStore>().byId(widget.bookId);
    // 排版设置变化要触发重建，才能把新字号/行距推给 WebView。
    context.watch<ReaderTypographyStore>();
    final tts = context.watch<TtsSession>();

    if (book == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('阅读')),
        body: const Center(child: Text('书籍不存在或已删除')),
      );
    }

    // 排版 / 皮肤变化时把新样式推给 WebView（渲染器就绪后）。
    final style = _buildStyle(context);
    final signature = _styleSignature(context);
    if (_opened && signature != _styleKey) {
      _styleKey = signature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _bridge.setStyle(style);
        // 版式重建会重置覆盖层，稍后重放划线（foliate 的 create-overlay 也会补当前章）。
        unawaited(Future<void>.delayed(
          const Duration(milliseconds: 260),
          _applyAnnotations,
        ));
        // 排版变化会重建分栏/页脚：先重设页码，新的页码等 JS 重算后回推。
        _syncPageLabel();
      });
    }

    final location = _location;
    final percent = book.chapterCount > 0
        ? ((location == null
                    ? book.overallProgress
                    : (location.chapterIndex + location.fraction) /
                        book.chapterCount) *
                100)
              .clamp(0, 100)
              .round()
        : book.progressPercent;

    // Web 端：正文 iframe 必须按顶/底栏高度内缩，否则栏上的按钮被 iframe 盖住，
    // 点击全部落进正文（目录、朗读、排版点不到就是这么来的）。
    final bool web = kIsWeb;
    final bool ttsBarVisible = tts.active && tts.bookId == book.id;
    final double webInsetTop = web ? _webTopBarHeight : 0;
    final double webInsetBottom = web
        ? _webBottomBarHeight + (ttsBarVisible ? _webTtsBarHeight : 0)
        : 0;

    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.only(
                  top: webInsetTop,
                  bottom: webInsetBottom,
                ),
                child: InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(_readerUrl)),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    transparentBackground: true,
                    supportZoom: false,
                    disableContextMenu: true,
                    // 本地 asset 不缓存：升级 APK 后必须拿到新版 index.html，
                    // 否则 WebView 会继续用旧桥协议（缺失段落索引字段）。
                    cacheEnabled: false,
                    cacheMode: CacheMode.LOAD_NO_CACHE,
                    // Web 端没有 AssetLoader：页面走同源 http(s) 直连。
                    webViewAssetLoader: kIsWeb
                        ? null
                        : WebViewAssetLoader(
                            domain: _assetDomain,
                            pathHandlers: [
                              AssetsPathHandler(path: '/assets/'),
                            ],
                          ),
                  ),
                  onWebViewCreated: _bridge.attach,
                  onConsoleMessage: (controller, message) {
                    if (message.message.startsWith('READER_MSG')) {
                      debugPrint('[reader:console] ${message.message}');
                    }
                  },
                ),
              ),
            ),
            // Web 端划词条浮起时正文 iframe 被置为不可点（否则栏上按钮点不到），
            // 于是「点正文取消选区」也没了落点：在正文区域铺一层透明层接管点击。
            if (web && _selection != null && !_loading && _error == null)
              Positioned(
                left: 0,
                right: 0,
                top: webInsetTop,
                bottom: webInsetBottom,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _dismissSelection,
                ),
              ),
            if (_selection != null && !_loading && _error == null)
              Positioned(
                left: (_selection!.x + _selection!.width / 2 - 118)
                    .clamp(8.0, MediaQuery.of(context).size.width - 244)
                    .toDouble(),
                // 划词坐标是 iframe 视口坐标，Web 端要补上顶栏内缩的偏移。
                top: (_selection!.y - 54 + webInsetTop)
                    .clamp(
                      webInsetTop + 8.0,
                      MediaQuery.of(context).size.height - 72,
                    )
                    .toDouble(),
                child: ReaderSelectionBar(
                  onHighlight: () => _saveHighlight(ReaderAnnotationColor.yellow),
                  onLookup: _lookupSelection,
                  onCopy: _copySelection,
                  onDismiss: _dismissSelection,
                ),
              ),
            if (_loading)
              Positioned.fill(
                // 遮罩同时吃掉触摸：平台视图在遮罩下面，不拦住的话用户的开场
                // 滑动会落到还没打开完的正文上，等落点定位完成又被覆盖掉，
                // 看起来就是「第一页怎么滑都不翻」。
                child: AbsorbPointer(
                  child: ColoredBox(
                    color: scheme.surface,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(strokeWidth: 2.4),
                          SizedBox(height: tokens.spaceMd),
                          Text('正在打开《${book.title}》…', style: tokens.bodyStyle),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_error != null)
              Positioned.fill(
                child: ColoredBox(
                  color: scheme.surface,
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(tokens.spaceLg),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error_outline_rounded, color: scheme.error),
                          SizedBox(height: tokens.spaceMd),
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: tokens.bodyStyle,
                          ),
                          SizedBox(height: tokens.spaceMd),
                          OutlinedButton(
                            onPressed: () => Navigator.of(context).maybePop(),
                            child: const Text('返回书架'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            // 顶栏（点击正文中间区域切换显隐）
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedSlide(
                offset: _toolbarVisible ? Offset.zero : const Offset(0, -1),
                duration: const Duration(milliseconds: 180),
                child: AnimatedOpacity(
                  opacity: _toolbarVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_toolbarVisible,
                    child: Container(
                      // Web 端固定高度：正文 iframe 就是按这个值内缩的。
                      height: web ? _webTopBarHeight : null,
                      color: scheme.surface,
                      padding: EdgeInsets.fromLTRB(
                        tokens.spaceXs,
                        tokens.spaceXs,
                        tokens.spaceSm,
                        tokens.spaceXs,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '返回',
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(Icons.arrow_back_ios_new_rounded),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  book.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.sectionStyle,
                                ),
                                Text(
                                  _subtitleText(book, location, percent),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.captionStyle,
                                ),
                              ],
                            ),
                          ),
                          if (book.source == ReaderBookSource.webArticle)
                            IconButton(
                              tooltip: '重新抓取',
                              onPressed:
                                  _refreshing ? null : () => _refreshWeb(book),
                              icon: _refreshing
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.refresh_rounded),
                            ),
                          if (book.source == ReaderBookSource.localPdf &&
                              _pdfPageMap != null)
                            IconButton(
                              tooltip: '跳转页码',
                              onPressed: () => _openPageJump(book),
                              icon: const Icon(Icons.numbers_rounded),
                            ),
                          IconButton(
                            tooltip: book.ttsAllowed
                                ? ((_tts.active && _tts.bookId == book.id)
                                      ? '听书控制'
                                      : '听书')
                                : '该 PDF 已关闭朗读',
                            onPressed: book.ttsAllowed
                                ? () => _toggleTts(book)
                                : null,
                            icon: Icon(
                              (_tts.active && _tts.bookId == book.id)
                                  ? Icons.headphones_rounded
                                  : Icons.headphones_outlined,
                            ),
                          ),
                          IconButton(
                            tooltip: '排版',
                            onPressed: _openSettings,
                            icon: const Icon(Icons.tune_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 沉浸阅读（顶栏隐藏）时左上角常驻章节 + 全书进度：
            // 落在渲染器的页眉留白里，渐隐衬底保证滚动模式下正文滚到顶部也清晰；
            // IgnorePointer 让点击/翻页手势照常穿透到 WebView。
            if (!_loading && _error == null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _toolbarVisible ? 0 : 1,
                    duration: const Duration(milliseconds: 180),
                    child: Container(
                      padding: EdgeInsets.fromLTRB(
                        tokens.spaceMd,
                        tokens.spaceXs,
                        tokens.spaceMd,
                        tokens.spaceSm,
                      ),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            scheme.surface,
                            scheme.surface.withValues(alpha: 0),
                          ],
                        ),
                      ),
                      child: Text(
                        '${_chapterLabel(book, location)} · 全书 $percent%',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.captionStyle.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // B 级提示：文字抽取不可靠的 PDF 关闭朗读（M10.3）。
            if (!book.ttsAllowed && _toolbarVisible)
              Positioned(
                top: 72,
                left: tokens.spaceSm,
                right: tokens.spaceSm,
                child: Material(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.headset_off_rounded,
                          size: 18,
                          color: scheme.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '该 PDF 文字抽取不可靠，已关闭朗读（仍可阅读）',
                            style: tokens.captionStyle.copyWith(
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // 听书控制条（退出页面后仍可在通知栏控制）
            if (tts.active && tts.bookId == book.id)
              Positioned(
                left: tokens.spaceSm,
                right: tokens.spaceSm,
                // Web 端压在底栏上方的内缩区里，按钮才点得到。
                bottom: web
                    ? _webBottomBarHeight + tokens.spaceXs
                    : (_toolbarVisible ? 66 : tokens.spaceSm),
                child: ReaderTtsBar(session: tts),
              ),
            // 底栏：进度 + 翻页
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: AnimatedSlide(
                offset: _toolbarVisible ? Offset.zero : const Offset(0, 1),
                duration: const Duration(milliseconds: 180),
                child: AnimatedOpacity(
                  opacity: _toolbarVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_toolbarVisible,
                    child: Container(
                      // Web 端固定高度：正文 iframe 就是按这个值内缩的。
                      height: web ? _webBottomBarHeight : null,
                      color: scheme.surface,
                      padding: EdgeInsets.fromLTRB(
                        tokens.spaceMd,
                        tokens.spaceXs,
                        tokens.spaceSm,
                        tokens.spaceXs,
                      ),
                      child: Row(
                        children: [
                          Text(
                            _typography.value.flow.label,
                            style: tokens.captionStyle,
                          ),
                          const Spacer(),
                          // 页码：翻页模式「当前页 / 总页数」（与常驻页脚同一口径）；
                          // 滚动模式无静态分页，退化为全书进度百分比。
                          if (_typography.value.flow == ReaderFlow.scrolled)
                            Text(
                              '全书 $percent%',
                              style: tokens.captionStyle.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          else if (_pageLabel() != null)
                            Text(
                              _pageLabel()!,
                              style: tokens.captionStyle.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          SizedBox(width: tokens.spaceXs),
                          // 目录图标固定在页面右下侧；翻页交给正文手势/点击。
                          IconButton(
                            tooltip: '目录',
                            onPressed: _openToc,
                            icon: const Icon(Icons.format_list_bulleted_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 阅读页 → TTS 的端口实现：所有 WebView 交互都经由 [ReaderBridge]。
class _BridgeTtsPort implements TtsReaderPort {
  _BridgeTtsPort(this._bridge);

  final ReaderBridge _bridge;

  @override
  Future<int> currentChapter() => _bridge.currentChapter();

  @override
  Future<List<String>> paragraphsOf(int chapterIndex) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    // 「该章从未就绪」与「就绪但抽不到正文」必须区分开：
    // 前者多为 WebView 被冻结/渲染进程被杀（如锁屏期间），抛
    // TtsReaderUnavailableException 让上层暂停等待恢复；后者才是真空章。
    // 若统一返回空数组，上层会按空章逐章连跳并把断点爬到几十章之外。
    var everReady = false;
    var emptyRetries = 0;
    while (DateTime.now().isBefore(deadline)) {
      if (await _bridge.isChapterReady(chapterIndex)) {
        everReady = true;
        // extractParagraphs 自带章号校验，抽到即返回，不再固定空等 240ms；
        // 这 240ms 曾直接叠加在「点耳机 → 出声」的等待里。
        final list = await _bridge.extractParagraphs(
          expectedChapter: chapterIndex,
        );
        if (list.isNotEmpty) return list;
        // 就绪却抽不到正文：封面/纯图片页本来就没有段落；分栏未完成的窗口
        // 也只差这一小会。短暂重试几次即按空章返回，**绝不再 goToChapter**：
        // 那会把正在翻页的用户反复拽回这一章（表现为「翻过去又自动弹回第一页」）。
        if (++emptyRetries > 2) return const [];
        await Future<void>.delayed(const Duration(milliseconds: 160));
        continue;
      }
      await _bridge.goToChapter(chapterIndex);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (!everReady) {
      throw const TtsReaderUnavailableException(
        '章节迟迟未渲染就绪，阅读页 WebView 可能已不可用',
      );
    }
    // 章已就绪但始终抽不到正文：按空章处理，不朗读任何可能错章的文本。
    return const [];
  }

  @override
  Future<List<String>?> readyParagraphs(int chapterIndex) async {
    // 只读当前已就绪的章，不触发任何跳章/重排：后台预热绝不能动用户的翻页。
    if (!await _bridge.isChapterReady(chapterIndex)) return null;
    final list = await _bridge.extractParagraphs(expectedChapter: chapterIndex);
    return list.isEmpty ? null : list;
  }

  @override
  Future<void> highlight(
    int paragraphIndex, {
    bool scroll = true,
    int? startChar,
    int? endChar,
  }) async {
    if (scroll) {
      await _bridge.highlightParagraph(
        paragraphIndex,
        startChar: startChar,
        endChar: endChar,
      );
    } else {
      await _bridge.markParagraph(
        paragraphIndex,
        startChar: startChar,
        endChar: endChar,
      );
    }
  }

  @override
  Future<void> clearHighlight() => _bridge.clearHighlight();

  @override
  Future<int> visibleParagraph() => _bridge.visibleParagraphIndex();

  @override
  Future<int?> visibleParagraphStrict() =>
      _bridge.visibleParagraphIndexOrNull();

  @override
  Future<ReaderSentenceAnchor?> firstVisibleSentence({
    int? expectedChapter,
  }) =>
      _bridge.firstVisibleSentence(expectedChapter: expectedChapter);
}
