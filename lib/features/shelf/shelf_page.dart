import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/dev_flags.dart';
import '../../app/di.dart';
import '../../app/theme/app_tokens.dart';
import '../../app/widgets/common.dart';
import '../../app/widgets/local_cover_image.dart';
import '../../app/widgets/recent_records.dart';
import '../../core/api/album_catalog.dart';
import '../../core/api/album_source.dart';
import '../../core/api/podcast_source.dart';
import '../../core/data/dao_demo.dart';
import '../../core/data/daos.dart';
import '../../core/data/local_database.dart';
import '../../core/domain/album.dart';
import '../../core/domain/reader_book.dart';
import '../../core/services/player/player_service.dart';
import '../../core/services/podcast_updates.dart';
import '../../core/services/reader/book_store.dart';
import '../../core/services/reader/local_document_source.dart';
import '../../core/services/reader/mobi_importer.dart';
import '../../core/services/reader/pdf_quality.dart';
import '../../core/services/reader/reader_import_service.dart';
import '../../core/services/reader/reader_progress_store.dart';
import '../../core/services/recent_records.dart';
import '../../core/services/shelf_controller.dart';
import '../discover/album_card.dart';
import '../reader/web_import_sheet.dart';
import 'shelf_folders.dart';
import 'shelf_tab.dart';
import 'shelf_updates.dart';

/// Tab 2 书架（PRD §5.3，M4 接入；分栏已合并为单一网格）。
///
/// 结构：
/// - 三列等宽网格：本地书与收藏专辑一起展示，固定按「最近」排序
///   （排序菜单已下线，避免手动排序把最新在听的内容挤下去）；
/// - 来源靠封面内角标区分（本地书显示格式，收藏专辑显示来源图标）；
/// - 类型：右上角一颗图标循环切换 全部 / 播客 / 听书 / 看书；
/// - 文件夹：把一张封面拖到另一张上即可合并成文件夹（拖到文件夹上则是放入），
///   长按文件夹重命名、点开可看全部并解散；
/// - 长按多选删除（含全选），本地书删除时同时清理本地文件；
/// - 空态引导。
///
/// 数据来自 [ShelfController.buildViews]（shelf × album × play_history 联合查询），
/// 每次 build 同步重读，保证切回页面 / 收藏状态变化后读到最新进度。
class ShelfPage extends StatefulWidget {
  const ShelfPage({super.key, this.initialFilter});

  /// 进入时预设的类型：podcast / audiobook / books（null = 全部）。
  final String? initialFilter;

  @override
  State<ShelfPage> createState() => _ShelfPageState();
}

/// MOBI 容器家族的扩展名（AZW 与 MOBI 同为 PalmDB；AZW3 / KF8 是另一种容器）。
const Set<String> _mobiExtensions = {'mobi', 'azw'};

/// 本地文档导入支持的类型；授权回落时沿用同一组过滤条件。
const List<String> _documentExtensions = ['txt', 'epub', 'pdf', 'mobi', 'azw'];

/// 书架类型筛选：一颗图标循环切换（全部 → 播客 → 听书 → 看书）。
///
/// 排序不再给用户选：固定「最近」（最近收听/阅读优先），排序图标已下线。
enum _ShelfFilter { all, podcast, audiobook, books }

extension _ShelfFilterX on _ShelfFilter {
  String get label => switch (this) {
    _ShelfFilter.all => '全部',
    _ShelfFilter.podcast => '播客',
    _ShelfFilter.audiobook => '听书',
    _ShelfFilter.books => '看书',
  };

  IconData get icon => switch (this) {
    _ShelfFilter.all => Icons.grid_view_rounded,
    _ShelfFilter.podcast => Icons.podcasts_rounded,
    _ShelfFilter.audiobook => Icons.headphones_rounded,
    _ShelfFilter.books => Icons.menu_book_rounded,
  };
}

/// 合并列表的统一条目：本地书 + 收藏专辑，排序/多选共用同一套逻辑。
sealed class _ShelfEntry {
  int get recentAt;
  int get collectedAt;
  String get title;
}

class _BookEntry extends _ShelfEntry {
  _BookEntry(this.book);

  final ReaderBook book;

  @override
  int get recentAt => (book.lastReadAt ?? book.addedAt).millisecondsSinceEpoch;

  @override
  int get collectedAt => book.addedAt.millisecondsSinceEpoch;

  @override
  String get title => book.title;
}

class _AlbumEntry extends _ShelfEntry {
  _AlbumEntry(this.view);

  final ShelfView view;

  @override
  int get recentAt => view.lastPlayedAt;

  @override
  int get collectedAt => view.collectedAt;

  @override
  String get title => view.title;
}

/// 条目的持久化键（文件夹用它引用条目，避免各建一张关系表）
String _entryKey(_ShelfEntry entry) => switch (entry) {
  _BookEntry(:final book) => ShelfFolder.bookKey(book.id),
  _AlbumEntry(:final view) => ShelfFolder.albumKey(view.item.albumId),
};

class _ShelfPageState extends State<ShelfPage> with WidgetsBindingObserver {
  /// 类型筛选（排序固定「最近」，不再提供排序菜单）
  _ShelfFilter _filter = _ShelfFilter.all;

  /// 搜索关键词（按标题过滤收藏 / 订阅 / 本地书）
  String _query = '';

  /// 文件夹数据（KV 持久化，仅书架页使用，故不进全局 DI）
  late final ShelfFolderStore _folderStore;

  /// 播客更新流（B 方案）：书架顶部「最近更新」的数据源。
  /// 只服务这一页，随页面生命周期创建/销毁，不进全局 DI。
  late final ShelfPodcastUpdates _updates;

  /// 「最近更新」是否展开（默认 3 条，超出折叠）。
  bool _updatesExpanded = false;

  final ScrollController _scroll = ScrollController();

  // 多选删除态（合并列表后专辑与本地书各用一个集合，顶部统一计数）
  bool _selecting = false;
  final Set<String> _selectedAlbums = {};
  final Set<String> _selectedBooks = {};

  bool _importing = false;

  // M1 数据层自检（保留：M1 准出证据，且 widget_test 依赖其文案）
  DaoDemoReport? _report;
  bool _running = false;
  Map<String, int> _counts = const {};

  @override
  void initState() {
    super.initState();
    _filter = switch (widget.initialFilter) {
      'podcast' => _ShelfFilter.podcast,
      'audiobook' => _ShelfFilter.audiobook,
      'books' => _ShelfFilter.books,
      _ => _ShelfFilter.all,
    };
    WidgetsBinding.instance.addObserver(this);
    _folderStore = ShelfFolderStore(context.read<AppServices>().kv);
    _updates = ShelfPodcastUpdates(
      daos: context.read<Daos>(),
      podcasts: context.read<PodcastSource>(),
      kv: context.read<AppServices>().kv,
    )..addListener(_onUpdatesChanged);
    // 旧版本备份/空壳收藏：进书架后静默补抓专辑元数据（最多 5 张，失败不打扰，
    // 点击卡片时再给出「重试」入口）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _backfillAlbumMeta());
    // 旧版本导入的本地 EPUB 没有封面：首帧后静默补一次（单本失败跳过）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _backfillLocalCovers());
    // 播客更新检查：首帧后跑一轮（每档 6 小时一次，节流在服务里）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncUpdates());
  }

