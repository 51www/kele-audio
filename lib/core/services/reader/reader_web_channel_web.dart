/// Web 平台实现：监听 `window.message`，把阅读器 iframe 的 `postMessage`
/// 还原成与 `addJavaScriptHandler` 相同的 `List<dynamic> args` 形态。
///
/// 阅读器与本页同源（`assets/assets/reader/index.html`），消息体固定为
/// `{channel: 'readerMessage', args: [{name, payload, ts}]}`；
/// 其他来源/形状的消息一律忽略，避免影响应用内其他 postMessage 通道。
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

const String _channel = 'readerMessage';

JSFunction? _listener;

void listenReaderMessages(void Function(List<dynamic> args) onMessage) {
  stopReaderMessages();
  _listener = ((web.Event event) {
    final message = event as web.MessageEvent;
    final data = message.data.dartify();
    if (data is! Map) return;
    if (data['channel'] != _channel) return;
    final args = data['args'];
    if (args is! List) return;
    onMessage(args);
  }).toJS;
  web.window.addEventListener('message', _listener!);
}

void stopReaderMessages() {
  final listener = _listener;
  if (listener == null) return;
  web.window.removeEventListener('message', listener);
  _listener = null;
}