/// 非 Web 平台的空实现：原生端走 `addJavaScriptHandler`，不需要这条通道。
library;

/// 监听阅读器消息；非 Web 平台什么都不做。
void listenReaderMessages(void Function(List<dynamic> args) onMessage) {}

/// 解除监听；非 Web 平台空实现。
void stopReaderMessages() {}