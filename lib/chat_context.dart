import 'session_store.dart';

/// 发送给大模型的默认 system prompt。
///
/// 放在这里而不是散落在 UI 里，方便单测与后续做成可配置项。
const String defaultSystemPrompt =
    '你是一个运行在 Flutter 演示 App 中的 AI 助手。'
    '回答简洁、准确；涉及代码时使用 Markdown 代码块。';

/// 默认上下文预算（字符数，粗算，不是 token）。
///
/// Demo 不做 tokenizer，用字符数控制请求体大小：
/// 超出预算时从最旧的消息开始丢弃，始终保留最后一条（当前问题）。
const int defaultMaxContextChars = 6000;

/// 把持久化的消息历史组装成 OpenAI 兼容的 `messages` 数组。
///
/// 设计要点：
/// 1. system prompt 永远在第一位；
/// 2. 按时间顺序保留 user / assistant 轮次；
/// 3. 清洗 UI 状态前缀（`[生成中断]`、`[已停止]`），避免把展示标记发给模型；
/// 4. 超出 [maxChars] 时从最旧的消息开始丢弃，保证请求体不会无限增长；
/// 5. 裁剪后如果以 assistant 开头，丢掉它，保证对话从 user 开始。
List<Map<String, String>> buildChatMessages(
  List<StoredMessage> history, {
  String systemPrompt = defaultSystemPrompt,
  int maxChars = defaultMaxContextChars,
}) {
  final normalized = <Map<String, String>>[];
  for (final message in history) {
    final content = _stripStatusPrefix(message.content).trim();
    if (content.isEmpty) continue;
    normalized.add({
      'role': message.role == 'assistant' ? 'assistant' : 'user',
      'content': content,
    });
  }

  // 从最新往回取，直到超出预算；最后一条永远保留。
  final kept = <Map<String, String>>[];
  var used = 0;
  for (final message in normalized.reversed) {
    final length = message['content']!.length;
    if (kept.isNotEmpty && used + length > maxChars) break;
    kept.add(message);
    used += length;
  }
  final ordered = kept.reversed.toList();

  // 裁剪可能把一轮对话的 user 丢掉，只留下 assistant；从 user 开始更稳。
  while (ordered.isNotEmpty && ordered.first['role'] == 'assistant') {
    ordered.removeAt(0);
  }

  return [
    if (systemPrompt.trim().isNotEmpty)
      {'role': 'system', 'content': systemPrompt.trim()},
    ...ordered,
  ];
}

/// 手动重试时，把半截回复作为 assistant 上下文插到当前 user 消息之前。
///
/// 这样模型能真正「接着写」，而不是只收到一句「请从中断处继续」。
/// 输入列表不会被修改，返回新列表。
List<Map<String, String>> insertResumeContext(
  List<Map<String, String>> messages,
  String partial,
) {
  if (partial.trim().isEmpty || messages.isEmpty) {
    return List<Map<String, String>>.from(messages);
  }

  final result = List<Map<String, String>>.from(messages);
  final last = result.removeLast();
  result.add({'role': 'assistant', 'content': partial});
  result.add(last);
  return result;
}

/// 去掉 UI 层加在内容前面的状态标记，模型只需要正文。
String _stripStatusPrefix(String content) {
  const prefixes = [
    '[生成中断] ',
    '[已停止] ',
    '[Interrupted] ',
    '[Stopped] ',
  ];
  for (final prefix in prefixes) {
    if (content.startsWith(prefix)) {
      return content.substring(prefix.length);
    }
  }
  return content;
}
