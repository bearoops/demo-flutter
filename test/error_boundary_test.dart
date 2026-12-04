import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:demo_flutter/error_boundary.dart';
import 'package:demo_flutter/retry_client.dart';
import 'package:demo_flutter/sse_client.dart';

void main() {
  const classifier = FailureClassifier();

  group('FailureClassifier 错误分类', () {
    test('网络断开 → network，可重试可降级', () {
      final f = classifier.classify(SocketException('断网了'));
      expect(f.kind, FailureKind.network);
      expect(f.title, '网络连接中断');
      expect(f.canRetry, isTrue);
      expect(f.canFallback, isTrue);
    });

    test('429 限流 → rateLimit', () {
      final f = classifier.classify(
        HttpException('SSE 请求失败 429: Too Many Requests'),
      );
      expect(f.kind, FailureKind.rateLimit);
      expect(f.title, '请求过于频繁');
      expect(f.canRetry, isTrue);
    });

    test('401 认证 → auth，不可重试但可降级', () {
      final f = classifier.classify(
        HttpException('SSE 请求失败 401: Invalid API Key'),
      );
      expect(f.kind, FailureKind.auth);
      expect(f.canRetry, isFalse, reason: '同样 Key 重试无意义');
      expect(f.canFallback, isTrue, reason: '可降级到 Mock 演示');
    });

    test('5xx 服务端错误 → server', () {
      final f = classifier.classify(
        HttpException('SSE 请求失败 503: Service Unavailable'),
      );
      expect(f.kind, FailureKind.server);
      expect(f.canRetry, isTrue);
    });

    test('内容审核 → contentPolicy，不可重试', () {
      final f = classifier.classify(
        HttpException('SSE 请求失败 400: content policy violation'),
      );
      expect(f.kind, FailureKind.contentPolicy);
      expect(f.canRetry, isFalse, reason: '同样内容重试仍会被拦截');
      expect(f.suggestion, contains('改写'));
    });

    test('超时文本 → network', () {
      final f = classifier.classify(StateError('Connection timeout'));
      expect(f.kind, FailureKind.network);
      expect(f.title, '请求超时');
    });

    test('未知错误 → unknown，仍给友好提示', () {
      final f = classifier.classify(ArgumentError('奇怪的错误'));
      expect(f.kind, FailureKind.unknown);
      expect(f.title, '生成中断');
      expect(f.suggestion, isNotEmpty);
    });

    test('重试耗尽：拆内层错误 + 保留半截内容 + 提示重试次数', () {
      final exhausted = RetryExhaustedException(
        '已收到的半截回复',
        lastError: SocketException('断网'),
        attempts: 3,
      );
      final f = classifier.classify(exhausted);

      expect(f.kind, FailureKind.network, reason: '应识别内层是网络错误');
      expect(f.partialContent, '已收到的半截回复');
      expect(f.suggestion, contains('3 次'));
      expect(f.canFallback, isTrue);
    });

    test('半截内容透传', () {
      final f = classifier.classify(
        SocketException('断网'),
        partialContent: '部分内容',
      );
      expect(f.partialContent, '部分内容');
    });

    test('SSE event:error 帧 → server，显示服务端消息', () {
      final f = classifier.classify(const SseServerException('模型限流'));
      expect(f.kind, FailureKind.server);
      expect(f.title, '服务端返回错误');
      expect(f.detail, '模型限流');
      expect(f.canRetry, isTrue);
      expect(f.canFallback, isTrue);
    });
  });

  group('FailingMockClient', () {
    test('按指定类型抛错', () async {
      final client = FailingMockClient(
        kind: FailureKind.rateLimit,
        delay: Duration.zero,
      );
      Stream<String> run() async* {
        await for (final chunk in client.streamChat([
          {'role': 'user', 'content': '测试'},
        ])) {
          yield chunk;
        }
      }

      expect(
        () async => await run().toList(),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'message',
            contains('429'),
          ),
        ),
      );
    });
  });
}

// FailureView 的 widget 测试单独放这里，避免与纯逻辑测试混在一起
