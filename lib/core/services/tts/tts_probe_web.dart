import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'edge_tts_web_client.dart';

/// 线上诊断入口：用浏览器打开 `?ttsprobe=edge` 时，让页面直连微软合成一句，
/// 结果只打到浏览器控制台（不渲染 UI、不改任何状态）。
///
/// 存在的意义：真机排查「这个浏览器到底能不能直连 Edge」时，不需要点开书、
/// 不需要登录，一次页面加载就能看到握手是否被接受。
void maybeRunTtsProbe() {
  final target = Uri.base.queryParameters['ttsprobe'];
  if (target == null || target.isEmpty) return;
  if (target == 'edge') unawaited(_runEdgeProbe());
}

Future<void> _runEdgeProbe() async {
  final ua = web.window.navigator.userAgent;
  _log('[ttsprobe] ua=$ua supported=${EdgeTtsWebClient.isEdgeBrowser}');
  final watch = Stopwatch()..start();
  try {
    final bytes = await EdgeTtsWebClient().synthesize(
      text: '你好，这是一次浏览器直连自检。',
      voice: EdgeTtsWebClient.defaultVoice,
    );
    final head = bytes
        .take(4)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    _log('[ttsprobe] ok bytes=${bytes.length} head=$head '
        'ms=${watch.elapsedMilliseconds}');
  } catch (error) {
    _log('[ttsprobe] fail ms=${watch.elapsedMilliseconds} $error');
  }
}

@JS('console.log')
external void _jsConsoleLog(JSAny? message);

void _log(String message) {
  try {
    _jsConsoleLog(message.toJS);
  } catch (_) {
    debugPrint(message);
  }
}
