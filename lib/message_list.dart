import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';
import 'session_store.dart';

/// 复制文本回调。注入到测试里可以断言复制内容，避免依赖平台剪贴板。
typedef CopyTextCallback = Future<void> Function(String text);

/// 删除消息回调，参数是消息在列表中的下标。
typedef DeleteMessageCallback = void Function(int index);

/// 默认的剪贴板实现。
Future<void> defaultCopyText(String text) =>
    Clipboard.setData(ClipboardData(text: text));

final RegExp _markdownPattern = RegExp(
  r'(```)|(^\s{0,3}#{1,6}\s)|(^\s{0,3}[-*+]\s)|(^\s*>\s)|(\*\*[^*]+\*\*)|(__[^_]+__)|(\[[^\]]+\]\([^)]+\))',
  multiLine: true,
);

bool _looksLikeMarkdown(String text) => _markdownPattern.hasMatch(text);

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
  final CopyTextCallback? onCopy;
  final DeleteMessageCallback? onDelete;

  const MessageList({
    super.key,
    required this.messages,
    required this.streamingText,
    required this.isStreaming,
    this.controller,
    this.onCopy,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final itemCount = messages.length + (isStreaming ? 1 : 0);

    if (itemCount == 0) {
      return Center(
        child: Text(
          AppL10n.of(context).waiting,
          style: const TextStyle(fontSize: 16),
        ),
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
        return _MessageBubble(
          message: messages[index],
          index: index,
          onCopy: onCopy,
          onDelete: onDelete,
        );
      },
    );
  }
}

/// 单条消息（无状态，可 const 优化）。
class _MessageBubble extends StatelessWidget {
  final StoredMessage message;
  final int index;
  final CopyTextCallback? onCopy;
  final DeleteMessageCallback? onDelete;

  const _MessageBubble({
    required this.message,
    required this.index,
    this.onCopy,
    this.onDelete,
  });

  Future<void> _copy(BuildContext context) async {
    final text = message.content;
    if (text.isEmpty) return;
    try {
      await (onCopy ?? defaultCopyText)(text);
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(AppL10n.of(context).copied),
            duration: Duration(seconds: 1),
          ),
        );
      }
    } catch (_) {
      // 剪贴板不可用时静默失败，不打断对话。
    }
  }

  /// 长按气泡弹出「复制 / 删除」菜单。
  Future<void> _showActions(BuildContext context) async {
    final l10n = AppL10n.of(context);
    // 用长按的位置作为菜单锚点（showMenu 需要相对屏幕的坐标）。
    final box = context.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    final size = box?.size ?? Size.zero;

    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        origin.dx,
        origin.dy + size.height,
        origin.dx + size.width,
        origin.dy + size.height,
      ),
      items: [
        PopupMenuItem<String>(
          value: 'copy',
          child: Row(
            children: [
              const Icon(Icons.copy, size: 18),
              const SizedBox(width: 8),
              Text(l10n.copy),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: Row(
            children: [
              const Icon(Icons.delete_outline, size: 18),
              const SizedBox(width: 8),
              Text(l10n.delete),
            ],
          ),
        ),
      ],
    );

    if (!context.mounted) return;
    if (action == 'copy') {
      await _copy(context);
    } else if (action == 'delete') {
      onDelete?.call(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final useMarkdown = !isUser && _looksLikeMarkdown(message.content);

    // 用父级实际给的约束宽度，而不是 MediaQuery.size.width：
    // 微信等 WebView 里 MediaQuery 可能是虚拟宽度，按比例算出的气泡会撑出屏幕，
    // 导致整页出现横向滚动、右侧内容被裁。constraints.maxWidth 一定是可用宽度。
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          key: const ValueKey('message_bubble_longpress'),
          onLongPress: () => _showActions(context),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.92),
            decoration: BoxDecoration(
              color: isUser ? Colors.deepPurple.shade50 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (useMarkdown)
                  // 关闭文本选择：长按由外层 GestureDetector 接管弹出复制/删除菜单，
                  // selectable:true 会抢走长按并弹出系统文本选择工具栏。
                  MarkdownBody(
                    data: message.content,
                    selectable: false,
                    fitContent: true,
                  )
                else
                  Text(message.content, style: const TextStyle(fontSize: 15)),
                if (!isUser && message.usage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${message.usage!.estimated ? '≈' : ''}'
                      '↑ ${message.usage!.promptTokens} · '
                      '↓ ${message.usage!.completionTokens} · '
                      'Σ ${message.usage!.totalTokens} tokens',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
              ],
            ),
          ),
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
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.92),
          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            text.isEmpty ? AppL10n.of(context).generating : '$text▍',
            style: const TextStyle(fontSize: 15),
          ),
        ),
      ),
    );
  }
}
