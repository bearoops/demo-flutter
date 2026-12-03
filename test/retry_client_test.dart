import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:demo_flutter/retry_client.dart';
import 'package:demo_flutter/sse_client.dart';

void main() {
  group('RetryConfig 退避计算', () {
    test('指数退避 500 → 1000 → 2000', () {
      const config = RetryConfig(
        initialDelay: Duration(milliseconds: 500),
        backoffFactor: 2.0,
        maxDelay: Duration(seconds: 10),
      );
      expect(config.delayFor(1), const Duration(milliseconds: 500));
      expect(config.delayFor(2), const Duration(milliseconds: 1000));
      expect(config.delayFor(3), const Duration(milliseconds: 2000));
    });

    test('退避有上限', () {
      const config = RetryConfig(
        initialDelay: Duration(milliseconds: 500),
        backoffFactor: 10.0,
        maxDelay: Duration(milliseconds: 1200),
      );
      expect(config.delayFor(2), const Duration(milliseconds: 1200));
      expect(config.delayFor(5), const Duration(milliseconds: 1200));
    });
  });

  group('RetryingSseClient 断流重试', () {
    test('断网一次后自动重试，已收内容不丢失', () async {
      final events = <RetryEvent>[];
      final client = RetryingSseClient(
        inner: FlakyMockSseClient(
          failAtIndex: 2,
          failCount: 1,
          chunkDelay: Duration.zero,
        ),
        config: const RetryConfig(
          maxRetries: 3,
          initialDelay: Duration(milliseconds: 1),
        ),
        onRetry: events.add,
      );

      final deltas = await client
          .streamChat([
            {'role': 'user', 'content': '测试'},
          ])
          .toList();

      // 关键验收：有内容产出，且触发了 1 次重试
      expect(deltas, isNotEmpty);
      expect(events.length, 1);
      expect(events.first.receivedChars, greaterThan(0));
      expect(events.first.attempt, 1);
    });

    test('重试耗尽时抛 RetryExhaustedException 并携带已收内容', () async {
      // 一个总是失败的内层客户端
      final alwaysFail = _AlwaysFailClient();
      final client = RetryingSseClient(
        inner: alwaysFail,
        config: const RetryConfig(
          maxRetries: 2,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      expect(
        () async => await client
            .streamChat([
              {'role': 'user', 'content': '测试'},
            ])
            .toList(),
        throwsA(isA<RetryExhaustedException>().having(
          (e) => e.partialContent,
          'partialContent',
          contains('半截内容'),
        )),
      );
    });

    test('重试时会把已收内容作为 assistant 消息续传', () async {
      final recorder = _RecordingClient(failOnce: true);
      final client = RetryingSseClient(
        inner: recorder,
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await client
          .streamChat([
            {'role': 'user', 'content': '问题'},
          ])
          .toList();

      // 第二次请求应包含上次收到的半截内容和续传指令
      expect(recorder.messagesPerCall.length, 2);
      final secondCall = recorder.messagesPerCall[1];
      expect(
        secondCall.any((m) => m['role'] == 'assistant' && m['content']!.contains('半截')),
        isTrue,
        reason: '重试应把已收内容作为 assistant 消息回传',
      );
      expect(
        secondCall.any((m) => m['content'] == RetryingSseClient.resumePrompt),
        isTrue,
        reason: '重试应包含续传指令',
      );
    });
  });
}

/// 总是失败，但先 yield 一点内容 —— 模拟「发了一半断线」。
class _AlwaysFailClient implements SseChatClient {
  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    yield '已收到的半截内容';
    throw SocketException('模拟断网');
  }
}

/// 记录每次收到的 messages，第一次失败后第二次成功。
class _RecordingClient implements SseChatClient {
  final bool failOnce;
  final List<List<Map<String, String>>> messagesPerCall = [];
  int _callCount = 0;

  _RecordingClient({this.failOnce = false});

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    messagesPerCall.add(List<Map<String, String>>.from(messages));
    final call = _callCount++;
    if (failOnce && call == 0) {
      yield '半截内容';
      throw SocketException('模拟断网');
    }
    yield '续传内容';
  }
}
