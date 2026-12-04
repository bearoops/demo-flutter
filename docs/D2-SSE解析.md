# D2：SSE 流式解析实现说明

> 对应 [第 1 个月执行计划](../../ios-career-upgrade/plans/第1个月执行计划.md) W1 D2。
> 目标：用 `dart:io HttpClient` 接收分块数据，按 `data:` 帧解析 JSON delta，打印到控制台。

---

## 1. 实现文件

| 文件 | 作用 |
|---|---|
| `lib/sse_client.dart` | SSE 解析核心 + 真实/Mock 客户端 |
| `lib/main.dart` | 最小验证界面（输入 → 逐字输出 + 解析日志） |
| `test/sse_client_test.dart` | 8 个单元测试（含"半行分块"关键场景） |

## 2. 关键设计决策

### 2.1 用 `dart:io HttpClient` 手动解析，不用第三方包

**原因**：SSE 流的生命周期（连接、接收、关闭、错误）需要完全控制——这正是 JD 里 "non-deterministic AI behavior" 和 "partial failure" 的工程基础。封装过度的包会在 D6/D9（断流重试、失效边界）时成为障碍。

### 2.2 核心难点：HTTP 分块会把一行切成两半

`HttpClientResponse` 是 `Stream<List<int>>`，一个 chunk 可能只有半行 JSON。实现用 `StringBuffer` 缓冲，只有遇到 `\n` 才处理完整行：

```dart
await for (final chunk in textStream) {
  buffer.write(chunk);
  while (true) {
    final newlineIndex = buffer.toString().indexOf('\n');
    if (newlineIndex == -1) break; // 行不完整，等下一个 chunk
    // 取出完整行处理...
  }
}
```

**这是面试可讲的技术点**：单元测试专门覆盖了「一个 JSON 帧切成 3 个 chunk」的场景。

### 2.3 SSE 协议细节

- 空行 = 事件分隔符 → 才 yield 一条 SseEvent
- `data:` 前缀后有一个可选空格 → 去掉
- 多行 `data:` 需拼接 → 用 `\n` join
- `: heartbeat` 注释行忽略
- 支持 CRLF（`\r\n`）换行
- 流结束时若还有未提交数据 → 补发一次

### 2.4 双客户端模式

| 客户端 | 用途 | 说明 |
|---|---|---|
| `LlmSseClient` | 真实 API（智谱/DeepSeek/OpenAI 兼容） | `dart:io HttpClient`，SSE 请求头 `Accept: text/event-stream` |
| `MockSseClient` | 无 API Key 验证 | `StreamController` 逐字推送，是 Flutter 流式 UI 的标准测试手法 |

两者都实现 `SseChatClient` 隐式接口，UI 通过开关切换。

**API Key 不入代码**：真实 API 通过 `--dart-define` 传入：
```bash
flutter run \
  --dart-define=LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4 \
  --dart-define=LLM_API_KEY=你的key \
  --dart-define=LLM_MODEL=deepseek-flash
```

## 3. 验收结果

### 3.1 静态分析
```
flutter analyze → No issues found!
```

### 3.2 单元测试（8/8 通过）
```
flutter test test/sse_client_test.dart
✓ 解析标准 SSE 帧（data + 空行分隔）
✓ 关键：一个 chunk 只有半行时能正确拼接
✓ 处理 CRLF 换行与注释/心跳行
✓ 流结束时未以空行结尾也能补发
✓ extractDelta: OpenAI 兼容格式
✓ extractDelta: [DONE] 返回 null
✓ extractDelta: 非 JSON 当纯文本
✓ MockSseClient: 能产出逐字 delta
```

### 3.3 控制台验收（运行时）
发送任意文本后，控制台应看到逐条打印：
```
[SSE delta] 你
[SSE delta] 好
[SSE delta] ！
```
这就是 D2 的验收标准：**控制台能看到逐 chunk 到达**。

## 4. 运行方式

```bash
export PATH="$HOME/flutter/bin:$PATH"
cd /Users/issuser/Documents/Repo11/demo-flutter

# Mock 模式（无需 API Key，默认）
flutter run

# 真实 API 模式
flutter run \
  --dart-define=LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4 \
  --dart-define=LLM_API_KEY=你的key
```

在界面输入任意文字 → 点「发送」→ 观察：
- 上方「输出」区逐字出现
- 下方「解析日志」列出每个 chunk
- 控制台打印 `[SSE delta]`

## 5. 与后续任务的衔接

| 后续任务 | 本模块提供的能力 |
|---|---|
| D3 逐字上屏 | `StreamBuilder` + delta 流已就绪，D3 只需打磨打字机效果 |
| D6 断流重试 | `LlmSseClient` 持有 `HttpClient`，可加重试与断点续传 |
| D9 失效边界 | `parseSseStream` 的错误处理 + `HttpException` 已预留 |
| 面试演示 | 单元测试覆盖"半行分块"——可直接讲这是移动端流式解析的真实难点 |

## 6. 已知限制（留给后续任务）

- 当前 UI 用 `setState` 全量重建，D10 需换 `ListView.builder` + `itemExtent` 优化长会话
- 未实现会话持久化（D8）
- 未实现切后台恢复（D7）
- 真实 API 的增量渲染需等 D3 接入 Markdown 组件
