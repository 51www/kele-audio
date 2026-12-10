import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/services/reader/local_document_source.dart';

void main() {
  group('缓冲流累积', () {
    test('分块累积成完整字节', () async {
      final bytes = await collectDocumentBytes(
        Stream<List<int>>.fromIterable([
          Uint8List.fromList([1, 2, 3]),
          Uint8List.fromList([4, 5]),
        ]),
      );
      expect(bytes, [1, 2, 3, 4, 5]);
    });

    test('超过上限立即失败，不继续累积', () async {
      var delivered = 0;
      final source = Stream<List<int>>.fromIterable([
        Uint8List(600),
        Uint8List(600),
      ]).map((chunk) {
        delivered += chunk.length;
        return chunk;
      });
      await expectLater(
        collectDocumentBytes(source, maxBytes: 1000),
        throwsA(
          isA<LocalDocumentException>().having(
            (e) => e.kind,
            'kind',
            LocalDocumentError.tooLarge,
          ),
        ),
      );
      expect(delivered, 600);
    });

    test('空流按空文件失败', () async {
      await expectLater(
        collectDocumentBytes(const Stream<List<int>>.empty()),
        throwsA(
          isA<LocalDocumentException>().having(
            (e) => e.kind,
            'kind',
            LocalDocumentError.empty,
          ),
        ),
      );
    });

    test('给定 expectedLength 时按预分配缓冲区填满', () async {
      final bytes = await collectDocumentBytes(
        Stream<List<int>>.fromIterable([
          Uint8List.fromList([1, 2]),
          Uint8List.fromList([3, 4, 5]),
        ]),
        expectedLength: 5,
      );
      expect(bytes, [1, 2, 3, 4, 5]);
    });

    test('实际内容比 expectedLength 长时不截断', () async {
      final bytes = await collectDocumentBytes(
        Stream<List<int>>.fromIterable([
          Uint8List(4),
          Uint8List.fromList([1, 2, 3]),
        ]),
        expectedLength: 4,
      );
      expect(bytes.length, 7);
      expect(bytes.sublist(4), [1, 2, 3]);
    });

    test('实际内容比 expectedLength 短时不补零', () async {
      final bytes = await collectDocumentBytes(
        Stream<List<int>>.fromIterable([
          Uint8List.fromList([1, 2, 3]),
        ]),
        expectedLength: 10,
      );
      expect(bytes, [1, 2, 3]);
    });
  });

  group('本地文档读取（传统 File API）', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('kele_document_');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    PlatformFile fileOf(File file) => PlatformFile(
      path: file.path,
      name: file.uri.pathSegments.last,
      size: file.lengthSync(),
    );

    test('可读路径按缓冲流读出完整内容', () async {
      final source = File('${dir.path}${Platform.pathSeparator}novel.txt');
      final expected = Uint8List.fromList(List<int>.generate(5000, (i) => i % 256));
      source.writeAsBytesSync(expected);

      final bytes = await readLocalDocumentBytes(
        fileOf(source),
        allowedExtensions: const ['txt'],
      );

      expect(bytes.length, expected.length);
      expect(bytes, expected);
    });

    test('超过上限时直接报文件过大', () async {
      final source = File('${dir.path}${Platform.pathSeparator}big.txt');
      source.writeAsBytesSync(Uint8List(2048));

      await expectLater(
        readLocalDocumentBytes(
          fileOf(source),
          allowedExtensions: const ['txt'],
          maxBytes: 1024,
        ),
        throwsA(
          isA<LocalDocumentException>().having(
            (e) => e.kind,
            'kind',
            LocalDocumentError.tooLarge,
          ),
        ),
      );
    });

    test('空文件报文件为空', () async {
      final source = File('${dir.path}${Platform.pathSeparator}empty.txt');
      source.writeAsBytesSync(const []);

      await expectLater(
        readLocalDocumentBytes(fileOf(source), allowedExtensions: const ['txt']),
        throwsA(
          isA<LocalDocumentException>().having(
            (e) => e.kind,
            'kind',
            LocalDocumentError.empty,
          ),
        ),
      );
    });

    test('ensureLocalDocumentPath 对可读文件返回原路径且不标记临时', () async {
      final source = File('${dir.path}${Platform.pathSeparator}book.pdf');
      source.writeAsBytesSync(Uint8List(64));

      final resolved = await ensureLocalDocumentPath(
        fileOf(source),
        allowedExtensions: const ['pdf'],
      );

      expect(resolved.path, source.path);
      expect(resolved.temporary, isFalse);
      // 非临时副本不删除。
      await releaseLocalDocumentPath(resolved);
      expect(source.existsSync(), isTrue);
    });

    test('releaseLocalDocumentPath 删除临时副本', () async {
      final temp = File('${dir.path}${Platform.pathSeparator}copy.pdf');
      temp.writeAsBytesSync(Uint8List(8));

      await releaseLocalDocumentPath(
        LocalDocumentPath(temp.path, temporary: true),
      );

      expect(temp.existsSync(), isFalse);
    });
  });
}