  void _onUpdatesChanged() {
    if (mounted) setState(() {});
  }

  /// 跑一轮播客更新检查（书架首帧 / 回到前台 / 下拉刷新）。
  Future<void> _syncUpdates({bool force = false}) async {
    await _updates.sync(force: force);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 隔夜回来：书架上的「最近更新」应该是新的，而不是昨晚那一版。
      unawaited(_syncUpdates());
    }
  }

  Future<void> _backfillLocalCovers() async {
    if (!mounted) return;
    await context.read<ReaderImportService>().backfillLocalCovers();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates
      ..removeListener(_onUpdatesChanged)
      ..dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _runDemo() async {
    final daos = context.read<Daos>();
    setState(() => _running = true);
    final report = await runDaoDemo(daos);
    final counts = await daos.db.counts();
    if (!mounted) return;
    setState(() {
      _report = report;
      _counts = counts;
      _running = false;
    });
  }

  // ───────────────────────────────────────────────────────── 续播
  Future<void> _resume(String albumId) async {
    final daos = context.read<Daos>();
    var album = daos.albums.get(albumId);
    if (album == null) {
      // 旧版备份只还原了 album_id：先按 id 现拉元数据/曲目入库再续播。
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('正在获取专辑信息…'),
            duration: Duration(seconds: 2),
          ),
        );
      album = await _fetchAlbumMeta(albumId);
      messenger.hideCurrentSnackBar();
      if (album == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: const Text('本地缺少这本专辑的信息（旧版备份未包含）。可重试补抓，或到发现页重新搜索后收藏。'),
              action: SnackBarAction(
                label: '重试',
                onPressed: () => _resume(albumId),
              ),
              duration: const Duration(seconds: 8),
            ),
          );
        return;
      }
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    final player = context.read<PlayerService>();
    // 播放入口统一语义：只有详情页「播放全部」才跳播放页；这里就地
    // 开播并显示播放条（点击播放条才进播放页），不随装载时序跳转
    // （原先 await 装载后 push，会出现播放条先弹出再跳页的突兀过渡）。
    unawaited(player.playAlbum(album)); // 不指定章节 → 自动续播到最后听的章节
  }

  /// 「最近更新」点一行：直接播这一集，并把它从清单里划掉。
  ///
  /// 不先进节目页：书架这一区的价值就是「一步听到最新一集」。
  /// 章节对象按快照现场合成（不进 `chapter` 表，避免打乱节目页的索引），
  /// 单集直链已在更新检查时写进 [PodcastSource] 的内存缓存，起播不用再等。
  Future<void> _playUpdate(PodcastUpdateEntry entry) async {
    final daos = context.read<Daos>();
    final player = context.read<PlayerService>();
    final chapter = Chapter(
      id: entry.episode.episodeId,
      albumId: entry.album.id,
      // 序号只用于「第 N 集」文案；快照里拿不到全局序号，用现有集数兜底。
      index: daos.chapters.countFor(entry.album.id),
      title: entry.episode.title,
      durationSec: entry.episode.durationSec,
      cid: entry.episode.trackId,
      releaseAt: entry.episode.releaseAt,
    );
    context.push('/player');
    final ok = await player.playAlbum(
      entry.album,
      chapters: [chapter],
      startIndex: 0,
    );
    // 起播成功才划掉；失败（取址被拦等）保留在清单里，避免「点过就丢了」。
    if (ok) await _updates.markSeen(entry);
  }

  /// 进节目页（看全部集数 / 收藏 / 描述）。
  ///
  /// 回来后重算一次：详情页会推进角标水位，封面数字应该当场消失；
  /// 「最近更新」清单只受播放和手动点掉影响，不受这次浏览干扰。
  Future<void> _openShow(String albumId) async {
    await context.push('/album/$albumId');
    if (mounted) setState(() {});
  }

  /// 缺专辑信息的收藏：按 id 现拉元数据 + 曲目并合并入库。
  /// 离线/音源失效时返回 null（由 [_resume] 给出明确提示与重试）。
  ///
  /// 走 [AlbumCatalog] 而不是直接用 [AlbumSource]：收藏里可能混着播客节目
  /// （`apple:show:` 前缀），门面会按 id 自动分发。
  Future<Album?> _fetchAlbumMeta(String albumId) async {
    final source = context.read<AlbumCatalog>();
    final daos = context.read<Daos>();
    try {
      final bundle = await source.loadById(albumId);
      await daos.albums.upsert(bundle.album);
      if (bundle.chapters.isNotEmpty) {
        await daos.chapters.upsertAll(bundle.chapters);
      }
      return bundle.album;
    } catch (_) {
      return null;
    }
  }

  Future<void> _backfillAlbumMeta() async {
    if (!mounted) return;
    final shelf = context.read<ShelfController>();
    final missing = [
      for (final v in shelf.buildViews())
        if (v.album == null) v.item.albumId,
    ].take(5).toList();
    if (missing.isEmpty) return;
    var changed = false;
    for (final id in missing) {
      if (!mounted) return;
      if (await _fetchAlbumMeta(id) != null) changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  // ───────────────────────────────────────────────── 本地书（M9.1）
  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _cancelSelectionAction() => TextButton(
    onPressed: () => setState(() {
      _selecting = false;
      _selectedAlbums.clear();
      _selectedBooks.clear();
    }),
    child: const Text('取消'),
  );

  // ───────────────────────────────────────────────────────── 文件夹
  /// 拖到另一张卡片上：目标已在文件夹里 → 并入该文件夹；
  /// 否则新建一个装下这两项的文件夹（长按文件夹可重命名）。
  Future<void> _dropOnItem(String sourceKey, String targetKey) async {
    if (sourceKey == targetKey) return;
    final targetFolder = _folderStore.folderOf(targetKey);
    if (targetFolder != null) {
      await _dropOnFolder(targetFolder, sourceKey);
      return;
    }
    final folder = await _folderStore.create(
      name: '文件夹 ${_folderStore.folders.length + 1}',
      items: [targetKey, sourceKey],
    );
    if (!mounted) return;
    setState(() {});
    _toast('已创建文件夹「${folder.name}」，长按可重命名');
  }

  Future<void> _dropOnFolder(ShelfFolder folder, String itemKey) async {
    await _folderStore.addItems(folder.id, [itemKey]);
    if (!mounted) return;
    setState(() {});
    _toast('已放入「${folder.name}」');
  }

  Future<void> _renameFolder(ShelfFolder folder) async {
    final name = await _askFolderName(context, folder.name);
    if (name == null || !mounted) return;
    await _folderStore.rename(folder.id, name);
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _dissolveFolder(ShelfFolder folder) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('解散文件夹'),
        content: Text('「${folder.name}」里的条目会回到书架，不会删除任何内容。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('解散'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _folderStore.dissolve(folder.id);
    if (!mounted) return;
    setState(() {});
    _toast('已解散「${folder.name}」');
  }

  /// 文件夹新建时的命名弹窗（预填当前名字，直接回车即确认）
  static Future<String?> _askFolderName(
    BuildContext context,
    String initial,
  ) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('文件夹名称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 20,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) {
            final name = v.trim();
            Navigator.of(dialogContext).pop(name.isEmpty ? null : name);
          },
          decoration: const InputDecoration(hintText: '比如：通勤播客'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final name = controller.text.trim();
              Navigator.of(dialogContext).pop(name.isEmpty ? null : name);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  /// 按键解析条目（文件夹面板用）：找不到（条目已被删）返回 null。
  ({String title, String subtitle, Widget cover, VoidCallback onOpen})?
  _describeKey(String key) {
    if (key.startsWith('book:')) {
      final id = key.substring('book:'.length);
      final book = context.read<ReaderBookStore>().byId(id);
      if (book == null) return null;
      return (
        title: book.title,
        subtitle: '本地书 · ${book.source.label}',
        cover: _BookCover(book: book),
        onOpen: () => _openLocalBook(book),
      );
    }
    if (key.startsWith('album:')) {
      final albumId = key.substring('album:'.length);
      ShelfView? view;
      for (final v in context.read<ShelfController>().buildViews()) {
        if (v.item.albumId == albumId) {
          view = v;
          break;
        }
      }
      final album = view?.album ?? context.read<Daos>().albums.get(albumId);
      if (album == null) return null;
      final isPodcast = album.source == ContentSource.apple;
      return (
        title: view?.title ?? album.title,
        subtitle: isPodcast ? '播客' : '听书 · ${album.upName}',
        cover: CoverImage(url: view?.coverUrl ?? album.coverUrl, title: album.title),
        onOpen: () => _resume(albumId),
      );
    }
    return null;
  }

  void _openFolder(ShelfFolder folder) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _FolderSheet(
        store: _folderStore,
        folderId: folder.id,
        describe: _describeKey,
        onOpen: (key) {
          final info = _describeKey(key);
          info?.onOpen();
        },
        onRename: (f) => _renameFolder(f),
        onDissolve: (f) => _dissolveFolder(f),
        onChanged: () {
          if (mounted) setState(() {});
        },
      ),
    );
  }

  void _toggleBook(String id) => setState(() {
    if (!_selectedBooks.remove(id)) _selectedBooks.add(id);
  });

  void _toggleAlbum(String id) => setState(() {
    if (!_selectedAlbums.remove(id)) _selectedAlbums.add(id);
  });

  void _startSelectingBook(String id) => setState(() {
    _selecting = true;
    _selectedBooks.add(id);
  });

  void _startSelectingAlbum(String id) => setState(() {
    _selecting = true;
    _selectedAlbums.add(id);
  });

  /// 合并列表的多选删除：收藏专辑移出书架，本地书同时删除本地文件。
  Future<void> _deleteSelected() async {
    final albumIds = [..._selectedAlbums];
    final bookIds = [..._selectedBooks];
    if (albumIds.isEmpty && bookIds.isEmpty) return;
    final total = albumIds.length + bookIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('从书架删除'),
        content: Text(
          '将删除 $total 项'
          '${bookIds.isEmpty ? '。' : '，其中 ${bookIds.length} 本本地书会同时删除本地文件。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    if (albumIds.isNotEmpty) {
      await context.read<ShelfController>().removeAll(albumIds);
      // 移出书架的节目不再需要「最近更新」快照。
      for (final id in albumIds) {
        unawaited(_updates.forget(id));
      }
    }
    if (!mounted) return;
    if (bookIds.isNotEmpty) {
      final store = context.read<ReaderBookStore>();
      final service = context.read<ReaderImportService>();
      for (final id in bookIds) {
        final book = store.byId(id);
        if (book == null) continue;
        await service.purge(book);
      }
    }
    if (!mounted) return;
    setState(() {
      _selecting = false;
      _selectedAlbums.clear();
      _selectedBooks.clear();
    });
    _toast('已删除 $total 项');
  }

  Future<void> _showImportMenu() async {
    final action = await showModalBottomSheet<_ImportAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('导入本地文件'),
              subtitle: const Text('TXT / EPUB / PDF / MOBI（PDF 仅文字层）'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_ImportAction.localFile),
            ),
            ListTile(
              leading: const Icon(Icons.link_rounded),
              title: const Text('导入网页链接'),
              subtitle: const Text('公众号 / 新闻 / 博客文章'),
              onTap: () => Navigator.of(sheetContext).pop(_ImportAction.web),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _ImportAction.localFile:
        await _importLocalFile();
      case _ImportAction.web:
        await _importWebLink();
    }
  }

  Future<void> _importLocalFile() async {
    // 原生端走路径 + 缓冲流读取（授权受阻时由读取层回落到选择器授权）；
    // Web 端 file_picker 只有 bytes，仍保留 withData。
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: _documentExtensions,
      withData: kIsWeb,
    );
    final file = result?.files.isEmpty == false ? result!.files.first : null;
    if (file == null) return;
    if (!mounted) return;

    final extension = (file.extension ?? '').toLowerCase();
    final isMobi = _mobiExtensions.contains(extension);
    if (extension == 'pdf') {
      await _importPdf(file);
      return;
    }
    if (extension != 'txt' && extension != 'epub' && !isMobi) {
      if (mounted) _toast('仅支持 TXT / EPUB / PDF / MOBI 文件');
      return;
    }
    if (isMobi && file.size > MobiImporter.maxFileBytes) {
      if (mounted) _toast('MOBI 文件过大（上限 64 MB）');
      return;
    }

    final Uint8List bytes;
    try {
      // 鸿蒙 4.2 / Android：传统 File API + 缓冲流读取；路径被沙箱或
      // 权限挡住时由读取层重新拉起文件选择器授权后按 URI 流式读取。
      bytes = await readLocalDocumentBytes(
        file,
        allowedExtensions: _documentExtensions,
        maxBytes: isMobi ? MobiImporter.maxFileBytes : null,
        onAuthorizationRequired: () {
          if (mounted) _toast('该文件需要授权才能读取，请重新选择并允许访问');
        },
      );
    } on LocalDocumentException catch (e) {
      if (!mounted) return;
      _toast(
        e.kind == LocalDocumentError.cancelled ? '已取消导入' : '导入失败：${e.message}',
      );
      return;
    } catch (e) {
      if (!mounted) return;
      _toast('导入失败：$e');
      return;
    }

    if (!mounted) return;
    final service = context.read<ReaderImportService>();
    setState(() => _importing = true);
    try {
      final ReaderBook book;
      if (extension == 'txt') {
        book = await service.importTxt(bytes: bytes, fileName: file.name);
      } else if (isMobi) {
        book = await service.importMobi(bytes: bytes, fileName: file.name);
      } else {
        book = await service.importEpub(bytes: bytes, fileName: file.name);
      }
      if (!mounted) return;
      _toast('已导入「${book.title}」· ${book.chapterCount} 章');
    } on ReaderImportException catch (e) {
      if (!mounted) return;
      _toast('导入失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// PDF 导入：进度/取消 → 质量提示 → 落盘（M10.1）。
  Future<void> _importPdf(PlatformFile file) async {
    if (kIsWeb) {
      await _showPdfNotice(
        title: '当前平台不支持 PDF 导入',
        message: 'PDF 文字层解析依赖本机原生库，请在 Android 客户端导入。',
      );
      return;
    }
    if (file.size > PdfLimits.maxFileBytes) {
      await _showPdfNotice(
        title: 'PDF 过大',
        message:
            '当前上限 100 MB，该文件约 '
            '${(file.size / 1024 / 1024).toStringAsFixed(1)} MB，暂不支持导入。',
      );
      return;
    }

    // PDF 原生库需要本机可读路径：路径可读时直接用；被鸿蒙沙箱/权限挡住
    // 时让用户重新授权，并把授权 URI 的内容流式拷进应用缓存再解析。
    final LocalDocumentPath documentPath;
    try {
      documentPath = await ensureLocalDocumentPath(
        file,
        allowedExtensions: _documentExtensions,
        maxBytes: PdfLimits.maxFileBytes,
        onAuthorizationRequired: () {
          if (mounted) _toast('该文件需要授权才能读取，请重新选择并允许访问');
        },
      );
    } on LocalDocumentException catch (e) {
      if (!mounted) return;
      _toast(
        e.kind == LocalDocumentError.cancelled ? '已取消导入' : '导入失败：${e.message}',
      );
      return;
    } catch (e) {
      if (!mounted) return;
      _toast('导入失败：$e');
      return;
    }
    try {
      await _runPdfImport(file, path: documentPath.path);
    } finally {
      await releaseLocalDocumentPath(documentPath);
    }
  }

  Future<void> _runPdfImport(PlatformFile file, {required String path}) async {
    final service = context.read<ReaderImportService>();
    var cancelled = false;
    var progressOpen = true;
    final progress = ValueNotifier<double>(0);
    final navigator = Navigator.of(context, rootNavigator: true);
    // 进度弹窗不阻塞交互层之外的页面；取消由回调传入解析器。
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('正在解析 PDF'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: value),
                const SizedBox(height: 12),
                Text('已处理 ${(value * 100).round()}%'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                if (progressOpen) {
                  navigator.pop();
                  progressOpen = false;
                }
              },
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );

    void closeProgress() {
      if (!progressOpen) return;
      progressOpen = false;
      navigator.pop();
    }

    setState(() => _importing = true);
    try {
      final data = await service.inspectPdf(
        path: path,
        fileName: file.name,
        onProgress: (value) {
          if (!cancelled) progress.value = value;
        },
        isCancelled: () => cancelled,
      );
      if (!mounted) return;
      closeProgress();
      if (!cancelled && data.inspection.quality != PdfReadQuality.good) {
        final proceed = await _confirmPdfImport(data.inspection);
        if (!mounted || !proceed) return;
      }
      if (cancelled) return;
      final book = await service.importPdf(data: data, fileName: file.name);
      if (!mounted) return;
      _toast(
        '已导入「${book.title}」· ${book.pdfPageCount} 页'
        '${book.pdfQuality == PdfReadQuality.mixed ? '（含无文字页）' : ''}',
      );
    } on ReaderImportException catch (e) {
      if (!mounted) return;
      closeProgress();
      if (e.kind == ReaderImportError.cancelled) {
        _toast('已取消导入');
      } else if (e.kind == ReaderImportError.pdfScanned) {
        await _showPdfNotice(
          title: '暂不支持扫描件 PDF',
          message:
              '该文件没有可抽取的文字层（每页都是图片）。\n'
              '当前版本不做 OCR，无法重排阅读或朗读；'
              '请使用带文字层的 PDF，或先用其他工具 OCR 后再导入。',
        );
      } else {
        _toast('导入失败：${e.message}');
      }
    } catch (e) {
      if (!mounted) return;
      closeProgress();
      _toast('导入失败：$e');
    } finally {
      progress.dispose();
      if (mounted) setState(() => _importing = false);
    }
  }

  /// 混合版/低质量确认；返回 true 表示继续导入。
  Future<bool> _confirmPdfImport(PdfInspection inspection) async {
    final isLowQuality = inspection.quality == PdfReadQuality.unreliable;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isLowQuality ? '文字抽取不可靠' : '检测到混合版 PDF'),
        content: Text(inspection.warningText ?? ''),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isLowQuality ? '仅阅读并导入' : '继续导入'),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _showPdfNotice({
    required String title,
    required String message,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _importWebLink() async {
    final service = context.read<ReaderImportService>();
    final outcome = await showWebImportSheet(context, service: service);
    if (!mounted || outcome == null) return;
    final book = outcome.book;
    final notice = outcome.notice;
    _toast(
      '已导入「${book.title}」· ${book.chapterCount} 章'
      '${notice == null ? '' : '；$notice'}',
    );
  }

  /// 打开本地书；文件缺失时给出重导/重抓引导（M9.4：还原备份后常见）。
  Future<void> _openLocalBook(ReaderBook book) async {
    final bookStore = context.read<ReaderBookStore>();
    if (!bookStore.isMissing(book.id)) {
      context.push('/reader/${book.id}');
      return;
    }
    final service = context.read<ReaderImportService>();
    final action = await showDialog<_MissingAction>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('书籍文件缺失'),
        content: Text(
          '「${book.title}」的书籍文件不在本机（还原备份或清理缓存后可能出现）。'
          '可重新导入原文件${book.originUrl != null ? '，或将网页文章重新抓取' : ''}。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          if (book.originUrl != null)
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_MissingAction.refetch),
              child: const Text('重新抓取'),
            ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(_MissingAction.reimport),
            child: const Text('重新导入文件'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MissingAction.reimport:
        await _importLocalFile();
      case _MissingAction.refetch:
        setState(() => _importing = true);
        try {
          final outcome = await service.refreshWeb(book);
          final updated = outcome.book;
          if (!mounted) return;
          _toast(
            '已重新抓取「${updated.title}」'
            '${outcome.notice == null ? '' : '；${outcome.notice}'}',
          );
          context.push('/reader/${updated.id}');
        } on ReaderImportException catch (e) {
          if (mounted) _toast('重新抓取失败：${e.message}');
        } catch (e) {
          if (mounted) _toast('重新抓取失败：$e');
        } finally {
          if (mounted) setState(() => _importing = false);
        }
    }
  }

  // ───────────────────────────────────────────────────────── 排序 / 筛选
  /// 合并列表排序：固定「最近」——最近收听 / 阅读过的排前面，
  /// 避免书架越攒越乱（排序菜单已下线，不再提供手动切换）。
  List<_ShelfEntry> _sortedEntries(
    List<ShelfView> views,
    List<ReaderBook> books,
  ) {
    final entries = <_ShelfEntry>[
      for (final view in views) _AlbumEntry(view),
      for (final book in books) _BookEntry(book),
    ]..sort((a, b) => b.recentAt.compareTo(a.recentAt));
    return entries;
  }

  /// 类型筛选口径：播客 = 苹果源；听书 = B 站等其余专辑；看书 = 本地书。
  bool _matchesFilter(_ShelfEntry entry) => switch (_filter) {
    _ShelfFilter.all => true,
    _ShelfFilter.books => entry is _BookEntry,
    _ShelfFilter.podcast =>
      entry is _AlbumEntry && entry.view.album?.source == ContentSource.apple,
    _ShelfFilter.audiobook =>
      entry is _AlbumEntry && entry.view.album?.source != ContentSource.apple,
  };

  bool _matchesQuery(_ShelfEntry entry) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return entry.title.toLowerCase().contains(q);
  }

  /// 单张卡片（本地书 / 收藏专辑），文件夹面板与网格共用同一套外观。
  Widget _cardFor(
    _ShelfEntry entry,
    ColorScheme scheme,
    ReaderBookStore bookStore,
  ) {
    switch (entry) {
      case _BookEntry(:final book):
        final missing = bookStore.isMissing(book.id);
        return _ShelfCard(
          cover: _BookCover(book: book),
          badge: _CoverBadge.text(book.source.label),
          title: book.title,
          progress: missing ? '文件缺失，请重新导入' : book.progressBrief,
          progressColor: missing ? scheme.error : scheme.primary,
          selecting: _selecting,
          selected: _selectedBooks.contains(book.id),
          onTap: () {
            if (_selecting) {
              _toggleBook(book.id);
            } else {
              _openLocalBook(book);
            }
          },
          onLongPress: () => _startSelectingBook(book.id),
        );
      case _AlbumEntry(:final view):
        // 播客：左上角话筒角标，有新集时叠数字（进详情页 / 点过某一集后减少）
        final isPodcast = view.album?.source == ContentSource.apple;
        final newCount = isPodcast ? _updates.newCount(view.item.albumId) : 0;
        return _ShelfCard(
          cover: CoverImage(url: view.coverUrl, title: view.title),
          badge: isPodcast
              ? _PodcastBadge(newCount: newCount)
              : const _CoverBadge.icon(
                  Icons.headphones_rounded,
                  semanticLabel: '收藏专辑',
                ),
          badgeOnTop: isPodcast,
          title: view.title,
          progress: view.totalChapters > 0
              ? '已听 ${view.finishedCount}/${view.totalChapters} · ${view.upName}'
              : '尚未收听 · ${view.upName}',
          progressColor: scheme.primary,
          selecting: _selecting,
          selected: _selectedAlbums.contains(view.item.albumId),
          onTap: () {
            if (_selecting) {
              _toggleAlbum(view.item.albumId);
            } else {
              // 卡片是「内容入口」：进节目页看全部集数（播客带最新一集，
              // 听书带完整章节），出声统一交给右下角播放键。
              _openShow(view.item.albumId);
            }
          },
          onPlay: () => _resume(view.item.albumId),
          onLongPress: () => _startSelectingAlbum(view.item.albumId),
        );
    }
  }

  /// 文件夹卡片：封面上拼前两件的封面，点开看全部，长按重命名。
  Widget _folderCard(ShelfFolder folder, ColorScheme scheme) {
    final previews = <Widget>[];
    for (final key in folder.items) {
      if (previews.length >= 2) break;
      final info = _describeKey(key);
      if (info != null) previews.add(info.cover);
    }
    final total = folder.items.length;
    return _CardDropTarget(
      onAccept: (itemKey) => _dropOnFolder(folder, itemKey),
      child: _ShelfCard(
        cover: _FolderCover(previews: previews),
        badge: _CoverBadge.icon(
          Icons.folder_rounded,
          semanticLabel: '文件夹',
        ),
        title: folder.name,
        progress: total == 0 ? '空文件夹' : '$total 项',
        progressColor: scheme.primary,
        selecting: false,
        selected: false,
        onTap: () => _openFolder(folder),
        onLongPress: () => _renameFolder(folder),
      ),
    );
  }

  /// 把卡片包成「可拖 + 可放」：拖到自己身上不算，落在别的卡片上就建/并入文件夹。
  Widget _draggableCard(String itemKey, String title, Widget card) {
    if (_selecting) return card;
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final feedback = Material(
      color: Colors.transparent,
      child: Container(
        width: 120,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withValues(alpha: 0.18),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: tokens.captionStyle,
        ),
      ),
    );
    // 桌面 / Web 用鼠标直接拖；手机上长按拖动，避免和列表滚动抢手势
    final touch =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final draggable = touch
        ? LongPressDraggable<String>(
            data: itemKey,
            feedback: feedback,
            childWhenDragging: Opacity(opacity: 0.35, child: card),
            child: card,
          )
        : Draggable<String>(
            data: itemKey,
            feedback: feedback,
            childWhenDragging: Opacity(opacity: 0.35, child: card),
            child: card,
          );
    return _CardDropTarget(
      enabled: true,
      onAccept: (sourceKey) => _dropOnItem(sourceKey, itemKey),
      child: draggable,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    // watch：收藏状态变化（详情/播放页 toggle）实时反映到书架
    final shelf = context.watch<ShelfController>();
    final db = context.read<LocalDatabase>();
    final bookStore = context.watch<ReaderBookStore>();

    final views = shelf.buildViews();
    // 本地书来源统一走 [shelfOriginOf]，避免页面里再散落一套归类判断。
    final localBooks = <ReaderBook>[
      for (final book in bookStore.books)
        if (shelfOriginOf(book.source) != null) book,
    ];
    final entries = _sortedEntries(views, localBooks);
    // 收进文件夹的条目不在网格里重复出现（文件夹卡片代替它们）
    final loose = <_ShelfEntry>[
      for (final entry in entries)
        if (_folderStore.folderOf(_entryKey(entry)) == null) entry,
    ];
    final visible = <_ShelfEntry>[
      for (final entry in loose)
        if (_matchesFilter(entry) && _matchesQuery(entry)) entry,
    ];
    // 文件夹只在「全部」且未搜索时展示：一个文件夹可能混装听书 / 播客 / 本地书，
    // 硬塞进单一类型筛选会让人以为内容丢了。
    final folders = _filter == _ShelfFilter.all && _query.trim().isEmpty
        ? _folderStore.folders
        : const <ShelfFolder>[];
    final albumIds = [
      for (final e in visible)
        if (e is _AlbumEntry) e.view.item.albumId,
    ];
    final bookIds = [
      for (final e in visible)
        if (e is _BookEntry) e.book.id,
    ];
    final tileCount = folders.length + visible.length;
    final selectedCount = _selectedAlbums.length + _selectedBooks.length;
    final allSelected = visible.isNotEmpty && selectedCount == visible.length;

    // 续读条：复用现有阅读 / 播放进度，取最近 1 条未读完的书或专辑。
    final continueRecord = RecentRecordsService(
      books: bookStore,
      progress: context.read<ReaderProgressStore>(),
      daos: context.read<Daos>(),
      kv: context.read<AppServices>().kv,
    ).latestUnfinished();

    // 最近更新：只在「全部 / 播客」下出现（看书、听书时它只会碍事）。
    final updateEntries =
        _filter == _ShelfFilter.all || _filter == _ShelfFilter.podcast
            ? _updates.entries()
            : const <PodcastUpdateEntry>[];

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        // 下拉 = 主动检查一次（忽略 6 小时节流）。
        onRefresh: () => _syncUpdates(force: true),
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          // 底部留白与常驻播放条保持独立安全间距（播放条在页面之外挂载）。
          padding: EdgeInsets.only(bottom: tokens.spaceLg),
          children: [
            PageHeader(
              leading: ModalRoute.of(context)?.canPop == true
                  ? IconButton(
                      tooltip: '返回',
                      onPressed: () => context.pop(),
                      icon: const Icon(Icons.arrow_back_rounded),
                    )
                  : null,
              title: '全部收藏',
              actions: _selecting
                  ? [_cancelSelectionAction()]
                  : [
                      IconButton(
                        tooltip: '导入',
                        onPressed: _importing ? null : _showImportMenu,
                        icon: _importing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.library_add_outlined),
                      ),
                      IconButton(
                        tooltip: '选择删除',
                        onPressed: () => setState(() {
                          _selecting = true;
                          _selectedAlbums.clear();
                          _selectedBooks.clear();
                        }),
                        icon: const Icon(Icons.checklist_rounded),
                      ),
                    ],
            ),

            // ── 搜索 + 类型胶囊（完整列表查找入口）──────────────────
            if (!_selecting) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spaceMd,
                  0,
                  tokens.spaceMd,
                  tokens.spaceSm,
                ),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: tokens.bodyStyle.copyWith(
                    color: scheme.onSurface,
                    fontSize: 13.5,
                  ),
                  decoration: InputDecoration(
                    hintText: '搜索收藏、订阅、本地书…',
                    hintStyle: tokens.captionStyle,
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 19,
                      color: scheme.onSurfaceVariant,
                    ),
                    isDense: true,
                    filled: true,
                    fillColor: scheme.surfaceContainer,
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      borderSide: BorderSide(color: tokens.hairlineColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      borderSide: BorderSide(color: tokens.hairlineColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      borderSide: BorderSide(color: scheme.primary, width: 1.5),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spaceMd,
                  0,
                  tokens.spaceMd,
                  tokens.spaceXs,
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final f in _ShelfFilter.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _ShelfFilterChip(
                            label: f.label,
                            selected: _filter == f,
                            onTap: () => setState(() => _filter = f),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],

            // ── 续读条：最近一条未读完的书 / 专辑（最多 1 条）───────
            if (!_selecting && continueRecord != null)
              ContinueRecordBar(
                record: continueRecord,
                onTap: () => openRecentRecord(context, continueRecord),
              ),

            // ── 最近更新：订阅节目的新集（B 方案）──────────────────
            if (!_selecting)
              ShelfUpdatesSection(
                entries: updateEntries,
                total: updateEntries.length,
                syncing: _updates.syncing,
                expanded: _updatesExpanded,
                onToggleExpand: () =>
                    setState(() => _updatesExpanded = !_updatesExpanded),
                onRefresh: () => _syncUpdates(force: true),
                onPlay: _playUpdate,
                onOpenShow: (entry) => _openShow(entry.albumId),
              ),

          // ── 多选删除操作条 ───────────────────────────────────────
          if (_selecting)
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spaceMd,
                0,
                tokens.spaceMd,
                tokens.spaceMd,
              ),
              child: KeleCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Text('已选 $selectedCount 项', style: tokens.bodyStyle),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setState(() {
                        if (allSelected) {
                          _selectedAlbums.clear();
                          _selectedBooks.clear();
                        } else {
                          _selectedAlbums
                            ..clear()
                            ..addAll(albumIds);
                          _selectedBooks
                            ..clear()
                            ..addAll(bookIds);
                        }
                      }),
                      child: Text(allSelected ? '取消全选' : '全选'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: selectedCount == 0 ? null : _deleteSelected,
                      child: const Text('删除'),
                    ),
                  ],
                ),
              ),
            ),

          // ── 合并网格：文件夹 + 本地书 + 收藏专辑（固定最近排序） ────
          if (tileCount == 0)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
              child: EmptyState(
                icon: _filter.icon,
                title: _query.trim().isNotEmpty
                    ? '没有找到「${_query.trim()}」'
                    : (_filter == _ShelfFilter.all
                        ? shelfEmptySpec.title
                        : '「${_filter.label}」里还没有内容'),
                message: _query.trim().isNotEmpty
                    ? '换个关键词试试，或清空搜索。'
                    : (_filter == _ShelfFilter.all
                        ? shelfEmptySpec.message
                        : '换一个类型看看，或把内容收进书架（上方类型可切回「全部」）。'),
                actionLabel: _filter == _ShelfFilter.all && _query.trim().isEmpty
                    ? shelfEmptySpec.actionLabel
                    : null,
                onAction: _showImportMenu,
              ),
            )
          else
            _ShelfGrid(
              itemCount: tileCount,
              itemBuilder: (context, index) {
                if (index < folders.length) {
                  return _folderCard(folders[index], scheme);
                }
                final entry = visible[index - folders.length];
                final card = _cardFor(entry, scheme, bookStore);
                // 多选态不接管拖动（此时长按是"开始多选"，拖动没有意义）
                return _draggableCard(_entryKey(entry), entry.title, card);
              },
            ),

          // ── 本地数据层自检（M1 准出证据；DevFlags 开启才渲染） ────
          if (DevFlags.showPanels)
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spaceMd,
                tokens.spaceLg,
                tokens.spaceMd,
                0,
              ),
              child: KeleCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.storage_rounded,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '本地数据层 · core/data',
                            style: tokens.sectionStyle,
                          ),
                        ),
                        const StageTag('M1 准出', tone: StageTone.accent),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '六张表（PRD §7.5）：${LocalDatabase.tableNames.join(' · ')}',
                      style: tokens.captionStyle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      db.createResult?.describe ?? '表尚未创建',
                      style: tokens.numStyle,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _running ? null : _runDemo,
                      child: Text(_running ? '运行中…' : '运行建表 + DAO 读写 Demo'),
                    ),
                    if (_report != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: scheme.onSurface.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  _report!.ok
                                      ? Icons.check_circle_rounded
                                      : Icons.error_rounded,
                                  size: 16,
                                  color: _report!.ok
                                      ? scheme.secondary
                                      : scheme.error,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _report!.summary,
                                    style: tokens.numStyle.copyWith(
                                      color: _report!.ok
                                          ? scheme.secondary
                                          : scheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            for (final s in _report!.steps)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Text(
                                  '· $s',
                                  style: tokens.captionStyle.copyWith(
                                    fontFamily: 'monospace',
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            if (_counts.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                '表行数：${_counts.entries.map((e) => '${e.key}=${e.value}').join('  ')}',
                                style: tokens.captionStyle.copyWith(
                                  fontFamily: 'monospace',
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 书架网格：固定三列等宽，列间距与左右安全边距相等。
///
/// 行高 = 满铺封面（3:4）+ 文案区（标题 + 紧凑进度），卡片内部不额外留白，
/// 行间距明显大于封面与标题之间的间距，整页节奏一致。
class _ShelfGrid extends StatelessWidget {
  const _ShelfGrid({required this.itemCount, required this.itemBuilder});

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = shelfGridColumns(constraints.maxWidth);
        final gap = tokens.spaceMd;
        final columnWidth =
            (constraints.maxWidth - tokens.spaceMd * 2 - gap * (columns - 1)) /
            columns;
        // +1px 余量，避免字体度量差异触发 0.x px 的溢出告警。
        final mainAxisExtent = columnWidth * 4 / 3 + _shelfTextHeight() + 1;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spaceMd,
            tokens.spaceXs,
            tokens.spaceMd,
            0,
          ),
          child: GridView.builder(
            shrinkWrap: true,
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: itemCount,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: tokens.spaceLg,
              crossAxisSpacing: gap,
              mainAxisExtent: mainAxisExtent,
            ),
            itemBuilder: itemBuilder,
          ),
        );
      },
    );
  }
}

