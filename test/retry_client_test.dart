import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:demo_flutter/retry_client.dart';
import 'package:demo_flutter/sse_client.dart';

/// 可控随机源：nextDouble 固定返回给定值，便于断言抖动边界。
/// Random 是抽象类（工厂构造），这里 implements 并提供最小实现。
class FixedRandom implements Random {
  final double value;
  FixedRandom(this.value);
  @override
  double nextDouble() => value;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}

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

  group('RetryConfig jitter 抖动', () {
    const config = RetryConfig(
      initialDelay: Duration(milliseconds: 500),
      backoffFactor: 2.0,
      maxDelay: Duration(seconds: 10),
      jitterFactor: 0.2,
    );

    test('jitterFactor=0 时退避精确无抖动', () {
      const noJitter = RetryConfig(
        initialDelay: Duration(milliseconds: 500),
        jitterFactor: 0,
      );
      expect(
        noJitter.delayForWithJitter(1, FixedRandom(1.0)),
        const Duration(milliseconds: 500),
      );
    });

    test('抖动下界：随机值 0 → 基础值 ×(1-20%)', () {
      // 第 2 次基础 1000ms，下限 800ms
      expect(
        config.delayForWithJitter(2, FixedRandom(0.0)),
        const Duration(milliseconds: 800),
      );
    });

    test('抖动上界：随机值接近 1 → 基础值 ×(1+20%)', () {
      // 第 2 次基础 1000ms，上限约 1200ms（nextDouble<1，故略小于）
      final upper = config.delayForWithJitter(2, FixedRandom(0.999999));
      expect(upper.inMilliseconds, greaterThanOrEqualTo(1199));
      expect(upper.inMilliseconds, lessThanOrEqualTo(1200));
    });

    test('抖动后不超过 maxDelay 上限', () {
      // 第 3 次基础 2000ms，加 20% 是 2400ms，但 maxDelay=... 另设
      const capped = RetryConfig(
        initialDelay: Duration(milliseconds: 500),
        backoffFactor: 2.0,
        maxDelay: Duration(milliseconds: 1000),
        jitterFactor: 0.5,
      );
      final d = capped.delayForWithJitter(3, FixedRandom(0.999999));
      expect(d.inMilliseconds, lessThanOrEqualTo(1000));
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

      final deltas = await client.streamChat([
        {'role': 'user', 'content': '测试'},
      ]).toList();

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
        () async => await client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(
          isA<RetryExhaustedException>().having(
            (e) => e.partialContent,
            'partialContent',
            contains('半截内容'),
          ),
        ),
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

      await client.streamChat([
        {'role': 'user', 'content': '问题'},
      ]).toList();

      // 第二次请求应包含上次收到的半截内容和续传指令
      expect(recorder.messagesPerCall.length, 2);
      final secondCall = recorder.messagesPerCall[1];
      expect(
        secondCall.any(
          (m) => m['role'] == 'assistant' && m['content']!.contains('半截'),
        ),
        isTrue,
        reason: '重试应把已收内容作为 assistant 消息回传',
      );
      expect(
        secondCall.any(
          (m) => m['content'] == RetryingSseClient.defaultResumePrompt,
        ),
        isTrue,
        reason: '重试应包含续传指令',
      );
    });
  });

  group('RetryingSseClient 错误分类', () {
    test('401 认证失败不自动重试，只请求一次', () async {
      final inner = _CountingFailClient(
        () => HttpException('SSE 请求失败 401: Invalid API Key'),
      );
      final retries = <RetryEvent>[];
      final client = RetryingSseClient(
        inner: inner,
        config: const RetryConfig(
          maxRetries: 3,
          initialDelay: Duration(milliseconds: 1),
        ),
        onRetry: retries.add,
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(isA<HttpException>()),
      );

      expect(inner.calls, 1, reason: '401 不应触发自动重试');
      expect(retries, isEmpty);
    });

    test('400 内容审核不自动重试', () async {
      final inner = _CountingFailClient(
        () => HttpException('SSE 请求失败 400: content policy violation'),
      );
      final client = RetryingSseClient(
        inner: inner,
        config: const RetryConfig(
          maxRetries: 3,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(isA<HttpException>()),
      );

      expect(inner.calls, 1, reason: '内容审核错误重试同样会被拦截');
    });

    test('429 限流会按 maxRetries 重试', () async {
      final inner = _CountingFailClient(
        () => HttpException('SSE 请求失败 429: Too Many Requests'),
      );
      final retries = <RetryEvent>[];
      final client = RetryingSseClient(
        inner: inner,
        config: const RetryConfig(
          maxRetries: 2,
          initialDelay: Duration(milliseconds: 1),
        ),
        onRetry: retries.add,
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(isA<RetryExhaustedException>()),
      );

      expect(inner.calls, 3, reason: '首次 + 2 次重试');
      expect(retries, hasLength(2));
    });

    test('503 服务端错误会重试', () async {
      final inner = _CountingFailClient(
        () => HttpException('SSE 请求失败 503: Service Unavailable'),
      );
      final client = RetryingSseClient(
        inner: inner,
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(isA<RetryExhaustedException>()),
      );

      expect(inner.calls, 2, reason: '首次 + 1 次重试');
    });

    test('StateError（代码/数据问题）不自动重试', () async {
      final inner = _CountingFailClient(() => StateError('模拟未知错误'));
      final client = RetryingSseClient(
        inner: inner,
        config: const RetryConfig(
          maxRetries: 3,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '测试'},
        ]).toList(),
        throwsA(isA<StateError>()),
      );

      expect(inner.calls, 1);
    });
  });
}

/// 每次调用都先 yield 半截内容再抛指定错误，用于统计调用次数。
class _CountingFailClient implements SseChatClient {
  final Object Function() errorFactory;
  int calls = 0;

  _CountingFailClient(this.errorFactory);

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    calls++;
    yield '半截内容';
    throw errorFactory();
  }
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
