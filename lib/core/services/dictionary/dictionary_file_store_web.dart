/// Web 平台实现：离线词库存浏览器 IndexedDB。
///
/// 浏览器没有文件系统，原生端 `documents/dictionaries/{version}/{fileName}`
/// 换成键值存储：库 `kele_dictionary`、表 `files`，键为 `{version}/{fileName}`，
/// 值为 `Uint8List`（结构化克隆直接存 TypedArray，读回来无需 Blob 转换）。
/// 对外返回的目录是 `idb://dictionaries/{version}` 这种伪路径，只作标识用，
/// 真正的定位依据是 version + fileName。持久化语义与 IO 端一致：除非用户
/// 清理站点数据，否则刷新/重开浏览器后词库仍在。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

const String _dbName = 'kele_dictionary';
const String _storeName = 'files';
const String _pathScheme = 'idb://dictionaries';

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
  tx.onerror = ((web.Event _) => c.completeError(Exception('IndexedDB 事务失败')))
      .toJS;
  tx.onabort = ((web.Event _) => c.completeError(Exception('IndexedDB 事务中止')))
      .toJS;
  return c.future;
}

String _key(String version, String fileName) => '$version/$fileName';

Future<String> dictionaryDirectoryPath(String version) async =>
    '$_pathScheme/$version';

Future<void> writeDictionaryBytes(
  String version,
  String fileName,
  List<int> bytes,
) async {
  final (store, tx) = await _store();
  store.put(
    (bytes is Uint8List ? bytes : Uint8List.fromList(bytes)).toJS,
    _key(version, fileName).toJS,
  );
  await _waitTx(tx);
}

Future<String?> readDictionaryString(String version, String fileName) async {
  final bytes = await _tryRead(version, fileName);
  if (bytes == null) return null;
  return utf8.decode(bytes, allowMalformed: true);
}

Future<Uint8List> readDictionaryBytes(String version, String fileName) async {
  final bytes = await _tryRead(version, fileName);
  if (bytes == null) throw Exception('词库文件不存在：$version/$fileName');
  return bytes;
}

Future<Uint8List?> _tryRead(String version, String fileName) async {
  try {
    final (store, tx) = await _store(readonly: true);
    final req = store.get(_key(version, fileName).toJS);
    final done = Completer<Uint8List?>();
    req.onsuccess = ((web.Event _) {
      final result = req.result;
      done.complete(result == null ? null : (result as JSUint8Array).toDart);
    }).toJS;
    req.onerror =
        ((web.Event _) => done.completeError(Exception('IndexedDB 读取失败')))
            .toJS;
    unawaited(_waitTx(tx).catchError((Object _) {}));
    return await done.future;
  } catch (_) {
    return null;
  }
}

Future<bool> dictionaryFileExists(String version, String fileName) async {
  try {
    final (store, tx) = await _store(readonly: true);
    final req = store.count(_key(version, fileName).toJS);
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

Future<void> deleteDictionaryFile(String version, String fileName) async {
  try {
    final (store, tx) = await _store();
    store.delete(_key(version, fileName).toJS);
    await _waitTx(tx);
  } catch (_) {
    // 删除是尽力而为，不阻断上层流程（与 IO 端一致）。
  }
}

Future<void> deleteDictionaryAll(String version) async {
  try {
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
    for (final key in await keys.future) {
      if (key.startsWith('$version/')) store.delete(key.toJS);
    }
    await _waitTx(tx);
  } catch (_) {
    // 同上。
  }
}
