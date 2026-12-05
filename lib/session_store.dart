import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'sse_client.dart';

/// 一条持久化消息。
class StoredMessage {
  final String role; // user / assistant
  final String content;
  final DateTime timestamp;
  final TokenUsage? usage;

  /// 推理模型的思考过程，与正文分开保存；UI 结束后折叠显示。
  /// 旧数据没有这个字段，读取时按空串处理。
  final String reasoning;

  const StoredMessage({
    required this.role,
    required this.content,
    required this.timestamp,
    this.usage,
    this.reasoning = '',
  });

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        'timestamp': timestamp.toIso8601String(),
        if (usage != null) 'usage': usage!.toJson(),
        if (reasoning.isNotEmpty) 'reasoning': reasoning,
      };

  factory StoredMessage.fromJson(Map<String, dynamic> json) => StoredMessage(
        role: json['role'] as String,
        content: json['content'] as String,
        timestamp: DateTime.parse(json['timestamp'] as String),
        usage: json['usage'] is Map<String, dynamic>
            ? TokenUsage.fromJson(json['usage'] as Map<String, dynamic>)
            : null,
        reasoning: json['reasoning'] as String? ?? '',
      );

  @override
  String toString() => '[$role] ${content.substring(0, content.length.clamp(0, 20))}';
}

/// 一个完整会话（D8 落盘单位）。
class StoredSession {
  final String id;
  final List<StoredMessage> messages;
  final DateTime updatedAt;

