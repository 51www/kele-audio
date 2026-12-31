import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../api/key_value_store.dart';
import '../../api/webdav_client.dart';
import '../backup/backup_keys.dart';
import '../backup/backup_service.dart';
import '../reader/book_file_store.dart';
import '../reader/book_store.dart';

/// 自动同步周期：应用运行期间每小时检查一次。
const Duration webdavAutoSyncInterval = Duration(hours: 1);

/// 一次同步的结果（页面 SnackBar 展示）。
class WebdavSyncResult {
  const WebdavSyncResult.ok(this.message) : ok = true;

  const WebdavSyncResult.fail(this.message) : ok = false;

  final bool ok;
  final String message;
}

/// 云端清单（`manifest.json`）：判断「哪边更新」与「哪本书要不要传」。
class WebdavManifest {
  const WebdavManifest({
    required this.updatedAt,
    this.appVersion = '',
    this.books = const [],
  });

  final DateTime updatedAt;
  final String appVersion;
  final List<WebdavBookRef> books;

  static WebdavManifest? fromJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final at = DateTime.tryParse('${m['updatedAt'] ?? ''}');
      if (at == null) return null;
      return WebdavManifest(
        updatedAt: at,
        appVersion: '${m['appVersion'] ?? ''}',
        books: [
          for (final e in (m['books'] as List? ?? const []))
            if (e is Map)
              WebdavBookRef(
                id: '${e['id'] ?? ''}',
                fileName: '${e['fileName'] ?? 'book.epub'}',
                size: int.tryParse('${e['size'] ?? 0}') ?? 0,
              ),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  String toJson() => jsonEncode({
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'appVersion': appVersion,
        'books': [
          for (final b in books)
            {'id': b.id, 'fileName': b.fileName, 'size': b.size},
        ],
      });
}

class WebdavBookRef {
  const WebdavBookRef({
    required this.id,
    required this.fileName,
    required this.size,
  });

  final String id;
  final String fileName;
  final int size;
}

/// WebDAV 同步（用户自有网盘，不经我们的服务端）。
///
/// 设计口径：
/// - **同步集 = 备份白名单全量 + 本地书文件**：设置、书架、收听/阅读进度、
///   统计、划线、书库索引走一份 `snapshot.json`（复用 [BackupService] 的
///   打包与 fail-safe 导入），书籍 EPUB/PDF 按 `books/{id}/{fileName}`
///   增量传输；
/// - **按更新时间覆盖**：`manifest.updatedAt` 与本地 `lastSyncAt` 比较，
///   云端更新则「下载覆盖」，否则「上传覆盖」；不做逐项合并；
/// - **入口只有两个**：手动 [syncNow] 与自动同步（开关打开后运行期间每个
///   [webdavAutoSyncInterval] 一轮，先读清单，只有云端更新或本机有改动才
///   真正传输）；
/// - **凭据只存本机 KV**，不解绑删除云端文件；
/// - Web 端浏览器直连受 CORS 限制，入口只在 IO 平台出现。
class WebdavSyncService extends ChangeNotifier with WidgetsBindingObserver {
  WebdavSyncService({
    required this.kv,
    required this.backup,
    required this.readerBooks,
    CloudStore Function(String url, String username, String password)?
        clientFactory,
    this.appVersionProvider,
    this.afterSync,
    this.syncInterval = webdavAutoSyncInterval,
  }) : _clientFactory = clientFactory ?? _defaultFactory {
    _localDirty = kv.getString(keyDirty) == '1';
  }

  static const String keyUrl = 'webdav_url';
  static const String keyUsername = 'webdav_username';
  static const String keyPassword = 'webdav_password';
  static const String keyDir = 'webdav_dir';
  static const String keyAuto = 'webdav_auto';
  static const String keyLastSync = 'webdav_last_sync';
  static const String keyDirty = 'webdav_local_dirty';
  static const String defaultDir = 'kele-audio';

  static const String snapshotFile = 'snapshot.json';
  static const String manifestFile = 'manifest.json';

  final KeyValueStore kv;
  final BackupService backup;
  final ReaderBookStore readerBooks;
  final CloudStore Function(String url, String username, String password)
      _clientFactory;
  final Future<String> Function()? appVersionProvider;

  /// 同步落库后的刷新钩子（重载主题/书架/播放参数/本地书等内存缓存）。
  final Future<void> Function()? afterSync;

  /// 自动同步周期（默认每小时；测试可缩短）。
  final Duration syncInterval;

  bool _busy = false;
  bool _localDirty = false;
  bool _suppressDirty = false;
  Timer? _autoTimer;
  DateTime? _lastAutoTickAt;

  bool get busy => _busy;

  /// 本机是否有尚未推送到云端的改动。
  bool get hasLocalChanges => _localDirty;

  /// 同步状态（我的页 / 同步页状态提示）。
  String get syncStatusLabel {
    if (!bound) return '未绑定';
    if (_busy) return '同步中';
    if (_localDirty) return '有本地改动';
    if (lastSyncAt == null) return '待首次同步';
    return '已同步';
  }

  String? get serverUrl {
    final v = (kv.getString(keyUrl) ?? '').trim();
    return v.isEmpty ? null : v;
  }

  String get username => kv.getString(keyUsername) ?? '';

  String get dir {
    final v = (kv.getString(keyDir) ?? '').trim();
    return v.isEmpty ? defaultDir : v;
  }

  bool get bound => serverUrl != null;

  /// 自动同步开关（默认关）：开着时运行期间每个 [syncInterval] 检查一次。
  bool get autoSync => kv.getString(keyAuto) == '1';

  DateTime? get lastSyncAt =>
      DateTime.tryParse(kv.getString(keyLastSync) ?? '')?.toLocal();

  static CloudStore _defaultFactory(
    String url,
    String username,
    String password,
  ) =>
      WebdavClient(baseUrl: url, username: username, password: password);

  CloudStore _store(String url, String username, String password) =>
      _clientFactory(url.trim(), username, password);

  (String, String, String)? _creds() {
    final url = serverUrl;
    if (url == null) return null;
    return (url, username, kv.getString(keyPassword) ?? '');
  }

  // ---------------------------------------------------------------- 绑定

  Future<WebdavSyncResult> testConnection({
    required String url,
    required String username,
    required String password,
  }) async {
    try {
      await _store(url, username, password).testConnection();
      return const WebdavSyncResult.ok('连接成功');
    } on WebdavException catch (e) {
      return WebdavSyncResult.fail(e.message);
    } catch (e) {
      return WebdavSyncResult.fail('连接失败：$e');
    }
  }

  Future<WebdavSyncResult> bind({
    required String url,
    required String username,
    required String password,
    String? dir,
  }) async {
    final u = url.trim();
    if (u.isEmpty || username.trim().isEmpty) {
      return const WebdavSyncResult.fail('请填写服务器地址与用户名');
    }
    await kv.setString(keyUrl, u);
    await kv.setString(keyUsername, username.trim());
    await kv.setString(keyPassword, password);
    final d = (dir ?? '').trim();
    if (d.isEmpty) {
      await kv.remove(keyDir);
    } else {
      await kv.setString(keyDir, d);
    }
    _startAutoTimer(); // 已开着自动同步时，绑定后立刻进入每小时节奏
    notifyListeners();
    return const WebdavSyncResult.ok('已保存，点「立即同步」开始');
  }

  /// 解绑只清本地凭据，云端文件保留。
  Future<WebdavSyncResult> unbind() async {
    for (final k in const [keyUrl, keyUsername, keyPassword, keyDir]) {
      await kv.remove(k);
    }
    _stopAutoTimer();
    notifyListeners();
    return const WebdavSyncResult.ok('已解绑，云端备份文件保留');
  }

  Future<void> setAutoSync(bool v) async {
    await kv.setString(keyAuto, v ? '1' : '0');
    if (v) {
      _startAutoTimer();
      unawaited(_autoTick()); // 开启后先按需同步一次，之后按周期检查
    } else {
      _stopAutoTimer();
    }
    notifyListeners();
  }

  /// 本地同步数据写入后由 [TrackingKeyValueStore] 回调：只置脏做状态提示，
  /// 传输交给「立即同步」或下一轮自动同步（边听边传会过于频繁）。
  void onLocalWrite(String key) {
    if (_suppressDirty || !_isSyncKey(key)) return;
    markLocalDirty();
  }

  /// 显式标记本机有未同步改动（测试 / 外部写入入口）。
  void markLocalDirty() {
    if (_localDirty) return;
    _localDirty = true;
    unawaited(kv.setString(keyDirty, '1'));
    notifyListeners();
  }

  /// 只有进入同步集的数据变更才算脏（缓存/接口参数/WebDAV 自身配置不计）。
  bool _isSyncKey(String key) {
    if (key.startsWith(BackupWhitelist.readerProgressPrefix)) return true;
    if (key.startsWith(BackupWhitelist.readerAnnotationPrefix)) return true;
    if (const {'t_shelf', 't_play_history', 't_play_log'}.contains(key)) {
      return true;
    }
    if (key == BackupWhitelist.shelfAlbumMetaKey) return true;
    if (BackupWhitelist.settingsItems.any((e) => e.key == key)) return true;
    if (BackupWhitelist.secureItems.any((e) => e.key == key)) return true;
    return false;
  }

  /// 自动同步计时器：只在「已绑定 + 开关打开」时运行。
  void _startAutoTimer() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (!autoSync || !bound) return;
    _autoTimer = Timer.periodic(syncInterval, (_) => unawaited(_autoTick()));
  }

  void _stopAutoTimer() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _lastAutoTickAt = null;
  }

