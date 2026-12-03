import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'retry_client.dart';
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

class _ChatPageState extends State<ChatPage> {
  final _controller = TextEditingController();
  final _output = StringBuffer();
  final _log = <String>[];

  StreamSubscription<String>? _subscription;
  bool _isStreaming = false;
  bool _useMock = true; // 默认 Mock，无需 API Key 即可验证
  bool _simulateDrop = false; // D6：是否模拟断网
  String? _retryStatus; // D6：当前重试状态（显示给用户看）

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
  void dispose() {
    _subscription?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _appendLog(String line) {
    setState(() => _log.add(line));
  }

  Future<void> _send() async {
    final prompt = _controller.text.trim();
    if (prompt.isEmpty || _isStreaming) return;

    _output.clear();
    _log.clear();
    _retryStatus = null;
    _controller.clear();
    setState(() => _isStreaming = true);

    // 基础客户端
    final SseChatClient base = _useMock
        ? (_simulateDrop
            ? FlakyMockSseClient(failAtIndex: 3, failCount: 1)
            : MockSseClient())
        : LlmSseClient(baseUrl: _baseUrl, apiKey: _apiKey, model: _model);

    // D6：包一层重试客户端
    final SseChatClient client = RetryingSseClient(
      inner: base,
      onRetry: (event) {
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
            },
            onDone: () {
              _appendLog('✅ 流结束，共 ${_output.length} 字符（内容未丢失）');
              setState(() {
                _isStreaming = false;
                _retryStatus = null;
              });
            },
            onError: (Object error) {
              if (error is RetryExhaustedException) {
                // 重试耗尽：保留已收到的半截内容
                _appendLog('❌ $error，已保留 ${error.partialContent.length} 字符');
              } else {
                _appendLog('❌ 错误: $error');
              }
              setState(() {
                _isStreaming = false;
                _retryStatus = null;
              });
            },
          );
    } catch (e) {
      _appendLog('❌ 连接失败: $e');
      setState(() => _isStreaming = false);
    }
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    _appendLog('⏹ 手动停止');
    setState(() => _isStreaming = false);
  }

  String _truncate(String s) {
    const max = 12;
    return s.length > max ? '${s.substring(0, max)}…' : s;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('SSE 解析验证 · D2'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          Row(
            children: [
              const Text('Mock'),
              Switch(
                value: _useMock,
                onChanged: _isStreaming ? null : (v) => setState(() => _useMock = v),
              ),
            ],
          ),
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
            Row(
              children: [
                ElevatedButton.icon(
                  onPressed: _isStreaming ? null : _send,
                  icon: const Icon(Icons.send),
                  label: const Text('发送'),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _isStreaming ? _stop : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('停止'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('输出：', style: Theme.of(context).textTheme.titleSmall),
            Expanded(
              flex: 3,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    _output.isEmpty ? '（等待输入…）' : _output.toString(),
                    style: const TextStyle(fontSize: 16),
                  ),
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
