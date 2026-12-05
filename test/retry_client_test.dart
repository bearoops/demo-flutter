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

    test('重试不会重复上报已经结束的思考内容', () async {
      final thoughts = <String>[];
      final client = RetryingSseClient(
        inner: _ReasoningFlakyClient(),
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
        onReasoning: thoughts.add,
      );

      final deltas = await client.streamChat([
        {'role': 'user', 'content': '测试'},
      ]).toList();

      expect(thoughts, ['思考片段'], reason: '正文开始后重试不应再次上报思考');
      expect(deltas.join(), contains('续传成功'));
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
      final recorder = _RecordingClient(failTimes: 1);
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

    test('多次重试不累积续传上下文（H2）', () async {
      // 每轮 yield 新的一段再失败：partial 逐轮变长，正是旧实现里
      // 「用当前 partial 去 removeWhere 匹配不到旧 partial」的触发条件。
      final recorder = _RecordingClient(failTimes: 3, chunks: ['甲', '乙', '丙']);
      final client = RetryingSseClient(
        inner: recorder,
        config: const RetryConfig(
          maxRetries: 2,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await expectLater(
        client.streamChat([
          {'role': 'system', 'content': 'sys'},
          {'role': 'user', 'content': '问题'},
        ]).toList(),
        throwsA(isA<RetryExhaustedException>()),
      );

      expect(recorder.messagesPerCall.length, 3, reason: '首次 + 2 次重试');
      // 第 1 次没有续传上下文；第 2/3 次**各自恰好一组**，不会叠加
      for (var i = 0; i < 3; i++) {
        final messages = recorder.messagesPerCall[i];
        final assistantCount =
            messages.where((m) => m['role'] == 'assistant').length;
        final resumeCount = messages
            .where((m) => m['content'] == RetryingSseClient.defaultResumePrompt)
            .length;
        final expected = i == 0 ? 0 : 1;
        expect(assistantCount, expected, reason: '第 ${i + 1} 次请求的 partial 数量');
        expect(resumeCount, expected, reason: '第 ${i + 1} 次请求的续传指令数量');
      }

      // 每次重试带的都是「当时」的完整累积内容，没有更早的残片
      expect(
        recorder.messagesPerCall[1]
            .firstWhere((m) => m['role'] == 'assistant')['content'],
        '甲',
      );
      expect(
        recorder.messagesPerCall[2]
            .firstWhere((m) => m['role'] == 'assistant')['content'],
        '甲乙',
      );
    });

    test('initialPartial 让首次请求就带上续传上下文，重试仍只有一组', () async {
      // 手动重试 / 冷启动续传：调用方已有半截内容，直接作为种子传入；
      // 续传指令也由调用方放在末尾（输入框里的「请从中断处继续」），
      // 重试层只负责把 partial 插到它前面。
      final recorder = _RecordingClient(failTimes: 1, chunks: ['继续']);
      final client = RetryingSseClient(
        inner: recorder,
        initialPartial: '半截',
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await client.streamChat([
        {'role': 'system', 'content': 'sys'},
        {'role': 'user', 'content': '问题'},
        {'role': 'user', 'content': '请从中断处继续'},
      ]).toList();

      // 首次请求：partial = 种子，插在续传指令之前，不额外追加指令
      final first = recorder.messagesPerCall[0];
      expect(first.map((m) => m['role']), ['system', 'user', 'assistant', 'user']);
      expect(first[2]['content'], '半截');
      expect(first.last['content'], '请从中断处继续');
      expect(
        first.where((m) => m['content'] == RetryingSseClient.defaultResumePrompt),
        isEmpty,
        reason: '调用方已有续传指令，重试层不应再追加一条',
      );

      // 重试请求：partial 换成「种子 + 本次新收到的内容」，仍只有一组
      final second = recorder.messagesPerCall[1];
      expect(second.map((m) => m['role']), ['system', 'user', 'assistant', 'user']);
      expect(second[2]['content'], '半截继续');
      expect(second.last['content'], '请从中断处继续');
      // 原始历史（user 问题）只出现一次，没有被续传上下文挤掉或复制
      expect(second.where((m) => m['content'] == '问题').length, 1);
    });

    test('冷启动续传：历史里同一段半截回复不会重复出现', () async {
      // 冷启动时中断的回复已带 [生成中断] 前缀落盘，buildChatMessages 剥掉
      // 前缀后历史末尾就是这半截内容；种子必须替换它而不是再插一份。
      final recorder = _RecordingClient(failTimes: 1, chunks: ['继续']);
      final client = RetryingSseClient(
        inner: recorder,
        initialPartial: '半截',
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await client.streamChat([
        {'role': 'user', 'content': '问题'},
        {'role': 'assistant', 'content': '半截'},
        {'role': 'user', 'content': '请从中断处继续'},
      ]).toList();

      final first = recorder.messagesPerCall[0];
      expect(first.map((m) => m['role']), ['user', 'assistant', 'user']);
      expect(first[1]['content'], '半截');
      expect(first.where((m) => m['role'] == 'assistant').length, 1);
    });

    test('重试耗尽时 partialContent 包含 initialPartial 种子', () async {
      final recorder = _RecordingClient(failTimes: 2, chunks: ['续', '写']);
      final client = RetryingSseClient(
        inner: recorder,
        initialPartial: '半截',
        config: const RetryConfig(
          maxRetries: 1,
          initialDelay: Duration(milliseconds: 1),
        ),
      );

      await expectLater(
        client.streamChat([
          {'role': 'user', 'content': '问题'},
        ]).toList(),
        throwsA(
          isA<RetryExhaustedException>().having(
            (e) => e.partialContent,
            'partialContent',
            '半截续写',
          ),
        ),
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

/// 每次调用都上报思考，第一次断线 —— 验证重试层不会重复转发思考。
class _ReasoningFlakyClient implements SseChatClient, ReasoningAwareClient {
  int _calls = 0;

  @override
  void Function(String reasoning)? onReasoning;

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    onReasoning?.call('思考片段');
    yield '半截正文';
    if (_calls++ == 0) throw SocketException('模拟断网');
    yield '续传成功';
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

/// 记录每次收到的 messages；前 [failTimes] 次先 yield 半截内容再抛错。
class _RecordingClient implements SseChatClient {
  final int failTimes;

  /// 每次失败前 yield 的片段（按调用序号取，越界则复用最后一个）。
  final List<String> chunks;
  final List<List<Map<String, String>>> messagesPerCall = [];
  int _callCount = 0;

  _RecordingClient({this.failTimes = 0, this.chunks = const ['半截内容']});

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    messagesPerCall.add(List<Map<String, String>>.from(messages));
    final call = _callCount++;
    if (call < failTimes) {
      yield chunks[call < chunks.length ? call : chunks.length - 1];
      throw SocketException('模拟断网（第 ${call + 1} 次连接）');
    }
    yield '续传内容';
  }
}
