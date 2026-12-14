import 'dart:async';

import 'package:flutter/foundation.dart';

import 'mimo_text_splitter.dart';
import 'mimo_tts_client.dart';
import 'tts_engine.dart';
import 'web_audio_outlet.dart';

/// MiMo 朗读引擎（Web）：**浏览器直连小米接口，不经过本站服务器**。
///
/// 小米的 `/v1/chat/completions` 对跨域完全放开（预检回
/// `access-control-allow-origin: *`、`allow-headers: authorization, content-type`），
/// 所以浏览器可以带着**用户自己填的 API Key** 直接请求：Key 只在本机
/// localStorage 里，请求从用户自己的 IP 出去，额度记在用户自己账号上，
/// 服务端既不转发也不转发凭据。
///
/// 与 io 版的差别只在于「音频不落盘」：合成结果直接以 Blob 在内存里播。
class TtsMimoEngine implements TtsEngine {
  TtsMimoEngine({
    required this.apiKeyProvider,
    required this.paramsProvider,
    MimoTtsClient? client,
    this.splitter = const MimoTextSplitter(),
  }) : _client = client ?? MimoTtsClient();

  /// 每次请求前取当前 Key（设置页即时改动用得上）。
  final String Function() apiKeyProvider;

  /// 每次合成前取当前参数（音色切换可从下一片生效，不打断在播片）。
  final TtsParams Function() paramsProvider;

  final MimoTtsClient _client;
  final MimoTextSplitter splitter;

  static const int _maxCacheEntries = 24;
  static const int _prefetchLimit = 2;

  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};
  final WebAudioOutlet _audio = WebAudioOutlet(mimeType: 'audio/wav');

  TtsParams _params = const TtsParams();
  int _token = 0;
  int _cacheGen = 0;

  @override
  String get id => 'mimo';

  String get _voice {
    final voice = paramsProvider().voice.trim();
    return voice.isEmpty ? 'mimo_default' : voice;
  }

  /// MiMo 接口没有语速参数：语速用播放端倍速近似（音高会随倍速轻微变化）。
  double get _playbackRate => _params.rate.clamp(0.5, 3.0).toDouble();

  @override
  Future<void> start(TtsParams params) async {
    if (_params.voice != params.voice) resetCache();
    _params = params;
  }

  @override
  void prefetch(String text) {
    if (apiKeyProvider().trim().isEmpty) return;
    final chunks = splitter.split(text);
    for (var i = 0; i < chunks.length && i < _prefetchLimit; i++) {
      _prewarm(chunks[i]);
    }
  }

  @override
  Future<void> speak(String text) async {
    if (apiKeyProvider().trim().isEmpty) {
      throw const TtsException(
        'config',
        '未配置 MiMo 朗读 API Key，请到「我的 → 听书设置 → MiMo 朗读」填写自己的 Key',
      );
    }
    final content = text.trim();
    if (content.isEmpty) return;
    final token = _token;
    final chunks = splitter.split(content);
    if (chunks.isEmpty) return;

    for (var i = 0; i < chunks.length; i++) {
      if (token != _token) return;
      // 播当前片时后台合成后两片：接口短文本 6~10 秒，预取很关键。
      for (var j = i + 1; j <= i + _prefetchLimit && j < chunks.length; j++) {
        _prewarm(chunks[j]);
      }
      final bytes = await _bytes(chunks[i], token);
      if (token != _token) return;
      if (bytes == null) continue;
      await _audio.play(bytes, _playbackRate);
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
    final key = apiKeyProvider().trim();
    if (key.isEmpty) {
      throw const TtsException(
        'config',
        '还没有填 MiMo API Key：请到「我的 → 听书设置 → MiMo 朗读」填写自己的 Key',
      );
    }
    final bytes = await _client.synthesize(
      apiKey: key,
      text: '你好，这是 MiMo 朗读连通性测试。',
      voice: _voice,
    );
    if (bytes.isEmpty) {
      throw const TtsException('empty_audio', 'MiMo 返回空音频');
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
        debugPrint('[tts:mimo:web] 预取失败：${_short(e)}');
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
      apiKey: apiKeyProvider(),
      text: chunk,
      voice: _voice,
    );
    if (token != _token || gen != _cacheGen) return null;
    _cache[key] = bytes;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return bytes;
  }

  String _cacheKey(String chunk) => '$_voice\u0000$chunk';

  static String _short(Object error) {
    final raw = error.toString().replaceFirst(
      RegExp(r'^TtsException\([^)]*\):\s*'),
      '',
    );
    return raw.length <= 120 ? raw : '${raw.substring(0, 120)}…';
  }
}
