/// 非 Web 平台的空实现：原生 WebView 是真正的平台视图，
/// Flutter 控件本来就在它上面且能正常接收点击。
library;

/// 打开/关闭阅读器 iframe 的指针穿透；原生端不需要，空实现。
void setReaderPointerPassthrough(bool passthrough) {}
