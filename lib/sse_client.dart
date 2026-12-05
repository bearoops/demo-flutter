import 'dart:async';
import 'dart:convert';

// 平台自适应：IO 用 dart:io HttpClient，Web 用 package:http 流式读取。
// 两者共用本文件里的 SSE 解析器与 deltasFromEvents。
export 'llm_sse_client_io.dart'
    if (dart.library.js_interop) 'llm_sse_client_web.dart';

/// 一条 SSE 事件。
/// 标准 SSE 格式：
///   event: message
///   data: {"choices":[...]}
///   id: 1
///   (空行表示事件结束)
class SseEvent {
  final String data;
  final String? event;
  final String? id;

  /// SSE 规范里的 `retry:` 字段：服务端建议的重连毫秒数。
  final int? retry;

  const SseEvent({required this.data, this.event, this.id, this.retry});

  @override
  String toString() =>
      'SseEvent(event: $event, id: $id, retry: $retry, data: ${data.length} chars)';
}

/// 一次 LLM 请求的 token 用量。
///
/// [estimated] 用于区分真实 API 返回的 usage 与 Mock 的按字符估算。
class TokenUsage {
  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final bool estimated;

  const TokenUsage({
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    this.estimated = false,
  });

  factory TokenUsage.fromJson(Map<String, dynamic> json) => TokenUsage(
    promptTokens: json['promptTokens'] as int? ?? 0,
    completionTokens: json['completionTokens'] as int? ?? 0,
    totalTokens: json['totalTokens'] as int? ?? 0,
    estimated: json['estimated'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'promptTokens': promptTokens,
    'completionTokens': completionTokens,
    'totalTokens': totalTokens,
    'estimated': estimated,
  };
}

/// 从 OpenAI 兼容的 SSE data 里解析 usage。
TokenUsage? extractUsage(String data) {
  try {
    final json = jsonDecode(data) as Map<String, dynamic>;
    final usage = json['usage'];
    if (usage == null || usage is! Map<String, dynamic>) return null;
    final prompt = usage['prompt_tokens'] as int? ?? 0;
    final completion = usage['completion_tokens'] as int? ?? 0;
    final total = usage['total_tokens'] as int? ?? (prompt + completion);
    return TokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: total,
    );
  } catch (_) {
    return null;
  }
}

/// 流在收到 `[DONE]` 之前就结束了。
///
/// 真实网络里很常见：连接被中间设备正常关闭，但服务端并没有发结束帧。
/// 抛出它可以让上层 `RetryingSseClient` 走重试，而不是把半截内容当成功。
class SseIncompleteException implements Exception {
  final String message;

  const SseIncompleteException(this.message);

  @override
  String toString() => 'SseIncompleteException: $message';
}

/// 服务端在流中显式下发的 `event: error` 帧。
///
/// 有些 OpenAI 兼容接口不用 HTTP 状态码报错，而是在 SSE 里发一条
/// `event: error` + 错误 JSON。这类帧的 data 不是文本 delta，必须单独
/// 抛出，否则会被当成回复内容显示出来。
class SseServerException implements Exception {
  final String message;

  const SseServerException(this.message);

  @override
  String toString() => 'SseServerException: $message';
}

/// 把任意字节流解析成 SSE 事件流。
///
/// 关键点（D2 的技术核心）：
/// 1. HTTP 分块到达，一个 chunk 可能只有半行 —— 必须用 StringBuffer 缓冲，按换行切分
/// 2. 空行是事件分隔符 —— 遇到空行才 yield 一条完整事件
/// 3. `data:` 前缀后有一个可选空格，需去掉
/// 4. 多行 data 需拼接（用 \n 连接）
Stream<SseEvent> parseSseStream(Stream<List<int>> byteStream) async* {
  yield* parseSseTextStream(byteStream.transform(utf8.decoder));
}

