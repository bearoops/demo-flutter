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
  /// 语言偏好落盘 key（与设置页「保存才生效」配合：只有保存才写）。
  static const String _languageKey = 'app_language_english';

  bool _english = false;

  @override
  void initState() {
    super.initState();
    _loadLanguage();
  }

  /// 冷启动读取上次选择的语言；存储不可用时保持默认中文。
  Future<void> _loadLanguage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final english = prefs.getBool(_languageKey) ?? false;
      if (mounted && english != _english) {
        setState(() => _english = english);
      }
    } catch (e) {
      // ignore: avoid_print
      print('[L10n] 读取语言偏好失败: $e');
    }
  }

  /// 切换语言并落盘（由设置页在「保存」时调用）。
  Future<void> _setLanguage(bool english) async {
    if (english != _english) setState(() => _english = english);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_languageKey, english);
    } catch (e) {
      // ignore: avoid_print
      print('[L10n] 保存语言偏好失败: $e');
    }
  }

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
  final _reasoning = StringBuffer(); // 思考过程：与正文分流，结束后折叠
  bool _reasoningDone = false;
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

  // 本轮请求的 token 用量（真实 API 或 Mock 估算）
  TokenUsage? _currentUsage;

  /// 是否「贴底」：只有用户本来就在底部时，新内容到达才自动滚动。
  /// 用户上翻看历史时保持不动，改为显示「跳到最新」按钮（M5）。
  bool _stickToBottom = true;

  /// 距底部多少像素以内算「贴底」。
  static const double _stickThreshold = 80;

  // 真实 API 默认值：Base URL / Key 一律由用户在设置页填写，不提供编译期回退。
  static const ApiConfig _defaultApiConfig = ApiConfig(model: 'deepseek-flash');
  ApiConfigStore? _apiConfigStore;
  static const RetryConfig _retryConfig = RetryConfig(
    maxRetries: 3,
    initialDelay: Duration(milliseconds: 400),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScrollChanged);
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
          unawaited(
            _send(
              resumePartial: snapshot.partialContent,
              resumeReasoning: snapshot.reasoning,
            ),
          );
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

      // 加载用户在设置页保存的 API 配置
      _apiConfigStore = ApiConfigStore(prefs);
      final loadedApi = _apiConfigStore!.load(defaults: _defaultApiConfig);
      _settings.apiConfig = loadedApi;
      // Mock 开关随 API 配置一起持久化（Web 端现在也支持真实 API）。
      _settings.useMock = loadedApi.useMock;

      // D7：先读草稿，_loadSession() 会清掉已消费的落盘草稿。
      final draft = await _store!.loadDraft();
      final sessions = await _store!.loadAllSessions();

      // 草稿记录了它属于哪个会话：多会话场景下必须续回那个会话，
      // 否则会把 A 会话的半截内容写进当前/最近的 B 会话（M6）。
      StoredSession? draftSession;
      if (draft != null && draft.sessionId.isNotEmpty) {
        for (final session in sessions) {
          if (session.id == draft.sessionId) {
            draftSession = session;
            break;
          }
        }
      }

      final toLoad = draftSession ?? (sessions.isEmpty ? null : sessions.first);
      if (toLoad != null && mounted) {
        _loadSession(toLoad);
        _appendLog('💾 已恢复上次会话（${toLoad.messages.length} 条消息）');
      } else if (mounted) {
        setState(() => _storeReady = true);
      }

      // D7：进程被杀前的流式快照，冷启动时询问是否继续。
      if (draft != null && draft.canResume && mounted) {
        if (draft.sessionId.isNotEmpty && draftSession == null) {
          // 草稿指向的会话已经不在了（被删 / 数据损坏）：直接丢弃，
          // 不能退化成「续到当前会话」——那会污染另一个会话的历史。
          await _store!.clearDraft();
          _appendLog('🗑 草稿所属会话已不存在，已丢弃中断快照');
        } else {
          final l10n = AppL10n.of(context);
          final resume = await _showDraftResumeDialog(draft);
          if (resume) {
            _controller.text = l10n.resumeUserPrompt;
            unawaited(
              _send(
                resumePartial: draft.partialContent,
                resumeReasoning: draft.reasoning,
              ),
            );
          } else {
            await _store!.clearDraft();
          }
        }
      }
    } catch (e) {
      // 存储不可用时降级为无持久化，不影响主流程
      // ignore: avoid_print
      print('[SessionStore] 初始化失败: $e');
      if (mounted) setState(() => _storeReady = true);
    }
  }

  /// 落盘写队列：所有存储写入串行执行。
  ///
  /// 追加消息 / 全量覆盖都是 `unawaited` 触发的，若并发执行，SQLite 里的
  /// 消息顺序可能变成「回复在问题之前」。串成一条链后写入顺序 = 调用顺序。
  Future<void> _writeQueue = Future<void>.value();

  Future<void> _enqueueWrite(Future<void> Function(SessionStore store) task) {
    final store = _store;
    if (store == null) return Future<void>.value();
    _writeQueue = _writeQueue.then((_) => task(store)).catchError(
      (Object error) {
        // ignore: avoid_print
        print('[SessionStore] 落盘失败: $error');
      },
    );
    return _writeQueue;
  }

  /// 新增一条消息：只追加一行（SQLite 增量写），不重写整条会话。
  ///
  /// 删除 / 载入 / 清空等会改变消息集合的操作仍走 [_persist] 全量覆盖。
  Future<void> _appendMessage(StoredMessage message) {
    _messages.add(message);
    final sessionId = _currentSessionId ??= _newSessionId();
    return _enqueueWrite(
      (store) => store.appendMessage(
        sessionId,
        message,
        updatedAt: DateTime.now(),
      ),
    );
  }

  String _newSessionId() => DateTime.now().millisecondsSinceEpoch.toString();

  /// D8：把当前消息列表整体落盘（删除消息、清空等场景）。
  Future<void> _persist() {
    final sessionId = _currentSessionId ??= _newSessionId();
    // 入队时快照一次，避免后续 setState 里的增删影响本次写入内容。
    final messages = List<StoredMessage>.from(_messages);
    final updatedAt = DateTime.now();
    return _enqueueWrite(
      (store) => store.saveSession(
        StoredSession(
          id: sessionId,
          messages: messages,
          updatedAt: updatedAt,
        ),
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
      reasoning: _reasoning.toString(),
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
            reasoning: snapshot.reasoning,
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

  /// 是否已经贴到底部（没有可滚动的列表也算贴底）。
  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;
    return position.maxScrollExtent - position.pixels <= _stickThreshold;
  }

  /// 滚动位置变化时更新「贴底」标记；只在跨过阈值时重建，避免滚动抖动。
  void _onScrollChanged() {
    final stick = _isNearBottom;
    if (stick == _stickToBottom) return;
    setState(() => _stickToBottom = stick);
  }

  /// 主动滚到最新一条（用户发消息、点「跳到最新」时用）。
  void _scrollToLatest({bool animate = true}) {
    if (!_stickToBottom) setState(() => _stickToBottom = true);
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    if (animate) {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  void _appendLog(String line) {
    setState(() => _log.add(line));
  }

  Future<void> _send({String? resumePartial, String? resumeReasoning}) async {
    final l10n = AppL10n.of(context);
    // 分类器带着当前语言：FailureState 的标题 / 建议由它直接产出
    final classifier = FailureClassifier(strings: l10n);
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

    final isResume = (resumePartial != null && resumePartial.isNotEmpty) ||
        (resumeReasoning != null && resumeReasoning.isNotEmpty);
    if (isResume) {
      // 手动重试：输出区从半截内容继续，思考过程也接着同一个折叠块。
      _output
        ..clear()
        ..write(resumePartial ?? '');
      if (resumeReasoning != null) {
        _reasoning
          ..clear()
          ..write(resumeReasoning);
      }
      // 一旦已有正文，就认为思考阶段已经结束。
      _reasoningDone = resumePartial != null && resumePartial.isNotEmpty;
    } else {
      _output.clear();
      _reasoning.clear();
      _reasoningDone = false;
    }
    _log.clear();
    _retryStatus = null;
    _retryAttempt = 0;
    _failure = null; // D9：清除上次错误态
    _currentUsage = null; // 新一轮请求重新统计 token
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());
    _controller.clear();

    // D8：记录用户消息并落盘（增量追加一行，不重写整条会话）
    unawaited(
      _appendMessage(
        StoredMessage(role: 'user', content: prompt, timestamp: DateTime.now()),
      ),
    );

    // 用户主动发消息：无论之前翻到哪，都拉回最新（想看到自己的消息与回复）
    _stickToBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });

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
      // 手动续传 / 冷启动续传：把已有半截内容作为续传种子
      initialPartial: resumePartial ?? '',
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

    // 思考过程走侧通道：收到片段先展开，正文开始 / 流结束时自动折叠。
    if (client is ReasoningAwareClient) {
      (client as ReasoningAwareClient).onReasoning = (text) {
        if (_reasoningDone) return;
        setState(() => _reasoning.write(text));
        _appendLog('thought: ${_truncate(text)}');
      };
    }

    // P0-1：把历史消息一起带上，支持多轮对话。
    // `_messages` 在调用前已追加当前用户消息，所以这里直接整体组装；
    // 超长历史会按字符预算从最旧的消息开始裁剪。
    // P0-3：手动续传只把半截内容交给 RetryingSseClient（initialPartial），
    // 由它统一拼「assistant partial + 续传指令」——续传上下文只有一处构造，
    // 自动重试时不会重复插入。
    final requestMessages = buildChatMessages(_messages);

    try {
      _subscription = client
          .streamChat(requestMessages)
          .listen(
            (delta) {
              // 验收点：控制台能看到逐 chunk 到达
              // ignore: avoid_print
              print('[SSE delta] ${delta.replaceAll('\n', '\\n')}');
              if (!_reasoningDone) _reasoningDone = true;
              _output.write(delta);
              _appendLog('delta: ${_truncate(delta)}');
              setState(() {});
              // D10：贴底时自动跟随；用户上翻历史时不打断阅读（M5）
              if (_stickToBottom && _scrollController.hasClients) {
                _scrollController.jumpTo(
                  _scrollController.position.maxScrollExtent,
                );
              }
            },
            onDone: () {
              // D8：保存 assistant 回复（增量追加）
              unawaited(
                _appendMessage(
                  StoredMessage(
                    role: 'assistant',
                    content: _output.toString(),
                    timestamp: DateTime.now(),
                    usage: _currentUsage,
                    reasoning: _reasoning.toString(),
                  ),
                ),
              );
              final usageHint = _currentUsage == null
                  ? ''
                  : ' · ${_currentUsage!.totalTokens} tokens';
              _appendLog('✅ 流结束，共 ${_output.length} 字符（已落盘）$usageHint');
              setState(() {
                _isStreaming = false;
                _retryStatus = null;
                _reasoningDone = true;
              });
            },
            onError: (Object error) {
              // D9：分类错误 → 生成错误态 UI
              final failure = classifier.classify(
                error,
                partialContent: _output.toString(),
              );
              setState(() {
                _failure = failure;
                _isStreaming = false;
                _retryStatus = null;
                _reasoningDone = true;
              });
              _appendLog('❌ ${failure.kind.name}: ${failure.title}');
              // D8：半截内容也落盘，重启后可见
              if (_output.isNotEmpty) {
                unawaited(
                  _appendMessage(
                    StoredMessage(
                      role: 'assistant',
                      content: '${l10n.interruptedPrefix}${_output.toString()}',
                      timestamp: DateTime.now(),
                      usage: _currentUsage,
                      reasoning: _reasoning.toString(),
                    ),
                  ),
                );
              }
            },
            // 错误后不再触发 onDone，避免同一段半截内容被落盘两次。
            cancelOnError: true,
          );
    } catch (e) {
      final failure = classifier.classify(
        e,
        partialContent: _output.toString(),
      );
      setState(() {
        _failure = failure;
        _isStreaming = false;
        _reasoningDone = true;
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
    if (_output.isNotEmpty || _reasoning.isNotEmpty) {
      unawaited(
        _appendMessage(
          StoredMessage(
            role: 'assistant',
            content: _output.isEmpty
                ? ''
                : '${AppL10n.of(context).stoppedPrefix}${_output.toString()}',
            timestamp: DateTime.now(),
            reasoning: _reasoning.toString(),
          ),
        ),
      );
    }

    _appendLog(_output.isEmpty ? '⏹ 手动停止' : '⏹ 手动停止，已保留 ${_output.length} 字符');
    setState(() {
      _isStreaming = false;
      _reasoningDone = true;
    });
  }

  /// D9 恢复动作 1：重试 —— 用已收内容续传。
  void _retryFromFailure() {
    final partial = _failure?.partialContent ?? '';
    _appendLog('🔄 用户手动重试（保留 ${partial.length} 字符）');
    _settings.simulateFailure = null; // 清掉模拟错误，避免再次触发

    // P0-3：错误时落盘的「[生成中断] + 半截内容」只是给用户看的快照；
    // 重试成功后会用一条完整回复替代它，避免同一段内容出现两份。
    _removeInterruptedSnapshot(partial);

    _failure = null;
    _controller.text = AppL10n.of(context).resumeUserPrompt;
    _send(resumePartial: partial, resumeReasoning: _reasoning.toString());
  }

  /// 去掉「[生成中断] + 半截内容」这条临时快照消息。
  ///
  /// 按**去掉状态前缀后的正文**匹配，所以出错后切换中英文
  /// （`[生成中断] ` ↔ `[Interrupted] `）依然能命中。
  ///
  /// 两条恢复路径（手动重试、Mock 降级）都必须调用：否则新回复落盘后
  /// 历史里会同时存在「半截快照」和「完整回复」，同一段内容出现两份。
  void _removeInterruptedSnapshot(String partial) {
    if (partial.isEmpty) return;
    final before = _messages.length;
    _messages.removeWhere(
      (m) => m.role == 'assistant' && stripStatusPrefix(m.content) == partial,
    );
    if (_messages.length != before) unawaited(_persist());
  }

  /// 把当前 useMock 状态落盘（设置页保存、降级到 Mock 都走这里）。
  Future<void> _saveUseMock() async {
    await _apiConfigStore?.save(
      _settings.apiConfig.copyWith(useMock: _settings.useMock),
    );
  }

  /// D9 恢复动作 2：降级到 Mock 模式。
  void _fallbackToMock() {
    // 降级前先记下这次失败留下的半截内容，稍后把它的快照消息清掉，
    // 否则 Mock 完整回复落盘后会与快照叠成两条 assistant 气泡。
    final partial = _failure?.partialContent ?? '';
    final reasoningForResume = _reasoning.toString();
    _appendLog('🔄 降级到 Mock 模式，继续演示');
    setState(() {
      _settings.useMock = true;
      _settings.simulateFailure = null;
      _settings.simulateDrop = false;
      _failure = null;
    });
    _removeInterruptedSnapshot(partial);
    // 降级切换到 Mock 也要持久化，否则重启会回到真实 API 模式
    unawaited(_saveUseMock());
    _controller.text = AppL10n.of(context).fallbackUserPrompt;
    _send(resumeReasoning: reasoningForResume);
  }

  /// 删除单条消息（长按气泡 → 删除），并同步落盘。
  void _deleteMessage(int index) {
    if (index < 0 || index >= _messages.length) return;
    setState(() => _messages.removeAt(index));
    unawaited(_persist());
  }

  /// D8：清空历史会话。
  Future<void> _clearHistory() async {
    // 走写队列，避免清空后又被排队中的追加写回来。
    await _enqueueWrite((store) => store.clearAll());
    _messages.clear();
    _currentSessionId = null;
    _output.clear();
    _reasoning.clear();
    _reasoningDone = false;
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
    _reasoning.clear();
    _reasoningDone = false;
    _log.clear();
    _failure = null;
    _retryStatus = null;
    _tracker.clearSnapshot();
    unawaited(_store?.clearDraft());
    setState(() => _storeReady = true);
    // 载入会话后定位到最新一条
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  /// 新对话：只清空当前界面，不删除已保存的历史会话。
  void _startNewChat() {
    if (_isStreaming) return;
    _subscription?.cancel();
    _subscription = null;
    _currentSessionId = null;
    _messages.clear();
    _output.clear();
    _reasoning.clear();
    _reasoningDone = false;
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
    // 语言开关也遵循「保存才生效」：设置页只改本地副本，保存时才回调。
    final l10n = AppL10n.of(context);
    final languageChanged = AppL10n.widgetOf(context).onLanguageChanged;
    // 只有设置页显式点「保存」才会返回 true；返回 / 侧滑丢弃修改。
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SettingsPage(
          settings: _settings,
          english: l10n.isEnglish,
          onLanguageChanged: (v) => languageChanged?.call(v),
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
      await _saveUseMock();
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
      // P1：桌面宽屏上内容居中，限制最大宽度，避免消息气泡拉得过长。
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
              // 对话区：占满中间，无外层卡片，保持聊天软件的干净界面
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  // D10：ListView.builder 懒加载
                  child: Stack(
                    children: [
                      MessageList(
                        messages: _messages,
                        streamingText: _output.toString(),
                        isStreaming: _isStreaming,
                        reasoningText: _reasoning.toString(),
                        reasoningDone: _reasoningDone,
                        controller: _scrollController,
                        onDelete: _deleteMessage,
                      ),
                      // 上翻历史时不再强制跟随，只给一个入口（M5）
                      if (!_stickToBottom)
                        Positioned(
                          right: 4,
                          bottom: 12,
                          child: FloatingActionButton.small(
                            tooltip: l10n.jumpToLatest,
                            onPressed: _scrollToLatest,
                            child: const Icon(Icons.arrow_downward, size: 18),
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
                    // 单个按钮按流式状态切换：空闲=发送，流式中=停止。
                    // 始终可点，避免两个按钮互斥禁用造成误触。
                    ElevatedButton.icon(
                      onPressed: _isStreaming ? _stop : _send,
                      icon: Icon(
                        _isStreaming ? Icons.stop : Icons.send,
                        size: 16,
                      ),
                      label: Text(_isStreaming ? l10n.stop : l10n.send),
                      style: ElevatedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        backgroundColor: _isStreaming
                            ? Theme.of(context).colorScheme.errorContainer
                            : null,
                        foregroundColor: _isStreaming
                            ? Theme.of(context).colorScheme.onErrorContainer
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
