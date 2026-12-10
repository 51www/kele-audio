import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'document_stream.dart';

/// 读取用户选中的本地文档全部字节。
///
/// 顺序：
/// 1. 选择器已给字节（Web / `withData`）时直接用；
/// 2. 传统 File API + 缓冲流（`File.openRead`）从路径读；
/// 3. 路径不是本机文件（`content://` 等 URI）或读取被拒（鸿蒙沙箱、
///    Android 分区存储、权限不足）时，重新拉起文件选择器让用户主动授权，
///    再用选择器经授权 URI 取到的数据流读取。
///
/// [allowedExtensions] 用于授权回落时保持与首次选择一致的文件类型过滤；
/// [onAuthorizationRequired] 在拉起选择器前回调，供界面提示用户。
Future<Uint8List> readLocalDocumentBytes(
  PlatformFile file, {
  required List<String> allowedExtensions,
  int? maxBytes,
  VoidCallback? onAuthorizationRequired,
}) async {
  final cached = file.bytes;
  if (cached != null) return _checkedBytes(cached, maxBytes: maxBytes);

  final directPath = _directPathOf(file.path);
  if (directPath != null) {
    try {
      return await _readPath(directPath, maxBytes: maxBytes);
    } on LocalDocumentException {
      rethrow;
    } on FileSystemException catch (error) {
      if (!_shouldRetryWithPicker(error)) {
        debugPrint('[document] 读取失败：${_describe(error)} · $directPath');
        throw const LocalDocumentException(
          LocalDocumentError.unreadable,
          '无法读取文件内容，请重试',
        );
      }
      debugPrint('[document] 路径不可读（${_describe(error)}），改为选择器授权读取');
    }
  } else if (file.path != null) {
    debugPrint('[document] 非本机文件路径（${file.path}），改为选择器授权读取');
  }

  onAuthorizationRequired?.call();
  final granted = await _pickAuthorized(allowedExtensions);
  if (granted == null) {
    throw const LocalDocumentException(LocalDocumentError.cancelled, '已取消选择文件');
  }
  final grantedBytes = granted.bytes;
  if (grantedBytes != null) return _checkedBytes(grantedBytes, maxBytes: maxBytes);

  final grantedPath = _directPathOf(granted.path);
  if (grantedPath != null) {
    try {
      return await _readPath(grantedPath, maxBytes: maxBytes);
    } on FileSystemException catch (error) {
      debugPrint('[document] 授权后仍无法读取：${_describe(error)} · $grantedPath');
    }
  }
  throw const LocalDocumentException(
    LocalDocumentError.permissionDenied,
    '没有读取该文件的权限，请重新选择并允许访问',
  );
}

/// 确保文档在本机有可读路径（PDF 原生库需要随机访问）。
///
/// 路径本身可读时原样返回；不可读时让用户重新授权，把授权 URI 的内容
/// 拷进应用缓存后返回临时副本（[LocalDocumentPath.temporary] 为 true）。
Future<LocalDocumentPath> ensureLocalDocumentPath(
  PlatformFile file, {
  required List<String> allowedExtensions,
  int? maxBytes,
  VoidCallback? onAuthorizationRequired,
}) async {
  final directPath = _directPathOf(file.path);
  if (directPath != null) {
    try {
      await _assertReadable(directPath, maxBytes: maxBytes);
      return LocalDocumentPath(directPath);
    } on LocalDocumentException {
      rethrow;
    } on FileSystemException catch (error) {
      if (!_shouldRetryWithPicker(error)) {
        debugPrint('[document] 路径不可读：${_describe(error)} · $directPath');
        throw const LocalDocumentException(
          LocalDocumentError.unreadable,
          '无法读取文件内容，请重试',
        );
      }
      debugPrint('[document] 路径不可读（${_describe(error)}），改为选择器授权后缓存副本');
    }
  } else if (file.path != null) {
    debugPrint('[document] 非本机文件路径（${file.path}），改为选择器授权后缓存副本');
  }

  onAuthorizationRequired?.call();
  final granted = await _pickAuthorized(allowedExtensions);
  if (granted == null) {
    throw const LocalDocumentException(LocalDocumentError.cancelled, '已取消选择文件');
  }

  final grantedPath = _directPathOf(granted.path);
  if (grantedPath != null) {
    try {
      await _assertReadable(grantedPath, maxBytes: maxBytes);
      return LocalDocumentPath(grantedPath);
    } on LocalDocumentException {
      rethrow;
    } on FileSystemException catch (error) {
      debugPrint('[document] 授权后路径仍不可读：${_describe(error)}');
    }
  }
  final bytes = granted.bytes;
  if (bytes == null) {
    throw const LocalDocumentException(
      LocalDocumentError.permissionDenied,
      '没有读取该文件的权限，请重新选择并允许访问',
    );
  }
  _checkedBytes(bytes, maxBytes: maxBytes);
  return LocalDocumentPath(
    await _writeCacheCopy(granted.name, bytes),
    temporary: true,
  );
}

