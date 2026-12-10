/// 用户选中的本地文档读取入口。
///
/// 鸿蒙 4.2（APK 兼容层）/ Android：先走传统 File API + 缓冲流；
/// 路径被沙箱或权限挡住时，重新拉起系统文件选择器让用户主动授权，
/// 再用授权 URI 读出的数据流读取。Web 端只有内存字节，单独实现。
library;

export 'document_stream.dart';
export 'local_document_source_io.dart'
    if (dart.library.js_interop) 'local_document_source_web.dart';
