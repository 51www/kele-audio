/// 阅读器 iframe 的指针开关（Web 专用），按平台条件导出。
///
/// Flutter Web 把 `flutter_inappwebview` 渲染成一个铺满正文区的 iframe，
/// 而 Flutter 画在平台视图之上的控件只有「画」没有「命中」：
/// 画布层是 `pointer-events: none`，点击会直接落进 iframe。
/// 于是阅读页的顶栏按钮、目录/排版/听书弹层全都点不到。
///
/// 这里在弹层打开期间把 iframe 设成 `pointer-events: none`，
/// 让指针事件回到 Flutter 自己手里；关闭弹层后恢复，正文照常可点可划词。
library;

export 'reader_pointer_gate_stub.dart'
    if (dart.library.js_interop) 'reader_pointer_gate_web.dart';
