import 'dart:convert';
import 'dart:io';

import 'sse_client.dart';

/// IO 平台（iOS/Android/macOS/桌面）的真实 SSE 客户端。
///
/// 用 dart:io HttpClient 手动处理，完全控制连接生命周期、
/// 连接超时与强制关闭，避免连接泄漏。
class LlmSseClient implements SseChatClient, ReasoningAwareClient {
  final String baseUrl;
  final String apiKey;
  final String model;

  /// 建立连接 / 等待响应头的上限。
  final Duration connectionTimeout;

  /// 连续多久没有收到任何 SSE 事件就判定为空闲超时。
  final Duration idleTimeout;

  /// 流结束时是否必须见过 `[DONE]`。
  final bool requireDoneSignal;

  /// 是否请求 OpenAI 兼容接口的 usage 统计。
  final bool includeUsage;

  /// 收到 usage 时的回调（真实 API 返回精确 token 数）。
  final void Function(TokenUsage usage)? onUsage;

  /// 推理模型的思考片段单独上报（不进正文流）。
  @override
  void Function(String reasoning)? onReasoning;

  HttpClient? _client;

  LlmSseClient({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.connectionTimeout = const Duration(seconds: 10),
    this.idleTimeout = const Duration(seconds: 15),
    this.requireDoneSignal = true,
    this.includeUsage = true,
    this.onUsage,
  });

  /// 建立 SSE 连接，返回文本 delta 流。
  /// [messages] 形如 [{'role':'user','content':'你好'}]
  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    _client?.close(force: true);
    final client = HttpClient()..connectionTimeout = connectionTimeout;
    _client = client;

    try {
      final uri = Uri.parse('$baseUrl/chat/completions');
      final request = await client.postUrl(uri);
      request.headers
        ..set('Authorization', 'Bearer $apiKey')
        ..set('Content-Type', 'application/json')
        ..set('Accept', 'text/event-stream');

      final body = <String, dynamic>{
        'model': model,
        'messages': messages,
        'stream': true,
        if (includeUsage) 'stream_options': {'include_usage': true},
      };
      request.add(utf8.encode(jsonEncode(body)));

      // 响应头也可能一直不返回，这里单独加超时，避免卡在 await。
      final response = await request.close().timeout(connectionTimeout);
      if (response.statusCode != 200) {
        final body = await response.transform(utf8.decoder).join();
        throw HttpException('SSE 请求失败 ${response.statusCode}: $body');
      }

      // P0-5：交给 deltasFromEvents 统一处理空闲超时与 [DONE] 校验。
      yield* deltasFromEvents(
        parseSseTextStream(response.transform(utf8.decoder)),
        idleTimeout: idleTimeout,
        requireDoneSignal: requireDoneSignal,
        onUsage: onUsage,
        onReasoning: onReasoning,
      );
    } finally {
      // 正常结束、异常、用户取消都走这里，避免连接泄漏。
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }

  void close() {
    _client?.close(force: true);
    _client = null;
  }
}
