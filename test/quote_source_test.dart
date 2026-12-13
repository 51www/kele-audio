import 'package:flutter_test/flutter_test.dart';
import 'package:kele_audio/core/api/key_value_store.dart';
import 'package:kele_audio/core/domain/reader_annotation.dart';
import 'package:kele_audio/core/services/quotes/quote_source.dart';
import 'package:kele_audio/core/services/reader/reader_annotation_store.dart';

ReaderAnnotation _annotation({
  required String id,
  String text = '生活从不会亏待认真的人',
  String bookTitle = '瓦尔登湖',
  String chapterTitle = '第 4 章 声音',
  DateTime? updatedAt,
}) =>
    ReaderAnnotation(
      id: id,
      bookId: 'book-1',
      bookTitle: bookTitle,
      chapterIndex: 3,
      chapterTitle: chapterTitle,
      cfi: 'epubcfi(/6/8!/4/2,$id)',
      text: text,
      color: ReaderAnnotationColor.yellow,
      createdAt: updatedAt ?? DateTime(2026, 12, 1),
      updatedAt: updatedAt ?? DateTime(2026, 12, 1),
    );

void main() {
  group('引言卡取词', () {
    test('没有划线时回退内置语料，且同一天稳定', () async {
      final store = ReaderAnnotationStore(MemoryKeyValueStore());
      await store.load();
      final source = QuoteSource(store);

      final day = DateTime(2026, 12, 13, 9);
      final a = source.resolve(now: day);
      final b = source.resolve(now: day.add(const Duration(hours: 9)));

      expect(a.fromUser, isFalse);
      expect(a.text, b.text);
      expect(a.meta, b.meta);
      expect(a.text, isNotEmpty);
      // 内置语料每天换一句：跨一天不应该还是同一句（语料长度 > 1）
      final next = source.resolve(now: day.add(const Duration(days: 1)));
      expect(next.text, isNot(a.text));
    });

    test('有划线时优先用自己的句子，并带上书名与章节', () async {
      final store = ReaderAnnotationStore(MemoryKeyValueStore());
      await store.load();
      await store.upsert(
        _annotation(
          id: 'a1',
          text: '我听见了远处的火车声',
          updatedAt: DateTime(2026, 12, 12),
        ),
      );

      final quote = QuoteSource(store).resolve(now: DateTime(2026, 12, 13));
      expect(quote.fromUser, isTrue);
      expect(quote.text, '我听见了远处的火车声');
      expect(quote.meta, '《瓦尔登湖》 · 第 4 章 声音');
    });

    test('过短或过长的划线不参与轮换，直接回退语料', () async {
      final store = ReaderAnnotationStore(MemoryKeyValueStore());
      await store.load();
      await store.upsert(_annotation(id: 'short', text: '风'));
      await store.upsert(_annotation(id: 'long', text: '长' * 80));

      final quote = QuoteSource(store).resolve(now: DateTime(2026, 12, 13));
      expect(quote.fromUser, isFalse);
    });

    test('多条划线时按日期轮换，不等于永远取第一条', () async {
      final store = ReaderAnnotationStore(MemoryKeyValueStore());
      await store.load();
      for (var i = 0; i < 3; i++) {
        await store.upsert(
          _annotation(
            id: 'a$i',
            text: '第 $i 句足够长的划线内容',
            updatedAt: DateTime(2026, 12, 10 + i),
          ),
        );
      }
      final source = QuoteSource(store);

      final texts = <String>{};
      for (var d = 0; d < 3; d++) {
        texts.add(source.resolve(now: DateTime(2026, 12, 13 + d)).text);
      }
      expect(texts.length, greaterThan(1));
    });

    test('书名或章节为空时仍给出可用小注', () async {
      final store = ReaderAnnotationStore(MemoryKeyValueStore());
      await store.load();
      await store.upsert(
        _annotation(id: 'a1', bookTitle: '', chapterTitle: ''),
      );

      final quote = QuoteSource(store).resolve(now: DateTime(2026, 12, 13));
      expect(quote.meta, '我的划线');
    });
  });
}