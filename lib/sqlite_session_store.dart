import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'session_store.dart';
import 'sse_client.dart';

/// SQLite 版会话存储（iOS / Android / macOS / Linux）。
///
/// 与 SharedPrefsSessionStore 实现同一个 [SessionStore] 接口，但做了两件事：
///
/// 1. **消息级存储**：`sessions` 只存元数据（id + updated_at），每条消息在
///    `messages` 表里单独一行。追加一条消息 = insert 一行 + update 一行，
///    不再像旧版那样把整条会话序列化成 JSON 重写一遍（长会话下写入量从
///    O(会话长度) 降到 O(1)）。
/// 2. **两次查询组装**：[loadAllSessions] 用「会话表 + 消息表各查一次」
///    再按 session_id 分组，避免逐条会话查消息的 N+1。
class SqliteSessionStore implements SessionStore {
  /// 当前表结构版本。
  ///
  /// v1：`sessions(id, payload, updated_at)` 整包 JSON。
  /// v2：`sessions(id, updated_at)` + `messages(...)` 消息级。
  /// v3：`messages.reasoning` 单独存思考过程（正文仍是不可变主体）。
  static const int schemaVersion = 3;

  final Database _db;

  const SqliteSessionStore(this._db);

  static Future<SqliteSessionStore> open({
    String databaseName = 'ai_chat.db',
  }) async {
    final dbPath = await getDatabasesPath();
    final db = await openDatabase(
      p.join(dbPath, databaseName),
      version: schemaVersion,
      onCreate: createTables,
      // v1 → v2 摊平旧 payload；v2 → v3 补 reasoning 列。
      onUpgrade: (db, oldVersion, newVersion) => createTables(db, newVersion),
    );
    return SqliteSessionStore(db);
  }

  /// 建表 / 升级（公开供测试直接调用）。
  ///
  /// 内部会先检测是否存在 v1 的 `payload` 列：有则把旧数据摊平成消息行，
  /// 因此 `onCreate` / `onUpgrade` 都能安全复用同一个入口。
  static Future<void> createTables(
    Database db, [
    int version = schemaVersion,
  ]) async {
    if (await _hasLegacyPayloadColumn(db)) {
      await _migrateLegacySessions(db);
      return;
    }
    await _createSchema(db);
    // v2 的库已经存在：CREATE IF NOT EXISTS 不会补列，需要显式升级。
    if (!await _hasColumn(db, 'messages', 'reasoning')) {
      await db.execute(
        "ALTER TABLE messages ADD COLUMN reasoning TEXT NOT NULL DEFAULT ''",
      );
    }
  }

