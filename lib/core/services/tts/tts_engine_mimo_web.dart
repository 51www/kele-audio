import 'tts_engine.dart';
import 'tts_engine_relay_web.dart';
import 'web_tts_relay.dart';

/// MiMo 朗读引擎（Web）：文本切片 → 同源 `/tts/mimo` 合成 → 浏览器播放。
///
/// 与 Android 版的差别只在「谁去连接口」：浏览器受 CORS 限制、也不能写文件，
/// 所以合成走本站中转，音频以 Blob 形式直接在内存里播；API Key 用的是**用户
/// 自己填的那一个**，只存在浏览器的 localStorage 里。
class TtsMimoEngine implements TtsEngine {
  TtsMimoEngine({required this.apiKeyProvider, required this.paramsProvider})
    : _relay = WebTtsRelay(engine: 'mimo') {
    _impl = RelayWebTtsEngine(
      id: 'mimo',
      credentialProbe: apiKeyProvider,
      emptyCredentialHint:
          '还没有填 MiMo API Key：请到「我的 → 听书设置 → MiMo 朗读」填写自己的 Key',
      rateProvider: () => _params.rate,
      prefetchLimit: 2,
      synth: (text) => _relay.synthesize(
        credential: apiKeyProvider(),
        text: text,
        voice: _voice,
        cancelToken: null,
      ),
    );
  }

  final String Function() apiKeyProvider;
  final TtsParams Function() paramsProvider;
  final WebTtsRelay _relay;
  late final RelayWebTtsEngine _impl;
  TtsParams _params = const TtsParams();

  String get _voice {
    final voice = paramsProvider().voice.trim();
    return voice.isEmpty ? 'mimo_default' : voice;
  }

  @override
  String get id => 'mimo';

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