  /// 一轮自动同步：先读云端清单（轻量 GET），只有「云端更新」或「本机有
  /// 改动」才真正传快照 / 书籍，两端都没变化就什么都不传。
  Future<WebdavSyncResult> _autoTick() async {
    if (!autoSync || !bound || _busy) {
      return const WebdavSyncResult.ok('无需同步');
    }
    final creds = _creds();
    if (creds == null) return const WebdavSyncResult.fail('尚未绑定 WebDAV');
    _lastAutoTickAt = DateTime.now();
    final res = await _guard(() async {
      final store = _store(creds.$1, creds.$2, creds.$3);
      await store.ensureDir(dir);
      final remote = WebdavManifest.fromJson(
        await store.getFile('$dir/$manifestFile'),
      );
      final since = lastSyncAt;
      final remoteNewer = remote != null &&
          (since == null || remote.updatedAt.isAfter(since.toUtc()));
      if (remoteNewer) return _download(store, remote);
      if (!_localDirty) {
        return const WebdavSyncResult.ok('云端与本机一致，无需同步');
      }
      return _upload(store);
    });
    if (!res.ok) debugPrint('[webdav] 自动同步失败：${res.message}');
    return res;
  }

  Future<void> _markClean() async {
    _localDirty = false;
    await kv.setString(keyDirty, '0');
  }

