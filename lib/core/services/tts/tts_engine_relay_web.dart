import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'mimo_text_splitter.dart';
import 'tts_engine.dart';

/// Web 端「同源中转合成 + 浏览器播放」引擎骨架（豆包 / MiMo 共用）。
///
/// 浏览器里没有 dart:io：既不能自己发带 Cookie 的 WebSocket 握手，也过不了
/// 第三方接口的 CORS，所以合成统一交给同源 `/tts/*` 中转——凭据由每个用户
/// 自己在设置页填写，只存在自己浏览器的 localStorage 里，每次请求以请求头
/// 带上，服务端只在本次请求内存里用一下，不落盘、不写日志。
///
/// 播放用 HTMLAudioElement + Blob URL；语速用 playbackRate 近似（音高会随
/// 倍速轻微变化，浏览器拿不到 PCM 就没法做不变调的变速）。
class RelayWebTtsEngine implements TtsEngine {
  RelayWebTtsEngine({
    required this.id,
    required this.synth,
    required this.rateProvider,
    this.credentialProbe,
    this.emptyCredentialHint = '未配置朗读凭据',
    this.maxCacheEntries = 16,
    this.prefetchLimit = 2,
  });

  @override
  final String id;

  /// 合成一片文本，返回 WAV 字节（由子类接到具体的中转接口）。
  final Future<Uint8List> Function(String text) synth;

  /// 当前语速（0.5~3.0），播放时用 playbackRate 近似。
  final double Function() rateProvider;

  /// 返回当前凭据（空串表示没填），用于给出比服务端更早的友好提示。
  final String? Function()? credentialProbe;

  final String emptyCredentialHint;
  final int maxCacheEntries;
  final int prefetchLimit;

  final MimoTextSplitter splitter = const MimoTextSplitter();
  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};

  _WebAudioOutlet? _outlet;
  TtsParams _params = const TtsParams();
  int _token = 0;
  int _cacheGen = 0;

  @override
  void prefetch(String text) {
    final credential = credentialProbe?.call();
    if (credential != null && credential.trim().isEmpty) return;
    final chunks = splitter.split(text);
    for (var i = 0; i < chunks.length && i < prefetchLimit; i++) {
      _prewarm(chunks[i]);
    }
  }

  @override
  Future<void> start(TtsParams params) async {
    if (_params.voice != params.voice ||
        _params.rate != params.rate ||
        _params.pitch != params.pitch) {
      // 音色/语速变了，旧音频不能再用（云端合成结果和参数绑定）。
      resetCache();
    }
    _params = params;
  }

  @override
  Future<void> speak(String text) async {
    final credential = credentialProbe?.call();
    if (credential != null && credential.trim().isEmpty) {
      throw TtsException('config', emptyCredentialHint);
    }
    final content = text.trim();
    if (content.isEmpty) return;
    final token = _token;
    final chunks = splitter.split(content);
    if (chunks.isEmpty) return;

    for (var i = 0; i < chunks.length; i++) {
      if (token != _token) return;
      // 播当前片时后台合成后两片（Web 端一次请求延迟明显，预取很关键）。
      for (var j = i + 1; j <= i + prefetchLimit && j < chunks.length; j++) {
        _prewarm(chunks[j]);
      }
      final bytes = await _bytes(chunks[i], token);
      if (token != _token) return;
      if (bytes == null) continue;
      await _play(bytes, token);
    }
  }

  @override
  Future<void> stop() async {
    _token++;
    _cacheGen++;
    _inflight.clear();
    await _outlet?.stop();
  }

  @override
  void resetCache() {
    _cacheGen++;
    _cache.clear();
    _inflight.clear();
  }

  @override
  Future<void> testConnection() async {
    final credential = credentialProbe?.call();
    if (credential != null && credential.trim().isEmpty) {
      throw TtsException('config', emptyCredentialHint);
    }
    final bytes = await synth('你好，这是一次朗读连通性测试。');
    if (bytes.length <= 44) {
      throw const TtsException('empty_audio', '朗读服务返回的音频为空');
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    _cache.clear();
    final outlet = _outlet;
    _outlet = null;
    await outlet?.dispose();
  }

  // ------------------------------------------------------------------ 内部

  void _prewarm(String chunk) {
    final key = _cacheKey(chunk);
    if (_cache.containsKey(key) || _inflight.containsKey(key)) return;
    unawaited(
      _get(chunk, _token).then<void>((_) {}).catchError((Object e) {
        debugPrint('[tts:web:$id] 预取失败：${_short(e)}');
      }),
    );
  }

  Future<Uint8List?> _bytes(String chunk, int token) async {
    final bytes = await _get(chunk, token);
    if (token != _token) return null;
    return bytes;
  }

  Future<Uint8List?> _get(String chunk, int token) {
    final key = _cacheKey(chunk);
    final cached = _cache[key];
    if (cached != null) {
      // 命中即刷新 LRU 顺序。
      _cache.remove(key);
      _cache[key] = cached;
      return Future.value(cached);
    }
    final running = _inflight[key];
    if (running != null) return running;
    final future = _fetch(chunk, key, token);
    _inflight[key] = future;
    return future.whenComplete(() {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    });
  }

  Future<Uint8List?> _fetch(String chunk, String key, int token) async {
    final gen = _cacheGen;
    final bytes = await synth(chunk);
    if (token != _token || gen != _cacheGen) return null;
    _cache[key] = bytes;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return bytes;
  }

  String _cacheKey(String chunk) {
    final voice = _params.voice.trim();
    final rate = _params.rate.toStringAsFixed(2);
    final pitch = _params.pitch.toStringAsFixed(2);
    return '$voice\u0000$rate\u0000$pitch\u0000$chunk';
  }

  Future<void> _play(Uint8List bytes, int token) async {
    _outlet ??= _WebAudioOutlet();
    final outlet = _outlet!;
    await outlet.play(bytes, rateProvider().clamp(0.5, 3.0));
    if (token != _token) {
      await outlet.stop();
    }
  }

  static String _short(Object error) {
    final raw = error.toString().replaceFirst(
      RegExp(r'^TtsException\([^)]*\):\s*'),
      '',
    );
    return raw.length <= 120 ? raw : '${raw.substring(0, 120)}…';
  }
}

/// Web 端播放出口：一段 WAV 字节 → Blob URL → `<audio>` 播完即回收。
class _WebAudioOutlet {
  web.HTMLAudioElement? _element;
  String? _objectUrl;
  JSFunction? _onEnded;
  JSFunction? _onError;
  Completer<void>? _pending;

  Future<void> play(Uint8List bytes, double rate) async {
    await _teardown();
    final blob = web.Blob(
      <JSAny>[bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'audio/wav'),
    );
    final url = web.URL.createObjectURL(blob);
    final element = web.HTMLAudioElement()
      ..src = url
      ..preload = 'auto';
    element.playbackRate = rate;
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
