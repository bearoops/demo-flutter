import 'dart:async';
import 'dart:math';

import 'network_errors.dart';
import 'sse_client.dart';

/// 一次重试事件的详情（供 UI 显示）。
class RetryEvent {
  final int attempt; // 第几次重试（从 1 开始）
  final Duration delay; // 本次退避等待时长
  final Object error; // 触发重试的错误
  final int receivedChars; // 断线时已收到的字符数

  const RetryEvent({
    required this.attempt,
    required this.delay,
    required this.error,
    required this.receivedChars,
  });

  @override
  String toString() =>
      '第 $attempt 次重试（等待 ${delay.inMilliseconds}ms，'
      '已收 $receivedChars 字符）: $error';
}

/// 判断一个错误是否值得自动重试。
///
/// 与 `FailureClassifier` 的分类口径保持一致：
/// - 网络 / 超时 / 429 / 5xx：可重试
/// - 401 / 403 / 400 / 内容审核：重试没有意义，直接抛给 UI
/// - StateError / FormatException / ArgumentError：代码或数据问题，重试也不会好
/// - 其他未知异常：保守重试
bool defaultShouldRetry(Object error) {
  if (isNetworkError(error) || error is TimeoutException) return true;

  if (isHttpError(error)) {
    final message = httpMessage(error);
    if (message.contains('429')) return true;
    if (RegExp(r'5\d\d').hasMatch(message)) return true;
    // 401/403 认证失败、400/内容审核都属于「原样重试无意义」。
    return false;
  }

  if (error is StateError ||
      error is FormatException ||
      error is ArgumentError) {
    return false;
  }

  return true;
}

/// 重试策略配置。
class RetryConfig {
  final int maxRetries; // 最大重试次数（不含首次）
  final Duration initialDelay; // 首次退避时长
  final double backoffFactor; // 指数因子（1.0 = 固定间隔）
  final Duration maxDelay; // 退避上限

  /// 抖动比例：在指数退避基础上加 ±[jitterFactor] 的随机偏移，
  /// 避免多个客户端被限流后按完全相同的节奏同时重试（惊群）。
  /// 默认 0.2（±20%）；设为 0 可关闭抖动。
  final double jitterFactor;

  const RetryConfig({
    this.maxRetries = 3,
    this.initialDelay = const Duration(milliseconds: 500),
    this.backoffFactor = 2.0,
    this.maxDelay = const Duration(seconds: 4),
    this.jitterFactor = 0.2,
  });

  /// 计算第 [attempt] 次重试的**基础**退避时长（指数退避 + 上限，无抖动）。
  /// 保留精确值便于测试与展示基准；实际等待用 [delayForWithJitter]。
  Duration delayFor(int attempt) {
    final ms = initialDelay.inMilliseconds * _pow(backoffFactor, attempt - 1);
    final capped = ms > maxDelay.inMilliseconds ? maxDelay.inMilliseconds : ms;
    return Duration(milliseconds: capped.round());
  }

  /// 带抖动的退避时长：基础值 × (1 + U(-jitterFactor, +jitterFactor))，
  /// 结果再夹到 [0, maxDelay] 内。
  ///
  /// [random] 可注入以便测试（默认新建 `Random()`）。
  Duration delayForWithJitter(int attempt, [Random? random]) {
    final baseMs = delayFor(attempt).inMilliseconds;
    if (jitterFactor <= 0 || baseMs == 0) {
      return Duration(milliseconds: baseMs);
    }
    final rnd = random ?? Random();
    // nextDouble() ∈ [0,1) → offset ∈ [-jitter, +jitter)
    final offset = (rnd.nextDouble() * 2 - 1) * jitterFactor;
    final jittered = (baseMs * (1 + offset)).round();
    // 抖动后不允许超过上限，也不低于 0
    final capped = jittered.clamp(0, maxDelay.inMilliseconds);
    return Duration(milliseconds: capped);
  }

  double _pow(double base, int exponent) {
    var result = 1.0;
    for (var i = 0; i < exponent; i++) {
      result *= base;
    }
    return result;
  }
}

