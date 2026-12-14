/// 阅读器 iframe → Flutter 的消息通道（Web 专用），按平台条件导出。
///
/// `flutter_inappwebview` 的 `addJavaScriptHandler` 官方只支持
/// Android / iOS / macOS / Windows，Web 实现直接抛 `UnimplementedError`，
/// 因此 Web 端改用 `postMessage`：阅读器在拿不到 `callHandler` 时把同样的
/// `{name, payload}` 投递给父页面，这里再转成原 `_handle(List<dynamic>)` 口径。
library;

export 'reader_web_channel_stub.dart'
    if (dart.library.js_interop) 'reader_web_channel_web.dart';