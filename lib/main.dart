import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'error_boundary.dart';
import 'failure_view.dart';
import 'lifecycle.dart';
import 'message_list.dart';
import 'retry_client.dart';
import 'session_store.dart';
import 'sse_client.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flutter AI Chat · D2 SSE 解析',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      home: const ChatPage(),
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
  bool _useMock = true; // 默认 Mock，无需 API Key 即可验证
  bool _simulateDrop = false; // D6：是否模拟断网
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
  FailureKind? _simulateFailure; // 演示用：模拟特定错误类型
  static const FailureClassifier _classifier = FailureClassifier();

  // 真实 API 配置通过 dart run 传入（不写入代码，避免 key 进仓库）：
  // flutter run --dart-define=LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4 \
  //             --dart-define=LLM_API_KEY=xxx \
  //             --dart-define=LLM_MODEL=glm-4-flash
  static const String _baseUrl = String.fromEnvironment('LLM_BASE_URL');
  static const String _apiKey = String.fromEnvironment('LLM_API_KEY');
  static const String _model = String.fromEnvironment('LLM_MODEL', defaultValue: 'glm-4-flash');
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
        // 回前台且有快照：提示用户流式会话可恢复
        setState(() => _lifecycleStatus =
            '回到前台 · 已恢复 ${snapshot.partialContent.length} 字符'
            '${snapshot.wasStreaming ? '（原会话在后台中断）' : ''}');
        _appendLog('🔄 切后台恢复：${snapshot.partialContent.length} 字符');
      },
    );
    _initStore();
  }

  /// D8：初始化存储并加载最近一次会话（杀进程重启后恢复）。
  Future<void> _initStore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _store = SharedPrefsSessionStore(prefs);
      final sessions = await _store!.loadAllSessions();
      if (sessions.isNotEmpty && mounted) {
        final latest = sessions.first;
        setState(() {
          _currentSessionId = latest.id;
          _messages
            ..clear()
            ..addAll(latest.messages);
          _output
            ..clear()
            ..write(latest.messages
                .where((m) => m.role == 'assistant')
                .map((m) => m.content)
                .join());
          _storeReady = true;
        });
        _appendLog('💾 已恢复上次会话（${latest.messages.length} 条消息）');
      } else if (mounted) {
        setState(() => _storeReady = true);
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
    await store.saveSession(StoredSession(
      id: _currentSessionId!,
      messages: List<StoredMessage>.from(_messages),
      updatedAt: DateTime.now(),
    ));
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

  Future<void> _send({bool keepOutput = false}) async {
    final prompt = _controller.text.trim();
    if (prompt.isEmpty || _isStreaming) return;

    if (!keepOutput) _output.clear();
    _log.clear();
    _retryStatus = null;
    _retryAttempt = 0;
    _failure = null; // D9：清除上次错误态
    _tracker.clearSnapshot();
    _controller.clear();

    // D8：记录用户消息并落盘
    _messages.add(StoredMessage(
      role: 'user',
      content: prompt,
      timestamp: DateTime.now(),
    ));
    unawaited(_persist());

    setState(() => _isStreaming = true);

    // 基础客户端
    SseChatClient base;
    if (_simulateFailure != null) {
      // D9 演示：按指定类型抛错
      base = FailingMockClient(kind: _simulateFailure!);
    } else if (_useMock) {
      base = _simulateDrop
          ? FlakyMockSseClient(failAtIndex: 3, failCount: 1)
          : MockSseClient();
    } else {
      base = LlmSseClient(baseUrl: _baseUrl, apiKey: _apiKey, model: _model);
    }

    // D6：包一层重试客户端
    final SseChatClient client = RetryingSseClient(
      inner: base,
      onRetry: (event) {
        _retryAttempt = event.attempt; // D7：快照记录当前重试次数
        _appendLog('🔄 ${event.toString()}');
        setState(() => _retryStatus = '重试 ${event.attempt}/${_retryConfig.maxRetries} · '
            '已收 ${event.receivedChars} 字符');
      },
    );

    try {
      _subscription = client
          .streamChat([
            {'role': 'user', 'content': prompt},
          ])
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
                _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
              }
            },
            onDone: () {
              // D8：保存 assistant 回复
              _messages.add(StoredMessage(
                role: 'assistant',
                content: _output.toString(),
                timestamp: DateTime.now(),
              ));
              unawaited(_persist());
              _appendLog('✅ 流结束，共 ${_output.length} 字符（已落盘）');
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
                _messages.add(StoredMessage(
                  role: 'assistant',
                  content: '[生成中断] ${_output.toString()}',
                  timestamp: DateTime.now(),
                ));
                unawaited(_persist());
              }
            },
          );
    } catch (e) {
      final failure = _classifier.classify(e, partialContent: _output.toString());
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
    _appendLog('⏹ 手动停止');
    setState(() => _isStreaming = false);
  }

  /// D9 恢复动作 1：重试 —— 用已收内容续传。
  void _retryFromFailure() {
    final partial = _failure?.partialContent ?? '';
    _appendLog('🔄 用户手动重试（保留 ${partial.length} 字符）');
    _simulateFailure = null; // 清掉模拟错误，避免再次触发
    _failure = null;
    // 保留已收内容，重新发起续传请求
    _controller.text = '请从中断处继续';
    _send(keepOutput: true);
  }

  /// D9 恢复动作 2：降级到 Mock 模式。
  void _fallbackToMock() {
    _appendLog('🔄 降级到 Mock 模式，继续演示');
    setState(() {
      _useMock = true;
      _simulateFailure = null;
      _simulateDrop = false;
      _failure = null;
    });
    _controller.text = '降级后继续生成';
    _send();
  }

  /// 模拟切后台 → 回前台（演示用，真机切后台走同样的 didChangeAppLifecycleState）。
  void _simulateBackground() {
    _tracker.handleStateChange(
      AppLifecycleState.paused,
      partialContent: _output.toString(),
      wasStreaming: _isStreaming,
      retryAttempt: _retryAttempt,
    );
    // 模拟短暂停留后恢复 —— onResume 回调会显示"已恢复 N 字符"提示
    Future<void>.delayed(const Duration(milliseconds: 800), () {
      if (!mounted) return;
      _tracker.handleStateChange(
        AppLifecycleState.resumed,
        partialContent: _output.toString(),
        wasStreaming: false, // 后台期间连接已断，恢复时按"已中断"处理
        retryAttempt: _retryAttempt,
      );
    });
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

  String _truncate(String s) {
    const max = 12;
    return s.length > max ? '${s.substring(0, max)}…' : s;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          '流式 AI 对话',
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Mock', style: TextStyle(fontSize: 11)),
              const SizedBox(width: 2),
              SizedBox(
                width: 40,
                child: Switch(
                  value: _useMock,
                  onChanged: _isStreaming ? null : (v) => setState(() => _useMock = v),
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _useMock
                          ? 'Mock 模式：本地逐字推送，无需 API Key'
                          : '真实 API：${_baseUrl.isEmpty ? '未配置 LLM_BASE_URL' : _baseUrl}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (_useMock)
                      Row(
                        children: [
                          const Text('模拟断网（D6）',
                              style: TextStyle(fontSize: 12)),
                          Switch(
                            value: _simulateDrop,
                            onChanged: _isStreaming
                                ? null
                                : (v) => setState(() => _simulateDrop = v),
                          ),
                        ],
                      ),
                    if (_retryStatus != null)
                      Text(
                        _retryStatus!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.orange,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    if (_lifecycleStatus != null)
                      Text(
                        _lifecycleStatus!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.blue,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    // D9：模拟错误类型下拉
                    Row(
                      children: [
                        const Text('模拟错误(D9)', style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButton<FailureKind?>(
                            value: _simulateFailure,
                            isDense: true,
                            isExpanded: true, // 窄屏下自适应宽度，避免内部 Row 溢出
                            hint: const Text('不模拟', style: TextStyle(fontSize: 12)),
                            items: [
                              const DropdownMenuItem<FailureKind?>(
                                value: null,
                                child: Text('不模拟', style: TextStyle(fontSize: 12)),
                              ),
                              ...FailureKind.values.map((k) => DropdownMenuItem<FailureKind?>(
                                    value: k,
                                    child: Text(k.name, style: const TextStyle(fontSize: 12)),
                                  )),
                            ],
                            onChanged: _isStreaming
                                ? null
                                : (v) => setState(() => _simulateFailure = v),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      _storeReady
                          ? '💾 会话持久化已启用 · ${_messages.length} 条消息'
                          : '💾 存储初始化中…',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(
                hintText: '输入一句话，观察逐字输出',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _send(),
            ),
            const SizedBox(height: 12),
            // 用 Wrap 替代 Row：窄屏（如 iPhone SE）自动换行，避免右侧溢出
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: _isStreaming ? null : _send,
                  icon: const Icon(Icons.send),
                  label: const Text('发送'),
                ),
                OutlinedButton.icon(
                  onPressed: _isStreaming ? _stop : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('停止'),
                ),
                OutlinedButton.icon(
                  onPressed: _simulateBackground,
                  icon: const Icon(Icons.airplane_ticket),
                  label: const Text('切后台(D7)'),
                ),
                IconButton(
                  onPressed: _isStreaming ? null : _clearHistory,
                  icon: const Icon(Icons.delete_outline),
                  tooltip: '清空历史(D8)',
                ),
              ],
            ),
            // D9：错误态 UI（有错误时显示，含重试/降级按钮）
            if (_failure != null)
              FailureView(
                failure: _failure!,
                onRetry: _retryFromFailure,
                onFallback: _fallbackToMock,
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text('对话（${_messages.length} 条）：',
                    style: Theme.of(context).textTheme.titleSmall),
                const Spacer(),
                const Text('长列表懒加载', style: TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
            Expanded(
              flex: 3,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                // D10：ListView.builder 懒加载，替代 SingleChildScrollView
                child: MessageList(
                  messages: _messages,
                  streamingText: _output.toString(),
                  isStreaming: _isStreaming,
                  controller: _scrollController,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text('解析日志（每个 chunk）：',
                style: Theme.of(context).textTheme.titleSmall),
            Expanded(
              flex: 2,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.builder(
                  itemCount: _log.length,
                  itemBuilder: (context, index) => Text(
                    '${index + 1}. ${_log[index]}',
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
