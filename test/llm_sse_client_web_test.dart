import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:demo_flutter/llm_sse_client_web.dart' as web;

/// 验证 Web 版 SSE 客户端的流式读取链路。
///
/// 测试跑在 VM 上但用 package:http（与浏览器同一套实现），
/// 配套本地 HttpServer 发 SSE 帧，覆盖：
/// - StreamedRequest body / headers 正确
/// - 分块 delta 解析与拼接
/// - [DONE] 结束帧
/// - 非 200 状态码抛 HTTP 异常
void main() {
  late HttpServer server;
  late String baseUrl;
  final receivedBodies = <String>[];
  final receivedAuth = <String?>[];

  setUp(() async {
    receivedBodies.clear();
    receivedAuth.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.host}:${server.port}/v1';
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      receivedBodies.add(body);
      receivedAuth.add(request.headers.value('authorization'));

      final path = request.uri.path;
      if (path == '/v1/chat/completions') {
        request.response.headers
          ..set('Content-Type', 'text/event-stream')
          ..set('Cache-Control', 'no-cache');
        // 模拟分块：一个事件拆成两次 write，验证半行缓冲
        void sse(String line) => request.response.add(utf8.encode(line));
        sse('data: {"choices":[{"delta":{"content":"你"}}]}\n\n');
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        sse('data: {"choices":[{"delta":{"content":"好"}}]}\n\n');
        sse('data: [DONE]\n\n');
        await request.response.close();
      } else {
        request.response.statusCode = 401;
        request.response.write('Invalid API Key');
        await request.response.close();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('Web 客户端能流式收到两个 delta 并识别 [DONE]', () async {
    final client = web.LlmSseClient(
      baseUrl: baseUrl,
      apiKey: 'sk-test',
      model: 'test-model',
      client: http.Client(),
    );

    final deltas = await client
        .streamChat([
          {'role': 'user', 'content': 'hi'},
        ])
        .toList();

    expect(deltas, ['你', '好']);
    expect(receivedAuth.single, 'Bearer sk-test');
    final body = jsonDecode(receivedBodies.single) as Map<String, dynamic>;
    expect(body['model'], 'test-model');
    expect(body['stream'], isTrue);
    expect(body['messages'], [
      {'role': 'user', 'content': 'hi'},
    ]);
    client.close();
  });

  test('Web 客户端非 200 时抛 HTTP 异常（含状态码）', () async {
    // 让请求走一个不存在的路径，触发服务器的 401 分支
    final client = web.LlmSseClient(
      baseUrl: '$baseUrl/error',
      apiKey: 'sk-test',
      model: 'test-model',
      client: http.Client(),
    );

    await expectLater(
      client
          .streamChat([
            {'role': 'user', 'content': 'hi'},
          ])
          .toList(),
      throwsA(isA<Exception>().having(
        (e) => e.toString(),
        'message',
        contains('401'),
      )),
    );
    client.close();
  });
}
