/// Web 平台的异常识别与构造。
///
/// Web 不能 import dart:io，用等价的自定义异常承载相同语义：
/// - message 保持与 IO 版一致的字符串格式（如 'SSE 请求失败 429: ...'），
///   这样 FailureClassifier / defaultShouldRetry 的状态码解析逻辑无需改动。
library;

class SseHttpException implements Exception {
  final String message;
  const SseHttpException(this.message);
  @override
  String toString() => 'HttpException: $message';
}

class SseNetworkException implements Exception {
  final String message;
  const SseNetworkException(this.message);
  @override
  String toString() => 'SocketException: $message';
}

bool isNetworkError(Object error) => error is SseNetworkException;

bool isHttpError(Object error) => error is SseHttpException;

String httpMessage(Object error) => (error as SseHttpException).message;

Object networkException(String message) => SseNetworkException(message);

Object httpException(String message) => SseHttpException(message);
