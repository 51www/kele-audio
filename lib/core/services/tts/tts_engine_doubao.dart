// Web / 移动端条件导出：浏览器做不到直连（Cookie 头不可设、CORS 拦死），
// 豆包朗读只在桌面/移动端提供，Web 端为占位实现。
export 'tts_engine_doubao_io.dart'
    if (dart.library.js_interop) 'tts_engine_doubao_stub.dart';