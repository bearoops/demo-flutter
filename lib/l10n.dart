import 'package:flutter/widgets.dart';

/// Demo 的双语文案。
///
/// 不做 ARB / gen-l10n，是因为这个 Demo 只需要中英两套固定文案；
/// 真实产品应改用 MaterialApp.localizationsDelegates + ARB。
class AppStrings {
  final bool isEnglish;

  const AppStrings({required this.isEnglish});

  bool get isChinese => !isEnglish;

  String get appTitle => isEnglish ? 'Streaming AI Chat' : '流式 AI 对话';
  String get newChat => isEnglish ? 'New chat' : '新对话';
  String get history => isEnglish ? 'History' : '历史会话';
  String get settings => isEnglish ? 'Settings' : '演示设置';
  String get save => isEnglish ? 'Save' : '保存';
  String get cancel => isEnglish ? 'Cancel' : '取消';
  String get resume => isEnglish ? 'Resume' : '继续';
  String get discard => isEnglish ? 'Discard' : '丢弃';
  String get delete => isEnglish ? 'Delete' : '删除';

  String get mockMode => isEnglish ? 'Mock mode' : 'Mock 模式';
  String get inputHint =>
      isEnglish ? 'Type a question and watch it stream' : '输入一句话，观察逐字输出';
  String get send => isEnglish ? 'Send' : '发送';
  String get stop => isEnglish ? 'Stop' : '停止';
  String get parseLogTitle => isEnglish ? 'Parsed chunks:' : '解析日志（每个 chunk）：';
  String get parseLogPageTitle => isEnglish ? 'Parsed chunks' : '解析日志';
  String get openParseLog => isEnglish ? 'View parsed chunks' : '解析日志';
  String get noLogsYet => isEnglish
      ? 'No chunks parsed yet. Send a message first.'
      : '暂无解析日志，先发送一条消息试试';
  String get waiting => isEnglish ? '(Waiting for input…)' : '（等待输入…）';
  String get generating => isEnglish ? 'Generating…' : '生成中…';
  String get jumpToLatest => isEnglish ? 'Jump to latest' : '跳到最新';
  String get thinkingTitle => isEnglish ? 'Thinking' : '思考过程';
  String get thinkingActive => isEnglish ? 'Thinking…' : '思考中…';
  String get thinkingDone => isEnglish ? 'Done' : '已结束';
  String get expandThinking => isEnglish ? 'Expand' : '展开';
  String get collapseThinking => isEnglish ? 'Collapse' : '收起';
  String get copy => isEnglish ? 'Copy' : '复制';
  String get copied => isEnglish ? 'Copied' : '已复制';

  String get needApiTitle =>
      isEnglish ? 'Real API not configured' : '需要配置真实 API';
  String get needApiBody => isEnglish
      ? 'Mock is off, but Base URL or API Key is empty. Configure them in Settings, or turn Mock back on.'
      : '当前已关闭 Mock，但还没有填写 Base URL 或 API Key。请先到设置页填写，或重新打开 Mock 模式。';
  String get goSettings => isEnglish ? 'Go to settings' : '去设置';

  String get resumeDraftTitle =>
      isEnglish ? 'Resume unfinished output?' : '恢复上次未完成的输出？';
  String resumeDraftBody(int chars, String time) => isEnglish
      ? 'Found $chars characters of unfinished output saved at $time. Resume from where it stopped?'
      : '发现 $chars 字符未完成的回复，保存于 $time。是否从中断处继续？';

  String get settingsTitle => isEnglish ? 'Demo settings' : '演示设置';
  String get language => isEnglish ? 'Language' : '语言';
  String get chinese => isEnglish ? 'Chinese' : '中文';
  String get english => isEnglish ? 'English' : '英文';
  String get dataSources => isEnglish ? 'Data source' : '数据来源';
  String mockSubtitle(bool on) => isEnglish
      ? (on ? 'Local streaming, no API Key needed' : 'Real API')
      : (on ? '本地逐字推送，无需 API Key' : '真实 API');
  String get failureDemo => isEnglish ? 'Failure demo' : '故障演示';
  String get simulateDrop => isEnglish ? 'Simulate dropped stream' : '模拟断流（D6）';
  String get simulateDropHint => isEnglish
      ? 'Drop at the 3rd chunk to verify resume'
      : '第 3 个 chunk 处断网，验证重试续传';
  String get simulateFailure =>
      isEnglish ? 'Simulate error (D9)' : '模拟错误类型（D9）';
  String get none => isEnglish ? 'None' : '不模拟';
  String get chooseFailure => isEnglish ? 'Choose error type' : '选择错误类型';
  String get outputRhythm => isEnglish ? 'Output pace' : '输出节奏';
  String get outputDelay =>
      isEnglish ? 'Chunk delay (D7 background demo)' : '输出延时（D7 切后台演示）';
  String delaySummary(int ms) => isEnglish
      ? 'Every ${ms}ms · ${delayHint(ms)}'
      : '每 ${ms}ms 推送一段 · ${delayHint(ms)}';
  String delayHint(int ms) {
    if (isEnglish) {
      if (ms < 100) return 'fast';
      if (ms < 250) return 'enough to background';
      return 'slow, easy to observe';
    }
    if (ms < 100) return '适合快速演示';
    if (ms < 250) return '可在输出中切后台';
    return '慢速，方便切后台观察';
  }

