import 'dart:async';

import 'l10n.dart';
import 'network_errors.dart';
import 'retry_client.dart';
import 'sse_client.dart';

/// 错误分类（D9 的核心）。
///
/// 为什么分类：不同错误需要不同的用户提示与恢复动作。
/// - 限流 429 → 等久一点再重试
/// - 认证 401 → 不该重试，提示检查配置
/// - 网络断开 → 可重试
/// - 内容审核 → 不该重试同样内容，提示改写
enum FailureKind {
  rateLimit, // 429 限流
  auth, // 401/403 认证失败
  network, // 网络断开/DNS/超时
  server, // 5xx 服务端错误
  contentPolicy, // 内容审核拦截
  unknown, // 未知
}

/// 一次失效的完整描述（供 UI 渲染）。
class FailureState {
  final FailureKind kind;
  final String title; // 用户能懂的标题
  final String detail; // 技术细节（可折叠）
  final String suggestion; // 建议动作
  final bool canRetry; // 是否值得重试
  final bool canFallback; // 是否可降级到 Mock
  final String? partialContent; // 已收到的半截内容
  final DateTime occurredAt;

  const FailureState({
    required this.kind,
    required this.title,
    required this.detail,
    required this.suggestion,
    required this.canRetry,
    required this.canFallback,
    this.partialContent,
    required this.occurredAt,
  });
}

/// 错误分类器：把任意异常映射成 [FailureState]。
///
/// 设计要点：
/// 1. 优先识别 RetryExhaustedException（内层错误藏在 lastError）
/// 2. HttpException 的 message 含状态码，需解析
/// 3. SocketException 是网络层错误
/// 4. 未知错误也给出友好的默认提示，不让 UI 白屏
/// 5. **标题与建议由分类器产出**（`FailureState.title/suggestion`），
///    View 层不再按 `kind` 二次映射 —— 否则「响应未正常结束」「已自动重试
///    N 次仍未成功」这类更具体的信息会被通用文案覆盖掉。
///    本地化通过注入 [AppStrings] 完成，默认中文。
class FailureClassifier {
  final AppStrings strings;

  const FailureClassifier({this.strings = const AppStrings(isEnglish: false)});

  FailureState classify(Object error, {String? partialContent}) {
    // D6 重试耗尽：拆开看内层真实错误
    if (error is RetryExhaustedException) {
      final inner = classify(
        error.lastError,
        partialContent: error.partialContent,
      );
      return _withRetryHint(
        inner,
        attempts: error.attempts,
        partialContent: error.partialContent,
      );
    }

    if (error is SseIncompleteException) {
      return FailureState(
        kind: FailureKind.network,
        title: strings.errIncomplete,
        detail: error.toString(),
        suggestion: strings.errIncompleteHint,
        canRetry: true,
        canFallback: true,
        partialContent: partialContent,
        occurredAt: DateTime.now(),
      );
    }

    if (error is SseServerException) {
      return FailureState(
        kind: FailureKind.server,
        title: strings.errServerStream,
        detail: error.message,
        suggestion: strings.errServerStreamHint,
        canRetry: true,
        canFallback: true,
        partialContent: partialContent,
        occurredAt: DateTime.now(),
      );
    }

    if (isNetworkError(error)) {
      return FailureState(
        kind: FailureKind.network,
        title: strings.errNetwork,
        detail: error.toString(),
        suggestion: strings.errNetworkHint,
        canRetry: true,
        canFallback: true,
        partialContent: partialContent,
        occurredAt: DateTime.now(),
      );
    }

    if (isHttpError(error)) {
      final msg = httpMessage(error);
      if (msg.contains('429')) {
        return FailureState(
          kind: FailureKind.rateLimit,
          title: strings.errRateLimit,
          detail: msg,
          suggestion: strings.errRateLimitHint,
          canRetry: true,
          canFallback: true,
          partialContent: partialContent,
          occurredAt: DateTime.now(),
        );
      }
      if (msg.contains('401') || msg.contains('403')) {
        return FailureState(
          kind: FailureKind.auth,
          title: strings.errAuth,
          detail: msg,
          suggestion: strings.errAuthHint,
          canRetry: false, // 重试无意义
          canFallback: true, // 可降级到 Mock 演示
          partialContent: partialContent,
          occurredAt: DateTime.now(),
        );
      }
      if (RegExp(r'5\d\d').hasMatch(msg)) {
        return FailureState(
          kind: FailureKind.server,
          title: strings.errServer,
          detail: msg,
          suggestion: strings.errServerHint,
          canRetry: true,
          canFallback: true,
          partialContent: partialContent,
          occurredAt: DateTime.now(),
        );
      }
      if (msg.contains('content') ||
          msg.contains('审核') ||
          msg.contains('400')) {
        return FailureState(
          kind: FailureKind.contentPolicy,
          title: strings.errContentPolicy,
          detail: msg,
          suggestion: strings.errContentPolicyHint,
          canRetry: false, // 同样内容重试无意义
          canFallback: true,
          partialContent: partialContent,
          occurredAt: DateTime.now(),
        );
      }
    }

    // 超时
    final errorText = error.toString().toLowerCase();
    if (errorText.contains('timeout') || errorText.contains('超时')) {
      return FailureState(
        kind: FailureKind.network,
        title: strings.errTimeout,
        detail: error.toString(),
        suggestion: strings.errTimeoutHint,
        canRetry: true,
        canFallback: true,
        partialContent: partialContent,
        occurredAt: DateTime.now(),
      );
    }

    return FailureState(
      kind: FailureKind.unknown,
      title: strings.errUnknown,
      detail: error.toString(),
      suggestion: strings.errUnknownHint,
      canRetry: true,
      canFallback: true,
      partialContent: partialContent,
      occurredAt: DateTime.now(),
    );
  }