  // ---------------------------------------------------------------- 同步

  /// 一键同步：云端比我新 → 下载覆盖；否则上传覆盖。
  Future<WebdavSyncResult> syncNow() async {
    final creds = _creds();
    if (creds == null) return const WebdavSyncResult.fail('尚未绑定 WebDAV');
    return _guard(() async {
      final store = _store(creds.$1, creds.$2, creds.$3);
      await store.ensureDir(dir);
      final remote = WebdavManifest.fromJson(
        await store.getFile('$dir/$manifestFile'),
      );
      final since = lastSyncAt;
      final remoteNewer = remote != null &&
          (since == null || remote.updatedAt.isAfter(since.toUtc()));
      if (remoteNewer) return _download(store, remote);
      return _upload(store);
    });
  }

  /// 只上传（本机 → 云端），供自动同步判定与测试复用；页面入口只有
  /// [syncNow]。
  Future<WebdavSyncResult> upload() async {
    final creds = _creds();
    if (creds == null) return const WebdavSyncResult.fail('尚未绑定 WebDAV');
    return _guard(() async {
      final store = _store(creds.$1, creds.$2, creds.$3);
      await store.ensureDir(dir);
      return _upload(store);
    });
  }

  /// 只下载（云端 → 本机，覆盖本机数据），同上，页面不再单独暴露。
  Future<WebdavSyncResult> download() async {
    final creds = _creds();
    if (creds == null) return const WebdavSyncResult.fail('尚未绑定 WebDAV');
    return _guard(() async {
      final store = _store(creds.$1, creds.$2, creds.$3);
      final remote = WebdavManifest.fromJson(
        await store.getFile('$dir/$manifestFile'),
      );
      if (remote == null) {
        return const WebdavSyncResult.fail('云端还没有数据，先「立即同步」一次');
      }
      return _download(store, remote);
    });
  }

