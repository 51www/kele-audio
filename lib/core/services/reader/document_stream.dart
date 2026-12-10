import 'dart:async';
import 'dart:typed_data';

/// 本地文档读取失败原因（供调用方映射成用户文案）。
enum LocalDocumentError {
  cancelled,
  permissionDenied,
  unreadable,
  empty,
  tooLarge,
}

/// 本地文档读取失败：带可展示原因与失败类型。
class LocalDocumentException implements Exception {
  const LocalDocumentException(this.kind, this.message);

  final LocalDocumentError kind;
  final String message;

  @override
  String toString() => message;
}

/// 文档在本机的可读位置。
///
/// [temporary] 为 true 表示：原路径不可读，是选择器重新授权后
/// 拷进应用缓存的临时副本，调用方用完需 [releaseLocalDocumentPath] 删除。
class LocalDocumentPath {
  const LocalDocumentPath(this.path, {this.temporary = false});

  final String path;
  final bool temporary;
}

/// 缓冲流读取：按块累积，避免一次性申请整份文件大小的连续内存，
/// 并在超过 [maxBytes] 时立刻失败（不把超大文件读进内存）。
///
/// 已知文件大小时传 [expectedLength]：预分配目标缓冲区逐块填入，
/// 峰值内存为 1 份文件大小（与 `File.readAsBytes` 一致，不多占一份）。
/// 未知大小时退回分块累积。
Future<Uint8List> collectDocumentBytes(
  Stream<List<int>> source, {
  int? maxBytes,
  int? expectedLength,
}) async {
  var buffer = (expectedLength != null && expectedLength > 0)
      ? Uint8List(expectedLength)
      : null;
  BytesBuilder? builder = buffer == null ? BytesBuilder(copy: false) : null;
  var received = 0;

  await for (final chunk in source) {
    if (chunk.isEmpty) continue;
    if (maxBytes != null && received + chunk.length > maxBytes) {
      throw LocalDocumentException(
        LocalDocumentError.tooLarge,
        '文件过大（上限 ${maxBytes ~/ (1024 * 1024)} MB）',
      );
    }
    if (buffer != null && received + chunk.length <= buffer.length) {
      buffer.setRange(received, received + chunk.length, chunk);
    } else if (buffer != null) {
      // 实际内容比探测的长（文件读取期间被改写）：转追加模式，不截断。
      builder = BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(buffer, 0, received))
        ..add(chunk);
      buffer = null;
    } else {
      builder!.add(chunk);
    }
    received += chunk.length;
  }

  if (received == 0) {
    throw const LocalDocumentException(LocalDocumentError.empty, '文件为空');
  }
  if (builder != null) return builder.takeBytes();
  if (received == buffer!.length) return buffer;
  return Uint8List.sublistView(buffer, 0, received);
}