  String get fast => isEnglish ? '30ms fast' : '30ms 快';
  String get slow => isEnglish ? '800ms slow' : '800ms 慢';
  String get backgroundHint => isEnglish
      ? 'Tip: raise the delay, send a message, background the app mid-stream, then return.'
      : '提示：调大延时后发送一条消息，趁逐字输出时用系统手势真机切后台，再切回即可验证状态恢复。';
  String get dataManagement => isEnglish ? 'Data' : '数据管理';
  String get clearHistory => isEnglish ? 'Clear chat history' : '清空历史会话（D8）';
  String currentMessages(int count) =>
      isEnglish ? '$count messages stored' : '当前 $count 条消息';
  String get clearHistoryTitle => isEnglish ? 'Clear all chats?' : '清空所有历史会话？';
  String get clearHistoryBody => isEnglish
      ? 'This deletes every saved chat. This action cannot be undone.'
      : '将删除全部已保存的会话，且无法恢复。确定继续吗？';
  String get realApiConfig => isEnglish ? 'Real API config' : '真实 API 配置';
  String get baseUrl => 'Base URL';
  String get apiKey => isEnglish ? 'API Key' : 'API Key';
  String get modelName => isEnglish ? 'Model' : '模型名';
  String currentKey(String masked) =>
      isEnglish ? 'Current key: $masked' : '当前 Key：$masked';
  String get keyWarning => isEnglish
      ? 'Demo stores config in plain text. Use a test key only.'
      : '⚠️ Demo 将配置明文存本地，请勿填生产密钥；面试演示建议用专用测试 Key。';
  String get runStatus => isEnglish ? 'Runtime status' : '运行状态';
  String get sessionStore => isEnglish ? 'Session store' : '会话持久化';
  String get storeReady => isEnglish ? 'Ready' : '已启用';
  String get storeInitializing => isEnglish ? 'Initializing…' : '初始化中…';
  String get retryStatus => isEnglish ? 'Auto retry' : '断流重试';
  String get lifecycleStatus => isEnglish ? 'Lifecycle' : '生命周期';
  String get settingsTip =>
      isEnglish ? 'Changes apply when you tap Save.' : '提示：修改配置后点「保存」才会生效。';
  String get historyTitle => isEnglish ? 'Chat history' : '历史会话';
  String get noHistory => isEnglish ? 'No saved chats yet' : '暂无历史会话';
  String historyMeta(int count, String time) =>
      isEnglish ? '$count messages · $time' : '$count 条消息 · $time';
  String get emptySession => isEnglish ? 'Empty chat' : '空会话';
  String get deleteSessionTitle => isEnglish ? 'Delete this chat?' : '删除这条会话？';
  String get deleteSessionBody =>
      isEnglish ? 'This cannot be undone.' : '删除后无法恢复。';
  String get deleteSessionTooltip => isEnglish ? 'Delete chat' : '删除会话';

  String get errNetwork => isEnglish ? 'Connection lost' : '网络连接中断';
  String get errTimeout => isEnglish ? 'Request timed out' : '请求超时';
  String get errRateLimit => isEnglish ? 'Too many requests' : '请求过于频繁';
  String get errAuth => isEnglish ? 'API authentication failed' : 'API 认证失败';
  String get errServer => isEnglish ? 'Server unavailable' : '服务端暂时不可用';
  String get errContentPolicy => isEnglish ? 'Content rejected' : '内容未通过审核';
  String get errUnknown => isEnglish ? 'Generation interrupted' : '生成中断';
  String get errIncomplete => isEnglish ? 'Response ended early' : '响应未正常结束';
  String get errServerStream =>
      isEnglish ? 'Server error in stream' : '服务端返回错误';

