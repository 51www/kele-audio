import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'document_stream.dart';

/// Web 端：选择器只给内存字节，没有本机文件路径与权限概念。
Future<Uint8List> readLocalDocumentBytes(
  PlatformFile file, {
  required List<String> allowedExtensions,
  int? maxBytes,
  VoidCallback? onAuthorizationRequired,
}) async {
  final bytes = file.bytes;
  if (bytes == null || bytes.isEmpty) {
    throw const LocalDocumentException(LocalDocumentError.empty, '文件为空');
  }
  if (maxBytes != null && bytes.length > maxBytes) {
    throw LocalDocumentException(
      LocalDocumentError.tooLarge,
      '文件过大（上限 ${maxBytes ~/ (1024 * 1024)} MB）',
    );
  }
  return bytes;
}

/// Web 端没有本机可读路径（PDF 导入本身也在 Web 关闭）。
Future<LocalDocumentPath> ensureLocalDocumentPath(
  PlatformFile file, {
  required List<String> allowedExtensions,
  int? maxBytes,
  VoidCallback? onAuthorizationRequired,
}) async {
  throw const LocalDocumentException(
    LocalDocumentError.unreadable,
    '当前平台不支持该文件读取方式',
  );
}

Future<void> releaseLocalDocumentPath(LocalDocumentPath? path) async {}
