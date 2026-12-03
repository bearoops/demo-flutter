import 'dart:async';
import 'dart:convert';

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
