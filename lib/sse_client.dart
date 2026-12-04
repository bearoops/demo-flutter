import 'dart:async';
import 'dart:convert';

// 平台自适应：IO 用 dart:io HttpClient，Web 用 package:http 流式读取。
// 两者共用本文件里的 SSE 解析器与 deltasFromEvents。
export 'llm_sse_client_io.dart' if (dart.library.js_interop) 'llm_sse_client_web.dart';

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

  const SseEvent({required this.data, this.event, this.id});

  @override
  String toString() => 'SseEvent(event: $event, id: $id, data: ${data.length} chars)';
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
    final total = usage['total_tokens'] as int? ??
        (prompt + completion);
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

/// 把任意字节流解析成 SSE 事件流。
///
/// 关键点（D2 的技术核心）：
/// 1. HTTP 分块到达，一个 chunk 可能只有半行 —— 必须用 StringBuffer 缓冲，按换行切分
/// 2. 空行是事件分隔符 —— 遇到空行才 yield 一条完整事件
/// 3. `data:` 前缀后有一个可选空格，需去掉
/// 4. 多行 data 需拼接（用 \n 连接）
Stream<SseEvent> parseSseStream(Stream<List<int>> byteStream) async* {
  yield* parseSseTextStream(
    byteStream.transform(utf8.decoder),
  );
}

/// 解析字符串流版本的 SSE（便于测试和复用 decoder 后的流）。
Stream<SseEvent> parseSseTextStream(Stream<String> textStream) async* {
  final buffer = StringBuffer();
  String? event;
  String? id;
  final dataLines = <String>[];

  await for (final chunk in textStream) {
    buffer.write(chunk);

    // 逐行处理；最后一行若不完整则留在 buffer 等下一个 chunk
    while (true) {
      final text = buffer.toString();
      final newlineIndex = text.indexOf('\n');
      if (newlineIndex == -1) break;

      var line = text.substring(0, newlineIndex);
      buffer.clear();
      buffer.write(text.substring(newlineIndex + 1));
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);

      if (line.isEmpty) {
        // 空行 = 事件结束
        if (dataLines.isNotEmpty) {
          yield SseEvent(
            data: dataLines.join('\n'),
            event: event,
            id: id,
          );
          dataLines.clear();
          event = null;
          id = null;
        }
        continue;
      }

      if (line.startsWith(':')) continue; // 注释/心跳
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
        // 其他字段（retry 等）忽略
      }
    }
  }

  // 流结束时若还有未提交的数据，补发一次
  if (dataLines.isNotEmpty) {
    yield SseEvent(data: dataLines.join('\n'), event: event, id: id);
  }
}

/// 从一条 SSE 事件的 data 中解析出 LLM 返回的文本 delta。
///
/// 兼容两种常见格式：
/// - OpenAI 兼容: {"choices":[{"delta":{"content":"你"}}]}
/// - 纯文本: 直接返回字符串内容
String? extractDelta(String data) {
  if (data == '[DONE]') return null;
  try {
    final json = jsonDecode(data) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final first = choices.first as Map<String, dynamic>;
    final delta = first['delta'] as Map<String, dynamic>?;
    return delta?['content'] as String?;
  } catch (_) {
    // 非 JSON：当作纯文本处理
    return data;
  }
}

/// 把 SSE 事件流转换成纯文本 delta 流，并负责结束与空闲判定。
///
/// - [idleTimeout]：连续多久没有新事件就抛 `TimeoutException`；
///   真实网络里「连接还在、但服务端不再推数据」比直接断网更常见。
/// - [requireDoneSignal]：流结束时是否必须见过 `[DONE]`。
///   OpenAI 兼容接口会发 `data: [DONE]`，缺失时抛 [SseIncompleteException]，
///   交给上层重试；个别不发送结束帧的供应商可以关掉这个检查。
Stream<String> deltasFromEvents(
  Stream<SseEvent> events, {
  Duration? idleTimeout,
  bool requireDoneSignal = true,
  void Function(TokenUsage usage)? onUsage,
}) async* {
  var sawDone = false;
  final source = idleTimeout == null ? events : events.timeout(idleTimeout);

  await for (final event in source) {
    if (event.data.trim() == '[DONE]') {
      sawDone = true;
      break;
    }
    // usage 通常在最后一个 data 帧里，且没有 choices。
    final usage = extractUsage(event.data);
    if (usage != null) onUsage?.call(usage);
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

/// Mock SSE 客户端：无 API Key 时用它验证解析与 UI。
/// 用 StreamController 模拟服务端逐块推送，正是 Flutter 流式 UI 的标准测试手法。
class MockSseClient implements SseChatClient {
  final Duration chunkDelay;
  final void Function(TokenUsage usage)? onUsage;
  final String Function(String prompt)? replyBuilder;

  MockSseClient({
    this.chunkDelay = const Duration(milliseconds: 60),
    this.onUsage,
    this.replyBuilder,
  });

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    final prompt = messages.last['content'] ?? '';
    final reply = replyBuilder?.call(prompt) ?? _mockReply(prompt);
    final chunks = _splitChunks(reply, 2);
    for (final chunk in chunks) {
      await Future<void>.delayed(chunkDelay);
      yield chunk;
    }
    // Mock 没有真实 tokenizer，用字符数近似，UI 会显示「≈」。
    onUsage?.call(TokenUsage(
      promptTokens: prompt.length,
      completionTokens: reply.length,
      totalTokens: prompt.length + reply.length,
      estimated: true,
    ));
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
