import 'package:material_ui/material_ui.dart';

import 'session_store.dart';

/// 历史会话列表页。
///
/// 点某条会话会把它作为返回值 pop 回主页面；删除会调用 [onDelete] 后刷新列表。
class HistoryPage extends StatefulWidget {
  final Future<List<StoredSession>> Function() loadSessions;
  final Future<void> Function(String id) onDelete;

  const HistoryPage({
    super.key,
    required this.loadSessions,
    required this.onDelete,
  });

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late List<StoredSession> _sessions;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final sessions = await widget.loadSessions();
    if (mounted) {
      setState(() {
        _sessions = sessions;
        _loading = false;
      });
    }
  }

  Future<void> _delete(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这条会话？'),
        content: const Text('删除后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.onDelete(id);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史会话'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _sessions.isEmpty
              ? const Center(child: Text('暂无历史会话'))
              : ListView.builder(
                  itemCount: _sessions.length,
                  itemBuilder: (context, index) {
                    final session = _sessions[index];
                    return ListTile(
                      title: Text(
                        _preview(session),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${session.messages.length} 条消息 · ${_formatTime(session.updatedAt)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onTap: () => Navigator.of(context).pop(session),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: '删除会话',
                        onPressed: () => _delete(session.id),
                      ),
                    );
                  },
                ),
    );
  }

  String _preview(StoredSession session) {
    if (session.messages.isEmpty) return '空会话';
    final text = session.messages.last.content.replaceAll(RegExp(r'\s+'), ' ');
    return text.length > 40 ? '${text.substring(0, 40)}…' : text;
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal().toString();
    return local.length >= 16 ? local.substring(0, 16).replaceFirst('T', ' ') : local;
  }
}
