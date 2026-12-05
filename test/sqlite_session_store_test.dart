import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:demo_flutter/session_store.dart';
import 'package:demo_flutter/sqlite_session_store.dart';
import 'package:demo_flutter/sse_client.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late SqliteSessionStore store;

  setUp(() async {
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await SqliteSessionStore.createTables(db);
    store = SqliteSessionStore(db);
  });

  tearDown(() async {
    await db.close();
  });

  StoredSession makeSession(String id, DateTime updatedAt) => StoredSession(
        id: id,
        updatedAt: updatedAt,
        messages: [
          StoredMessage(
            role: 'user',
            content: '问题 $id',
            timestamp: updatedAt,
          ),
          StoredMessage(
            role: 'assistant',
            content: '回复 $id',
            timestamp: updatedAt,
          ),
        ],
      );

  test('保存后能按 id 读取', () async {
    final session = makeSession('s1', DateTime(2026, 12, 3, 10));
    await store.saveSession(session);

    final loaded = await store.loadSession('s1');

    expect(loaded, isNotNull);
    expect(loaded!.id, 's1');
    expect(loaded.messages.length, 2);
    expect(loaded.messages.last.content, '回复 s1');
  });

  test('loadAllSessions 按更新时间倒序', () async {
    await store.saveSession(makeSession('old', DateTime(2026, 12, 1)));
    await store.saveSession(makeSession('new', DateTime(2026, 12, 3)));

    final sessions = await store.loadAllSessions();

    expect(sessions.map((s) => s.id), ['new', 'old']);
  });

  test('删除与清空', () async {
    await store.saveSession(makeSession('s1', DateTime(2026, 12, 3)));
    await store.deleteSession('s1');
    expect(await store.loadSession('s1'), isNull);

    await store.saveSession(makeSession('s2', DateTime(2026, 12, 3)));
    await store.clearAll();
    expect(await store.loadAllSessions(), isEmpty);
  });

  test('流式草稿单独存一行，clearAll 会一并清除', () async {
    final draft = StoredDraft(
      sessionId: 's1',
      partialContent: '未完成的回复',
      wasStreaming: true,
      retryAttempt: 2,
      savedAt: DateTime(2026, 12, 3, 10),
    );

    await store.saveDraft(draft);
    final loaded = await store.loadDraft();

    expect(loaded, isNotNull);
    expect(loaded!.partialContent, '未完成的回复');
    expect(loaded.canResume, isTrue);

    await store.clearAll();
    expect(await store.loadDraft(), isNull);
  });

  group('消息级增量存储', () {
    test('appendMessage 不需要先 saveSession，会自动建会话元数据', () async {
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'user',
          content: '你好',
          timestamp: DateTime(2026, 12, 3, 10),
        ),
        updatedAt: DateTime(2026, 12, 3, 10),
      );

      final loaded = await store.loadSession('s1');
      expect(loaded, isNotNull);
      expect(loaded!.messages.single.content, '你好');
      expect(loaded.updatedAt, DateTime(2026, 12, 3, 10));
    });

    test('连续追加保持写入顺序，且 updatedAt 跟随最后一条', () async {
      final base = DateTime(2026, 12, 3, 10);
      await store.appendMessage(
        's1',
        StoredMessage(role: 'user', content: '第 1 条', timestamp: base),
        updatedAt: base,
      );
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'assistant',
          content: '第 2 条',
          timestamp: base.add(const Duration(seconds: 1)),
        ),
        updatedAt: base.add(const Duration(seconds: 1)),
      );
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'user',
          content: '第 3 条',
          timestamp: base.add(const Duration(seconds: 2)),
        ),
        updatedAt: base.add(const Duration(seconds: 2)),
      );

      final loaded = await store.loadSession('s1');
      expect(
        loaded!.messages.map((m) => m.content),
        ['第 1 条', '第 2 条', '第 3 条'],
      );
      expect(loaded.updatedAt, base.add(const Duration(seconds: 2)));
    });

    test('appendMessage 不会重写已有消息（只增不改）', () async {
      await store.saveSession(makeSession('s1', DateTime(2026, 12, 3, 9)));
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'user',
          content: '追加的一条',
          timestamp: DateTime(2026, 12, 3, 10),
        ),
        updatedAt: DateTime(2026, 12, 3, 10),
      );

      final loaded = await store.loadSession('s1');
      expect(loaded!.messages.length, 3);
      expect(loaded.messages.first.content, '问题 s1');
      expect(loaded.messages.last.content, '追加的一条');
    });

    test('token 用量随消息落盘并能读回', () async {
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'assistant',
          content: '带用量的回复',
          timestamp: DateTime(2026, 12, 3, 10),
          usage: const TokenUsage(
            promptTokens: 11,
            completionTokens: 22,
            totalTokens: 33,
            estimated: true,
          ),
        ),
        updatedAt: DateTime(2026, 12, 3, 10),
      );

      final usage = (await store.loadSession('s1'))!.messages.single.usage;
      expect(usage, isNotNull);
      expect(usage!.promptTokens, 11);
      expect(usage.completionTokens, 22);
      expect(usage.totalTokens, 33);
      expect(usage.estimated, isTrue);
    });

    test('没有 usage 的消息读回时 usage 为 null', () async {
      await store.appendMessage(
        's1',
        StoredMessage(
          role: 'user',
          content: '无用量',
          timestamp: DateTime(2026, 12, 3, 10),
        ),
        updatedAt: DateTime(2026, 12, 3, 10),
      );

      expect((await store.loadSession('s1'))!.messages.single.usage, isNull);
    });

    test('思考过程随消息落盘并与正文分开', () async {
      await store.appendMessage(
        's-thought',
        StoredMessage(
          role: 'assistant',
          content: '最终答案',
          reasoning: '先列提纲',
          timestamp: DateTime(2026, 12, 3, 10),
        ),
        updatedAt: DateTime(2026, 12, 3, 10),
      );

      final message = (await store.loadSession('s-thought'))!.messages.single;
      expect(message.content, '最终答案');
      expect(message.reasoning, '先列提纲');
    });

    test('saveSession 全量覆盖会清掉旧消息行', () async {
      final base = DateTime(2026, 12, 3, 10);
      await store.appendMessage(
        's1',
        StoredMessage(role: 'user', content: 'A', timestamp: base),
        updatedAt: base,
      );
      await store.appendMessage(
        's1',
        StoredMessage(role: 'assistant', content: 'B', timestamp: base),
        updatedAt: base,
      );

      await store.saveSession(
        StoredSession(
          id: 's1',
          messages: [
            StoredMessage(role: 'user', content: '只剩这一条', timestamp: base),
          ],
          updatedAt: base,
        ),
      );

      final loaded = await store.loadSession('s1');
      expect(loaded!.messages.map((m) => m.content), ['只剩这一条']);
    });

    test('deleteSession 会同时删掉消息行', () async {
      await store.saveSession(makeSession('s1', DateTime(2026, 12, 3)));
      await store.deleteSession('s1');

      final rows = await db.query('messages', where: 'session_id = ?',
          whereArgs: ['s1']);
      expect(rows, isEmpty);
    });

    test('loadAllSessions 一次查出多条会话各自的消息', () async {
      await store.saveSession(makeSession('s1', DateTime(2026, 12, 1)));
      await store.saveSession(makeSession('s2', DateTime(2026, 12, 2)));
      await store.appendMessage(
        's2',
        StoredMessage(
          role: 'user',
          content: 's2 追加',
          timestamp: DateTime(2026, 12, 2, 12),
        ),
        updatedAt: DateTime(2026, 12, 2, 12),
      );

      final sessions = await store.loadAllSessions();
      expect(sessions.map((s) => s.id), ['s2', 's1']);
      expect(sessions.first.messages.length, 3);
      expect(sessions.first.messages.last.content, 's2 追加');
      expect(sessions.last.messages.length, 2);
    });
  });

  group('v2 → v3 迁移', () {
    test('旧 messages 表补上 reasoning 列，旧消息读回为空串', () async {
      await db.close();
      db = await databaseFactory.openDatabase(inMemoryDatabasePath);
      await db.execute('''
        CREATE TABLE sessions (
          id TEXT PRIMARY KEY,
          updated_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id TEXT NOT NULL,
          role TEXT NOT NULL,
          content TEXT NOT NULL,
          timestamp INTEGER NOT NULL,
          prompt_tokens INTEGER,
          completion_tokens INTEGER,
          total_tokens INTEGER,
          estimated INTEGER
        )
      ''');
      await db.execute('''
        CREATE TABLE draft (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          payload TEXT NOT NULL
        )
      ''');
      await db.insert('sessions', {
        'id': 'old',
        'updated_at': DateTime(2026, 12, 3, 10).millisecondsSinceEpoch,
      });
      await db.insert('messages', {
        'session_id': 'old',
        'role': 'assistant',
        'content': '旧回复',
        'timestamp': DateTime(2026, 12, 3, 10).millisecondsSinceEpoch,
      });
      store = SqliteSessionStore(db);

      await SqliteSessionStore.createTables(db);

      final columns = await db.rawQuery('PRAGMA table_info(messages)');
      expect(
        columns.any((c) => c['name'] == 'reasoning'),
        isTrue,
        reason: 'v2 库升级后应有 reasoning 列',
      );
      final old = (await store.loadSession('old'))!.messages.single;
      expect(old.content, '旧回复');
      expect(old.reasoning, '');

      await store.appendMessage(
        'old',
        StoredMessage(
          role: 'assistant',
          content: '新回复',
          reasoning: '新思考',
          timestamp: DateTime(2026, 12, 3, 11),
        ),
        updatedAt: DateTime(2026, 12, 3, 11),
      );
      expect((await store.loadSession('old'))!.messages.last.reasoning, '新思考');
    });
  });

  group('v1 整包表迁移', () {
    Future<void> createLegacyDb() async {
      await db.close();
      db = await databaseFactory.openDatabase(inMemoryDatabasePath);
      await db.execute('''
        CREATE TABLE sessions (
          id TEXT PRIMARY KEY,
          payload TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE draft (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          payload TEXT NOT NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX idx_sessions_updated_at ON sessions(updated_at DESC)',
      );
      store = SqliteSessionStore(db);
    }

    test('旧 payload 摊平成消息行后仍能完整读回', () async {
      await createLegacyDb();
      final legacy = makeSession('legacy', DateTime(2026, 12, 3, 10));
      await db.insert('sessions', {
        'id': legacy.id,
        'payload': jsonEncode(legacy.toJson()),
        'updated_at': legacy.updatedAt.millisecondsSinceEpoch,
      });

      await SqliteSessionStore.createTables(db);

      final loaded = await store.loadSession('legacy');
      expect(loaded, isNotNull);
      expect(loaded!.messages.map((m) => m.content), ['问题 legacy', '回复 legacy']);
      expect(loaded.updatedAt, DateTime(2026, 12, 3, 10));
    });

    test('迁移后继续追加消息走增量路径', () async {
      await createLegacyDb();
      final legacy = makeSession('legacy', DateTime(2026, 12, 3, 10));
      await db.insert('sessions', {
        'id': legacy.id,
        'payload': jsonEncode(legacy.toJson()),
        'updated_at': legacy.updatedAt.millisecondsSinceEpoch,
      });
      await SqliteSessionStore.createTables(db);

      await store.appendMessage(
        'legacy',
        StoredMessage(
          role: 'user',
          content: '迁移后追加',
          timestamp: DateTime(2026, 12, 3, 11),
        ),
        updatedAt: DateTime(2026, 12, 3, 11),
      );

      final loaded = await store.loadSession('legacy');
      expect(loaded!.messages.length, 3);
      expect(loaded.messages.last.content, '迁移后追加');
    });

    test('损坏的 payload 行被丢弃，不影响其他会话', () async {
      await createLegacyDb();
      final good = makeSession('good', DateTime(2026, 12, 2));
      await db.insert('sessions', {
        'id': 'good',
        'payload': jsonEncode(good.toJson()),
        'updated_at': good.updatedAt.millisecondsSinceEpoch,
      });
      await db.insert('sessions', {
        'id': 'broken',
        'payload': '{not json',
        'updated_at': DateTime(2026, 12, 3).millisecondsSinceEpoch,
      });

      await SqliteSessionStore.createTables(db);

      final sessions = await store.loadAllSessions();
      expect(sessions.map((s) => s.id), ['good']);
      expect(sessions.single.messages.length, 2);
    });

    test('重复调用 createTables 是幂等的', () async {
      await store.saveSession(makeSession('s1', DateTime(2026, 12, 3)));
      await SqliteSessionStore.createTables(db);
      await SqliteSessionStore.createTables(db);

      final loaded = await store.loadSession('s1');
      expect(loaded!.messages.length, 2);
    });
  });
}
