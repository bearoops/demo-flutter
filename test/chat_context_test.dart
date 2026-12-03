import 'package:flutter_test/flutter_test.dart';

import 'package:demo_flutter/chat_context.dart';
import 'package:demo_flutter/session_store.dart';

StoredMessage user(String content) =>
    StoredMessage(role: 'user', content: content, timestamp: DateTime(2026));

StoredMessage assistant(String content) => StoredMessage(
      role: 'assistant',
      content: content,
      timestamp: DateTime(2026),
    );

void main() {
  group('buildChatMessages', () {
    test('空历史时只返回 system prompt', () {
      final messages = buildChatMessages([]);

      expect(messages, hasLength(1));
      expect(messages.single['role'], 'system');
      expect(messages.single['content'], defaultSystemPrompt);
    });

    test('system prompt 永远在第一位，历史按顺序保留', () {
      final messages = buildChatMessages([
        user('第一问'),
        assistant('第一答'),
        user('第二问'),
      ]);

      expect(messages.map((m) => m['role']), ['system', 'user', 'assistant', 'user']);
      expect(messages[1]['content'], '第一问');
      expect(messages[2]['content'], '第一答');
      expect(messages[3]['content'], '第二问');
    });

    test('清洗 [生成中断] / [已停止] 展示前缀', () {
      final messages = buildChatMessages([
        user('写个排序'),
        assistant('[生成中断] 已生成的一半'),
        user('继续'),
        assistant('[已停止] 用户主动停止的内容'),
      ]);

      expect(messages[2]['content'], '已生成的一半');
      expect(messages[4]['content'], '用户主动停止的内容');
    });

    test('跳过空白消息', () {
      final messages = buildChatMessages([
        user('   '),
        assistant(''),
        user('有效问题'),
      ]);

      expect(messages.map((m) => m['content']), [defaultSystemPrompt, '有效问题']);
    });

    test('超出预算时丢弃最旧消息，但保留最后一条', () {
      final messages = buildChatMessages(
        [
          user('a' * 100),
          assistant('b' * 100),
          user('c' * 100),
          assistant('d' * 100),
          user('last'),
        ],
        maxChars: 250,
      );

      // 从最新往回取：last + d + c = 204 字符，再加 b 会超预算。
      expect(messages.map((m) => m['content']), [
        defaultSystemPrompt,
        'c' * 100,
        'd' * 100,
        'last',
      ]);
    });

    test('裁剪后如果以 assistant 开头，丢掉它', () {
      final messages = buildChatMessages(
        [
          assistant('没有对应问题的旧回答'),
          user('新问题'),
        ],
        maxChars: 1000,
      );

      expect(messages.map((m) => m['role']), ['system', 'user']);
      expect(messages.last['content'], '新问题');
    });

    test('systemPrompt 为空时不插入 system 消息', () {
      final messages = buildChatMessages(
        [user('你好')],
        systemPrompt: '',
      );

      expect(messages, hasLength(1));
      expect(messages.single['role'], 'user');
    });
  });

  group('insertResumeContext', () {
    test('把半截回复插到当前 user 消息之前', () {
      final base = [
        {'role': 'system', 'content': 'system'},
        {'role': 'user', 'content': '上一问'},
        {'role': 'assistant', 'content': '上一答'},
        {'role': 'user', 'content': '请从中断处继续'},
      ];

      final result = insertResumeContext(base, '半截回复');

      expect(result.map((m) => m['role']), [
        'system',
        'user',
        'assistant',
        'assistant',
        'user',
      ]);
      expect(result[3]['content'], '半截回复');
      expect(result.last['content'], '请从中断处继续');
    });

    test('不修改传入的列表', () {
      final base = [
        {'role': 'user', 'content': '问题'},
      ];

      insertResumeContext(base, '半截');

      expect(base, hasLength(1));
    });

    test('partial 为空时原样返回', () {
      final base = [
        {'role': 'user', 'content': '问题'},
      ];

      final result = insertResumeContext(base, '   ');

      expect(result, base);
    });
  });
}
