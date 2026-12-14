import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'tts_engine.dart';

/// Web 端音频播放出口：一段音频字节 → Blob URL → `<audio>` 播完即回收。
///
/// 只做「播完这一段」这一件事，不含队列：队列由各引擎自己管。
/// [mimeType] 决定 Blob 类型——Edge 回 MP3，MiMo 回 WAV，浏览器靠它选解码器。
///
/// [playbackRate] 用于没有语速参数的服务（MiMo）；Edge 的语速已经在 SSML 里
/// 生效，传 1.0 即可，避免叠加变速把音高也改掉。
class WebAudioOutlet {
  WebAudioOutlet({this.mimeType = 'audio/wav'});

  /// 音频容器类型，如 `audio/mpeg` / `audio/wav`。
  final String mimeType;

  web.HTMLAudioElement? _element;
  String? _objectUrl;
  JSFunction? _onEnded;
  JSFunction? _onError;
  Completer<void>? _pending;

  Future<void> play(Uint8List bytes, double playbackRate) async {
    await _teardown();
    final blob = web.Blob(
      <JSAny>[bytes.toJS].toJS,
      web.BlobPropertyBag(type: mimeType),
    );
    final url = web.URL.createObjectURL(blob);
    final element = web.HTMLAudioElement()
      ..src = url
      ..preload = 'auto';
    element.playbackRate = playbackRate;
    _element = element;
    _objectUrl = url;

    final completer = Completer<void>();
    _pending = completer;
    _onEnded = ((web.Event _) {
      if (!completer.isCompleted) completer.complete();
    }).toJS;
    _onError = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(
          const TtsException('playback_failed', '浏览器播放失败，请重试'),
        );
      }
    }).toJS;
    element.addEventListener('ended', _onEnded);
    element.addEventListener('error', _onError);

    try {
      await element.play().toDart;
    } catch (e) {
      throw const TtsException(
        'autoplay',
        '浏览器拦截了自动播放：请先在页面上点一下，再点「开始听书」',
      );
    }
    try {
      // 兜底超时：结尾事件丢失时不至于把整段朗读卡死。
      await completer.future.timeout(const Duration(seconds: 120));
    } on TimeoutException {
      debugPrint('[tts:web] 播放超时，按已完成处理');
    } finally {
      await _teardown();
    }
  }

  Future<void> stop() async {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    await _teardown();
  }

  Future<void> dispose() async {
    await _teardown();
  }

  Future<void> _teardown() async {
    final element = _element;
    final url = _objectUrl;
    final onEnded = _onEnded;
    final onError = _onError;
    _element = null;
    _objectUrl = null;
    _onEnded = null;
    _onError = null;
    if (element != null) {
      try {
        element.pause();
        if (onEnded != null) element.removeEventListener('ended', onEnded);
        if (onError != null) element.removeEventListener('error', onError);
        element.removeAttribute('src');
        element.load();
      } catch (e) {
        debugPrint('[tts:web] 释放播放器失败：$e');
      }
    }
    if (url != null) {
      try {
        web.URL.revokeObjectURL(url);
      } catch (e) {
        debugPrint('[tts:web] 释放 Blob URL 失败：$e');
      }
    }
  }
}
