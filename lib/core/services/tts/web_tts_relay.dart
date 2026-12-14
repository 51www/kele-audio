import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'tts_engine.dart';

/// Web 端朗读合成客户端：把「文本 + 用户自己的凭据」POST 到同源 `/tts/<engine>`。
///
/// 凭据只出现在这一次请求头里：不进 URL、不进 localStorage 之外的任何存储，
/// 服务端只在本次请求内存中使用，不落盘、不写日志。每个用户的凭据各自存在
/// 自己浏览器的 localStorage，换一台电脑就是空的，互不影响。
class WebTtsRelay {
  WebTtsRelay({required this.engine, Dio? dio}) : _dio = dio ?? Dio();

  /// 中转路由名：`mimo` / `doubao`。
  final String engine;
  final Dio _dio;

  Future<Uint8List> synthesize({
    required String credential,
    required String text,
    required String voice,
    int rate = 0,
    int pitch = 0,
    CancelToken? cancelToken,
  }) async {
    final Response<List<int>> response;
    try {
      response = await _dio.post<List<int>>(
        '/tts/$engine',
        data: {'text': text, 'voice': voice, 'rate': rate, 'pitch': pitch},
        options: Options(
          responseType: ResponseType.bytes,
          contentType: Headers.jsonContentType,
          headers: {'x-kele-tts-cred': credential},
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 45),
        ),
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw const TtsException('cancelled', '已取消');
      }
      throw TtsException(
        'network',
        '连不上朗读服务：${e.message ?? e.type.name}',
      );
    }

    final status = response.statusCode ?? 0;
    final bytes = Uint8List.fromList(response.data ?? const <int>[]);
    if (status == 200 && bytes.length > 44) return bytes;
    throw TtsException(
      status == 401 ? 'auth' : 'server',
      _errorText(status, bytes),
    );
  }

  String _errorText(int status, Uint8List bytes) {
    if (bytes.isEmpty) return '朗读服务无响应（HTTP $status）';
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map && decoded['error'] != null) {
        final message = decoded['error'].toString().trim();
        if (message.isNotEmpty) return message;
      }
    } catch (_) {
      // 非 JSON 响应（网关错误页等），走下面的兜底文案。
    }
    return '朗读服务返回异常（HTTP $status）';
  }
}
