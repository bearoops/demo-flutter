import 'package:material_ui/material_ui.dart';

import 'error_boundary.dart';

/// D9：错误态 UI 组件。
///
/// 三种恢复动作：
/// - 重试（canRetry）：用已收内容续传
/// - 降级（canFallback）：切到 Mock 模式继续演示
/// - 查看半截内容：展开保留的部分回复
class FailureView extends StatefulWidget {
  final FailureState failure;
  final VoidCallback onRetry;
  final VoidCallback onFallback;

  const FailureView({
    super.key,
    required this.failure,
    required this.onRetry,
    required this.onFallback,
  });

  @override
  State<FailureView> createState() => _FailureViewState();
}

class _FailureViewState extends State<FailureView> {
  bool _showDetail = false;
  bool _showPartial = false;

  IconData get _icon => switch (widget.failure.kind) {
        FailureKind.rateLimit => Icons.speed,
        FailureKind.auth => Icons.key_off,
        FailureKind.network => Icons.wifi_off,
        FailureKind.server => Icons.cloud_off,
        FailureKind.contentPolicy => Icons.gpp_bad,
        FailureKind.unknown => Icons.error_outline,
      };

  Color get _color => switch (widget.failure.kind) {
        FailureKind.auth || FailureKind.contentPolicy => Colors.orange.shade800,
        FailureKind.rateLimit || FailureKind.server => Colors.deepOrange.shade700,
        FailureKind.network => Colors.blue.shade800,
        FailureKind.unknown => Colors.red.shade800,
      };

  @override
  Widget build(BuildContext context) {
    final f = widget.failure;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _color.withValues(alpha: 0.08),
        border: Border.all(color: _color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_icon, color: _color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  f.title,
                  style: TextStyle(
                    color: _color,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(f.suggestion, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 8),

          // 恢复动作按钮
          Row(
            children: [
              if (f.canRetry)
                ElevatedButton.icon(
                  onPressed: widget.onRetry,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('重试'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              if (f.canFallback) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: widget.onFallback,
                  icon: const Icon(Icons.science_outlined, size: 16),
                  label: const Text('Mock 降级'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ],
            ],
          ),

          // 半截内容（可展开）
          if (f.partialContent != null && f.partialContent!.isNotEmpty) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => setState(() => _showPartial = !_showPartial),
              child: Row(
                children: [
                  Icon(
                    _showPartial ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                  ),
                  Text(
                    '已保留的半截内容（${f.partialContent!.length} 字符）',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            if (_showPartial)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(8),
                color: Colors.grey.shade100,
                child: Text(
                  f.partialContent!,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                ),
              ),
          ],

          // 技术细节（可展开）
          const SizedBox(height: 4),
          InkWell(
            onTap: () => setState(() => _showDetail = !_showDetail),
            child: Row(
              children: [
                Icon(
                  _showDetail ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                ),
                const Text('技术细节', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          if (_showDetail)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                f.detail,
                style: const TextStyle(
                  fontSize: 11,
                  fontFamily: 'monospace',
                  color: Colors.grey,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
