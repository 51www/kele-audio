// Web / 移动端条件导出：浏览器直连微软（仅 Edge 浏览器），其它平台走 dart:io。
export 'tts_engine_edge_io.dart'
    if (dart.library.js_interop) 'tts_engine_edge_web.dart';