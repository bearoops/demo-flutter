import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:demo_flutter/session_store.dart';
import 'package:demo_flutter/sse_client.dart';

void main() {
  StoredSession makeSession(String id, {DateTime? updatedAt}) => StoredSession(
        id: id,
        updatedAt: updatedAt ?? DateTime.now(),
        messages: [
          StoredMessage(
            role: 'user',
            content: '问题 $id',
            timestamp: DateTime.now(),
          ),
          StoredMessage(
            role: 'assistant',
            content: '回复 $id',
            timestamp: DateTime.now(),
          ),
        ],
      );

  group('StoredSession JSON 序列化', () {
    test('toJson / fromJson 往返无损', () {
      final original = makeSession('s1');
      final json = jsonEncode(original.toJson());
      final restored = StoredSession.fromJson(
        jsonDecode(json) as Map<String, dynamic>,
      );

      expect(restored.id, 's1');
      expect(restored.messages.length, 2);
      expect(restored.messages.first.content, '问题 s1');
      expect(restored.messages.last.role, 'assistant');
    });

    test('timestamp 正确保留', () {
      final t = DateTime.parse('2026-12-03T10:00:00.000');
      final session = StoredSession(
        id: 's2',
        updatedAt: t,
        messages: [
          StoredMessage(role: 'user', content: 'x', timestamp: t),
        ],
      );
      final restored = StoredSession.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      );
      expect(restored.updatedAt, t);
      expect(restored.messages.first.timestamp, t);
    });
  });


    test('usage 随消息一起序列化', () {
      final session = StoredSession(
        id: 's-usage',
        updatedAt: DateTime.now(),
        messages: [
          StoredMessage(
            role: 'assistant',
            content: '回复',
            timestamp: DateTime.now(),
            usage: const TokenUsage(
              promptTokens: 12,
              completionTokens: 7,
              totalTokens: 19,
              estimated: true,
            ),
          ),
        ],
      );

      final restored = StoredSession.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      );

      expect(restored.messages.single.usage, isNotNull);
      expect(restored.messages.single.usage!.totalTokens, 19);
      expect(restored.messages.single.usage!.estimated, isTrue);
    });

    test('思考过程随消息序列化，旧数据缺省为空串', () {
      final session = StoredSession(
        id: 's-thought',
        updatedAt: DateTime.now(),
        messages: [
          StoredMessage(
            role: 'assistant',
            content: '答案',
            reasoning: '先想想',
            timestamp: DateTime.now(),
          ),
        ],
      );
      final restored = StoredSession.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      );
      expect(restored.messages.single.reasoning, '先想想');

      final legacy = StoredMessage.fromJson({
        'role': 'assistant',
        'content': '旧回复',
        'timestamp': DateTime.now().toIso8601String(),
      });
      expect(legacy.reasoning, '');
    });

  group('InMemorySessionStore 会话管理', () {
    test('保存后能加载', () async {
      final store = InMemorySessionStore();
      await store.saveSession(makeSession('s1'));

      final loaded = await store.loadSession('s1');
      expect(loaded, isNotNull);
      expect(loaded!.messages.length, 2);
    });

    test('不存在的会话返回 null', () async {
      final store = InMemorySessionStore();
      expect(await store.loadSession('不存在'), isNull);
    });

    test('loadAllSessions 按更新时间倒序', () async {
      final store = InMemorySessionStore();
      await store.saveSession(makeSession(
        'old',
        updatedAt: DateTime.parse('2026-12-01T00:00:00Z'),
      ));
      await store.saveSession(makeSession(
        'new',
        updatedAt: DateTime.parse('2026-12-03T00:00:00Z'),
      ));

      final all = await store.loadAllSessions();
      expect(all.length, 2);
      expect(all.first.id, 'new', reason: '最新的会话排前面');
    });

    test('同一 id 再次保存会覆盖（模拟持续追加消息）', () async {
      final store = InMemorySessionStore();
      await store.saveSession(makeSession('s1'));

      final updated = StoredSession(
        id: 's1',
        updatedAt: DateTime.now(),
        messages: [
          ...makeSession('s1').messages,
          StoredMessage(
            role: 'user',
            content: '追加消息',
            timestamp: DateTime.now(),
          ),
        ],
      );
      await store.saveSession(updated);

      final loaded = await store.loadSession('s1');
      expect(loaded!.messages.length, 3);
    });

    test('删除与清空', () async {
      final store = InMemorySessionStore();
      await store.saveSession(makeSession('s1'));
      await store.saveSession(makeSession('s2'));

      await store.deleteSession('s1');
      expect(await store.loadSession('s1'), isNull);
      expect((await store.loadAllSessions()).length, 1);

      await store.clearAll();
      expect(await store.loadAllSessions(), isEmpty);
    });
  });


  group('D7 流式快照落盘', () {
    test('StoredDraft JSON 往返无损', () {
      final draft = StoredDraft(
        sessionId: 's1',
        partialContent: '半截回复',
        wasStreaming: true,
        retryAttempt: 2,
        savedAt: DateTime.parse('2026-12-03T10:00:00.000'),
        reasoning: '中断前的思考',
      );

      final restored = StoredDraft.fromJson(
        jsonDecode(jsonEncode(draft.toJson())) as Map<String, dynamic>,
      );

      expect(restored.sessionId, 's1');
      expect(restored.partialContent, '半截回复');
      expect(restored.wasStreaming, isTrue);
      expect(restored.retryAttempt, 2);
      expect(restored.savedAt, draft.savedAt);
      expect(restored.reasoning, '中断前的思考');
      expect(restored.canResume, isTrue);
    });

    test('SharedPrefs 新建实例仍能读到草稿（跨重启）', () async {
      SharedPreferences.setMockInitialValues({});
      final prefsBefore = await SharedPreferences.getInstance();
      await SharedPrefsSessionStore(prefsBefore).saveDraft(
        StoredDraft(
          sessionId: 'survive',
          partialContent: '未完成的输出',
          wasStreaming: true,
          retryAttempt: 1,
          savedAt: DateTime(2026, 12, 3),
        ),
      );

      final prefsAfter = await SharedPreferences.getInstance();
      final storeAfter = SharedPrefsSessionStore(prefsAfter);
      final loaded = await storeAfter.loadDraft();

      expect(loaded, isNotNull);
      expect(loaded!.partialContent, '未完成的输出');
      expect(loaded.canResume, isTrue);

      await storeAfter.clearDraft();
      expect(await storeAfter.loadDraft(), isNull);
    });
  });

  group('D8 关键验收：杀进程重启恢复', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('SharedPrefs 新建实例仍能读到之前保存的会话（真正的跨重启）', () async {
      SharedPreferences.setMockInitialValues({});

      // "进程重启前"：写入会话
      final prefsBefore = await SharedPreferences.getInstance();
      final storeBefore = SharedPrefsSessionStore(prefsBefore);
      await storeBefore.saveSession(makeSession('survive'));

      // "进程重启后"：重新获取实例（模拟 App 重启后重新初始化）
      final prefsAfter = await SharedPreferences.getInstance();
      final storeAfter = SharedPrefsSessionStore(prefsAfter);
      final loaded = await storeAfter.loadSession('survive');

      expect(loaded, isNotNull, reason: '杀进程后会话应能恢复');
      expect(loaded!.id, 'survive');
      expect(loaded.messages.length, 2);
    });

    test('损坏的 JSON 不会导致崩溃', () async {
      SharedPreferences.setMockInitialValues({
        'chat_session_broken': '{坏掉的json',
      });
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPrefsSessionStore(prefs);

      expect(await store.loadSession('broken'), isNull);
    });
  });
}
