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

  /// 本轮已经收到的思考过程；结束后自动折叠，与正文视觉分离。
  final String reasoningText;
  final bool reasoningDone;
  final ScrollController? controller;
  final CopyTextCallback? onCopy;
  final DeleteMessageCallback? onDelete;

  const MessageList({
    super.key,
    required this.messages,
    required this.streamingText,
    required this.isStreaming,
    this.reasoningText = '',
    this.reasoningDone = false,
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
          return _StreamingBubble(
            text: streamingText,
            reasoningText: reasoningText,
            reasoningDone: reasoningDone,
          );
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
                if (!isUser && message.reasoning.isNotEmpty)
                  _ThinkingBlock(
                    text: message.reasoning,
                    isDone: true,
                  ),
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

/// 思考过程：生成中展开，结束后自动折叠；与正文用底色 / 边框区分。
///
/// 用户可以在结束后手动展开查看，但每次「思考结束」都会回到折叠态，
/// 避免长思考把正文挤到屏幕外。
class _ThinkingBlock extends StatefulWidget {
  final String text;
  final bool isDone;

  const _ThinkingBlock({required this.text, required this.isDone});

  @override
  State<_ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<_ThinkingBlock> {
  late bool _expanded = !widget.isDone;

  @override
  void didUpdateWidget(covariant _ThinkingBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 思考刚结束 → 自动收起；之后用户手动展开不会被下一次 rebuild 打断。
    if (!oldWidget.isDone && widget.isDone && _expanded) {
      setState(() => _expanded = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppL10n.of(context);
    final status = widget.isDone ? l10n.thinkingDone : l10n.thinkingActive;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.teal.shade50,
        border: Border(
          left: BorderSide(color: Colors.teal.shade300, width: 3),
        ),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(8),
          bottomRight: Radius.circular(8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('thinking_toggle'),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(
                children: [
                  Icon(
                    Icons.lightbulb_outline,
                    size: 14,
                    color: Colors.teal.shade700,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${l10n.thinkingTitle} · $status',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.teal.shade800,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    widget.isDone
                        ? (_expanded
                            ? l10n.collapseThinking
                            : l10n.expandThinking)
                        : '',
                    style: TextStyle(fontSize: 11, color: Colors.teal.shade700),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: Colors.teal.shade700,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded && widget.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Text(
                widget.text,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: Colors.teal.shade900,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 正在流式生成的消息（带光标动画提示）。
class _StreamingBubble extends StatelessWidget {
  final String text;
  final String reasoningText;
  final bool reasoningDone;

  const _StreamingBubble({
    required this.text,
    this.reasoningText = '',
    this.reasoningDone = false,
  });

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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (reasoningText.isNotEmpty)
                _ThinkingBlock(text: reasoningText, isDone: reasoningDone),
              Text(
                text.isEmpty ? AppL10n.of(context).generating : '$text▍',
                style: const TextStyle(fontSize: 15),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
