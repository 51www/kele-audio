import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:kele_audio/core/api/key_value_store.dart';
import 'package:kele_audio/core/api/webdav_client.dart';
import 'package:kele_audio/core/data/local_database.dart';
import 'package:kele_audio/core/services/backup/backup_service.dart';
import 'package:kele_audio/core/services/reader/book_store.dart';
import 'package:kele_audio/core/services/settings_store.dart';
import 'package:kele_audio/core/services/sync/webdav_sync_service.dart';

/// 内存版 CloudStore：模拟一台 WebDAV 服务器（路径 → 内容）。
class FakeCloud implements CloudStore {
  final Map<String, String> texts = {};
  final Map<String, Uint8List> blobs = {};
  int testCalls = 0;
  bool failTest = false;

  @override
  Future<void> testConnection() async {
    testCalls++;
    if (failTest) throw WebdavException(401, '账号或密码不正确（401）');
  }

  @override
  Future<void> ensureDir(String path) async {}

  @override
  Future<void> putFile(String path, String content) async {
    texts[path] = content;
  }

  @override
  Future<String?> getFile(String path) async => texts[path];

  @override
  Future<void> putBytes(String path, Uint8List bytes, {String? contentType}) async {
    blobs[path] = bytes;
  }

  @override
  Future<Uint8List?> getBytes(String path) async => blobs[path];

  @override
  Future<void> delete(String path) async {
    texts.remove(path);
    blobs.remove(path);
  }
}

class _Device {
  _Device()
      : kv = TrackingKeyValueStore(MemoryKeyValueStore()),
        db = LocalDatabase(MemoryKeyValueStore()) {
    // db 与 kv 共用一台设备的本地库，便于断言
    service = BackupService(kv: kv, db: db);
    sync = WebdavSyncService(
      kv: kv,
      backup: service,
      readerBooks: ReaderBookStore(kv),
      clientFactory: (_, _, _) => cloud!,
    );
    kv.onWrite = sync.onLocalWrite;
  }

  final TrackingKeyValueStore kv;
  final LocalDatabase db;
  late final BackupService service;
  late final WebdavSyncService sync;
}

FakeCloud? cloud;

