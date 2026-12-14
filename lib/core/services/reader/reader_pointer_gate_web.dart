/// Web 平台实现：直接改阅读器 iframe 的 `pointer-events`。
///
/// 只认 `reader/index.html` 那个 iframe，避免误伤应用里其它（将来的）iframe。
library;

import 'package:web/web.dart' as web;

void setReaderPointerPassthrough(bool passthrough) {
  final frames = web.document.querySelectorAll('iframe');
  for (var i = 0; i < frames.length; i++) {
    final node = frames.item(i);
    if (node == null) continue;
    final frame = node as web.HTMLIFrameElement;
    if (!frame.src.contains('reader/index.html')) continue;
    frame.style.pointerEvents = passthrough ? 'none' : '';
  }
}
