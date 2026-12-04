/// 平台自适应的网络异常层。
///
/// - IO 平台：导出 dart:io 的 HttpException / SocketException 识别；
/// - Web 平台：导出等价的自定义异常（Web 无法 import dart:io）。
///
/// 上层（retry_client / error_boundary）只用这里的函数，不直接碰 dart:io。
library;

export 'network_errors_io.dart' if (dart.library.js_interop) 'network_errors_web.dart';
