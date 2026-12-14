import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'edge_tts_token.dart';
import 'tts_engine.dart';

/// Edge 朗读的**浏览器直连**客户端（Web 端专用，不经过任何服务器）。
///
/// 为什么能直连：微软只校验握手 UA 是否含 `Edg/`，以及 `Sec-MS-GEC` 是不是
/// v2 令牌；Origin 不做限制（响应头 `access-control-allow-origin: *`）。浏览器
/// 不能自定义握手头，但 UA 由用户浏览器自带、令牌在本地就能算，于是请求直接从
/// **用户自己的网络**发出，微软按用户 IP 计额度，我们服务器完全不参与。
///
/// 为什么只支持 Edge：令牌可以本地算，UA 不能伪造（浏览器安全模型）。实测
/// Chrome / Firefox / Safari 的握手一律被拒（close 1006），所以这类浏览器
/// 用不了本引擎——只能走系统朗读。
class EdgeTtsWebClient {
  EdgeTtsWebClient({this.totalTimeout = const Duration(seconds: 45)});

  /// 单次合成总超时（握手 + 合成；实测首包 1~2s，45s 足够兜住抖动）。
  final Duration totalTimeout;

  static const String trustedClientToken = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';

  /// v2 令牌格式 + Chromium 版本号，与 UA 主版本号无需一致（已实测）。
  static const String secMsGecVersion = '2-143.0.3650.75';

  static const String outputFormat = 'audio-24khz-48kbitrate-mono-mp3';
  static const String defaultVoice = 'zh-CN-XiaoxiaoNeural';

  static const String _wsBase =
      'wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1';

  static final Random _random = Random.secure();

  /// 当前浏览器是否是 Edge（只有它带 `Edg/` UA，也只有它能直连）。
  static bool get isEdgeBrowser {
    try {
      return web.window.navigator.userAgent.contains('Edg/');
    } catch (_) {
      return false;
    }
  }

  /// 合成一段文本，返回 MP3 字节。
  Future<Uint8List> synthesize({
    required String text,
    required String voice,
    double rate = 1.0,
    double pitch = 1.0,
  }) async {
    final voiceName = voice.trim().isEmpty ? defaultVoice : voice.trim();
    final locale =
        RegExp(r'[a-z]{2}-[A-Z]{2}').firstMatch(voiceName)?.group(0) ?? 'zh-CN';
    // 与 io 版同一口径：语速是百分比，音调是 Hz（都相对默认值）。
    final ratePercent = ((rate - 1.0) * 100).round().clamp(-100, 100);
    final pitchHz = ((pitch - 1.0) * 50).round().clamp(-50, 50);
    final rateAttr = '${ratePercent >= 0 ? '+' : ''}$ratePercent%';
    final pitchAttr = '${pitchHz >= 0 ? '+' : ''}${pitchHz}Hz';

    final requestId = _randomHex(16);
    final url = '$_wsBase'
        '?TrustedClientToken=$trustedClientToken'
        '&Sec-MS-GEC=${EdgeTtsUtils.generateSecMsGecV2(trustedClientToken)}'
        '&Sec-MS-GEC-Version=$secMsGecVersion'
        '&ConnectionId=$requestId';

    final completer = Completer<Uint8List>();
    final audio = BytesBuilder(copy: false);
    web.WebSocket? socket;
    Timer? timer;
    var settled = false;

    void closeSocket() {
      final ws = socket;
      socket = null;
      try {
        ws?.close();
      } catch (_) {}
    }

    void complete([Object? error]) {
      if (settled) return;
      settled = true;
      timer?.cancel();
      closeSocket();
      if (error != null) {
        completer.completeError(error);
        return;
      }
      final bytes = audio.takeBytes();
      if (bytes.isEmpty) {
        completer.completeError(
          const TtsException('empty_audio', '微软朗读服务没有返回音频，请稍后重试'),
        );
        return;
      }
      completer.complete(bytes);
    }

    late final web.WebSocket ws;
    try {
      ws = web.WebSocket(url);
    } catch (e) {
      throw TtsException('connect_failed', '浏览器无法建立朗读连接：$e');
    }
    socket = ws;
    ws.binaryType = 'arraybuffer';

    ws.addEventListener(
      'open',
      ((web.Event _) {
        if (settled) return;
        final timestamp = _jsTimestamp();
        final config = jsonEncode({
          'context': {
            'synthesis': {
              'audio': {
                'metadataoptions': {
                  'sentenceBoundaryEnabled': 'false',
                  'wordBoundaryEnabled': 'false',
                },
                'outputFormat': outputFormat,
              },
            },
          },
        });
        final ssml =
            '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" '
            'xmlns:mstts="https://www.w3.org/2001/mstts" xml:lang="$locale">'
            '<voice name="$voiceName">'
            '<prosody pitch="$pitchAttr" rate="$rateAttr" volume="+0%">'
            '${_xmlEscape(text)}'
            '</prosody></voice></speak>';
        try {
          ws.send(
            ('X-Timestamp:$timestamp\r\n'
                    'Content-Type:application/json; charset=utf-8\r\n'
                    'Path:speech.config\r\n\r\n$config')
                .toJS,
          );
          ws.send(
            ('X-RequestId:$requestId\r\n'
                    'Content-Type:application/ssml+xml\r\n'
                    'X-Timestamp:${timestamp}Z\r\n'
                    'Path:ssml\r\n\r\n$ssml')
                .toJS,
          );
        } catch (e) {
          complete(TtsException('send_failed', '朗读请求发送失败：$e'));
        }
      }).toJS,
    );

    ws.addEventListener(
      'message',
      ((web.MessageEvent event) {
        if (settled) return;
        final data = event.data;
        if (data == null) return;
        if (data.typeofEquals('string')) {
          final text = (data as JSString).toDart;
          if (text.contains('Path:turn.end')) complete();
          return;
        }
        if (data.isA<JSArrayBuffer>()) {
          final bytes = (data as JSArrayBuffer).toDart.asUint8List();
          if (bytes.length < 3) return;
          // 二进制帧 = 2 字节大端头长度 + 头文本 + 音频（MP3）。
          final headerLength = (bytes[0] << 8) | bytes[1];
          final start = 2 + headerLength;
          if (start >= bytes.length) return;
          audio.add(bytes.sublist(start));
        }
      }).toJS,
    );

    ws.addEventListener(
      'error',
      ((web.Event _) {
        complete(
          const TtsException(
            'handshake_rejected',
            'Edge 朗读连接被拒绝：请确认当前用的是 Edge 浏览器，或改用系统朗读',
          ),
        );
      }).toJS,
    );

    ws.addEventListener(
      'close',
      ((web.CloseEvent event) {
        complete(
          TtsException(
            'closed',
            'Edge 朗读连接中断（${event.code}），请重试或改用系统朗读',
          ),
        );
      }).toJS,
    );

    timer = Timer(totalTimeout, () {
      complete(const TtsException('timeout', 'Edge 朗读超时，请重试'));
    });

    return completer.future;
  }

  static String _jsTimestamp() {
    final utc = DateTime.now().toUtc();
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final day = utc.day.toString().padLeft(2, '0');
    final hh = utc.hour.toString().padLeft(2, '0');
    final mm = utc.minute.toString().padLeft(2, '0');
    final ss = utc.second.toString().padLeft(2, '0');
    return '${weekdays[utc.weekday - 1]} ${months[utc.month - 1]} $day '
        '${utc.year} $hh:$mm:$ss GMT+0000 (Coordinated Universal Time)';
  }

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _randomHex(int byteCount) {
    final buffer = StringBuffer();
    for (var i = 0; i < byteCount; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
