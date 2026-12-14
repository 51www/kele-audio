// 朗读直连诊断入口：Web 走浏览器实测，其它平台空实现。
export 'tts_probe_io.dart' if (dart.library.js_interop) 'tts_probe_web.dart';
