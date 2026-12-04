import 'dart:io';

/// IO 平台（iOS/Android/macOS/桌面）的异常识别与构造。
///
/// 保留 dart:io 原生类型，现有单测里 `isA<HttpException>()` 等断言继续成立。

bool isNetworkError(Object error) => error is SocketException;

bool isHttpError(Object error) => error is HttpException;

String httpMessage(Object error) => (error as HttpException).message;

Object networkException(String message) => SocketException(message);

Object httpException(String message) => HttpException(message);
