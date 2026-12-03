import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// 两种 SSE 客户端的公共接口（Dart 隐式接口）。
abstract class SseChatClient {
  Stream<String> streamChat(List<Map<String, String>> messages);
}

/// 真实 SSE 客户端：用 dart:io HttpClient 手动处理，完全控制连接生命周期。
class LlmSseClient implements SseChatClient {
  final String baseUrl;
  final String apiKey;
  final String model;
  HttpClient? _client;

  LlmSseClient({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
  });

  /// 建立 SSE 连接，返回文本 delta 流。
  /// [messages] 形如 [{'role':'user','content':'你好'}]
  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    _client?.close(force: true);
    _client = HttpClient();

    final uri = Uri.parse('$baseUrl/chat/completions');
    final request = await _client!.postUrl(uri);
    request.headers
      ..set('Authorization', 'Bearer $apiKey')
      ..set('Content-Type', 'application/json')
      ..set('Accept', 'text/event-stream');

    request.add(utf8.encode(jsonEncode({
      'model': model,
      'messages': messages,
      'stream': true,
    })));

    final response = await request.close();
    if (response.statusCode != 200) {
      final body = await response.transform(utf8.decoder).join();
      throw HttpException('SSE 请求失败 ${response.statusCode}: $body');
    }

    await for (final event in parseSseTextStream(response.transform(utf8.decoder))) {
      final delta = extractDelta(event.data);
      if (delta != null && delta.isNotEmpty) yield delta;
    }
  }

  void close() {
    _client?.close(force: true);
    _client = null;
  }
}

/// Mock SSE 客户端：无 API Key 时用它验证解析与 UI。
/// 用 StreamController 模拟服务端逐块推送，正是 Flutter 流式 UI 的标准测试手法。
class MockSseClient implements SseChatClient {
  final Duration chunkDelay;

  MockSseClient({this.chunkDelay = const Duration(milliseconds: 60)});

  @override
  Stream<String> streamChat(List<Map<String, String>> messages) async* {
    final prompt = messages.last['content'] ?? '';
    final chunks = _mockChunks(prompt);
    for (final chunk in chunks) {
      await Future<void>.delayed(chunkDelay);
      yield chunk;
    }
  }

  List<String> _mockChunks(String prompt) {
    // 模拟一段"正在生成"的回复，按词切分，验证逐字上屏效果
    final reply = '你好！你问的是「$prompt」。'
        '这是一段 Mock 流式回复，用于验证 SSE 解析与逐字渲染。'
        '每个 chunk 模拟一次服务端推送。';
    final chunks = <String>[];
    final buffer = StringBuffer();
    for (final rune in reply.runes) {
      buffer.writeCharCode(rune);
      if (buffer.length >= 2) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) chunks.add(buffer.toString());
    return chunks;
  }
}
