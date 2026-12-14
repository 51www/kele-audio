import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../core/services/reader/book_file_store.dart';

/// 本地书封面（Web）：封面字节存在 IndexedDB 里，路径是
/// `idb://books/{bookId}/cover.jpg` 这种伪路径，读完再用 `Image.memory` 画。
///
/// 读取失败/还在一帧内没读到时先给 [placeholder]，读完自动换成真封面，
/// 不闪白框、不影响导入。
Widget localCoverImage({
  required String path,
  required Widget placeholder,
}) {
  if (path.isEmpty) return placeholder;
  return _WebLocalCover(path: path, placeholder: placeholder);
}

class _WebLocalCover extends StatefulWidget {
  const _WebLocalCover({required this.path, required this.placeholder});

  final String path;
  final Widget placeholder;

  @override
  State<_WebLocalCover> createState() => _WebLocalCoverState();
}

class _WebLocalCoverState extends State<_WebLocalCover> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_WebLocalCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _bytes = null;
      _load();
    }
  }

  Future<void> _load() async {
    final id = _bookIdOf(widget.path);
    final fileName = _fileNameOf(widget.path);
    if (id == null || fileName == null) return;
    final bytes = await readReaderBookFile(id, fileName);
    if (!mounted) return;
    setState(() => _bytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null || bytes.isEmpty) return widget.placeholder;
    return Image.memory(
      bytes,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => widget.placeholder,
    );
  }

  /// `idb://books/{bookId}/{fileName}` → bookId
  static String? _bookIdOf(String path) {
    const prefix = 'idb://books/';
    if (!path.startsWith(prefix)) return null;
    final rest = path.substring(prefix.length);
    final slash = rest.indexOf('/');
    if (slash <= 0) return null;
    return rest.substring(0, slash);
  }

  /// `idb://books/{bookId}/{fileName}` → fileName
  static String? _fileNameOf(String path) {
    const prefix = 'idb://books/';
    if (!path.startsWith(prefix)) return null;
    final rest = path.substring(prefix.length);
    final slash = rest.indexOf('/');
    if (slash < 0 || slash == rest.length - 1) return null;
    return rest.substring(slash + 1);
  }
}