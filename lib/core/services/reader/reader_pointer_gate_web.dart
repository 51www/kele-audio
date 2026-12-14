/// Web 平台实现：把阅读器 iframe 连同它的宿主包装层一起设成 `pointer-events:none`。
///
/// 只认 `reader/index.html` 那个 iframe，避免误伤应用里其它（将来的）iframe。
/// 注意不能只改 iframe 本身：flutter_inappwebview 会把它塞进
/// `div#flutter_inappwebview-N-container` → `flt-platform-view` 两层宿主，
/// 这两层仍是 `pointer-events:auto`，光改 iframe 的话点击照样被宿主吃掉，
/// 上层 Flutter 的划词条、点击空白关闭都收不到事件。
library;

import 'package:web/web.dart' as web;

/// 需要一起放行的宿主层数（container + platform-view）。
const int _hostDepth = 2;

List<web.HTMLElement> _targets(web.HTMLIFrameElement frame) {
  final list = <web.HTMLElement>[frame];
  web.Element? node = frame.parentElement;
  for (var i = 0; i < _hostDepth && node != null; i++) {
    final tag = node.localName;
    if (tag == 'body' || tag == 'html') break;
    list.add(node as web.HTMLElement);
    node = node.parentElement;
  }
  return list;
}

void setReaderPointerPassthrough(bool passthrough) {
  final frames = web.document.querySelectorAll('iframe');
  for (var i = 0; i < frames.length; i++) {
    final node = frames.item(i);
    if (node == null) continue;
    final frame = node as web.HTMLIFrameElement;
    if (!frame.src.contains('reader/index.html')) continue;
    for (final el in _targets(frame)) {
      el.style.pointerEvents = passthrough ? 'none' : '';
    }
  }
}
