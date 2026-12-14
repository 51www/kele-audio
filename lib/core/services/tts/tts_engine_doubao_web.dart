import 'tts_engine.dart';
import 'tts_engine_relay_web.dart';
import 'web_tts_relay.dart';

/// 豆包朗读引擎（Web，实验性）：同源 `/tts/doubao` 中转 + 浏览器播放。
///
/// 浏览器不能自己发带 Cookie 的 WebSocket 握手，所以握手在服务端完成；Cookie
/// 由用户在设置页粘贴自己的登录态，存本地 localStorage，随请求头转发，服务端
/// 只在本次请求里用一下、不落盘不写日志。
///
/// 与 Android 版保持一致的风控策略：多句合并（BatchingTtsEngine）降低请求数，
/// 预取收窄到 1。语速/音调由服务端的 `speech_rate`/`pitch` 生效，播放端不再叠加倍速。
class TtsDoubaoEngine implements TtsEngine, BatchingTtsEngine {
  TtsDoubaoEngine({required this.cookieProvider})
    : _relay = WebTtsRelay(engine: 'doubao') {
    _impl = RelayWebTtsEngine(
      id: 'doubao',
      credentialProbe: _cookie,
      emptyCredentialHint:
          '还没有填豆包 Cookie：请到「我的 → 听书设置 → 豆包朗读」粘贴自己浏览器里 '
          'doubao.com 的完整 Cookie',
      // 语速/音调已经在服务端合成时生效，播放端保持 1.0 倍速，避免叠加变速。
      rateProvider: () => 1.0,
      prefetchLimit: 1,
      synth: (text) {
        final params = _params;
        return _relay.synthesize(
          credential: _cookie(),
          text: text,
          voice: params.voice,
          rate: ((params.rate - 1.0) * 100).round().clamp(-100, 100),
          pitch: ((params.pitch - 1.0) * 100).round().clamp(-100, 100),
        );
      },
    );
  }

  /// 登录态 Cookie 提供者。设置页可能粘贴了多行（轮换池），Web 端取第一条有效行。
  final String Function() cookieProvider;
  final WebTtsRelay _relay;
  late final RelayWebTtsEngine _impl;
  TtsParams _params = const TtsParams();

  // 豆包网页端有风控：8 句约 300 字一次请求，预取只留 1 片。
  @override
  int get maxSentencesPerSegment => 8;

  @override
  int get prefetchDepth => 1;

  @override
  String get id => 'doubao';

  String _cookie() {
    final raw = cookieProvider().trim();
    if (raw.isEmpty) return '';
    for (final line in raw.split(RegExp(r'[\r\n]+'))) {
      final value = line.trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  @override
  Future<void> start(TtsParams params) {
    _params = params;
    return _impl.start(params);
  }

  @override
  void prefetch(String text) => _impl.prefetch(text);

  @override
  Future<void> speak(String text) => _impl.speak(text);

  @override
  Future<void> stop() => _impl.stop();

  @override
  void resetCache() => _impl.resetCache();

  @override
  Future<void> testConnection() => _impl.testConnection();

  @override
  Future<void> dispose() => _impl.dispose();
}
