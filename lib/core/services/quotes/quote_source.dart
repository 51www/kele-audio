import '../../domain/reader_annotation.dart';
import '../reader/reader_annotation_store.dart';

/// 播放页引言卡的一行文字。
///
/// 两种来源共用同一个展示结构：主句 + 一行小注。
/// - 用户划线：主句是划线原文，小注是「《书名》· 章节」；
/// - 内置语料：主句与副句成对写死，小注就是副句。
class QuoteLine {
  const QuoteLine({
    required this.text,
    required this.meta,
    this.fromUser = false,
  });

  final String text;
  final String meta;

  /// 是否来自用户自己的划线（决定是否可点进「我的划线」）。
  final bool fromUser;
}

/// 引言卡的取词逻辑：**用户划线优先，内置语料兜底**。
///
/// 取舍说明：
/// - 音源来自 B 站/苹果播客，多数专辑没有可对应的电子书，所以不做「按当前
///   专辑匹配划线」，而是从最近的全部划线里取——语义上就是「随手翻到的一页」；
/// - 选句按「年积日」取模，同一天内稳定不闪动，跨天自然换一句，不必持久化；
/// - 划线只取长度适中（6–48 字）的，过长会撑爆卡片，过短（如两字词）没信息量。
class QuoteSource {
  QuoteSource(this._annotations);

  final ReaderAnnotationStore _annotations;

  /// 划线可用长度区间（按 trim 后的字符数）。
  static const int minLength = 6;
  static const int maxLength = 48;

  /// 参与轮换的最近划线条数上限，避免句子池无限大导致选句几乎不重复。
  static const int recentWindow = 30;

  QuoteLine resolve({DateTime? now}) {
    final index = _dayIndex(now ?? DateTime.now());
    final mine = _recentHighlights();
    if (mine.isNotEmpty) {
      return _fromAnnotation(mine[index % mine.length]);
    }
    final fallback = corpus[index % corpus.length];
    return QuoteLine(text: fallback.$1, meta: fallback.$2);
  }

  List<ReaderAnnotation> _recentHighlights() {
    final usable = <ReaderAnnotation>[];
    for (final item in _annotations.all) {
      final length = item.text.trim().length;
      if (length < minLength || length > maxLength) continue;
      usable.add(item);
      if (usable.length >= recentWindow) break;
    }
    return usable;
  }

  QuoteLine _fromAnnotation(ReaderAnnotation item) {
    final chapter = item.chapterTitle.trim();
    final book = item.bookTitle.trim();
    final where = [
      if (book.isNotEmpty) '《$book》',
      if (chapter.isNotEmpty) chapter,
    ].join(' · ');
    return QuoteLine(
      text: item.text.trim(),
      meta: where.isEmpty ? '我的划线' : where,
      fromUser: true,
    );
  }

  /// 本地日序（1970 起的天数），保证同一自然日内结果一致。
  static int _dayIndex(DateTime now) {
    final local = now.toLocal();
    return DateTime(local.year, local.month, local.day)
            .difference(DateTime(1970))
            .inDays
            .abs();
  }

  /// 内置语料：主句 + 副句成对，短、素、不煽情。
  static const List<(String, String)> corpus = [
    ('生活从不会亏待认真的人', '每一本书，都是一束光，照亮前行的路。'),
    ('慢一点读，字句才有回声', '一天十页，也比读完就忘要好。'),
    ('安静是读书最好的伴', '把手机放远一点，世界就近一点。'),
    ('读书不是为了赶路', '是为了让路变宽。'),
    ('你翻过的每一页', '都在悄悄改你的脾气。'),
    ('有些句子要过几年才响', '听不懂也没关系，先放着。'),
    ('故事慢慢讲', '听的人也慢慢老去，这很好。'),
    ('夜里最适合听书', '白天想不通的事，晚上会自己开口。'),
    ('读书人的富足', '是心里多出几间屋子。'),
    ('一本书读不完也别急', '它会等你。'),
    ('把书读到卷边', '比把书读完更难得。'),
    ('好的句子不必记住', '它会在该来的时候来。'),
    ('读一点，走一段', '路和书都是这样长出来的。'),
    ('留一页空白给明天', '今天读到这里就很好。'),
    ('书页翻动的声音', '是最不吵的陪伴。'),
    ('不必读得快', '只要读的时候人在。'),
  ];
}