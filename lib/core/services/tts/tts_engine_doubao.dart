// Web / 移动端条件导出：浏览器走同源中转，其它平台走 dart:io 直连。
export 'tts_engine_doubao_io.dart'
    if (dart.library.js_interop) 'tts_engine_doubao_web.dart';