  // 错误态建议（分类器直接产出的 FailureState 用这些文案）
  String get errNetworkHint => isEnglish
      ? 'Check the connection; received content is kept.'
      : '检查网络后重试，已收到的内容会保留';
  String get errTimeoutHint => isEnglish
      ? 'Slow network — retry, or demo with Mock mode.'
      : '网络较慢，可重试；或用 Mock 模式演示';
  String get errIncompleteHint => isEnglish
      ? 'The stream ended without a stop frame. Content is kept; safe to retry.'
      : '服务端没有发送结束帧，已保留内容，可重试';
  String get errServerStreamHint => isEnglish
      ? 'The server sent an error inside the stream; retry or fall back to Mock.'
      : '服务端在流中返回了错误，可重试或降级到 Mock 演示';
  String get errRateLimitHint => isEnglish
      ? 'Wait a moment, or lower the request rate.'
      : '稍等片刻再试，或降低请求频率';
  String get errAuthHint =>
      isEnglish ? 'Check the API key and base URL.' : '检查 API Key 与接口地址配置';
  String get errServerHint =>
      isEnglish ? 'Server issue, retry later.' : '服务端问题，稍后重试';
  String get errContentPolicyHint => isEnglish
      ? 'Rewrite the prompt; retrying the same text will fail again.'
      : '改写输入内容后重试，原样重试仍会被拦截';
  String get errUnknownHint =>
      isEnglish ? 'Retry, or switch to Mock mode.' : '可重试，或切换到 Mock 模式';

  /// 自动重试耗尽时拼在建议前面的前缀（分类器用）。
  String retryExhaustedHint(int attempts) => isEnglish
      ? 'Retried $attempts times automatically, still failing'
      : '已自动重试 $attempts 次仍未成功';

  String get failureRetry => isEnglish ? 'Retry' : '重试';
  String get failureFallback => isEnglish ? 'Mock fallback' : 'Mock 降级';
  String get failurePartial => isEnglish ? 'Kept partial output' : '已保留的半截内容';
  String get failureDetail => isEnglish ? 'Technical details' : '技术细节';

  String mockReply(String prompt) => isEnglish
      ? 'Hi! You asked: "$prompt". This is a Mock streaming reply used to verify SSE parsing and incremental rendering. Each chunk simulates one server push.'
      : '你好！你问的是「$prompt」。这是一段 Mock 流式回复，用于验证 SSE 解析与逐字渲染。每个 chunk 模拟一次服务端推送。';
  String get flakyReply => isEnglish
      ? 'This is a streaming reply for the retry demo. Even if the connection drops midway, received content is kept and generation resumes from the break.'
      : '这是一段测试断流重试的回复。即使中途网络断开，已收到的内容也会保留，重连后从中断处继续生成，不会让用户看到的内容丢失。';
  String get failingPartial => isEnglish
      ? 'Partial output before the simulated error.'
      : '这是一段先生成的内容，随后触发错误态。';
  String get stoppedPrefix => isEnglish ? '[Stopped] ' : '[已停止] ';
  String get interruptedPrefix => isEnglish ? '[Interrupted] ' : '[生成中断] ';
  String get resumePrompt => isEnglish
      ? '(The previous reply was interrupted. Continue from where it stopped without repeating.)'
      : '（上一条回复因网络中断，请从中断处继续，不要重复已生成的内容。）';
  String get resumeUserPrompt =>
      isEnglish ? 'Please continue from where it stopped.' : '请从中断处继续';
  String get fallbackUserPrompt =>
      isEnglish ? 'Continue in Mock mode.' : '降级后继续生成';
}

/// 把 [AppStrings] 暴露给整棵 Widget 树。
class AppL10n extends InheritedWidget {
  final AppStrings strings;
  final ValueChanged<bool>? onLanguageChanged;

  const AppL10n({
    super.key,
    required this.strings,
    required this.onLanguageChanged,
    required super.child,
  });

  /// 没有祖先时回退中文，方便单测里直接渲染局部 Widget。
  static AppStrings of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppL10n>()?.strings ??
      const AppStrings(isEnglish: false);

  static AppL10n widgetOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppL10n>()!;

  @override
  bool updateShouldNotify(AppL10n old) =>
      old.strings.isEnglish != strings.isEnglish;
}