/// 带自动重试的 SSE 客户端（装饰器）。
///
/// 核心设计（D6 的技术要点）：
/// 1. LLM 流式接口无法做到字节级断点续传 —— 重试时把**已收到的内容作为
///    assistant 消息回传**，让模型从断点继续生成，而不是从头再来。
/// 2. 指数退避，避免服务端限流时雪上加霜。
/// 3. 重试期间已 yield 的 delta 不撤回 —— 用户看到的内容永不丢失。
/// 4. 通过 [onRetry] 回调把重试状态暴露给 UI（面试可演示）。
class RetryingSseClient implements SseChatClient, ReasoningAwareClient {
  final SseChatClient inner;
  final RetryConfig config;
  final void Function(RetryEvent)? onRetry;

  /// 推理内容转发给 UI（只在正文出现前转发，重试不会重复上报思考）。
  @override
  void Function(String reasoning)? onReasoning;
  bool _reasoningDone = false;

  /// 可注入的重试判定，默认用 [defaultShouldRetry]。
  /// 测试或特殊业务可以覆盖（例如只对网络错误重试）。
  final bool Function(Object error) shouldRetry;

  /// 续传指令（可本地化）。
  final String resumePrompt;

  /// 本轮请求开始前**已经生成好的半截内容**（手动重试 / 冷启动续传时传入）。
  ///
  /// 有了它，续传上下文的构造只有这里一处：首次请求就会带上
  /// `assistant: partial` + 续传指令，后续自动重试只是把 partial 换成更长
  /// 的累积内容，不会出现「调用方插一份、重试层再插一份」的重复。
  final String initialPartial;

  RetryingSseClient({
    required this.inner,
    this.config = const RetryConfig(),
    this.onRetry,
    this.shouldRetry = defaultShouldRetry,
    this.resumePrompt = defaultResumePrompt,
    this.initialPartial = '',
    this.onReasoning,
  }) {
    // 重试层只装饰正文流；思考片段由底层客户端回调上来再转发。
    if (inner is ReasoningAwareClient) {
      (inner as ReasoningAwareClient).onReasoning = _forwardReasoning;
    }
  }

  void _forwardReasoning(String reasoning) {
    if (_reasoningDone) return;
    onReasoning?.call(reasoning);
  }

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    // 新一轮请求重新允许思考上报；一旦正文开始，后续重试不再重复上报。
    _reasoningDone = false;

    // 原始请求快照（拷贝一份，不受调用方后续修改影响）。
    // 每轮重试都从它重建请求体，绝不就地累加续传上下文 —— 否则第 2 次
    // 重试会同时带着旧 partial、旧续传指令和新 partial（H2）。
    final baseMessages = [
      for (final message in messages) Map<String, String>.from(message),
    ];
    final received = StringBuffer(initialPartial);
    var attempt = 0;

    while (true) {
      // 每轮新建列表：第 N 次重试与第 1 次的差别只有 partial 更长。
      final requestMessages = received.isEmpty
          ? baseMessages
          : _withResumeContext(baseMessages, received.toString());

      try {
        await for (final delta in inner.streamChat(requestMessages)) {
          // 正文开始 = 思考阶段结束；后续重试即使再次产出 reasoning 也丢弃。
          _reasoningDone = true;
          received.write(delta);
          yield delta; // 实时推送，已收内容不缓存到最后
        }
        return; // 成功完成
      } catch (e) {
        // 用户主动取消（StreamSubscription.cancel）不应重试
        if (e is StateError && e.message.contains('cancel')) rethrow;

        // P0-4：先判断该不该重试。401/400/审核类直接抛出，
        // 由 FailureClassifier 渲染成「不可重试」的错误卡片。
        if (!shouldRetry(e)) rethrow;

        if (attempt >= config.maxRetries) {
          // 重试耗尽：把已收内容一并返回，让 UI 至少保留半截回复
          throw RetryExhaustedException(
            received.toString(),
            lastError: e,
            attempts: attempt,
          );
        }

        attempt++;
        final delay = config.delayForWithJitter(attempt);
        onRetry?.call(
          RetryEvent(
            attempt: attempt,
            delay: delay,
            error: e,
            receivedChars: received.length,
          ),
        );

        await Future<void>.delayed(delay);
        // 无需在此追加续传上下文：下一轮开头会用最新的 received 重建。
      }
    }
  }

  /// 用「原始请求 + 当前已收内容」拼出本轮请求。
  ///
  /// 纯函数：不改入参，所以重试多少次都只会有**一组** partial + 续传指令。
  ///
  /// 两种入口的形状不同（都只插一次，绝不叠加）：
  /// - 手动 / 冷启动续传（[initialPartial] 非空）：调用方已在末尾放了一条
  ///   续传指令，把 partial 插到它**前面**即可，不再追加第二条指令；
  /// - 纯自动重试：末尾是用户的原始问题，追加 `partial` + 续传指令，
  ///   让模型明确「接着写、别重复」。
  List<Map<String, String>> _withResumeContext(
    List<Map<String, String>> base,
    String partial,
  ) {
    final result = [
      for (final message in base) Map<String, String>.from(message),
    ];

    if (initialPartial.isNotEmpty &&
        result.isNotEmpty &&
        result.last['role'] == 'user') {
      final last = result.removeLast();
      // 冷启动续传时这半截回复已经随会话落过盘（带 `[生成中断]` 前缀，
      // buildChatMessages 会剥掉），按精确值去掉，避免 partial 出现两份。
      while (result.isNotEmpty &&
          result.last['role'] == 'assistant' &&
          result.last['content'] == partial) {
        result.removeLast();
      }
      result.add({'role': 'assistant', 'content': partial});
      result.add(last);
      return result;
    }

    // 不引入自定义字段 —— 续传标记就是普通 user 消息文本，
    // 这样真实 API（只认 role/content）和 Mock 都能正确处理。
    result.add({'role': 'assistant', 'content': partial});
    result.add({'role': 'user', 'content': resumePrompt});
    return result;
  }

  /// 续传指令（公开常量，Mock 用它识别续传场景）。
  static const String defaultResumePrompt = '（上一条回复因网络中断，请从中断处继续，不要重复已生成的内容。）';
}

