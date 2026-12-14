import 'dart:convert';

import '../../core/api/key_value_store.dart';

/// 书架文件夹：把若干书架条目收进一个命名分组（纯本地，随 KV 持久化）。
///
/// 条目用 `类型:ID` 的字符串键引用，不为「本地书 / 收藏专辑」各建一张表：
/// - `album:<albumId>` 收藏专辑（B 站听书 / 苹果播客）
/// - `book:<bookId>`   本地书
///
/// 同一个条目最多属于一个文件夹；文件夹只是「视图分组」，不复制数据，
/// 因此条目在别处被删除后，这里的引用会被页面按现存条目过滤掉。
class ShelfFolder {
  ShelfFolder({
    required this.id,
    required this.name,
    required List<String> items,
  }) : items = [...items];

  final String id;
  String name;
  final List<String> items;

  static String albumKey(String albumId) => 'album:$albumId';

  static String bookKey(String bookId) => 'book:$bookId';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'items': items,
  };

  static ShelfFolder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final name = raw['name'];
    final items = raw['items'];
    return ShelfFolder(
      id: id,
      name: name is String && name.trim().isNotEmpty ? name.trim() : '未命名文件夹',
      items: [
        if (items is List)
          for (final e in items)
            if (e is String && e.isNotEmpty) e,
      ],
    );
  }
}

/// 文件夹读写：整份 JSON 落在 KV 的一个键里（条目数很少，无需建表）。
class ShelfFolderStore {
  ShelfFolderStore(this._kv) {
    _load();
  }

  static const String keyFolders = 'shelf_folders_v1';

  final KeyValueStore _kv;
  final List<ShelfFolder> _folders = [];

  List<ShelfFolder> get folders => List.unmodifiable(_folders);

  /// 某条目所在的文件夹（没有则 null）
  ShelfFolder? folderOf(String itemKey) {
    for (final folder in _folders) {
      if (folder.items.contains(itemKey)) return folder;
    }
    return null;
  }

  ShelfFolder? byId(String id) {
    for (final folder in _folders) {
      if (folder.id == id) return folder;
    }
    return null;
  }

  void _load() {
    _folders.clear();
    final raw = _kv.getString(keyFolders);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final e in decoded) {
        final folder = ShelfFolder.fromJson(e);
        if (folder != null) _folders.add(folder);
      }
    } catch (_) {
      // 坏数据不阻塞书架：当作没有文件夹，下次写入时自然覆盖
      _folders.clear();
    }
  }

  Future<void> _persist() => _kv.setString(
    keyFolders,
    jsonEncode([for (final folder in _folders) folder.toJson()]),
  );

  /// 新建文件夹（放在最前面，创建后立刻可见）
  Future<ShelfFolder> create({
    required String name,
    required List<String> items,
  }) async {
    final folder = ShelfFolder(
      id: 'folder_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      items: items,
    );
    _folders.insert(0, folder);
    await _persist();
    return folder;
  }

  /// 把条目并进已有文件夹（已在别的文件夹里的先摘出去）
  Future<void> addItems(String folderId, List<String> itemKeys) async {
    final folder = byId(folderId);
    if (folder == null) return;
    for (final key in itemKeys) {
      for (final other in _folders) {
        other.items.remove(key);
      }
      if (!folder.items.contains(key)) folder.items.add(key);
    }
    await _persist();
  }

  Future<void> rename(String folderId, String name) async {
    final folder = byId(folderId);
    final trimmed = name.trim();
    if (folder == null || trimmed.isEmpty) return;
    folder.name = trimmed;
    await _persist();
  }

  Future<void> removeItem(String folderId, String itemKey) async {
    final folder = byId(folderId);
    if (folder == null) return;
    folder.items.remove(itemKey);
    await _persist();
  }

  /// 解散：条目回到书架，文件夹本身删除
  Future<void> dissolve(String folderId) async {
    _folders.removeWhere((folder) => folder.id == folderId);
    await _persist();
  }
}