/// 删除 [ensureLocalDocumentPath] 产生的临时副本；非临时路径不动。
Future<void> releaseLocalDocumentPath(LocalDocumentPath? path) async {
  if (path == null || !path.temporary) return;
  try {
    final file = File(path.path);
    if (await file.exists()) await file.delete();
  } catch (error) {
    debugPrint('[document] 清理临时副本失败：$error');
  }
}

/// 传统 File API + 缓冲流：先判断大小，再按块填满预分配缓冲区。
Future<Uint8List> _readPath(String path, {int? maxBytes}) async {
  final file = File(path);
  final length = await file.length();
  _checkLength(length, maxBytes);
  // 有界读取：即使文件在读的过程中被改写，也不会读超探测到的长度。
  return collectDocumentBytes(
    file.openRead(0, length),
    maxBytes: maxBytes,
    expectedLength: length,
  );
}

/// 只做“能打开且有权限”的探测，不把整份文件读进内存。
Future<void> _assertReadable(String path, {int? maxBytes}) async {
  final file = File(path);
  _checkLength(await file.length(), maxBytes);
  final handle = await file.open();
  try {
    await handle.read(1);
  } finally {
    await handle.close();
  }
}

void _checkLength(int length, int? maxBytes) {
  if (length == 0) {
    throw const LocalDocumentException(LocalDocumentError.empty, '文件为空');
  }
  if (maxBytes != null && length > maxBytes) {
    throw LocalDocumentException(
      LocalDocumentError.tooLarge,
      '文件过大（上限 ${maxBytes ~/ (1024 * 1024)} MB）',
    );
  }
}

Uint8List _checkedBytes(Uint8List bytes, {int? maxBytes}) {
  _checkLength(bytes.length, maxBytes);
  return bytes;
}

/// 重新拉起系统文件选择器，让用户主动授权。
///
/// `withData` 让插件经授权 URI（Android `content://`）读出内容：
/// 读到的是应用有权限的副本，绕开直接路径的沙箱限制。
Future<PlatformFile?> _pickAuthorized(List<String> allowedExtensions) async {
  FilePickerResult? result;
  try {
    result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      withData: true,
    );
  } on PlatformException catch (error) {
    debugPrint('[document] 选择器授权失败：${error.code} ${error.message}');
    throw LocalDocumentException(
      LocalDocumentError.permissionDenied,
      '系统文件选择器不可用（${error.code}），请重启应用后重试',
    );
  }
  if (result == null || result.files.isEmpty) return null;
  final picked = result.files.first;
  debugPrint(
    '[document] 授权完成：${picked.name}'
    '${picked.identifier == null ? '' : ' · ${picked.identifier}'}',
  );
  return picked;
}

/// 拷进应用缓存：原生库/后续流程只认应用自己有权限的文件。
Future<String> _writeCacheCopy(String name, Uint8List bytes) async {
  final base = await getTemporaryDirectory();
  final dir = Directory('${base.path}${Platform.pathSeparator}document_cache');
  if (!await dir.exists()) await dir.create(recursive: true);
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final file = File(
    '${dir.path}${Platform.pathSeparator}${stamp}_${_safeFileName(name)}',
  );
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

String _safeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return cleaned.isEmpty ? 'document' : cleaned;
}

/// 只接受本机文件路径；`content://`、`http(s)://` 等 URI 交给选择器授权。
String? _directPathOf(String? raw) {
  final value = raw?.trim();
  if (value == null || value.isEmpty) return null;
  if (value.startsWith('file://')) {
    try {
      return Uri.parse(value).toFilePath();
    } on Object {
      return null;
    }
  }
  if (value.contains('://')) return null;
  return value;
}

/// 路径读取失败中，值得让用户重新授权的场景。
///
/// 鸿蒙/Android 的沙箱拒绝常见表现：EACCES(13)、EPERM(1)，
/// 部分是 ENOENT(2)「No such file or directory」；Windows 为 5。
bool _shouldRetryWithPicker(FileSystemException error) {
  final code = error.osError?.errorCode;
  if (code == 1 || code == 2 || code == 5 || code == 13) return true;
  final text = '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();
  return text.contains('permission') ||
      text.contains('denied') ||
      text.contains('not permitted') ||
      text.contains('access is denied') ||
      text.contains('no such file') ||
      text.contains('eacces');
}

String _describe(FileSystemException error) {
  final code = error.osError?.errorCode;
  final message = error.osError?.message ?? error.message;
  return code == null ? message : '$message (errno $code)';
}