/// 卡片正文高度（标题间距 6 + 单行标题 + 3 + 单行进度），与卡片内 SizedBox 同步。
const double _shelfTitleSize = 13;
const double _shelfProgressSize = 11.5;

double _shelfTextHeight() =>
    6 + _shelfTitleSize * 1.3 + 3 + _shelfProgressSize * 1.4;

/// 统一书架卡片：满铺裁切封面 + 单行标题（+ 单行紧凑进度）。
///
/// 无描边、无阴影、无悬浮位移；标题左对齐封面左边缘，卡内无额外内边距。
class _ShelfCard extends StatelessWidget {
  const _ShelfCard({
    required this.cover,
    required this.badge,
    required this.title,
    this.badgeOnTop = false,
    required this.progress,
    required this.progressColor,
    required this.selecting,
    required this.selected,
    required this.onTap,
    this.onPlay,
    required this.onLongPress,
  });

  final Widget cover;

  /// 封面内角标：不占文本行，也不改变卡片等高。
  final Widget badge;

  /// 角标位置：默认左下（集数/格式），播客放左上（多选态让位给勾选圈）。
  final bool badgeOnTop;

  final String title;
  final String progress;
  final Color progressColor;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;

  /// 封面右下角的播放入口：点卡片是「进内容页」，点这里才是「直接出声」。
  /// 为空时不渲染（文件缺失等不可播状态）。
  final VoidCallback? onPlay;

  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: selecting ? null : onLongPress,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: 3 / 4,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    cover,
                    if (badgeOnTop)
                      Positioned(
                        left: 4,
                        top: 4,
                        child: selecting ? const SizedBox.shrink() : badge,
                      )
                    else
                      Positioned(left: 4, bottom: 4, child: badge),
                    if (onPlay != null && !selecting)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: _CardPlayButton(onTap: onPlay!),
                      ),
                    if (selecting)
                      Positioned(
                        left: 4,
                        top: 4,
                        child: _SelectDot(selected: selected),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              height: _shelfTitleSize * 1.3,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: _shelfTitleSize,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 3),
            SizedBox(
              width: double.infinity,
              height: _shelfProgressSize * 1.4,
              child: Text(
                progress,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.captionStyle.copyWith(
                  fontSize: _shelfProgressSize,
                  height: 1.4,
                  color: progressColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 封面右下角的播放键：**独立命中区**，不会触发卡片的「进内容页」。
///
/// 只出现在专辑卡片上（播客 / 听书）：点一下续播上次那一集，
/// 想找最新一集或完整目录就点卡片进节目页。本地书不设这个键，
/// 打开阅读器后由正文页的耳机按钮起播。
class _CardPlayButton extends StatelessWidget {
  const _CardPlayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: '直接播放',
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Material(
          color: scheme.primary,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 34,
              height: 34,
              child: Icon(
                Icons.play_arrow_rounded,
                size: 22,
                color: scheme.onPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 封面内角标：半透明底色保证在任何封面上都清晰可读。
class _CoverBadge extends StatelessWidget {
  const _CoverBadge.text(this.text) : icon = null, semanticLabel = null;

  const _CoverBadge.icon(this.icon, {this.semanticLabel}) : text = null;

  final String? text;
  final IconData? icon;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: semanticLabel,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: scheme.surface.withValues(alpha: 0.86),
          borderRadius: BorderRadius.circular(4),
        ),
        child: text != null
            ? Text(
                text!,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              )
            : Icon(icon, size: 12, color: scheme.onSurface),
      ),
    );
  }
}

/// 播客角标：「播客」图标（与发现页切换按钮同一符号，不用话筒）；
/// 有新集时在右侧叠一个数字标签（>9 显示 9+）。
class _PodcastBadge extends StatelessWidget {
  const _PodcastBadge({required this.newCount});

  final int newCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: newCount > 0 ? '播客，更新 $newCount 集' : '播客',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surface.withValues(alpha: 0.86),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Icon(
              Icons.podcasts_rounded,
              size: 12,
              color: scheme.onSurface,
            ),
          ),
          if (newCount > 0) ...[
            const SizedBox(width: 3),
            Container(
              constraints: const BoxConstraints(minWidth: 14),
              height: 14,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                newCount > 9 ? '9+' : '$newCount',
                style: TextStyle(
                  fontSize: 9,
                  height: 1.0,
                  fontWeight: FontWeight.w700,
                  color: scheme.onPrimary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 多选态勾选圈：叠在封面左上角，带半透明底保证在任何封面上可见。
class _SelectDot extends StatelessWidget {
  const _SelectDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.9),
        shape: BoxShape.circle,
      ),
      child: Icon(
        selected ? Icons.check_circle_rounded : Icons.circle_outlined,
        size: 18,
        color: selected ? scheme.primary : tokens.onHairline,
      ),
    );
  }
}

enum _ImportAction { localFile, web }

enum _MissingAction { reimport, refetch }

/// 本地书封面：优先展示 EPUB 解析出的真实封面（`books/{id}/cover.jpg`），
/// 没有封面（TXT/PDF/MOBI/网页/解析失败）时回退主题渐变 + 书名首字占位。
class _BookCover extends StatelessWidget {
  const _BookCover({required this.book});

  final ReaderBook book;

  @override
  Widget build(BuildContext context) {
    final placeholder = _letterCover(context);
    final coverPath = book.coverPath;
    if (coverPath == null || coverPath.isEmpty) return placeholder;
    return localCoverImage(path: coverPath, placeholder: placeholder);
  }

  /// 与发现页卡片一致的纸底 + 灰墨首字占位（朴素皮肤下不再用主题色渐变）。
  Widget _letterCover(BuildContext context) {
    final initial = book.title.trim().isEmpty
        ? '书'
        : book.title.trim().characters.first;

    return Stack(
      fit: StackFit.expand,
      children: [
        const Image(
          image: AssetImage('assets/images/cover_paper.png'),
          fit: BoxFit.cover,
        ),
        Center(
          child: Text(
            initial,
            style: const TextStyle(
              color: Color(0xFF8A7A66),
              fontSize: 30,
              fontWeight: FontWeight.w600,
              height: 1.0,
            ),
          ),
        ),
      ],
    );
  }
}

/// 可投放的卡片外框：有东西悬在上面时描一圈主色，松手即触发 [onAccept]。
class _CardDropTarget extends StatelessWidget {
  const _CardDropTarget({
    required this.onAccept,
    required this.child,
    this.enabled = true,
  });

  final ValueChanged<String> onAccept;
  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    if (!enabled) return child;
    return DragTarget<String>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => onAccept(details.data),
      builder: (context, candidate, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          border: candidate.isEmpty
              ? null
              : Border.all(color: scheme.primary, width: 2),
        ),
        child: child,
      ),
    );
  }
}