/// 解析字符串流版本的 SSE（便于测试和复用 decoder 后的流）。
///
/// 覆盖 SSE 规范的边界情况：
/// - UTF-8 BOM（`\uFEFF`）：只出现在流的最开头，必须剥掉否则首个字段名带 BOM；
/// - 三种换行：`\n`、`\r\n`、CR-only `\r`（老服务器/嵌入式设备会用）；
/// - `retry:`：服务端建议的重连毫秒数，解析到 [SseEvent.retry]；
/// - 注释行（`:` 开头）与多行 `data:` 拼接。
Stream<SseEvent> parseSseTextStream(Stream<String> textStream) async* {
  final buffer = StringBuffer();
  String? event;
  String? id;
  int? retry;
  final dataLines = <String>[];
  var isFirstChunk = true;

  await for (final chunk in textStream) {
    var incoming = chunk;
    // BOM 只可能在流的第一个字符；跨 chunk 时它也在第一个 chunk 里。
    if (isFirstChunk) {
      isFirstChunk = false;
      if (incoming.startsWith('\uFEFF')) {
        incoming = incoming.substring(1);
      }
    }
    buffer.write(incoming);

    // 逐行处理；最后一行若不完整则留在 buffer 等下一个 chunk。
    // 同时识别 \n / \r\n / 单个 \r，且 CRLF 只算一个换行。
    while (true) {
      final text = buffer.toString();
      var breakIndex = -1;
      var breakLength = 0;
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        if (c == 10) {
          // \n（可能是 \r\n 的后半，此时前面的 \r 已被单独处理）
          breakIndex = i;
          breakLength = 1;
          break;
        }
        if (c == 13) {
          // \r：若是 \r\n 则吃掉两个字符，否则只吃一个（CR-only）
          breakIndex = i;
          breakLength = (i + 1 < text.length && text.codeUnitAt(i + 1) == 10)
              ? 2
              : 1;
          break;
        }
      }
      if (breakIndex == -1) break;

      final line = text.substring(0, breakIndex);
      buffer.clear();
      buffer.write(text.substring(breakIndex + breakLength));

      if (line.isEmpty) {
        // 空行 = 事件结束
        if (dataLines.isNotEmpty) {
          yield SseEvent(
            data: dataLines.join('\n'),
            event: event,
            id: id,
            retry: retry,
          );
          dataLines.clear();
          event = null;
          id = null;
          retry = null;
        }
        continue;
      }

      if (line.startsWith(':')) {
        // 注释/心跳：yield 一个不携带内容的心跳事件，
        // 让事件层 idle watchdog 能重置计时（deltasFromEvents 会忽略它）。
        yield const SseEvent(data: '', event: ':');
        continue;
      }
      final colonIndex = line.indexOf(':');
      final field = colonIndex == -1 ? line : line.substring(0, colonIndex);
      var value = colonIndex == -1 ? '' : line.substring(colonIndex + 1);
      if (value.startsWith(' ')) value = value.substring(1);

      switch (field) {
        case 'data':
          dataLines.add(value);
        case 'event':
          event = value;
        case 'id':
          id = value;
        case 'retry':
          // 非数字值按规范忽略（SSE 规定只取十进制整数）
          retry = int.tryParse(value.trim());
        // 其他字段忽略
      }
    }
  }

  // 流结束时若还有未提交的数据，补发一次
  if (dataLines.isNotEmpty) {
    yield SseEvent(
      data: dataLines.join('\n'),
      event: event,
      id: id,
      retry: retry,
    );
  }
}

/// 从一条 SSE 事件的 data 中解析出 LLM 返回的**正文** delta。
///
/// 兼容格式：
/// - OpenAI 兼容: {"choices":[{"delta":{"content":"你"}}]}
/// - 推理模型（DeepSeek R1 / o1 等）: `delta.reasoning_content` 是思考过程，
///   由 [extractReasoning] 单独取出；这里只返回 `content`，两者不再混进正文。
/// - 纯文本: 直接返回字符串内容
String? extractDelta(String data) {
  if (data == '[DONE]') return null;
  try {
    final json = jsonDecode(data) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final first = choices.first as Map<String, dynamic>;
    final delta = first['delta'] as Map<String, dynamic>?;
    if (delta == null) return null;
    return delta['content'] as String?;
  } catch (_) {
    // 非 JSON：当作纯文本处理
    return data;
  }
}

/// 取出推理模型的思考片段（与正文分流）。
///
/// 只在 JSON 的 `delta.reasoning_content` 里找；纯文本 / usage 帧返回 null。
String? extractReasoning(String data) {
  if (data == '[DONE]') return null;
  try {
    final json = jsonDecode(data) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final first = choices.first as Map<String, dynamic>;
    final delta = first['delta'] as Map<String, dynamic>?;
    if (delta == null) return null;
    return delta['reasoning_content'] as String?;
  } catch (_) {
    return null;
  }
}

/// 从 `event: error` 帧的 data 里取出可读错误信息。
/// 兼容 OpenAI 的 `{"error":{"message":"..."}}` 与纯文本两种形式。
String _readableError(String data) {
  try {
    final json = jsonDecode(data);
    if (json is Map<String, dynamic>) {
      final error = json['error'];
      if (error is Map<String, dynamic>) {
        return error['message'] as String? ?? error.toString();
      }
      return json['message'] as String? ?? json['error'] as String? ?? data;
    }
  } catch (_) {
    // 非 JSON：原样当纯文本错误
  }
  return data;
}

