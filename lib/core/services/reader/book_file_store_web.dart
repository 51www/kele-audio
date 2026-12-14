/// Web 平台实现：书籍字节存浏览器 IndexedDB。
///
/// 浏览器没有文件系统，原生的 `documents/books/{id}/{fileName}` 换成键值存储：
/// 库 `kele_books`、表 `files`，键为 `{bookId}/{fileName}`，值为 `Uint8List`
///（结构化克隆直接存 TypedArray，读回来不需要再做 Blob → ArrayBuffer 转换）。
///
/// 对外返回的路径统一是 `idb://books/{bookId}/{fileName}` 这种伪路径：
/// 它只用来回填 `ReaderBook.coverPath`（界面据此显示封面），真正的
/// 定位依据是解析出来的 bookId + fileName。持久化语义与 IO 端一致
/// ——除非用户清站点数据，否则刷新/重开浏览器后书还在。
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

const String _dbName = 'kele_books';
const String _storeName = 'files';
const String _pathScheme = 'idb://books';

web.IDBDatabase? _db;
Future<web.IDBDatabase>? _opening;

Future<web.IDBDatabase> _open() async {
  final cached = _db;
  if (cached != null) return cached;
  final opening = _opening;
  if (opening != null) return opening;

  final completer = Completer<web.IDBDatabase>();
  _opening = completer.future;

  final req = web.window.indexedDB.open(_dbName, 1);
  req.onupgradeneeded = ((web.Event _) {
    (req.result as web.IDBDatabase).createObjectStore(_storeName);
  }).toJS;
  req.onsuccess = ((web.Event _) {
    final db = req.result as web.IDBDatabase;
    _db = db;
    completer.complete(db);
  }).toJS;
  req.onerror = ((web.Event _) {
    _opening = null;
    completer.completeError(Exception('IndexedDB 打开失败'));
  }).toJS;

  return completer.future;
}

Future<(web.IDBObjectStore, web.IDBTransaction)> _store({
  bool readonly = false,
}) async {
  final db = await _open();
  final tx = db.transaction(
    _storeName.toJS,
    readonly ? 'readonly' : 'readwrite',
  );
  return (tx.objectStore(_storeName), tx);
}

Future<void> _waitTx(web.IDBTransaction tx) {
  final c = Completer<void>();
  tx.oncomplete = ((web.Event _) => c.complete()).toJS;
  tx.onerror = ((web.Event _) =>
          c.completeError(Exception('IndexedDB 事务失败')))
      .toJS;
  tx.onabort = ((web.Event _) =>
          c.completeError(Exception('IndexedDB 事务中止')))
      .toJS;
  return c.future;
}

String _key(String id, String fileName) => '$id/$fileName';

/// 伪目录：Web 端只需要一个稳定的标识串（不参与任何路径拼接）。
Future<String> readerBookDir(String id) async => '$_pathScheme/$id';

/// 保存书籍字节，返回伪路径（用于 `coverPath` 回填与后续读取定位）。
Future<String> saveReaderBookFile(
  String id,
  Uint8List bytes, {
  String fileName = 'book.epub',
}) async {
  final (store, tx) = await _store();
  store.put(bytes.toJS, _key(id, fileName).toJS);
  await _waitTx(tx);
  return '$_pathScheme/$id/$fileName';
}

/// 读取书籍字节；不存在（或索引库被清空）时返回 null。
Future<Uint8List?> readReaderBookFile(String id, String fileName) async {
  try {
    final (store, tx) = await _store(readonly: true);
    final req = store.get(_key(id, fileName).toJS);
    final done = Completer<Uint8List?>();
    req.onsuccess = ((web.Event _) {
      final result = req.result;
      done.complete(
        result == null ? null : (result as JSUint8Array).toDart,
      );
    }).toJS;
    req.onerror = ((web.Event _) =>
            done.completeError(Exception('IndexedDB 读取失败')))
        .toJS;
    unawaited(_waitTx(tx).catchError((Object _) {}));
    return await done.future;
  } catch (_) {
    return null;
  }
}

/// 书籍文件是否存在。
Future<bool> readerBookFileExists(String id, String fileName) async {
  try {
    final (store, tx) = await _store(readonly: true);
    final req = store.count(_key(id, fileName).toJS);
    final done = Completer<bool>();
    req.onsuccess = ((web.Event _) {
      final raw = req.result?.dartify();
      done.complete(raw is num && raw > 0);
    }).toJS;
    req.onerror = ((web.Event _) => done.complete(false)).toJS;
    unawaited(_waitTx(tx).catchError((Object _) {}));
    return await done.future;
  } catch (_) {
    return false;
  }
}

/// 删除某本书的全部文件（书 + 封面 + 页码侧车）。
Future<void> deleteReaderBookDir(String id) async {
  try {
    final prefixes = ['$id/'];
    final (store, tx) = await _store();
    final keysReq = store.getAllKeys();
    final keys = Completer<List<String>>();
    keysReq.onsuccess = ((web.Event _) {
      final raw = keysReq.result?.dartify();
      final list = <String>[];
      if (raw is List) {
        for (final item in raw) {
          if (item != null) list.add(item.toString());
        }
      }
      keys.complete(list);
    }).toJS;
    keysReq.onerror = ((web.Event _) => keys.complete(const <String>[])).toJS;
    final all = await keys.future;
    for (final key in all) {
      if (prefixes.any(key.startsWith)) {
        store.delete(key.toJS);
      }
    }
    await _waitTx(tx);
  } catch (_) {
    // 删除失败不阻断书架移除（与 IO 端一致：文件清理是尽力而为）。
  }
}