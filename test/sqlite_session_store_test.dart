import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:demo_flutter/session_store.dart';
import 'package:demo_flutter/sqlite_session_store.dart';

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
}
