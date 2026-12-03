import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:demo_flutter/sse_client.dart';

/// D2 验收测试：验证 SSE 解析能处理真实世界里的分块情况。
void main() {
  group('parseSseStream 核心解析', () {
    test('解析标准 SSE 帧（data + 空行分隔）', () async {
      final raw = utf8.encode(
        'event: message\n'
        'data: {"choices":[{"delta":{"content":"你"}}]}\n'
        '\n'
        'data: {"choices":[{"delta":{"content":"好"}}]}\n'
        '\n'
        'data: [DONE]\n'
        '\n',
      );

      final events = await parseSseStream(Stream.value(raw)).toList();

      expect(events.length, 3);
      expect(events[0].event, 'message');
      expect(extractDelta(events[0].data), '你');
      expect(extractDelta(events[1].data), '好');
      expect(extractDelta(events[2].data), isNull); // [DONE]
    });

    test('关键：一个 chunk 只有半行时能正确拼接', () async {
      // 模拟 HTTP 分块：一个 JSON 帧被切成 3 个 chunk
      final full = 'data: {"choices":[{"delta":{"content":"流式"}}]}\n\n';
      final bytes = utf8.encode(full);
      final controller = StreamController<List<int>>();

      // 模拟 HTTP 分块推送（分 3 块，故意切断 JSON 中间）
      Future.microtask(() {
        controller.add(bytes.sublist(0, 10));
        controller.add(bytes.sublist(10, 25));
        controller.add(bytes.sublist(25));
        controller.close();
      });

      final events = await parseSseStream(controller.stream).toList();

      expect(events.length, 1);
      expect(extractDelta(events[0].data), '流式');
    });

    test('处理 CRLF 换行与注释/心跳行', () async {
      final raw = utf8.encode(
        ': heartbeat\r\n'
        'data: 纯文本回复\r\n'
        '\r\n',
      );
      final events = await parseSseStream(Stream.value(raw)).toList();

      expect(events.length, 1);
      expect(extractDelta(events[0].data), '纯文本回复');
    });

    test('流结束时未以空行结尾也能补发', () async {
      final raw = utf8.encode('data: 最后一条没有空行\n');
      final events = await parseSseStream(Stream.value(raw)).toList();

      expect(events.length, 1);
      expect(events[0].data, '最后一条没有空行');
    });
  });


  group('TokenUsage 解析', () {
    test('extractUsage 读取 OpenAI usage 字段', () {
      final usage = extractUsage(
        '{"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":7,"total_tokens":19}}',
      );

      expect(usage, isNotNull);
      expect(usage!.promptTokens, 12);
      expect(usage.completionTokens, 7);
      expect(usage.totalTokens, 19);
      expect(usage.estimated, isFalse);
    });

    test('缺少 usage 时返回 null', () {
      expect(
        extractUsage('{"choices":[{"delta":{"content":"你好"}}]}'),
        isNull,
      );
    });

    test('deltasFromEvents 会把 usage 回调出去', () async {
      TokenUsage? captured;
      final events = [
        SseEvent(
          data: '{"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}',
        ),
        const SseEvent(data: '[DONE]'),
      ];

      final deltas = await deltasFromEvents(
        Stream<SseEvent>.fromIterable(events),
        onUsage: (usage) => captured = usage,
      ).toList();

      expect(deltas, isEmpty);
      expect(captured?.totalTokens, 5);
    });
  });

  group('extractDelta', () {
    test('OpenAI 兼容格式', () {
      final data = jsonEncode({
        'choices': [{'delta': {'content': 'Hello'}}],
      });
      expect(extractDelta(data), 'Hello');
    });

    test('[DONE] 返回 null', () {
      expect(extractDelta('[DONE]'), isNull);
    });

    test('非 JSON 当纯文本', () {
      expect(extractDelta('直接文本'), '直接文本');
    });
  });


  group('deltasFromEvents 结束与空闲判定', () {
    Stream<SseEvent> events(List<String> data) =>
        Stream<SseEvent>.fromIterable(data.map((d) => SseEvent(data: d)));

    test('收到 [DONE] 时正常结束并只输出内容 delta', () async {
      final deltas = await deltasFromEvents(events([
        '{"choices":[{"delta":{"content":"你"}}]}',
        '{"choices":[{"delta":{"content":"好"}}]}',
        '[DONE]',
      ])).toList();

      expect(deltas, ['你', '好']);
    });

    test('没有 [DONE] 就结束会抛 SseIncompleteException', () async {
      await expectLater(
        deltasFromEvents(events([
          '{"choices":[{"delta":{"content":"半截"}}]}',
        ])).toList(),
        throwsA(isA<SseIncompleteException>()),
      );
    });

    test('requireDoneSignal=false 时允许无 [DONE] 结束', () async {
      final deltas = await deltasFromEvents(
        events([
          '{"choices":[{"delta":{"content":"纯文本"}}]}',
        ]),
        requireDoneSignal: false,
      ).toList();

      expect(deltas, ['纯文本']);
    });

    test('空闲超时会抛 TimeoutException', () async {
      final controller = StreamController<SseEvent>();
      addTearDown(controller.close);

      await expectLater(
        deltasFromEvents(
          controller.stream,
          idleTimeout: const Duration(milliseconds: 10),
        ).toList(),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  group('LlmSseClient 结束帧', () {
    Future<HttpServer> serve(String body) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        request.response.write(body);
        await request.response.close();
      });
      return server;
    }

    test('收到 [DONE] 时正常返回 delta', () async {
      final server = await serve(
        'data: {"choices":[{"delta":{"content":"你"}}]}\n\n'
        'data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":1,"total_tokens":4}}\n\n'
        'data: [DONE]\n\n',
      );
      addTearDown(() => server.close(force: true));

      TokenUsage? captured;
      final client = LlmSseClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'test-key',
        model: 'test-model',
        idleTimeout: const Duration(seconds: 2),
        onUsage: (usage) => captured = usage,
      );

      final deltas = await client
          .streamChat([
            {'role': 'user', 'content': '测试'},
          ])
          .toList();

      expect(deltas.join(), '你');
      expect(captured?.totalTokens, 4);
    });

    test('没有 [DONE] 时抛 SseIncompleteException', () async {
      final server = await serve(
        'data: {"choices":[{"delta":{"content":"半截"}}]}\n\n',
      );
      addTearDown(() => server.close(force: true));

      final client = LlmSseClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'test-key',
        model: 'test-model',
        idleTimeout: const Duration(seconds: 2),
      );

      await expectLater(
        client
            .streamChat([
              {'role': 'user', 'content': '测试'},
            ])
            .toList(),
        throwsA(isA<SseIncompleteException>()),
      );
    });
  });

  group('MockSseClient', () {
    test('能产出逐字 delta', () async {
      final client = MockSseClient(chunkDelay: Duration.zero);
      final deltas = await client
          .streamChat([
            {'role': 'user', 'content': '测试'},
          ])
          .toList();

      expect(deltas.length, greaterThan(1));
      expect(deltas.join(), contains('Mock 流式回复'));
    });
  });
}