/// 文件夹封面：没内容显示文件夹图标，1 件铺满，2 件左右拼。
class _FolderCover extends StatelessWidget {
  const _FolderCover({required this.previews});

  final List<Widget> previews;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = scheme.onSurface.withValues(alpha: 0.06);
    if (previews.isEmpty) {
      return ColoredBox(
        color: base,
        child: Center(
          child: Icon(
            Icons.folder_rounded,
            size: 30,
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (previews.length == 1) {
      return ColoredBox(color: base, child: previews.first);
    }
    return ColoredBox(
      color: base,
      child: Row(
        children: [
          Expanded(child: previews[0]),
          Expanded(child: previews[1]),
        ],
      ),
    );
  }
}

/// 文件夹内容面板：条目列表 + 重命名 / 解散，条目可单独移出。
class _FolderSheet extends StatefulWidget {
  const _FolderSheet({
    required this.store,
    required this.folderId,
    required this.describe,
    required this.onOpen,
    required this.onRename,
    required this.onDissolve,
    required this.onChanged,
  });

  final ShelfFolderStore store;
  final String folderId;
  final ({String title, String subtitle, Widget cover, VoidCallback onOpen})?
  Function(String key) describe;
  final void Function(String key) onOpen;
  final Future<void> Function(ShelfFolder folder) onRename;
  final Future<void> Function(ShelfFolder folder) onDissolve;
  final VoidCallback onChanged;

  @override
  State<_FolderSheet> createState() => _FolderSheetState();
}

class _FolderSheetState extends State<_FolderSheet> {
  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final folder = widget.store.byId(widget.folderId);
    if (folder == null) return const SizedBox.shrink();
    final entries = <({String key, String title, String subtitle, Widget cover})>[];
    for (final key in folder.items) {
      final info = widget.describe(key);
      if (info == null) continue;
      entries.add((
        key: key,
        title: info.title,
        subtitle: info.subtitle,
        cover: info.cover,
      ));
    }

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.62,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(folder.name, style: tokens.sectionStyle),
                  ),
                  Text(
                    '${entries.length} 项',
                    style: tokens.captionStyle,
                  ),
                  IconButton(
                    tooltip: '重命名',
                    onPressed: () async {
                      await widget.onRename(folder);
                      if (mounted) setState(() {});
                    },
                    icon: const Icon(Icons.edit_outlined, size: 20),
                  ),
                  IconButton(
                    tooltip: '解散文件夹',
                    onPressed: () async {
                      await widget.onDissolve(folder);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.folder_delete_outlined, size: 20),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: entries.isEmpty
                  ? const EmptyState(
                      icon: Icons.folder_open_rounded,
                      title: '空文件夹',
                      message: '把书架上的封面拖到文件夹上就能收进来。',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 16),
                      itemCount: entries.length,
                      itemBuilder: (context, i) {
                        final e = entries[i];
                        return ListTile(
                          leading: SizedBox(
                            width: 40,
                            height: 54,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: e.cover,
                            ),
                          ),
                          title: Text(
                            e.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.bodyStyle,
                          ),
                          subtitle: Text(
                            e.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.captionStyle,
                          ),
                          trailing: IconButton(
                            tooltip: '移出文件夹',
                            onPressed: () async {
                              await widget.store.removeItem(folder.id, e.key);
                              if (!mounted) return;
                              setState(() {});
                              widget.onChanged();
                            },
                            icon: const Icon(
                              Icons.remove_circle_outline,
                              size: 20,
                            ),
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onOpen(e.key);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 全部收藏页顶部的类型筛选胶囊（全部 / 播客 / 听书 / 看书）。
class _ShelfFilterChip extends StatelessWidget {
  const _ShelfFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.18)
          : scheme.surfaceContainer,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
          child: Text(
            label,
            style: tokens.captionStyle.copyWith(
              color: selected ? scheme.primary : scheme.onSurface,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
        ),
      ),
    );
  }
}