void main() {
  setUp(() => cloud = FakeCloud());

  test('joinUrl：容忍缺尾斜杠，路径逐段 percent-encode', () {
    expect(
      WebdavClient.joinUrl('https://dav.example.com/dav', 'kele-audio'),
      'https://dav.example.com/dav/kele-audio',
    );
    expect(
      WebdavClient.joinUrl('https://dav.example.com/dav/', '/kele-audio/a b.json'),
      'https://dav.example.com/dav/kele-audio/a%20b.json',
    );
    expect(
      WebdavClient.joinUrl('https://dav.example.com/dav/', 'books/我的书/book.epub'),
      'https://dav.example.com/dav/books/%E6%88%91%E7%9A%84%E4%B9%A6/book.epub',
    );
  });

  test('basicAuth：标准 Authorization 头', () {
    expect(
      WebdavClient.basicAuth('u@x.com', 'pass'),
      'Basic ${base64.encode(utf8.encode('u@x.com:pass'))}',
    );
  });

  test('manifest 往返：时间与书籍清单可序列化', () {
    final at = DateTime.utc(2026, 12, 19, 10, 30);
    final m = WebdavManifest(
      updatedAt: at,
      appVersion: '1.5.0+2040',
      books: const [
        WebdavBookRef(id: 'b1', fileName: 'book.epub', size: 1024),
      ],
    );
    final back = WebdavManifest.fromJson(m.toJson())!;
    expect(back.updatedAt, at);
    expect(back.appVersion, '1.5.0+2040');
    expect(back.books.single.id, 'b1');
    expect(back.books.single.size, 1024);
    expect(WebdavManifest.fromJson('not json'), isNull);
  });

  test('测试连接：失败把 WebdavException 消息交回页面', () async {
    final d = _Device();
    cloud!.failTest = true;
    final res = await d.sync.testConnection(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    expect(res.ok, isFalse);
    expect(res.message, contains('401'));
    expect(cloud!.testCalls, 1);
  });

  test('上传后可解绑再绑：快照与清单落到云端目录', () async {
    final d = _Device();
    await d.kv.setString(SettingsStore.keyWifiOnly, '0');
    await d.kv.setString('theme_preset', '3');
    await d.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    expect(d.sync.bound, isTrue);
    expect(d.sync.dir, WebdavSyncService.defaultDir);

    final res = await d.sync.upload();
    expect(res.ok, isTrue, reason: res.message);
    expect(cloud!.texts.keys, contains('kele-audio/manifest.json'));
    expect(cloud!.blobs.keys, contains('kele-audio/snapshot.json'));
    expect(d.sync.lastSyncAt, isNotNull);
  });

  test('下载：云端快照覆盖本机设置并更新 lastSync', () async {
    final src = _Device();
    await src.kv.setString(SettingsStore.keyWifiOnly, '0');
    await src.kv.setString('theme_preset', '3');
    await src.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    expect((await src.sync.upload()).ok, isTrue);

    final dst = _Device();
    await dst.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    final res = await dst.sync.download();
    expect(res.ok, isTrue, reason: res.message);
    expect(dst.kv.getString(SettingsStore.keyWifiOnly), '0');
    expect(dst.kv.getString('theme_preset'), '3');
    expect(dst.sync.lastSyncAt, isNotNull);
  });

  test('syncNow：云端比本机新 → 下载覆盖；本机更新 → 上传', () async {
    final a = _Device();
    await a.kv.setString('theme_preset', '5');
    await a.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    expect((await a.sync.upload()).ok, isTrue);

    // b 绑同一目录，本机没有 lastSync → 云端视为更新 → 下载
    final b = _Device();
    await b.kv.setString('theme_preset', '1');
    await b.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    expect((await b.sync.syncNow()).ok, isTrue);
    expect(b.kv.getString('theme_preset'), '5', reason: '云端更新应覆盖本机');

    // b 把 lastSync 改成未来 → 本机视为更新 → 上传，云端被覆盖
    await b.kv.setString(
      WebdavSyncService.keyLastSync,
      DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
    );
    await b.kv.setString('theme_preset', '4');
    expect((await b.sync.syncNow()).ok, isTrue);
    expect(
      WebdavManifest.fromJson(cloud!.texts['kele-audio/manifest.json'])!.updatedAt
          .isAfter(DateTime.now().toUtc().subtract(const Duration(minutes: 1))),
      isTrue,
    );
  });

  test('云端无清单：download 明确提示先同步', () async {
    final d = _Device();
    await d.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    final res = await d.sync.download();
    expect(res.ok, isFalse);
    expect(res.message, contains('云端还没有数据'));
  });

  test('未绑定时同步被拦下', () async {
    final d = _Device();
    expect((await d.sync.syncNow()).ok, isFalse);
    expect((await d.sync.upload()).ok, isFalse);
    expect((await d.sync.download()).ok, isFalse);
  });

  test('启动自动同步：本机新增阅读记录时上传而不是被云端覆盖', () async {
    final d = _Device();
    await d.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await d.kv.setString(WebdavSyncService.keyAuto, '1');
    await d.kv.setString('reader_history', '[{"bookId":"b1"}]');
    expect((await d.sync.upload()).ok, isTrue);

    // 上传后本地继续阅读产生新记录，云端未变
    const updated = '[{"bookId":"b1","chapter":5}]';
    await d.kv.setString('reader_history', updated);
    await d.sync.autoSyncOnStart();

    expect(d.kv.getString('reader_history'), updated, reason: '本机阅读记录不应被覆盖');
    final snapshot = jsonDecode(
      utf8.decode(cloud!.blobs['kele-audio/snapshot.json']!),
    ) as Map<String, dynamic>;
    final keys = (snapshot['payload'] as Map)['keys'] as Map;
    expect(keys['reader_history'], updated, reason: '本机改动应自动推送到云端');
  });

  test('启动自动同步：云端自上次同步后更新则下载', () async {
    final a = _Device();
    await a.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await a.kv.setString('theme_preset', '5');
    expect((await a.sync.upload()).ok, isTrue);

    final b = _Device();
    await b.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await b.kv.setString(WebdavSyncService.keyAuto, '1');
    await b.kv.setString('theme_preset', '1');
    await b.sync.autoSyncOnStart();

    expect(b.kv.getString('theme_preset'), '5');
  });

  test('后台自动推送：只上传本机改动，云端已更新则跳过', () async {
    final a = _Device();
    await a.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await a.kv.setString(WebdavSyncService.keyAuto, '1');
    await a.kv.setString('reader_history', '[{"bookId":"old"}]');
    expect((await a.sync.upload()).ok, isTrue);

    await a.kv.setString('reader_history', '[{"bookId":"new"}]');
    a.sync.markLocalDirty();
    await a.sync.autoPushOnBackground();
    final pushed = jsonDecode(
      utf8.decode(cloud!.blobs['kele-audio/snapshot.json']!),
    ) as Map<String, dynamic>;
    expect(
      ((pushed['payload'] as Map)['keys'] as Map)['reader_history'],
      '[{"bookId":"new"}]',
    );

    // b 的本机比云端旧：后台推送应跳过，不改写本机，也不覆盖云端
    final b = _Device();
    await b.sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await b.kv.setString(WebdavSyncService.keyAuto, '1');
    await b.kv.setString(WebdavSyncService.keyLastSync, '2000-01-01T00:00:00Z');
    await b.kv.setString('reader_history', '[{"bookId":"local"}]');
    b.sync.markLocalDirty();
    await b.sync.autoPushOnBackground();
    expect(b.kv.getString('reader_history'), '[{"bookId":"local"}]');
    final kept = jsonDecode(
      utf8.decode(cloud!.blobs['kele-audio/snapshot.json']!),
    ) as Map<String, dynamic>;
    expect(
      ((kept['payload'] as Map)['keys'] as Map)['reader_history'],
      '[{"bookId":"new"}]',
    );
  });

  test('自动同步：开启后按周期检查，有本地改动才上传', () async {
    final kv = TrackingKeyValueStore(MemoryKeyValueStore());
    final db = LocalDatabase(kv);
    final backup = BackupService(kv: kv, db: db);
    final sync = WebdavSyncService(
      kv: kv,
      backup: backup,
      readerBooks: ReaderBookStore(kv),
      clientFactory: (_, _, _) => cloud!,
      syncInterval: const Duration(milliseconds: 60),
    );
    kv.onWrite = sync.onLocalWrite;
    await sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    // 先手动同步一次，再打开自动同步，避免与自动同步的首轮撞在 _busy 上
    expect((await sync.upload()).ok, isTrue);
    await sync.setAutoSync(true);
    expect(sync.hasLocalChanges, isFalse);

    // 同步集内的键：置脏，等待一个周期后由自动同步推送
    await kv.setString('reader_history', '[{"bookId":"auto"}]');
    expect(sync.hasLocalChanges, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(sync.hasLocalChanges, isFalse);
    final snapshot = jsonDecode(
      utf8.decode(cloud!.blobs['kele-audio/snapshot.json']!),
    ) as Map<String, dynamic>;
    expect(
      ((snapshot['payload'] as Map)['keys'] as Map)['reader_history'],
      '[{"bookId":"auto"}]',
    );

    // 非同步集内的缓存键：不置脏
    await kv.setString('some_cache_key', 'x');
    expect(sync.hasLocalChanges, isFalse);
  });

  test('自动同步关闭后不再按周期上传', () async {
    final kv = TrackingKeyValueStore(MemoryKeyValueStore());
    final db = LocalDatabase(kv);
    final backup = BackupService(kv: kv, db: db);
    final sync = WebdavSyncService(
      kv: kv,
      backup: backup,
      readerBooks: ReaderBookStore(kv),
      clientFactory: (_, _, _) => cloud!,
      syncInterval: const Duration(milliseconds: 60),
    );
    kv.onWrite = sync.onLocalWrite;
    await sync.bind(
      url: 'https://dav.example.com/dav/',
      username: 'u',
      password: 'p',
    );
    await sync.setAutoSync(true);
    await sync.setAutoSync(false);

    await kv.setString('reader_history', '[{"bookId":"off"}]');
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(sync.hasLocalChanges, isTrue, reason: '关闭后不该再自动上传');
    expect(cloud!.blobs['kele-audio/snapshot.json'], isNull);
  });
}
