import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:demo_flutter/lifecycle.dart';

void main() {
  group('SessionLifecycleTracker 前后台状态机', () {
    test('后台时正在流式接收 → 保存快照', () {
      final tracker = SessionLifecycleTracker();

      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '已收到的半截回复',
        wasStreaming: true,
      );

      expect(tracker.isInBackground, isTrue);
      expect(tracker.hasPendingResume, isTrue);
      expect(tracker.snapshot!.partialContent, '已收到的半截回复');
      expect(tracker.snapshot!.wasStreaming, isTrue);
    });

    test('回前台触发恢复回调，快照被消费', () {
      SessionSnapshot? resumed;
      final tracker = SessionLifecycleTracker(
        onResume: (s) => resumed = s,
      );

      // 切后台
      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '半截内容',
        wasStreaming: true,
        retryAttempt: 2,
      );
      // 回前台
      tracker.handleStateChange(
        AppLifecycleState.resumed,
        partialContent: '半截内容',
        wasStreaming: false,
      );

      expect(resumed, isNotNull);
      expect(resumed!.partialContent, '半截内容');
      expect(resumed!.retryAttempt, 2);
      expect(tracker.hasPendingResume, isFalse, reason: '快照应被消费');
      expect(tracker.isInBackground, isFalse);
    });

    test('快照同时保存思考内容，回前台原样交回', () {
      SessionSnapshot? resumed;
      final tracker = SessionLifecycleTracker(onResume: (s) => resumed = s);

      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '半截正文',
        wasStreaming: true,
        reasoning: '中断前的思考',
      );
      tracker.handleStateChange(
        AppLifecycleState.resumed,
        partialContent: '半截正文',
        wasStreaming: false,
      );

      expect(resumed!.reasoning, '中断前的思考');
    });

    test('后台时未在流式接收 → 不保存快照', () {
      final tracker = SessionLifecycleTracker();

      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '',
        wasStreaming: false,
      );

      expect(tracker.hasPendingResume, isFalse);
    });

    test('每次状态变化都记录，含当时的接收进度', () {
      final tracker = SessionLifecycleTracker();

      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '12345',
        wasStreaming: true,
      );
      tracker.handleStateChange(
        AppLifecycleState.resumed,
        partialContent: '12345',
        wasStreaming: false,
      );

      expect(tracker.records.length, 2);
      expect(tracker.records[0].state, AppLifecycleState.paused);
      expect(tracker.records[0].receivedChars, 5);
      expect(tracker.records[1].state, AppLifecycleState.resumed);
    });

    test('hidden / detached 也视为后台', () {
      final tracker = SessionLifecycleTracker();

      tracker.handleStateChange(
        AppLifecycleState.hidden,
        partialContent: 'x',
        wasStreaming: true,
      );
      expect(tracker.isInBackground, isTrue);

      tracker.handleStateChange(
        AppLifecycleState.detached,
        partialContent: 'x',
        wasStreaming: true,
      );
      expect(tracker.isInBackground, isTrue);
    });

    test('onStateChanged 回调 fires', () {
      LifecycleRecord? captured;
      final tracker = SessionLifecycleTracker(
        onStateChanged: (r) => captured = r,
      );

      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: 'abc',
        wasStreaming: true,
      );

      expect(captured, isNotNull);
      expect(captured!.state, AppLifecycleState.paused);
      expect(captured.toString(), contains('已收 3 字符'));
    });

    test('手动 clearSnapshot 可丢弃待恢复会话', () {
      final tracker = SessionLifecycleTracker();
      tracker.handleStateChange(
        AppLifecycleState.paused,
        partialContent: '内容',
        wasStreaming: true,
      );
      expect(tracker.hasPendingResume, isTrue);

      tracker.clearSnapshot();
      expect(tracker.hasPendingResume, isFalse);
    });
  });

  group('forwardLifecycleState', () {
    test('辅助函数正确转发到 tracker', () {
      final tracker = SessionLifecycleTracker();

      forwardLifecycleState(
        tracker,
        AppLifecycleState.paused,
        partialContent: '测试内容',
        wasStreaming: true,
        retryAttempt: 1,
      );

      expect(tracker.snapshot!.partialContent, '测试内容');
      expect(tracker.snapshot!.retryAttempt, 1);
    });
  });
}
