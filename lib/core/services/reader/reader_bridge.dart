import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../domain/reader_annotation.dart';
import 'reader_typography.dart';
import 'reader_web_channel.dart';

/// 一本书在 WebView 内解析出的元数据（`onBookMeta`）。
class ReaderBookMeta {
  const ReaderBookMeta({
    required this.title,
    required this.author,
    required this.chapterCount,
  });

  final String title;
  final String author;
  final int chapterCount;
}

/// 阅读位置（`onRelocated`）。
class ReaderLocation {
  const ReaderLocation({
    required this.chapterIndex,
    required this.fraction,
    required this.cfi,
    this.page,
    this.pageCount,
    this.paragraphIndex,
    this.ttsScroll = false,
  });

  final int chapterIndex;
  final double fraction;
  final String cfi;

  /// 全书当前页码 / 总页数（JS 侧按字数估算，拿不到时为 null）。
  final int? page;
  final int? pageCount;

  /// 本次重定位时页首可见段落下标（段落尚未提取时为 null）。
  final int? paragraphIndex;

  /// 该次重定位是否由朗读高亮滚动触发（是则应忽略，避免反写朗读位置）。
  final bool ttsScroll;
}

/// 用户在正文中的选区（供划线与查词共用）。
/// 坐标为 WebView 视口坐标，用于放置 Flutter 浮层。
class ReaderSelection {
  const ReaderSelection({
    required this.chapterIndex,
    required this.cfi,
    required this.text,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int chapterIndex;
  final String cfi;
  final String text;
  final double x;
  final double y;
  final double width;
  final double height;

  double get bottom => y + height;
}

/// 起播句锚点：当前页第一句所在的段落下标与该句在段内归一化文本中的起始下标。
/// 字符口径与 [ReaderBridge.extractParagraphs] 返回的段落文本一致。
class ReaderSentenceAnchor {
  const ReaderSentenceAnchor({
    required this.paragraph,
    required this.charIndex,
  });

  final int paragraph;
  final int charIndex;
}

/// 目录项（`onToc`）。
class ReaderTocItem {
  const ReaderTocItem({
    required this.index,
    required this.label,
    required this.href,
  });

  final int index;
  final String label;
  final String href;
}

/// 一条 JS→Dart 桥消息。
class ReaderBridgeMessage {
  const ReaderBridgeMessage({required this.name, required this.payload});

  final String name;
  final Map<String, dynamic> payload;

  /// 解析 `{name, payload}`；结构不合法返回 null（JS 侧异常不应带崩页面）。
  static ReaderBridgeMessage? parse(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name']?.toString();
    if (name == null || name.isEmpty) return null;
    final payload = raw['payload'];
    return ReaderBridgeMessage(
      name: name,
      payload: payload is Map
          ? Map<String, dynamic>.from(payload)
          : const <String, dynamic>{},
    );
  }
}

/// 注入给 WebView 的排版 / 主题载荷（`setStyle`）。
class ReaderStylePayload {
  const ReaderStylePayload({
    required this.typography,
    required this.background,
    required this.foreground,
    required this.muted,
    required this.accent,
    required this.hairline,
    required this.isDark,
  });

  final ReaderTypography typography;
  final Color background;
  final Color foreground;
  final Color muted;
  final Color accent;
  final Color hairline;
  final bool isDark;

  /// `#AARRGGBB` → `#RRGGBB`（css 不接受 8 位写法时更稳妥）。
  static String _hex(Color color) {
    final argb = color.toARGB32();
    final rgb = argb & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  Map<String, dynamic> toJson() => {
    'fontSize': typography.fontSize,
    'lineHeight': typography.lineHeight,
    'margin': typography.margin,
    'weight': typography.weight,
    'mode': typography.flow.jsValue,
    'colors': {
      'bg': _hex(background),
      'fg': _hex(foreground),
      'muted': _hex(muted),
      'accent': _hex(accent),
      'line': _hex(hairline),
    },
    'dark': isDark,
  };
}

/// WebView ↔ Dart 桥协议封装（docs/reader-design.md §4.2）。
///
/// 页面层只通过本类读写阅读会话，禁止在 UI 代码里直接调用 webview API。
class ReaderBridge {
  ReaderBridge({
    this.onReady,
    this.onBookMeta,
    this.onRelocated,
    this.onToc,
    this.onTapCenter,
    this.onSelection,
    this.onSelectionCleared,
    this.onAnnotationTap,
    this.onError,
    this.log,
  });

  static const handlerName = 'readerMessage';

  /// 每次 evaluateJavascript 传输的 base64 长度（4 的倍数），
  /// 避免单条 JS 表达式过大导致 Android WebView 卡顿/失败。
  static const int chunkSize = 200000;

  final VoidCallback? onReady;
  final ValueChanged<ReaderBookMeta>? onBookMeta;
  final ValueChanged<ReaderLocation>? onRelocated;
  final ValueChanged<List<ReaderTocItem>>? onToc;
  final VoidCallback? onTapCenter;
  final ValueChanged<ReaderSelection>? onSelection;
  final VoidCallback? onSelectionCleared;
  final ValueChanged<String>? onAnnotationTap;
  final ValueChanged<String>? onError;
  final void Function(String message)? log;

  InAppWebViewController? _controller;
  final List<String> _pending = [];
  bool _ready = false;
  Completer<bool>? _loadCompleter;

  /// 最近一次打开书籍失败时 JS 侧回传的原因（成功/未报错为 null）。
  ///
  /// 解析失败在 WebView 内被 catch 后只剩布尔结果，页面只能给出笼统提示；
  /// 保留原始原因便于定位（如低版本内核不支持某解压格式）。
  String? lastLoadError;

  bool get isReady => _ready;

  /// 必须在 `onWebViewCreated` 内调用（注册 JS handler + 保存 controller）。
  ///
  /// Web 端没有 `addJavaScriptHandler`（调用会抛 `UnimplementedError`），
  /// 改走 `postMessage` 通道，回调口径与原生保持一致。
  void attach(InAppWebViewController controller) {
    _controller = controller;
    if (kIsWeb) {
      listenReaderMessages(_handle);
      return;
    }
    controller.addJavaScriptHandler(
      handlerName: handlerName,
      callback: _handle,
    );
  }

  void _handle(List<dynamic> args) {
    final message = args.isEmpty
        ? null
        : ReaderBridgeMessage.parse(args.first);
    if (message == null) return;
    final p = message.payload;
    switch (message.name) {
      case 'onReady':
        _ready = true;
        log?.call('bridge ready');
        _flush();
        onReady?.call();
      case 'onBookMeta':
        onBookMeta?.call(
          ReaderBookMeta(
            title: p['title']?.toString() ?? '',
            author: p['author']?.toString() ?? '',
            chapterCount: (p['chapterCount'] as num?)?.toInt() ?? 0,
          ),
        );
      case 'onLoadComplete':
        if (_loadCompleter?.isCompleted == false) {
          _loadCompleter!.complete(true);
        }
      case 'onRelocated':
        onRelocated?.call(
          ReaderLocation(
            chapterIndex: (p['index'] as num?)?.toInt() ?? 0,
            fraction: (p['fraction'] as num?)?.toDouble() ?? 0,
            cfi: p['cfi']?.toString() ?? '',
            page: (p['page'] as num?)?.toInt(),
            pageCount: (p['pageCount'] as num?)?.toInt(),
            paragraphIndex: (p['paragraph'] as num?)?.toInt(),
            ttsScroll: p['ttsScroll'] == true,
          ),
        );
      case 'onToc':
        final raw = p['items'];
        final items = <ReaderTocItem>[];
        if (raw is List) {
          for (var i = 0; i < raw.length; i++) {
            final item = raw[i];
            if (item is! Map) continue;
            items.add(
              ReaderTocItem(
                index: (item['index'] as num?)?.toInt() ?? i,
                label: item['label']?.toString() ?? '第${i + 1}章',
                href: item['href']?.toString() ?? '',
              ),
            );
          }
        }
        onToc?.call(items);
      case 'onTapCenter':
        onTapCenter?.call();
      case 'onSelection':
        final cfi = p['cfi']?.toString() ?? '';
        final text = p['text']?.toString().trim() ?? '';
        if (cfi.isNotEmpty && text.isNotEmpty) {
          onSelection?.call(
            ReaderSelection(
              chapterIndex: (p['chapterIndex'] as num?)?.toInt() ?? 0,
              cfi: cfi,
              text: text,
              x: (p['x'] as num?)?.toDouble() ?? 0,
              y: (p['y'] as num?)?.toDouble() ?? 0,
              width: (p['width'] as num?)?.toDouble() ?? 0,
              height: (p['height'] as num?)?.toDouble() ?? 0,
            ),
          );
        }
      case 'onSelectionCleared':
        onSelectionCleared?.call();
      case 'onAnnotationTap':
        final cfi = p['cfi']?.toString() ?? '';
        if (cfi.isNotEmpty) onAnnotationTap?.call(cfi);
      case 'onError':
        final message = p['message']?.toString() ?? '未知错误';
        lastLoadError = message;
        onError?.call(message);
        if (_loadCompleter?.isCompleted == false) {
          _loadCompleter!.complete(false);
        }
      default:
        log?.call('未处理消息 ${message.name}');
    }
  }

  /// 打开书籍：分片传 base64，避免单条 JS 表达式过大。
  ///
  /// 完成信号走 `onLoadComplete` / `onError` 消息（`evaluateJavascript`
  /// 对 async 函数只会拿到 Promise，不能靠返回值判断）。
  Future<bool> loadBook({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (_controller == null) return false;
    final completer = Completer<bool>();
    _loadCompleter = completer;
    lastLoadError = null;
    try {
      final b64 = base64Encode(bytes);
      _send('window.reader.beginLoad(${b64.length})');
      for (var i = 0; i < b64.length; i += chunkSize) {
        final end = (i + chunkSize > b64.length) ? b64.length : i + chunkSize;
        // 个别 WebView 执行脚本不回传返回值（null）并不代表写入失败，
        // 是否完整由 finishLoad 里的长度校验兜底，这里只拦明确的失败。
        final ok = await _eval(
          "window.reader.pushChunk('${b64.substring(i, end)}')",
        );
        if (ok == false) return false;
      }
      await _eval('window.reader.finishLoad(${jsonEncode(fileName)})');
      return await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          // Web 端最容易踩的是「桥没通」：evaluateJavascript 静默返回 null，
          // 阅读器永远等不到字节。把原因写进 lastLoadError，页面能直接显示。
          lastLoadError = kIsWeb
              ? '阅读器 60 秒内没有拿到书籍数据（Web 桥接异常或文件过大）'
              : '阅读器 60 秒内没有完成解析';
          return false;
        },
      );
    } finally {
      if (identical(_loadCompleter, completer)) _loadCompleter = null;
    }
  }

  /// 定位：优先 CFI（章内精确位置），否则章节索引 + 章内比例。
  Future<void> openAt({
    int chapterIndex = 0,
    double fraction = 0,
    String? cfi,
  }) {
    final payload = <String, dynamic>{
      'chapterIndex': chapterIndex,
      'fraction': fraction,
      if (cfi != null && cfi.isNotEmpty) 'cfi': cfi,
    };
    return _send('window.reader.openAt(${jsonEncode(payload)})');
  }

  /// 排版 / 主题注入。
  Future<void> setStyle(ReaderStylePayload style) {
    return _send('window.reader.setStyle(${jsonEncode(style.toJson())})');
  }

  Future<void> requestToc() => _send('window.reader.requestToc()');

  Future<void> goToChapter(int index) =>
      _send('window.reader.goToChapter($index)');

  Future<void> goToHref(String href) =>
      _send('window.reader.goToHref(${jsonEncode(href)})');

  Future<void> next() => _send('window.reader.next()');

  Future<void> prev() => _send('window.reader.prev()');

  /// 页脚页码：写入渲染器自带的页脚留白（不遮正文、随排版重建后重设）。
  Future<void> setPageLabel(String label) =>
      _send('window.reader.setPageLabel(${jsonEncode(label)})');

  // ---- M9.3 TTS：段落提取 / 高亮跟随 / 位置查询 -------------------------

  /// 当前渲染章节索引（未就绪返回 0）。
  Future<int> currentChapter() async {
    final raw = await _eval('window.reader.currentChapterIndex()');
    return _asInt(raw);
  }

  Future<bool> isChapterReady(int index) async {
    final raw = await _eval('window.reader.isChapterReady($index)');
    return raw == true || raw?.toString() == 'true';
  }

  /// 提取当前章节正文段落（纯文本数组，同步 JS 调用）。
  /// [expectedChapter] 给定时，JS 端会校验渲染文档确属该章，否则返回空数组，
  /// 避免换章过渡期把上一章正文当成新章朗读。
  Future<List<String>> extractParagraphs({int? expectedChapter}) async {
    final arg = expectedChapter == null ? '' : '$expectedChapter';
    final raw = await _eval('window.reader.extractParagraphs($arg)');
    final decoded = raw is String ? _tryDecode(raw) : raw;
    if (decoded is List) {
      return [
        for (final item in decoded)
          if (item != null && item.toString().trim().isNotEmpty)
            item.toString(),
      ];
    }
    return const [];
  }

  /// 高亮并滚动到指定段落；返回是否真正命中（章节未就绪/节点缺失为 false）。
  /// [startChar]/[endChar] 给定时只高亮段内这一短句区间。
  Future<bool> highlightParagraph(
    int index, {
    int? startChar,
    int? endChar,
  }) =>
      _callTtsMark(
        'highlightParagraph',
        index,
        startChar: startChar,
        endChar: endChar,
      );

  /// 只换高亮、不滚动（暂停中翻页同步用，避免把页面拽回长段开头）。
  Future<bool> markParagraph(
    int index, {
    int? startChar,
    int? endChar,
  }) =>
      _callTtsMark(
        'markParagraph',
        index,
        startChar: startChar,
        endChar: endChar,
      );

  Future<bool> _callTtsMark(
    String method,
    int index, {
    int? startChar,
    int? endChar,
  }) async {
    final args = <String>[index.toString()];
    if (startChar != null && endChar != null && endChar > startChar) {
      args.add(startChar.toString());
      args.add(endChar.toString());
    }
    final raw = await _eval('window.reader.$method(${args.join(',')})');
    return raw == true || raw?.toString() == 'true';
  }

  Future<void> clearHighlight() => _send('window.reader.clearHighlight()');

  /// 当前可见区域所在段落；取不到返回 0。
  Future<int> visibleParagraphIndex() async {
    final raw = await _eval('window.reader.visibleParagraphIndex()');
    return _asInt(raw);
  }

  /// 当前可见区域所在段落；判定不出来返回 null，而非误回退到「章首第 0 段」。
  Future<int?> visibleParagraphIndexOrNull() async {
    final raw = await _eval('window.reader.visibleParagraphIndexStrict()');
    if (raw == null) return null;
    final value = _asInt(raw);
    return value >= 0 ? value : null;
  }

  /// 当前页第一句的锚点（段落下标 + 段内字符起点）；判定不出来返回 null。
  /// [expectedChapter] 给定时 JS 端会校验文档确属该章，避免换章过渡期串章。
  Future<ReaderSentenceAnchor?> firstVisibleSentence({
    int? expectedChapter,
  }) async {
    final arg = expectedChapter == null ? '' : '$expectedChapter';
    final raw = await _eval('window.reader.firstVisibleSentence($arg)');
    final decoded = raw is String ? _tryDecode(raw) : raw;
    if (decoded is! Map) return null;
    final paragraph = int.tryParse(decoded['paragraph']?.toString() ?? '');
    final charIndex = int.tryParse(decoded['char']?.toString() ?? '');
    if (paragraph == null || charIndex == null) return null;
    if (paragraph < 0 || charIndex < 0) return null;
    return ReaderSentenceAnchor(paragraph: paragraph, charIndex: charIndex);
  }

  // ---- 划线标注 ---------------------------------------------------------

  /// 整本书标注重放（打开书籍 / 主题色变化后调用）。
  Future<void> setAnnotations(List<ReaderAnnotation> items) {
    final payload = items.map((e) => e.toJson()).toList();
    return _send('window.reader.setAnnotations(${jsonEncode(payload)})');
  }

  Future<void> addAnnotation(ReaderAnnotation annotation) =>
      _send('window.reader.addAnnotation(${jsonEncode(annotation.toJson())})');

  Future<void> removeAnnotation(String cfi) =>
      _send('window.reader.removeAnnotation(${jsonEncode(cfi)})');

  /// 跳转到标注位置并短暂高亮。
  Future<void> showAnnotation(String cfi) =>
      _send('window.reader.showAnnotation(${jsonEncode(cfi)})');

  Future<void> clearSelection() =>
      _send('window.reader.clearSelection()');

  static int _asInt(dynamic raw) {
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }

  static dynamic _tryDecode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _pending.clear();
    _controller = null;
    if (kIsWeb) stopReaderMessages();
  }

  /// 未就绪时排队，就绪后按序补发。
  Future<void> _send(String js) async {
    if (_ready && _controller != null) {
      await _controller!.evaluateJavascript(source: js);
    } else {
      _pending.add(js);
    }
  }

  Future<dynamic> _eval(String js) async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      return await controller.evaluateJavascript(source: js);
    } catch (e) {
      log?.call('JS 执行失败：$e');
      return null;
    }
  }

  void _flush() {
    final controller = _controller;
    if (controller == null) return;
    for (final js in _pending) {
      controller.evaluateJavascript(source: js);
    }
    _pending.clear();
  }
}