/// 把 SSE 事件流转换成纯文本 delta 流，并负责结束与空闲判定。
///
/// - [idleTimeout]：连续多久没有新事件就抛 `TimeoutException`；
///   真实网络里「连接还在、但服务端不再推数据」比直接断网更常见。
///   `:` 心跳注释会被解析器 yield 成心跳事件，在这里重置计时但不输出内容。
/// - [requireDoneSignal]：流结束时是否必须见过 `[DONE]`。
///   OpenAI 兼容接口会发 `data: [DONE]`，缺失时抛 [SseIncompleteException]，
///   交给上层重试；个别不发送结束帧的供应商可以关掉这个检查。
Stream<String> deltasFromEvents(
  Stream<SseEvent> events, {
  Duration? idleTimeout,
  bool requireDoneSignal = true,
  void Function(TokenUsage usage)? onUsage,
  void Function(String reasoning)? onReasoning,
}) async* {
  var sawDone = false;
  final source = idleTimeout == null ? events : events.timeout(idleTimeout);

  await for (final event in source) {
    // 心跳事件：只用于重置 idle watchdog，不向外输出。
    if (event.event == ':') continue;
    // 服务端显式错误帧：不能当 delta 显示，交给上层分类重试
    if (event.event == 'error') {
      throw SseServerException(_readableError(event.data));
    }
    if (event.data.trim() == '[DONE]') {
      sawDone = true;
      break;
    }
    // usage 通常在最后一个 data 帧里，且没有 choices。
    final usage = extractUsage(event.data);
    if (usage != null) onUsage?.call(usage);
    // 推理内容走独立回调，UI 才能把它折叠成「思考过程」区块；
    // 不再像旧版那样在 content 为空时回退成正文（H：正文/思考混在一起）。
    final reasoning = extractReasoning(event.data);
    if (reasoning != null && reasoning.isNotEmpty) {
      onReasoning?.call(reasoning);
    }
    final delta = extractDelta(event.data);
    if (delta != null && delta.isNotEmpty) yield delta;
  }

  if (requireDoneSignal && !sawDone) {
    throw const SseIncompleteException('SSE 流在收到 [DONE] 前结束');
  }
}

/// 两种 SSE 客户端的公共接口（Dart 隐式接口）。
abstract class SseChatClient {
  Stream<String> streamChat(List<Map<String, String>> messages);
}

/// 能把 `reasoning_content` 单独上报给 UI 的客户端。
///
/// 思考过程不混进 [SseChatClient.streamChat] 的正文流，避免重试续传时
/// 被当成回答内容反复发送；实现者用它把片段转发到 UI 的折叠区块。
abstract class ReasoningAwareClient {
  void Function(String reasoning)? onReasoning;
}

/// Mock SSE 客户端：无 API Key 时用它验证解析与 UI。
/// 用 StreamController 模拟服务端逐块推送，正是 Flutter 流式 UI 的标准测试手法。
class MockSseClient implements SseChatClient, ReasoningAwareClient {
  final Duration chunkDelay;
  final void Function(TokenUsage usage)? onUsage;
  final String Function(String prompt)? replyBuilder;

  /// 演示/测试推理模型：先上报一段思考内容，再开始正文流。
  final String Function(String prompt)? reasoningBuilder;
  @override
  void Function(String reasoning)? onReasoning;

  MockSseClient({
    this.chunkDelay = const Duration(milliseconds: 60),
    this.onUsage,
    this.replyBuilder,
    this.reasoningBuilder,
    this.onReasoning,
  });

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    final prompt = messages.last['content'] ?? '';
    final reasoning = reasoningBuilder?.call(prompt);
    if (reasoning != null && reasoning.isNotEmpty) {
      onReasoning?.call(reasoning);
    }
    final reply = replyBuilder?.call(prompt) ?? _mockReply(prompt);
    final chunks = _splitChunks(reply, 2);
    for (final chunk in chunks) {
      await Future<void>.delayed(chunkDelay);
      yield chunk;
    }
    // Mock 没有真实 tokenizer，用字符数近似，UI 会显示「≈」。
    onUsage?.call(
      TokenUsage(
        promptTokens: prompt.length,
        completionTokens: reply.length,
        totalTokens: prompt.length + reply.length,
        estimated: true,
      ),
    );
  }

  String _mockReply(String prompt) =>
      '你好！你问的是「$prompt」。'
      '这是一段 Mock 流式回复，用于验证 SSE 解析与逐字渲染。'
      '每个 chunk 模拟一次服务端推送。';

  List<String> _splitChunks(String text, int size) {
    final chunks = <String>[];
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      buffer.writeCharCode(rune);
      if (buffer.length >= size) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) chunks.add(buffer.toString());
    return chunks;
  }
}
