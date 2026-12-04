import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'chat_context.dart';
import 'error_boundary.dart';
import 'failure_view.dart';
import 'history_page.dart';
import 'l10n.dart';
import 'lifecycle.dart';
import 'log_page.dart';
import 'message_list.dart';
import 'retry_client.dart';
import 'session_store.dart';
import 'session_store_factory.dart';
import 'settings_page.dart';
import 'sse_client.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  bool _english = false;

  void _setLanguage(bool english) => setState(() => _english = english);

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings(isEnglish: _english);
    return AppL10n(
      strings: strings,
      onLanguageChanged: _setLanguage,
      child: MaterialApp(
        title: strings.appTitle,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
          useMaterial3: true,
        ),
        // 微信内置 WebView 会读取微信「字体大小」设置并放大页面文字，
        // 导致 Flutter 按钮/间距变形（截图里按钮被撑成大圆形）。
        // 锁定 textScaler 为 1.0，保证 Demo 在任何微信字号设置下样式一致。
        builder: (context, child) => MediaQuery.withNoTextScaling(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const ChatPage(),
      ),
    );
  }
}

/// D2 验证页：输入 → SSE 解析 → 逐字上屏 → 控制台打印每个 delta。
class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _output = StringBuffer();
  final _log = <String>[];
  final _scrollController = ScrollController(); // D10：长列表滚动控制

  StreamSubscription<String>? _subscription;
  bool _isStreaming = false;
  final DemoSettings _settings = DemoSettings(); // 演示配置（设置页共享）
  String? _retryStatus; // D6：当前重试状态（显示给用户看）

  // D7：生命周期追踪（mixin 需要的字段）
  late final SessionLifecycleTracker _tracker;
  String? _lifecycleStatus; // 前后台状态提示
  int _retryAttempt = 0; // 当前重试次数（供快照记录）

  // D8：会话持久化
  SessionStore? _store;
  final List<StoredMessage> _messages = [];
  String? _currentSessionId;
  bool _storeReady = false;

  // D9：失效边界
  FailureState? _failure;
  static const FailureClassifier _classifier = FailureClassifier();

  // 本轮请求的 token 用量（真实 API 或 Mock 估算）
  TokenUsage? _currentUsage;

  // 真实 API 配置：编译期 dart-define 作为默认值，App 内设置页可覆盖并持久化。
  // flutter run --dart-define=LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4 \
  //             --dart-define=LLM_API_KEY=xxx \
  //             --dart-define=LLM_MODEL=deepseek-flash
  static const ApiConfig _defaultApiConfig = ApiConfig(
    baseUrl: String.fromEnvironment('LLM_BASE_URL'),
    apiKey: String.fromEnvironment('LLM_API_KEY'),
    model: String.fromEnvironment('LLM_MODEL', defaultValue: 'deepseek-flash'),
  );
  ApiConfigStore? _apiConfigStore;
  static const RetryConfig _retryConfig = RetryConfig(
    maxRetries: 3,
    initialDelay: Duration(milliseconds: 400),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tracker = SessionLifecycleTracker(
      onStateChanged: (record) {
        setState(() => _lifecycleStatus = record.toString());
        // ignore: avoid_print
        print('[Lifecycle] $record');
      },
      onResume: (snapshot) {
        // 回前台且有快照：先把状态展示给用户，再用 partial 真正续传。
        setState(() {
          _lifecycleStatus =
              '回到前台 · 已恢复 ${snapshot.partialContent.length} 字符'
              '${snapshot.wasStreaming ? '（原会话在后台中断）' : ''}';
          if (snapshot.wasStreaming) _isStreaming = false;
        });
        _appendLog('🔄 切后台恢复：${snapshot.partialContent.length} 字符');
        unawaited(_store?.clearDraft());

        if (snapshot.wasStreaming && snapshot.partialContent.isNotEmpty) {
          // 旧连接可能仍在后台存活，先取消再由 _send 发起新请求。
          _subscription?.cancel();
          _subscription = null;
          _controller.text = AppL10n.of(context).resumeUserPrompt;
          unawaited(_send(resumePartial: snapshot.partialContent));
        }
      },
    );
    _initStore();
  }

  /// D8：初始化存储并加载最近一次会话（杀进程重启后恢复）。
  Future<void> _initStore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // 移动端 / 桌面端用 SQLite（首次自动迁移旧数据），Web 仍用 SharedPreferences。
      _store = await createSessionStore(prefs);

      // 加载 App 内配置的 API（编译期 dart-define 作为默认值回退）
      _apiConfigStore = ApiConfigStore(prefs);
      final loadedApi = _apiConfigStore!.load(defaults: _defaultApiConfig);
      _settings.apiConfig = loadedApi;
      // Mock 开关随 API 配置一起持久化（Web 端现在也支持真实 API）。
      _settings.useMock = loadedApi.useMock;

      // D7：先读草稿，_loadSession() 会清掉已消费的落盘草稿。
      final draft = await _store!.loadDraft();
      final sessions = await _store!.loadAllSessions();
      if (sessions.isNotEmpty && mounted) {
        final latest = sessions.first;
        _loadSession(latest);
        _appendLog('💾 已恢复上次会话（${latest.messages.length} 条消息）');
      } else if (mounted) {
        setState(() => _storeReady = true);
      }

      // D7：进程被杀前的流式快照，冷启动时询问是否继续。
      if (draft != null && draft.canResume && mounted) {
        final l10n = AppL10n.of(context);
        final resume = await _showDraftResumeDialog(draft);
        if (resume) {
          _controller.text = l10n.resumeUserPrompt;
          unawaited(_send(resumePartial: draft.partialContent));
        } else {
          await _store!.clearDraft();
        }
      }
    } catch (e) {
      // 存储不可用时降级为无持久化，不影响主流程
      // ignore: avoid_print
      print('[SessionStore] 初始化失败: $e');
      if (mounted) setState(() => _storeReady = true);
    }
  }

  /// D8：把当前消息列表落盘。
  Future<void> _persist() async {
    final store = _store;
    if (store == null) return;
    _currentSessionId ??= DateTime.now().millisecondsSinceEpoch.toString();
    await store.saveSession(
      StoredSession(
        id: _currentSessionId!,
        messages: List<StoredMessage>.from(_messages),
        updatedAt: DateTime.now(),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    forwardLifecycleState(
      _tracker,
      state,
      partialContent: _output.toString(),
      wasStreaming: _isStreaming,
      retryAttempt: _retryAttempt,
    );

    // D7：切后台时把快照落盘，进程被系统杀掉后仍可恢复。
    final snapshot = _tracker.snapshot;
    final store = _store;
    if (snapshot != null && store != null) {
      unawaited(
        store.saveDraft(
          StoredDraft(
            sessionId: _currentSessionId ?? '',
            partialContent: snapshot.partialContent,
            wasStreaming: snapshot.wasStreaming,
            retryAttempt: snapshot.retryAttempt,
            savedAt: snapshot.savedAt,
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _appendLog(String line) {
    setState(() => _log.add(line));
  }

  Future<void> _send({String? resumePartial}) async {
    final l10n = AppL10n.of(context);
    final prompt = _controller.text.trim();
    if (prompt.isEmpty || _isStreaming) return;

    // 收起键盘：点发送按钮或回车提交后都让出屏幕空间给对话
    FocusManager.instance.primaryFocus?.unfocus();

    // Web 端也走真实 API（package:http 流式读取），不再强制 Mock。
    final useMock = _settings.useMock;

    // 关闭 Mock 却没填 Base URL / Key 时，不要发请求，先引导去设置页。
    if (!useMock && !_settings.apiConfig.isValid) {
      _appendLog('⚠️ 未配置真实 API，已拦截发送');
      await _showApiConfigRequired();
      return;
    }

    final isResume = resumePartial != null && resumePartial.isNotEmpty;
    if (isResume) {
      // 手动重试：输出区从半截内容继续，最终只落一条完整回复。
      _output
        ..clear()
        ..write(resumePartial);
    } else {
      _output.clear();
    }
    _log.clear();
    _retryStatus = null;
    _retryAttempt = 0;
    _failure = null; // D9：清除上次错误态
    _currentUsage = null; // 新一轮请求重新统计 token
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());
    _controller.clear();

    // D8：记录用户消息并落盘
    _messages.add(
      StoredMessage(role: 'user', content: prompt, timestamp: DateTime.now()),
    );
    unawaited(_persist());

    setState(() => _isStreaming = true);

    // 基础客户端
    void onUsage(TokenUsage usage) => _currentUsage = usage;
    SseChatClient base;
    if (_settings.simulateFailure != null) {
      // D9 演示：按指定类型抛错
      base = FailingMockClient(
        kind: _settings.simulateFailure!,
        onUsage: onUsage,
        replyBuilder: (_) => l10n.failingPartial,
      );
    } else if (useMock) {
      final delay = Duration(milliseconds: _settings.chunkDelayMs);
      base = _settings.simulateDrop
          ? FlakyMockSseClient(
              failAtIndex: 3,
              failCount: 1,
              chunkDelay: delay,
              onUsage: onUsage,
              replyBuilder: (_) => l10n.flakyReply,
              resumePrompt: l10n.resumePrompt,
            )
          : MockSseClient(
              chunkDelay: delay,
              onUsage: onUsage,
              replyBuilder: l10n.mockReply,
            );
    } else {
      final api = _settings.apiConfig;
      base = LlmSseClient(
        baseUrl: api.baseUrl,
        apiKey: api.apiKey,
        model: api.model,
        onUsage: onUsage,
      );
    }

    // D6：包一层重试客户端
    final SseChatClient client = RetryingSseClient(
      inner: base,
      resumePrompt: l10n.resumePrompt,
      onRetry: (event) {
        _retryAttempt = event.attempt; // D7：快照记录当前重试次数
        _appendLog('🔄 ${event.toString()}');
        setState(
          () => _retryStatus =
              '重试 ${event.attempt}/${_retryConfig.maxRetries} · '
              '已收 ${event.receivedChars} 字符',
        );
      },
    );

    // P0-1：把历史消息一起带上，支持多轮对话。
    // `_messages` 在调用前已追加当前用户消息，所以这里直接整体组装；
    // 超长历史会按字符预算从最旧的消息开始裁剪。
    // P0-3：手动重试时把半截回复作为 assistant 上下文插到当前问题之前，
    // 让模型真正接着写，而不是只收到一句「请从中断处继续」。
    final requestMessages = isResume
        ? insertResumeContext(buildChatMessages(_messages), resumePartial)
        : buildChatMessages(_messages);

    try {
      _subscription = client
          .streamChat(requestMessages)
          .listen(
            (delta) {
              // 验收点：控制台能看到逐 chunk 到达
              // ignore: avoid_print
              print('[SSE delta] ${delta.replaceAll('\n', '\\n')}');
              _output.write(delta);
              _appendLog('delta: ${_truncate(delta)}');
              setState(() {});
              // D10：流式输出时自动滚到底部
              if (_scrollController.hasClients) {
                _scrollController.jumpTo(
                  _scrollController.position.maxScrollExtent,
                );
              }
            },
            onDone: () {
              // D8：保存 assistant 回复
              _messages.add(
                StoredMessage(
                  role: 'assistant',
                  content: _output.toString(),
                  timestamp: DateTime.now(),
                  usage: _currentUsage,
                ),
              );
              unawaited(_persist());
              final usageHint = _currentUsage == null
                  ? ''
                  : ' · ${_currentUsage!.totalTokens} tokens';
              _appendLog('✅ 流结束，共 ${_output.length} 字符（已落盘）$usageHint');
              setState(() {
                _isStreaming = false;
                _retryStatus = null;
              });
            },
            onError: (Object error) {
              // D9：分类错误 → 生成错误态 UI
              final failure = _classifier.classify(
                error,
                partialContent: _output.toString(),
              );
              setState(() {
                _failure = failure;
                _isStreaming = false;
                _retryStatus = null;
              });
              _appendLog('❌ ${failure.kind.name}: ${failure.title}');
              // D8：半截内容也落盘，重启后可见
              if (_output.isNotEmpty) {
                _messages.add(
                  StoredMessage(
                    role: 'assistant',
                    content: '${l10n.interruptedPrefix}${_output.toString()}',
                    timestamp: DateTime.now(),
                    usage: _currentUsage,
                  ),
                );
                unawaited(_persist());
              }
            },
            // 错误后不再触发 onDone，避免同一段半截内容被落盘两次。
            cancelOnError: true,
          );
    } catch (e) {
      final failure = _classifier.classify(
        e,
        partialContent: _output.toString(),
      );
      setState(() {
        _failure = failure;
        _isStreaming = false;
      });
      _appendLog('❌ 连接失败: ${failure.title}');
    }
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());

    // 关键点：已生成的半截内容必须转成一条正式消息，
    // 否则 _isStreaming 变 false 后 MessageList 不再渲染它，看起来像被"删除"
    if (_output.isNotEmpty) {
      _messages.add(
        StoredMessage(
          role: 'assistant',
          content: '${AppL10n.of(context).stoppedPrefix}${_output.toString()}',
          timestamp: DateTime.now(),
        ),
      );
      unawaited(_persist());
    }

    _appendLog(_output.isEmpty ? '⏹ 手动停止' : '⏹ 手动停止，已保留 ${_output.length} 字符');
    setState(() => _isStreaming = false);
  }

  /// D9 恢复动作 1：重试 —— 用已收内容续传。
  void _retryFromFailure() {
    final partial = _failure?.partialContent ?? '';
    _appendLog('🔄 用户手动重试（保留 ${partial.length} 字符）');
    _settings.simulateFailure = null; // 清掉模拟错误，避免再次触发

    // P0-3：错误时落盘的「[生成中断] + 半截内容」只是给用户看的快照；
    // 重试成功后会用一条完整回复替代它，避免同一段内容出现两份。
    if (partial.isNotEmpty) {
      final prefix = AppL10n.of(context).interruptedPrefix;
      _messages.removeWhere(
        (m) => m.role == 'assistant' && m.content == '$prefix$partial',
      );
      unawaited(_persist());
    }

    _failure = null;
    _controller.text = AppL10n.of(context).resumeUserPrompt;
    _send(resumePartial: partial);
  }

  /// D9 恢复动作 2：降级到 Mock 模式。
  void _fallbackToMock() {
    _appendLog('🔄 降级到 Mock 模式，继续演示');
    setState(() {
      _settings.useMock = true;
      _settings.simulateFailure = null;
      _settings.simulateDrop = false;
      _failure = null;
    });
    _controller.text = AppL10n.of(context).fallbackUserPrompt;
    _send();
  }

  /// D8：清空历史会话。
  Future<void> _clearHistory() async {
    await _store?.clearAll();
    _messages.clear();
    _currentSessionId = null;
    _output.clear();
    _log.clear();
    _appendLog('🗑 历史已清空');
    setState(() {});
  }

  /// 把一条已保存会话载入当前界面。
  void _loadSession(StoredSession session) {
    _currentSessionId = session.id;
    _messages
      ..clear()
      ..addAll(session.messages);
    // 非流式状态下 _output 不显示，但保留最后一段回答便于状态提示与续传。
    _output
      ..clear()
      ..write(
        session.messages
            .where((m) => m.role == 'assistant')
            .map((m) => m.content)
            .join(),
      );
    _log.clear();
    _failure = null;
    _retryStatus = null;
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());
    setState(() => _storeReady = true);
  }

  /// 新对话：只清空当前界面，不删除已保存的历史会话。
  void _startNewChat() {
    if (_isStreaming) return;
    _subscription?.cancel();
    _subscription = null;
    _currentSessionId = null;
    _messages.clear();
    _output.clear();
    _log.clear();
    _failure = null;
    _retryStatus = null;
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());
    _controller.clear();
    setState(() {});
  }

  /// 打开历史列表，选择一条会话后载回主界面。
  Future<void> _openHistory() async {
    final selected = await Navigator.of(context).push<StoredSession>(
      MaterialPageRoute<StoredSession>(
        builder: (_) => HistoryPage(
          loadSessions: () async =>
              _store?.loadAllSessions() ?? <StoredSession>[],
          onDelete: (id) async => _store?.deleteSession(id),
        ),
      ),
    );
    if (selected != null && mounted) {
      _loadSession(selected);
      _appendLog('📂 已打开历史会话（${selected.messages.length} 条消息）');
    }
  }

  /// 冷启动时发现落盘的流式快照，询问是否续传。
  Future<bool> _showDraftResumeDialog(StoredDraft draft) async {
    final l10n = AppL10n.of(context);
    final resume = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.resumeDraftTitle),
        content: Text(
          l10n.resumeDraftBody(
            draft.partialContent.length,
            draft.savedAt
                .toLocal()
                .toString()
                .substring(0, 16)
                .replaceFirst('T', ' '),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.discard),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.resume),
          ),
        ],
      ),
    );
    return resume ?? false;
  }

  /// 真实 API 配置缺失时，拦截发送并引导用户去设置页。
  Future<void> _showApiConfigRequired() async {
    final l10n = AppL10n.of(context);
    final goSettings = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.needApiTitle),
        content: Text(l10n.needApiBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.goSettings),
          ),
        ],
      ),
    );
    if (goSettings == true && mounted) {
      await _openSettings();
    }
  }

  /// 打开解析日志二级页（SSE chunk 的可观测面）。
  void _openLogs() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LogPage(logs: List<String>.from(_log)),
      ),
    );
  }

  /// 打开二级设置页（演示配置与次要操作都在这里）。
  Future<void> _openSettings() async {
    // 只有设置页显式点「保存」才会返回 true；返回 / 侧滑丢弃修改。
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SettingsPage(
          settings: _settings,
          onClearHistory: _clearHistory,
          retryStatus: _retryStatus,
          lifecycleStatus: _lifecycleStatus,
          messageCount: _messages.length,
          storeReady: _storeReady,
        ),
      ),
    );
    if (saved == true) {
      // 以主页面为准同步 useMock（降级到 Mock 等路径也会改它），
      // 与 API 信息一起持久化（Web 端配置也单独存，互不干扰）。
      await _apiConfigStore?.save(
        _settings.apiConfig.copyWith(useMock: _settings.useMock),
      );
    }
    if (mounted) setState(() {});
  }

  String _truncate(String s) {
    const max = 12;
    return s.length > max ? '${s.substring(0, max)}…' : s;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.appTitle, overflow: TextOverflow.ellipsis),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: l10n.newChat,
            onPressed: _isStreaming ? null : _startNewChat,
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: l10n.history,
            onPressed: _isStreaming ? null : _openHistory,
          ),
          IconButton(
            icon: const Icon(Icons.article_outlined),
            tooltip: l10n.openParseLog,
            onPressed: _openLogs,
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: l10n.settings,
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 精简状态条：配置与次要操作已移到「演示设置」二级页面
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Row(
              children: [
                Icon(
                  _settings.useMock
                      ? Icons.science_outlined
                      : Icons.cloud_outlined,
                  size: 14,
                  color: Colors.grey,
                ),
                const SizedBox(width: 4),
                Text(
                  _settings.useMock ? l10n.mockMode : l10n.realApi,
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const Spacer(),
                Text(
                  l10n.messagesCount(_messages.length),
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
          // D9：错误态 UI（有错误时显示，含重试/降级按钮）
          if (_failure != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FailureView(
                failure: _failure!,
                strings: l10n,
                onRetry: _retryFromFailure,
                onFallback: _fallbackToMock,
              ),
            ),
          // 对话区：占满中间，聊天软件式布局
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        l10n.conversationTitle(_messages.length),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const Spacer(),
                      Text(
                        l10n.lazyList,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.grey,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      // D10：ListView.builder 懒加载
                      child: MessageList(
                        messages: _messages,
                        streamingText: _output.toString(),
                        isStreaming: _isStreaming,
                        controller: _scrollController,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 底部输入区：输入框 + 发送/停止，固定在页面底部（聊天软件式）
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: InputDecoration(
                      hintText: l10n.inputHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    maxLines: 1,
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: _isStreaming ? null : _send,
                  icon: const Icon(Icons.send, size: 16),
                  label: Text(l10n.send),
                  style: ElevatedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
                const SizedBox(width: 4),
                OutlinedButton.icon(
                  onPressed: _isStreaming ? _stop : null,
                  icon: const Icon(Icons.stop, size: 16),
                  label: Text(l10n.stop),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