  const StoredSession({
    required this.id,
    required this.messages,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'messages': messages.map((m) => m.toJson()).toList(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory StoredSession.fromJson(Map<String, dynamic> json) => StoredSession(
        id: json['id'] as String,
        messages: (json['messages'] as List<dynamic>)
            .map((m) => StoredMessage.fromJson(m as Map<String, dynamic>))
            .toList(),
        updatedAt: DateTime.parse(json['updatedAt'] as String),
      );
}

/// D7：流式中断快照（落盘，进程被杀也能恢复）。
class StoredDraft {
  final String sessionId;
  final String partialContent;
  final bool wasStreaming;
  final int retryAttempt;
  final DateTime savedAt;

  /// 中断时已经收到的思考内容，续传后仍归同一个折叠区块。
  final String reasoning;

  const StoredDraft({
    required this.sessionId,
    required this.partialContent,
    required this.wasStreaming,
    required this.retryAttempt,
    required this.savedAt,
    this.reasoning = '',
  });

  bool get canResume => wasStreaming && partialContent.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'sessionId': sessionId,
        'partialContent': partialContent,
        'wasStreaming': wasStreaming,
        'retryAttempt': retryAttempt,
        'savedAt': savedAt.toIso8601String(),
        'reasoning': reasoning,
      };

  factory StoredDraft.fromJson(Map<String, dynamic> json) => StoredDraft(
        sessionId: json['sessionId'] as String? ?? '',
        partialContent: json['partialContent'] as String? ?? '',
        wasStreaming: json['wasStreaming'] as bool? ?? false,
        retryAttempt: json['retryAttempt'] as int? ?? 0,
        savedAt: DateTime.tryParse(json['savedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        reasoning: json['reasoning'] as String? ?? '',
      );
}

/// 会话存储抽象（便于测试与替换实现）。
abstract class SessionStore {
  Future<void> saveSession(StoredSession session);

  /// 增量追加一条消息（SQLite 实现不会重写整条会话）。
  Future<void> appendMessage(
    String sessionId,
    StoredMessage message, {
    required DateTime updatedAt,
  });

  Future<StoredSession?> loadSession(String id);
  Future<List<StoredSession>> loadAllSessions();
  Future<void> deleteSession(String id);

  /// D7：流式快照单独落盘，与会话消息解耦。
  Future<void> saveDraft(StoredDraft draft);
  Future<StoredDraft?> loadDraft();
  Future<void> clearDraft();

  Future<void> clearAll();
}

/// 基于 shared_preferences 的实现。
///
/// 设计决策：
/// - 用 JSON 字符串存整个会话（简单、可读、无需数据库）
/// - 每个会话一个 key，另用一个索引 key 记录所有会话 id
/// - 写入用 [SharedPreferences.setString]，异步但不阻塞 UI
class SharedPrefsSessionStore implements SessionStore {
  static const String _indexKey = 'chat_sessions_index';
  static const String _draftKey = 'chat_stream_draft';
  final SharedPreferences _prefs;

  SharedPrefsSessionStore(this._prefs);

  String _keyFor(String id) => 'chat_session_$id';

  @override
  Future<void> saveSession(StoredSession session) async {
    await _prefs.setString(_keyFor(session.id), jsonEncode(session.toJson()));
    await _addToIndex(session.id);
  }

  @override
  Future<void> appendMessage(
    String sessionId,
    StoredMessage message, {
    required DateTime updatedAt,
  }) async {
    // Web / 无 SQLite 环境仍整包读写；SQLite 实现才是真正增量写入。
    final existing = await loadSession(sessionId);
    final session = existing ??
        StoredSession(id: sessionId, messages: const [], updatedAt: updatedAt);
    await saveSession(StoredSession(
      id: sessionId,
      messages: [...session.messages, message],
      updatedAt: updatedAt,
    ));
  }

  @override
  Future<StoredSession?> loadSession(String id) async {
    final raw = _prefs.getString(_keyFor(id));
    if (raw == null) return null;
    try {
      return StoredSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      // 数据损坏时返回 null，不崩溃
      return null;
    }
  }

  @override
  Future<List<StoredSession>> loadAllSessions() async {
    final ids = _indexIds;
    final sessions = <StoredSession>[];
    for (final id in ids) {
      final session = await loadSession(id);
      if (session != null) sessions.add(session);
    }
    // 按更新时间倒序
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  @override
  Future<void> deleteSession(String id) async {
    await _prefs.remove(_keyFor(id));
    final ids = _indexIds..remove(id);
    await _prefs.setStringList(_indexKey, ids);
  }

  @override
  Future<void> saveDraft(StoredDraft draft) async {
    await _prefs.setString(_draftKey, jsonEncode(draft.toJson()));
  }

  @override
  Future<StoredDraft?> loadDraft() async {
    final raw = _prefs.getString(_draftKey);
    if (raw == null) return null;
    try {
      return StoredDraft.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clearDraft() async {
    await _prefs.remove(_draftKey);
  }

  @override
  Future<void> clearAll() async {
    for (final id in _indexIds) {
      await _prefs.remove(_keyFor(id));
    }
    await _prefs.remove(_indexKey);
    await clearDraft();
  }

  List<String> get _indexIds => _prefs.getStringList(_indexKey) ?? [];

  Future<void> _addToIndex(String id) async {
    final ids = _indexIds;
    if (!ids.contains(id)) {
      ids.add(id);
      await _prefs.setStringList(_indexKey, ids);
    }
  }
}

/// 内存实现（单元测试用，无 Flutter 依赖）。
class InMemorySessionStore implements SessionStore {
  final Map<String, StoredSession> _sessions = {};
  StoredDraft? _draft;

  @override
  Future<void> saveSession(StoredSession session) async {
    _sessions[session.id] = session;
  }

  @override
  Future<void> appendMessage(
    String sessionId,
    StoredMessage message, {
    required DateTime updatedAt,
  }) async {
    final existing = _sessions[sessionId];
    _sessions[sessionId] = StoredSession(
      id: sessionId,
      messages: [...?existing?.messages, message],
      updatedAt: updatedAt,
    );
  }

  @override
  Future<StoredSession?> loadSession(String id) async => _sessions[id];

  @override
  Future<List<StoredSession>> loadAllSessions() async {
    final list = _sessions.values.toList();
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Future<void> deleteSession(String id) async => _sessions.remove(id);

  @override
  Future<void> saveDraft(StoredDraft draft) async => _draft = draft;

  @override
  Future<StoredDraft?> loadDraft() async => _draft;

  @override
  Future<void> clearDraft() async => _draft = null;

  @override
  Future<void> clearAll() async {
    _sessions.clear();
    _draft = null;
  }
}
