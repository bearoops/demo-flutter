import 'package:flutter/widgets.dart';

/// D7：一次前后台切换的记录（供 UI 显示与测试断言）。
class LifecycleRecord {
  final AppLifecycleState state;
  final DateTime timestamp;
  final int receivedChars; // 状态变化时已收到的字符数

  const LifecycleRecord({
    required this.state,
    required this.timestamp,
    required this.receivedChars,
  });

  @override
  String toString() =>
      '${state.name} @ ${timestamp.toIso8601String()} · 已收 $receivedChars 字符';
}

/// D7：会话快照 —— 切后台时保存的最小状态。
///
/// 只保存「恢复所需的信息」，不保存整个 Widget 树：
/// - 已收到的文本（核心，不能丢）
/// - 已收到的思考过程（续传后仍折叠显示）
/// - 是否正在流式接收
/// - 断线时的重试次数（配合 D6）
class SessionSnapshot {
  final String partialContent;
  final bool wasStreaming;
  final int retryAttempt;
  final DateTime savedAt;
  final String reasoning;

  const SessionSnapshot({
    required this.partialContent,
    required this.wasStreaming,
    required this.retryAttempt,
    required this.savedAt,
    this.reasoning = '',
  });

  bool get isEmpty => partialContent.isEmpty && !wasStreaming;
}

/// D7：生命周期状态机（纯 Dart 逻辑，便于单元测试）。
///
/// 职责：
/// 1. 记录每次生命周期变化 + 当时的接收进度
/// 2. 后台时保存快照；前台时提供是否可恢复的判断
/// 3. 统计后台期间流失的连接（流式请求在后台通常会被系统挂起/断开）
class SessionLifecycleTracker {
  final List<LifecycleRecord> _records = [];
  SessionSnapshot? _snapshot;
  AppLifecycleState _currentState = AppLifecycleState.resumed;

  /// 状态变化回调（UI 用它显示提示）
  final void Function(LifecycleRecord)? onStateChanged;
  /// 恢复回调（UI 用它决定是否续传）
  final void Function(SessionSnapshot)? onResume;

  SessionLifecycleTracker({this.onStateChanged, this.onResume});

  List<LifecycleRecord> get records => List.unmodifiable(_records);
  SessionSnapshot? get snapshot => _snapshot;
  AppLifecycleState get currentState => _currentState;

  /// 当前是否处于后台（含不可见/暂停/隐藏）。
  bool get isInBackground =>
      _currentState == AppLifecycleState.paused ||
      _currentState == AppLifecycleState.hidden ||
      _currentState == AppLifecycleState.detached;

  /// 当生命周期变化时调用（由 WidgetsBindingObserver 转发）。
  ///
  /// [receivedChars] 由调用方传入当前已收字符数 —— tracker 不持有 UI 状态。
  void handleStateChange(
    AppLifecycleState newState, {
    required String partialContent,
    required bool wasStreaming,
    int retryAttempt = 0,
    String reasoning = '',
  }) {
    final record = LifecycleRecord(
      state: newState,
      timestamp: DateTime.now(),
      receivedChars: partialContent.length,
    );
    _records.add(record);
    _currentState = newState;
    onStateChanged?.call(record);

    if (isInBackground && wasStreaming) {
      // 切后台：保存快照。流式连接可能被系统挂起，必须记下进度。
      _snapshot = SessionSnapshot(
        partialContent: partialContent,
        wasStreaming: wasStreaming,
        retryAttempt: retryAttempt,
        savedAt: DateTime.now(),
        reasoning: reasoning,
      );
    } else if (newState == AppLifecycleState.resumed && _snapshot != null) {
      // 回前台：有快照说明切后台时正在流式接收，需要恢复。
      final toResume = _snapshot!;
      _snapshot = null;
      onResume?.call(toResume);
    }
  }

  /// 手动清除快照（如用户主动停止、或已成功续传后）。
  void clearSnapshot() => _snapshot = null;

  /// 是否有待恢复的会话。
  bool get hasPendingResume => _snapshot != null;
}

/// 把 AppLifecycleState 转给 [SessionLifecycleTracker] 的辅助函数。
///
/// 在 StatefulWidget 中这样用（泛型 mixin 会引起 State 类型冲突，
/// 所以用独立函数更稳妥）：
/// ```dart
/// class _MyWidgetState extends State<MyWidget> with WidgetsBindingObserver {
///   @override
///   void didChangeAppLifecycleState(AppLifecycleState state) {
///     tracker.handleStateChange(state,
///         partialContent: output.toString(), wasStreaming: isStreaming);
///   }
/// }
/// ```
void forwardLifecycleState(
  SessionLifecycleTracker tracker,
  AppLifecycleState state, {
  required String partialContent,
  required bool wasStreaming,
  int retryAttempt = 0,
  String reasoning = '',
}) {
  tracker.handleStateChange(
    state,
    partialContent: partialContent,
    wasStreaming: wasStreaming,
    retryAttempt: retryAttempt,
    reasoning: reasoning,
  );
}
