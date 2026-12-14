import 'dart:async';

import 'package:flutter/foundation.dart';

import 'edge_tts_web_client.dart';
import 'mimo_text_splitter.dart';
import 'tts_engine.dart';
import 'web_audio_outlet.dart';

/// Edge 朗读引擎（Web）：**浏览器直连微软，不经过本站服务器**。
///
/// 请求从用户自己的网络发出，微软按用户 IP 计额度，所以每个人的用量互不
/// 影响，也不存在「全站共享一份出口额度被刷爆」的问题。
///
/// 代价是只有 Edge 浏览器能用：微软在握手时校验 UA 里必须有 `Edg/`，而
/// UA 是浏览器自己填的、JS 改不了（Chrome / Firefox / Safari 一律被拒）。
/// 非 Edge 环境直接给出可执行的提示，由用户决定换浏览器还是用系统朗读。
class TtsEdgeEngine implements TtsEngine {
  TtsEdgeEngine({
    EdgeTtsWebClient? client,
    MimoTextSplitter? splitter,
  }) : _client = client ?? EdgeTtsWebClient(),
       splitter = splitter ?? const MimoTextSplitter(maxChars: 300);

  final EdgeTtsWebClient _client;
  final MimoTextSplitter splitter;

  static const int _maxCacheEntries = 16;
  static const int _prefetchLimit = 2;

  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};
  final WebAudioOutlet _audio = WebAudioOutlet(mimeType: 'audio/mpeg');

  TtsParams _params = const TtsParams();
  int _token = 0;
  int _cacheGen = 0;

  /// 非 Edge 浏览器给同一句提示（设置页与播放页共用文案口径）。
  static const String unsupportedHint =
      'Edge 朗读只在 Edge 浏览器里可用：它由浏览器直连微软，用你自己的网络额度；'
      '当前浏览器做不到，请用 Edge 打开本站，或改用系统朗读';

  /// 当前浏览器是否支持直连 Edge（Edge 带 `Edg/` UA）。
  static bool get isSupported => EdgeTtsWebClient.isEdgeBrowser;

  @override
  String get id => 'edge';

  void _ensureSupported() {
    if (isSupported) return;
    throw const TtsException('unsupported', unsupportedHint);
  }

  @override
  Future<void> start(TtsParams params) async {
    _ensureSupported();
    if (_params.voice != params.voice ||
        _params.rate != params.rate ||
        _params.pitch != params.pitch) {
      // 音色/语速变了，旧音频不能再用（合成结果和参数绑定）。
      resetCache();
    }
    _params = params;
  }

  @override
  void prefetch(String text) {
    if (!isSupported) return;
    final chunks = splitter.split(text);
    for (var i = 0; i < chunks.length && i < _prefetchLimit; i++) {
      _prewarm(chunks[i]);
    }
  }

  @override
  Future<void> speak(String text) async {
    _ensureSupported();
    final content = text.trim();
    if (content.isEmpty) return;
    final token = _token;
    final chunks = splitter.split(content);
    if (chunks.isEmpty) return;

    for (var i = 0; i < chunks.length; i++) {
      if (token != _token) return;
      // 播当前片时后台合成后两片：直连首包实测 1~2s，预取能盖住段间空白。
      for (var j = i + 1; j <= i + _prefetchLimit && j < chunks.length; j++) {
        _prewarm(chunks[j]);
      }
      final bytes = await _bytes(chunks[i], token);
      if (token != _token) return;
      if (bytes == null) continue;
      await _audio.play(bytes, 1.0); // 语速已在 SSML 里生效，这里不再叠加倍速
      if (token != _token) return;
    }
  }

  @override
  Future<void> stop() async {
    _token++;
    _cacheGen++;
    _inflight.clear();
    await _audio.stop();
  }

  @override
  void resetCache() {
    _cacheGen++;
    _cache.clear();
    _inflight.clear();
  }

  @override
  Future<void> testConnection() async {
    _ensureSupported();
    final bytes = await _client.synthesize(
      text: '你好，这是一次 Edge 朗读连通性测试。',
      voice: _params.voice,
      rate: _params.rate,
      pitch: _params.pitch,
    );
    if (bytes.length < 1000) {
      throw const TtsException('empty_audio', 'Edge 返回的音频过短，请重试');
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    _cache.clear();
    await _audio.dispose();
  }

  // ------------------------------------------------------------------ 内部

  void _prewarm(String chunk) {
    final key = _cacheKey(chunk);
    if (_cache.containsKey(key) || _inflight.containsKey(key)) return;
    unawaited(
      _get(chunk, _token).then<void>((_) {}).catchError((Object e) {
        debugPrint('[tts:edge:web] 预取失败：${_short(e)}');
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
    final bytes = await _client.synthesize(
      text: chunk,
      voice: _params.voice,
      rate: _params.rate,
      pitch: _params.pitch,
    );
    if (token != _token || gen != _cacheGen) return null;
    _cache[key] = bytes;
    while (_cache.length > _maxCacheEntries) {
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

  static String _short(Object error) {
    final raw = error.toString().replaceFirst(
      RegExp(r'^TtsException\([^)]*\):\s*'),
      '',
    );
    return raw.length <= 120 ? raw : '${raw.substring(0, 120)}…';
  }
}