  /// 重试耗尽时：保留分类但更新提示（明确告诉用户已重试 N 次）。
  FailureState _withRetryHint(
    FailureState base, {
    required int attempts,
    required String? partialContent,
  }) {
    return FailureState(
      kind: base.kind,
      title: base.title,
      detail: base.detail,
      suggestion: '${strings.retryExhaustedHint(attempts)} · ${base.suggestion}',
      canRetry: base.canRetry,
      canFallback: true,
      partialContent: partialContent,
      occurredAt: DateTime.now(),
    );
  }
}

/// 可模拟指定错误类型的客户端（D9 演示用）。
/// 先 yield 一些内容，再抛出对应类型的错误。
class FailingMockClient implements SseChatClient {
  final FailureKind kind;
  final Duration delay;
  final void Function(TokenUsage usage)? onUsage;
  final String Function(String prompt)? replyBuilder;
  int _calls = 0;

  FailingMockClient({
    required this.kind,
    this.delay = const Duration(milliseconds: 40),
    this.onUsage,
    this.replyBuilder,
  });

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    // 只在第一次调用时给半截内容。自动重试时不再重复 yield，
    // 否则 D9 演示里同一句话会被追加多次，看起来像内容重复。
    if (_calls++ == 0) {
      final partial = replyBuilder?.call('') ?? '这是一段先生成的内容，随后触发错误态。';
      yield partial;
      onUsage?.call(
        TokenUsage(
          promptTokens: 0,
          completionTokens: partial.length,
          totalTokens: partial.length,
          estimated: true,
        ),
      );
    }
    await Future<void>.delayed(delay);
    throw _errorFor(kind);
  }

  Object _errorFor(FailureKind kind) => switch (kind) {
    FailureKind.network => networkException('模拟网络连接中断'),
    FailureKind.rateLimit => httpException('SSE 请求失败 429: Too Many Requests'),
    FailureKind.auth => httpException('SSE 请求失败 401: Invalid API Key'),
    FailureKind.server => httpException('SSE 请求失败 503: Service Unavailable'),
    FailureKind.contentPolicy => httpException(
      'SSE 请求失败 400: content policy violation',
    ),
    FailureKind.unknown => StateError('模拟未知错误'),
  };
}
