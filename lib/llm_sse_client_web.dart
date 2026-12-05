import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'network_errors.dart';
import 'sse_client.dart';

/// Web 平台的真实 SSE 客户端。
///
/// 浏览器没有 dart:io HttpClient，用 package:http 的 `Client.send()`：
/// - [http.StreamedRequest] 设置 method/url/headers 并写 JSON body；
/// - [http.StreamedResponse.stream] 是分块的字节流，交给公共的
///   [parseSseTextStream] / [deltasFromEvents] 处理，与 IO 端解析逻辑完全一致。
///
/// 注意：浏览器直连大模型需要服务端允许 CORS（部分厂商默认不允许），
/// 这是浏览器安全模型限制，不是客户端代码问题。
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

  final http.Client _httpClient;

  LlmSseClient({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.connectionTimeout = const Duration(seconds: 10),
    this.idleTimeout = const Duration(seconds: 15),
    this.requireDoneSignal = true,
    this.includeUsage = true,
    this.onUsage,
    http.Client? client,
  }) : _httpClient = client ?? http.Client();

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    final uri = Uri.parse('$baseUrl/chat/completions');
    final request = http.StreamedRequest('POST', uri)
      ..headers.addAll({
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
      });

    final body = <String, dynamic>{
      'model': model,
      'messages': messages,
      'stream': true,
      if (includeUsage) 'stream_options': {'include_usage': true},
    };

    try {
      // 异步写 body：send() 返回的 Future 在响应头到达时完成。
      unawaited(() async {
        try {
          request.sink.add(utf8.encode(jsonEncode(body)));
          await request.sink.close();
        } catch (_) {
          // 连接被取消时 sink 可能已关闭，忽略即可。
        }
      }());

      final response = await _httpClient.send(request).timeout(connectionTimeout);
      if (response.statusCode != 200) {
        final body = await http.Response.fromStream(response).then((r) => r.body);
        throw httpException('SSE 请求失败 ${response.statusCode}: $body');
      }

      // 与 IO 端共用同一套 SSE 解析 / [DONE] 校验 / 空闲超时逻辑。
      yield* deltasFromEvents(
        parseSseTextStream(utf8.decoder.bind(response.stream)),
        idleTimeout: idleTimeout,
        requireDoneSignal: requireDoneSignal,
        onUsage: onUsage,
        onReasoning: onReasoning,
      );
    } finally {
      // send 失败或流被取消时，确保 request 关闭，释放底层连接。
      try {
        request.sink.close();
      } catch (_) {}
    }
  }

  void close() {
    _httpClient.close();
  }
}
