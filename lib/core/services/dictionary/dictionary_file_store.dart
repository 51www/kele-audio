/// 词库文件存储（Android/iOS 落盘；Web 走 IndexedDB）。
library;

export 'dictionary_file_store_stub.dart'
    if (dart.library.io) 'dictionary_file_store_io.dart'
    if (dart.library.js_interop) 'dictionary_file_store_web.dart';