/// 重试耗尽异常：携带已收内容，便于 UI 保留半截回复。
class RetryExhaustedException implements Exception {
  final String partialContent;
  final Object lastError;
  final int attempts;

  const RetryExhaustedException(
    this.partialContent, {
    required this.lastError,
    required this.attempts,
  });

  @override
  String toString() => '重试 $attempts 次后仍失败: $lastError';
}

/// 可模拟断网的 Mock 客户端（D6 演示用）。
///
/// 在指定 chunk 处抛 SocketException，触发 RetryingSseClient 的重试。
/// 重试次数由内部计数器控制 —— 断网 [failCount] 次后恢复正常。
class FlakyMockSseClient implements SseChatClient {
  final int failAtIndex; // 在第几个 chunk 处断网
  final int failCount; // 总共断网几次
  final Duration chunkDelay;
  final void Function(TokenUsage usage)? onUsage;
  final String Function(String prompt)? replyBuilder;
  final String resumePrompt;
  int _streamCount = 0;

  FlakyMockSseClient({
    this.failAtIndex = 3,
    this.failCount = 1,
    this.chunkDelay = const Duration(milliseconds: 50),
    this.onUsage,
    this.replyBuilder,
    this.resumePrompt = RetryingSseClient.defaultResumePrompt,
  });

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    final streamIndex = _streamCount++;
    final isResume = messages.any((m) => m['content'] == resumePrompt);

    final allChunks = _chunks(replyBuilder?.call('') ?? _reply);
    final chunks = isResume ? allChunks.sublist(_safeResumeIndex) : allChunks;

    for (var i = 0; i < chunks.length; i++) {
      await Future<void>.delayed(chunkDelay);

      // 模拟断网：前 failCount 次流在 failAtIndex 处中断
      // 续传那次不再断网，保证重试能成功
      if (!isResume && streamIndex < failCount && i == failAtIndex) {
        throw networkException('模拟网络中断（第 ${streamIndex + 1} 次连接）');
      }

      yield chunks[i];
    }

    onUsage?.call(
      TokenUsage(
        promptTokens: 0,
        completionTokens: (replyBuilder?.call('') ?? _reply).length,
        totalTokens: (replyBuilder?.call('') ?? _reply).length,
        estimated: true,
      ),
    );
  }

  /// 续传起点：跳过已生成的 chunk 数（failAtIndex + 1）。
  int get _safeResumeIndex => (failAtIndex + 1).clamp(0, 1000);

  static const String _reply =
      '这是一段测试断流重试的回复。'
      '即使中途网络断开，已收到的内容也会保留，'
      '重连后从中断处继续生成，不会让用户看到的内容丢失。';

  List<String> _chunks(String reply) {
    final chunks = <String>[];
    final buffer = StringBuffer();
    for (final rune in reply.runes) {
      buffer.writeCharCode(rune);
      if (buffer.length >= 3) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) chunks.add(buffer.toString());
    return chunks;
  }
}