  static Future<bool> _hasColumn(
    Database db,
    String table,
    String column,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    return columns.any((c) => c['name'] == column);
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        reasoning TEXT NOT NULL DEFAULT '',
        timestamp INTEGER NOT NULL,
        prompt_tokens INTEGER,
        completion_tokens INTEGER,
        total_tokens INTEGER,
        estimated INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS draft (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sessions_updated_at '
      'ON sessions(updated_at DESC)',
    );
    // 会话内按自增 id 顺序读取，即写入顺序。
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_messages_session '
      'ON messages(session_id, id)',
    );
  }

  /// v1 的 `sessions` 表是否还带 `payload` 列。
  static Future<bool> _hasLegacyPayloadColumn(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(sessions)');
    return columns.any((column) => column['name'] == 'payload');
  }

  /// v1 → v2：把整包 JSON 摊平成消息行。
  ///
  /// 旧表数据量很小（会话数 × 单会话），先读进内存再重建表，逻辑最直白；
  /// 损坏的行直接丢弃，不让一次迁移失败卡死启动。
  static Future<void> _migrateLegacySessions(Database db) async {
    final legacyRows = await db.query('sessions');
    final sessionRows = <String, Map<String, Object?>>{};
    final messageRows = <Map<String, Object?>>[];

    for (final row in legacyRows) {
      final raw = row['payload'];
      if (raw is! String) continue;
      final StoredSession session;
      try {
        session = StoredSession.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      } catch (_) {
        continue;
      }
      sessionRows[session.id] = {
        'id': session.id,
        'updated_at':
            (row['updated_at'] as int?) ??
            session.updatedAt.millisecondsSinceEpoch,
      };
      for (final message in session.messages) {
        messageRows.add(_messageRow(session.id, message));
      }
    }

    await db.execute('DROP TABLE IF EXISTS sessions');
    await _createSchema(db);

    if (sessionRows.isEmpty) return;
    final batch = db.batch();
    for (final row in sessionRows.values) {
      batch.insert('sessions', row, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final row in messageRows) {
      batch.insert('messages', row);
    }
    await batch.commit(noResult: true);
  }

  static Map<String, Object?> _messageRow(
    String sessionId,
    StoredMessage message,
  ) {
    final usage = message.usage;
    return {
      'session_id': sessionId,
      'role': message.role,
      'content': message.content,
      'reasoning': message.reasoning,
      'timestamp': message.timestamp.millisecondsSinceEpoch,
      'prompt_tokens': usage?.promptTokens,
      'completion_tokens': usage?.completionTokens,
      'total_tokens': usage?.totalTokens,
      'estimated': usage == null ? null : (usage.estimated ? 1 : 0),
    };
  }

  static StoredMessage _messageFromRow(Map<String, Object?> row) {
    final prompt = row['prompt_tokens'] as int?;
    final completion = row['completion_tokens'] as int?;
    final total = row['total_tokens'] as int?;
    final hasUsage = prompt != null || completion != null || total != null;
    return StoredMessage(
      role: row['role'] as String? ?? 'user',
      content: row['content'] as String? ?? '',
      reasoning: row['reasoning'] as String? ?? '',
      timestamp: DateTime.fromMillisecondsSinceEpoch(
        row['timestamp'] as int? ?? 0,
      ),
      usage: hasUsage
          ? TokenUsage(
              promptTokens: prompt ?? 0,
              completionTokens: completion ?? 0,
              totalTokens: total ?? 0,
              estimated: (row['estimated'] as int? ?? 0) == 1,
            )
          : null,
    );
  }

  @override
  Future<void> saveSession(StoredSession session) async {
    await _db.transaction((txn) async {
      await txn.insert(
        'sessions',
        {
          'id': session.id,
          'updated_at': session.updatedAt.millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      // 全量覆盖：先清掉旧消息行再批量插入（删改单条消息走这条路径）。
      await txn.delete(
        'messages',
        where: 'session_id = ?',
        whereArgs: [session.id],
      );
      if (session.messages.isEmpty) return;
      final batch = txn.batch();
      for (final message in session.messages) {
        batch.insert('messages', _messageRow(session.id, message));
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> appendMessage(
    String sessionId,
    StoredMessage message, {
    required DateTime updatedAt,
  }) async {
    final timestamp = updatedAt.millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      final updated = await txn.update(
        'sessions',
        {'updated_at': timestamp},
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      // 首条消息时元数据行还不存在，补一行。
      if (updated == 0) {
        await txn.insert('sessions', {
          'id': sessionId,
          'updated_at': timestamp,
        });
      }
      await txn.insert('messages', _messageRow(sessionId, message));
    });
  }

  @override
  Future<StoredSession?> loadSession(String id) async {
    final rows = await _db.query(
      'sessions',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.isEmpty) return null;
    final messageRows = await _db.query(
      'messages',
      where: 'session_id = ?',
      whereArgs: [id],
      orderBy: 'id ASC',
    );
    return StoredSession(
      id: id,
      messages: messageRows.map(_messageFromRow).toList(),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        rows.first['updated_at'] as int? ?? 0,
      ),
    );
  }

  @override
  Future<List<StoredSession>> loadAllSessions() async {
    final sessionRows = await _db.query('sessions', orderBy: 'updated_at DESC');
    if (sessionRows.isEmpty) return const [];
    // 一次取出全部消息再分组，避免逐条会话查一次（N+1）。
    final messageRows = await _db.query(
      'messages',
      orderBy: 'session_id ASC, id ASC',
    );
    final grouped = <String, List<StoredMessage>>{};
    for (final row in messageRows) {
      final sessionId = row['session_id'] as String? ?? '';
      grouped.putIfAbsent(sessionId, () => []).add(_messageFromRow(row));
    }
    return sessionRows.map((row) {
      final id = row['id'] as String? ?? '';
      return StoredSession(
        id: id,
        messages: grouped[id] ?? const [],
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          row['updated_at'] as int? ?? 0,
        ),
      );
    }).toList();
  }

  @override
  Future<void> deleteSession(String id) async {
    await _db.transaction((txn) async {
      await txn.delete('sessions', where: 'id = ?', whereArgs: [id]);
      await txn.delete('messages', where: 'session_id = ?', whereArgs: [id]);
    });
  }

  @override
  Future<void> saveDraft(StoredDraft draft) async {
    await _db.insert(
      'draft',
      {'id': 1, 'payload': jsonEncode(draft.toJson())},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<StoredDraft?> loadDraft() async {
    final rows = await _db.query('draft', where: 'id = ?', whereArgs: [1]);
    if (rows.isEmpty) return null;
    final raw = rows.first['payload'] as String?;
    if (raw == null) return null;
    try {
      return StoredDraft.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clearDraft() async {
    await _db.delete('draft', where: 'id = ?', whereArgs: [1]);
  }

  @override
  Future<void> clearAll() async {
    await _db.transaction((txn) async {
      await txn.delete('messages');
      await txn.delete('sessions');
      await txn.delete('draft');
    });
  }

  Future<void> close() => _db.close();
}
