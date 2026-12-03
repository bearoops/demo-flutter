import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'session_store.dart';

/// SQLite 版会话存储（iOS / Android / macOS / Linux）。
///
/// 与 SharedPrefsSessionStore 实现同一个 [SessionStore] 接口，
/// 但把每条会话作为一行存，避免长会话时反复整包读写 SharedPreferences。
class SqliteSessionStore implements SessionStore {
  final Database _db;

  const SqliteSessionStore(this._db);

  static Future<SqliteSessionStore> open({
    String databaseName = 'ai_chat.db',
  }) async {
    final dbPath = await getDatabasesPath();
    final db = await openDatabase(
      p.join(dbPath, databaseName),
      version: 1,
      onCreate: createTables,
    );
    return SqliteSessionStore(db);
  }

  static Future<void> createTables(Database db, [int version = 1]) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS draft (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sessions_updated_at ON sessions(updated_at DESC)',
    );
  }

  @override
  Future<void> saveSession(StoredSession session) async {
    await _db.insert(
      'sessions',
      {
        'id': session.id,
        'payload': jsonEncode(session.toJson()),
        'updated_at': session.updatedAt.millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<StoredSession?> loadSession(String id) async {
    final rows = await _db.query('sessions', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return _parseSession(rows.first['payload'] as String?);
  }

  @override
  Future<List<StoredSession>> loadAllSessions() async {
    final rows = await _db.query('sessions', orderBy: 'updated_at DESC');
    return rows
        .map((row) => _parseSession(row['payload'] as String?))
        .whereType<StoredSession>()
        .toList();
  }

  @override
  Future<void> deleteSession(String id) async {
    await _db.delete('sessions', where: 'id = ?', whereArgs: [id]);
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
    await _db.delete('sessions');
    await clearDraft();
  }

  Future<void> close() => _db.close();

  StoredSession? _parseSession(String? raw) {
    if (raw == null) return null;
    try {
      return StoredSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}
