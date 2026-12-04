import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// 解析日志二级页面（D2 的可观测面）。
///
/// 设计动机：主页面保持聊天软件的干净布局（消息列表 + 底部输入），
/// 调试用的 chunk 解析日志移到二级页面，需要演示 SSE 解析时再打开。
class LogPage extends StatelessWidget {
  final List<String> logs;

  const LogPage({super.key, required this.logs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.parseLogTitle),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: logs.isEmpty
          ? Center(child: Text(l10n.noLogsYet))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: logs.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '${index + 1}. ${logs[index]}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
    );
  }
}