  /// 自动同步起点（[autoSync] 打开时由 DI 调用，失败静默）。
  ///
  /// 冷启动算作运行起点：先启动每小时计时器，再立刻跑一轮 [_autoTick]
  /// 判定；不能无条件 [download]，否则会把本机尚未推送的阅读记录覆盖掉。
  Future<void> autoSyncOnStart() async {
    if (!autoSync || !bound) return;
    _startAutoTimer();
    await _autoTick();
  }

  /// 注册应用前后台监听：退到后台时自动推送本机改动。
  void attachLifecycle() {
    if (_lifecycleAttached) return;
    _lifecycleAttached = true;
    WidgetsBinding.instance.addObserver(this);
  }

  bool _lifecycleAttached = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      autoPushOnBackground();
    } else if (state == AppLifecycleState.resumed) {
      _resumeAutoSync();
    }
  }

  /// 回到前台：计时器可能被系统长期挂起，重建一次；距上次检查已超过一个
  /// 周期就立刻补一轮。
  void _resumeAutoSync() {
    if (!autoSync || !bound) return;
    _startAutoTimer();
    final last = _lastAutoTickAt;
    if (last == null || DateTime.now().difference(last) >= syncInterval) {
      unawaited(_autoTick());
    }
  }

  /// 退到后台时的自动推送：只上传、不改写本机；云端自上次同步后有更新
  /// 则跳过，把冲突判定留给下次启动（避免覆盖另一台设备刚推上去的数据）。
  Future<void> autoPushOnBackground() async {
    if (!autoSync || !bound || _busy || !hasLocalChanges) return;
    final creds = _creds();
    if (creds == null) return;
    final res = await _guard(() async {
      final store = _store(creds.$1, creds.$2, creds.$3);
      return _pushIfRemoteNotNewer(store);
    });
    if (!res.ok) debugPrint('[webdav] 后台自动推送失败：${res.message}');
  }

  Future<WebdavSyncResult> _pushIfRemoteNotNewer(CloudStore store) async {
    await store.ensureDir(dir);
    final remote = WebdavManifest.fromJson(
      await store.getFile('$dir/$manifestFile'),
    );
    final since = lastSyncAt;
    final remoteNewer = remote != null &&
        (since == null || remote.updatedAt.isAfter(since.toUtc()));
    if (remoteNewer) {
      return const WebdavSyncResult.ok('云端有新数据，跳过自动推送');
    }
    return _upload(store);
  }

  @override
  void dispose() {
    _stopAutoTimer();
    if (_lifecycleAttached) {
      WidgetsBinding.instance.removeObserver(this);
      _lifecycleAttached = false;
    }
    super.dispose();
  }

  // ---------------------------------------------------------------- 内部

  Future<WebdavSyncResult> _upload(CloudStore store) async {
    await store.ensureDir('$dir/books');
    await backup.db.ensureCreated();

    // 1) 快照：直接复用备份打包（白名单全量，未加密）
    final snapshot = await backup.buildBackup();
    await store.putBytes('$dir/$snapshotFile', snapshot);

    // 2) 书籍文件：只传云端没有或大小不同的
    final remote = WebdavManifest.fromJson(
      await store.getFile('$dir/$manifestFile'),
    );
    final remoteSizes = {
      for (final b in remote?.books ?? const <WebdavBookRef>[])
        b.id: b.size,
    };
    final refs = <WebdavBookRef>[];
    var uploaded = 0;
    for (final book in readerBooks.books) {
      final bytes = await readReaderBookFile(book.id, book.fileName);
      if (bytes == null) continue; // 文件缺失（还原后未下载）不阻塞同步
      refs.add(WebdavBookRef(
        id: book.id,
        fileName: book.fileName,
        size: bytes.length,
      ));
      if (remoteSizes[book.id] == bytes.length) continue;
      await store.ensureDir('$dir/books/${book.id}');
      await store.putBytes(
        '$dir/books/${book.id}/${book.fileName}',
        bytes,
        contentType: book.fileName.toLowerCase().endsWith('.pdf')
            ? 'application/pdf'
            : 'application/epub+zip',
      );
      uploaded++;
    }

    // 3) 清单最后写：清单存在即代表这次上传完整
    final now = DateTime.now().toUtc();
    final version = await appVersionProvider?.call() ?? '';
    await store.putFile(
      '$dir/$manifestFile',
      WebdavManifest(
        updatedAt: now,
        appVersion: version,
        books: refs,
      ).toJson(),
    );
    await _markClean();
    await kv.setString(keyLastSync, now.toIso8601String());
    notifyListeners();
    return WebdavSyncResult.ok(
      '已上传：快照 1 份${uploaded > 0 ? '、书籍 $uploaded 本' : ''}',
    );
  }

  Future<WebdavSyncResult> _download(
    CloudStore store,
    WebdavManifest remote,
  ) async {
    final raw = await store.getBytes('$dir/$snapshotFile');
    if (raw == null) {
      return const WebdavSyncResult.fail('云端缺少快照文件，请重新上传一次');
    }
    try {
      final staged = await backup.parseImport(raw);
      // 应用云端快照时的写入不算「本机改动」，否则会立刻再触发一次上传。
      _suppressDirty = true;
      try {
        await backup.applyImport(staged);
      } finally {
        _suppressDirty = false;
      }
    } on BackupFailure catch (e) {
      return WebdavSyncResult.fail('云端快照无法导入：${e.message}');
    }

    // 书籍文件：本地没有的才下载（元数据已由快照带入）
    var fetched = 0;
    for (final ref in remote.books) {
      if (ref.id.isEmpty) continue;
      final exists = await readerBookFileExists(ref.id, ref.fileName);
      if (exists) continue;
      await store.ensureDir('$dir/books/${ref.id}');
      final bytes = await store.getBytes('$dir/books/${ref.id}/${ref.fileName}');
      if (bytes == null) continue;
      await saveReaderBookFile(ref.id, bytes, fileName: ref.fileName);
      fetched++;
    }

    await _markClean();
    await kv.setString(
      keyLastSync,
      remote.updatedAt.toUtc().toIso8601String(),
    );
    await afterSync?.call();
    notifyListeners();
    return WebdavSyncResult.ok(
      '已同步云端数据${fetched > 0 ? '，补下书籍 $fetched 本' : ''}',
    );
  }

  Future<WebdavSyncResult> _guard(
    Future<WebdavSyncResult> Function() body,
  ) async {
    if (_busy) return const WebdavSyncResult.fail('正在同步，请稍候');
    _busy = true;
    notifyListeners();
    try {
      return await body();
    } on WebdavException catch (e) {
      return WebdavSyncResult.fail(e.message);
    } on BackupFailure catch (e) {
      return WebdavSyncResult.fail(e.message);
    } catch (e) {
      return WebdavSyncResult.fail('同步失败：$e');
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}
