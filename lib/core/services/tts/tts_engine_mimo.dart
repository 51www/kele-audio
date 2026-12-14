// Web / 移动端条件导出：两端都是直连小米接口（浏览器 CORS 已放行），
// 差别只在音频落盘还是走 Blob。
export 'tts_engine_mimo_io.dart'
    if (dart.library.js_interop) 'tts_engine_mimo_web.dart';