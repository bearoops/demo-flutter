import 'package:material_ui/material_ui.dart';

import 'session_store.dart';

/// D10：长会话消息列表（懒加载）。
///
/// 为什么不用 SingleChildScrollView + Column：
/// - Column 会一次性 build 所有子 Widget，100 条消息 = 100+ Widget 常驻
/// - ListView.builder 只 build 视口内 + cacheExtent 的项，滚动时复用
///
/// 为什么不用 itemExtent：
/// - 消息文本长度可变，固定高度会截断内容
/// - 真正的优化点是 builder 的懒加载 + 分离的 item widget（const 构造）
class MessageList extends StatelessWidget {
  final List<StoredMessage> messages;
  final String streamingText; // 正在流式生成的文本
  final bool isStreaming;
  final ScrollController? controller;

  const MessageList({
    super.key,
    required this.messages,
    required this.streamingText,
    required this.isStreaming,
    this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final itemCount = messages.length + (isStreaming ? 1 : 0);

    if (itemCount == 0) {
      return const Center(
        child: Text('（等待输入…）', style: TextStyle(fontSize: 16)),
      );
    }

    return ListView.builder(
      controller: controller,
      // 预加载区域：比默认 250 稍大，滚动更顺滑
      // Flutter 3.41+ 用 scrollCacheExtent（旧名 cacheExtent 已弃用）
      scrollCacheExtent: const ScrollCacheExtent.pixels(400),
      itemCount: itemCount,
      itemBuilder: (context, index) {
        // 最后一项且正在流式 → 显示实时生成的文本
        if (isStreaming && index == messages.length) {
          return _StreamingBubble(text: streamingText);
        }
        return _MessageBubble(message: messages[index]);
      },
    );
  }
}

/// 单条消息（无状态，可 const 优化）。
class _MessageBubble extends StatelessWidget {
  final StoredMessage message;

  const _MessageBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: isUser ? Colors.deepPurple.shade50 : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          message.content,
          style: const TextStyle(fontSize: 15),
        ),
      ),
    );
  }
}

/// 正在流式生成的消息（带光标动画提示）。
class _StreamingBubble extends StatelessWidget {
  final String text;

  const _StreamingBubble({required this.text});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: Colors.blue.shade50,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          text.isEmpty ? '生成中…' : '$text▍',
          style: const TextStyle(fontSize: 15),
        ),
      ),
    );
  }
}
