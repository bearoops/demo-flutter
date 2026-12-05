import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:demo_flutter/message_list.dart';
import 'package:demo_flutter/sse_client.dart';
import 'package:demo_flutter/session_store.dart';

void main() {
  List<StoredMessage> makeMessages(int count) => List.generate(
    count,
    (i) => StoredMessage(
      role: i.isEven ? 'user' : 'assistant',
      content: '消息 $i',
      timestamp: DateTime.now(),
    ),
  );

  ui.Widget buildApp(List<StoredMessage> messages) => ui.MaterialApp(
    home: ui.Scaffold(
      body: ui.SizedBox(
        height: 400, // 固定视口，模拟手机屏幕
        child: MessageList(
          messages: messages,
          streamingText: '',
          isStreaming: false,
        ),
      ),
    ),
  );

  testWidgets('渲染 500 条消息不崩溃', (tester) async {
    await tester.pumpWidget(buildApp(makeMessages(500)));

    expect(tester.takeException(), isNull);
    expect(find.byType(MessageList), findsOneWidget);
  });

  testWidgets('关键：懒加载 —— 只构建视口内的消息，不全量构建', (tester) async {
    // 500 条消息，每条约 40px，视口 400px → 只应构建约 10-20 条
    await tester.pumpWidget(buildApp(makeMessages(500)));

    // 前几条可见
    expect(find.text('消息 0'), findsOneWidget);
    expect(find.text('消息 1'), findsOneWidget);
    expect(
      find.byType(MarkdownBody),
      findsNothing,
      reason: '纯文本回复不应引入 Markdown 渲染开销',
    );

    // 第 400 条在视口外 —— ListView.builder 不应构建它
    expect(
      find.text('消息 400'),
      findsNothing,
      reason: '懒加载生效：视口外的消息不在 widget 树中',
    );

    // ListView.builder 只挂载可见项，断言总 Text widget 数远小于 500
    final allTexts = find.byType(ui.Text);
    expect(
      allTexts.evaluate().length,
      lessThan(60),
      reason: '只构建可见区域的 widget，证明懒加载生效',
    );
  });

  testWidgets('流式消息作为最后一项显示', (tester) async {
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: ui.SizedBox(
            height: 400,
            child: MessageList(
              messages: [makeMessages(2).first],
              streamingText: '正在生成的内容▍',
              isStreaming: true,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('正在生成的内容'), findsOneWidget);
  });

  testWidgets('助手回复支持 Markdown 渲染与复制', (tester) async {
    const markdown = '```dart\nvoid main() {}\n```';
    String? copied;

    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: ui.SizedBox(
            height: 400,
            child: MessageList(
              messages: [
                StoredMessage(
                  role: 'assistant',
                  content: markdown,
                  timestamp: DateTime.now(),
                ),
              ],
              streamingText: '',
              isStreaming: false,
              onCopy: (text) async => copied = text,
            ),
          ),
        ),
      ),
    );

    expect(find.byType(MarkdownBody), findsOneWidget);

    // 复制改为长按气泡 → 菜单「复制」
    expect(find.byIcon(ui.Icons.copy), findsNothing, reason: '气泡内不再常驻复制按钮');
    // 长按气泡容器（避开 MarkdownBody 的文本选择手势竞争）
    final bubble = find.byKey(const ui.ValueKey('message_bubble_longpress'));
    await tester.longPress(bubble);
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget);
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied, markdown);
  });

  testWidgets('长按气泡菜单包含复制与删除，删除回调带正确下标', (tester) async {
    int? deletedIndex;
    final messages = [
      StoredMessage(role: 'user', content: '第一条', timestamp: DateTime.now()),
      StoredMessage(
        role: 'assistant',
        content: '第二条',
        timestamp: DateTime.now(),
      ),
    ];

    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: ui.SizedBox(
            height: 400,
            child: MessageList(
              messages: messages,
              streamingText: '',
              isStreaming: false,
              onDelete: (index) => deletedIndex = index,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 长按第二条消息（index=1）
    final bubbles = find.byKey(const ui.ValueKey('message_bubble_longpress'));
    expect(bubbles, findsNWidgets(2));
    await tester.longPress(bubbles.at(1));
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(deletedIndex, 1, reason: '应删除被长按的那条消息');
  });

  testWidgets('助手消息展示 token 用量', (tester) async {
    await tester.pumpWidget(
      buildApp([
        StoredMessage(
          role: 'assistant',
          content: '普通回复',
          timestamp: DateTime.now(),
          usage: const TokenUsage(
            promptTokens: 12,
            completionTokens: 7,
            totalTokens: 19,
          ),
        ),
      ]),
    );

    expect(find.textContaining('↑ 12'), findsOneWidget);
    expect(find.textContaining('↓ 7'), findsOneWidget);
    expect(find.textContaining('19 tokens'), findsOneWidget);
  });

  testWidgets('空列表显示占位符', (tester) async {
    await tester.pumpWidget(buildApp([]));
    expect(find.text('（等待输入…）'), findsOneWidget);
  });

  testWidgets('已保存消息的思考过程默认折叠，点开才显示正文之外的推理', (tester) async {
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: ui.SizedBox(
            height: 400,
            child: MessageList(
              messages: [
                StoredMessage(
                  role: 'assistant',
                  content: '最终答案',
                  reasoning: '先列提纲再计算',
                  timestamp: DateTime.now(),
                ),
              ],
              streamingText: '',
              isStreaming: false,
            ),
          ),
        ),
      ),
    );

    expect(find.text('先列提纲再计算'), findsNothing, reason: '思考结束后默认折叠');
    expect(find.textContaining('思考过程'), findsOneWidget);
    expect(find.text('最终答案'), findsOneWidget);

    await tester.tap(find.byKey(const ui.ValueKey('thinking_toggle')));
    await tester.pump();
    expect(find.text('先列提纲再计算'), findsOneWidget);
  });

  testWidgets('流式思考在生成时展开，思考结束后自动折叠', (tester) async {
    ui.Widget streaming(bool done) => ui.MaterialApp(
      home: ui.Scaffold(
        body: ui.SizedBox(
          height: 400,
          child: MessageList(
            messages: const [],
            streamingText: '正式回答',
            isStreaming: true,
            reasoningText: '正在推理的片段',
            reasoningDone: done,
          ),
        ),
      ),
    );

    await tester.pumpWidget(streaming(false));
    expect(find.text('正在推理的片段'), findsOneWidget, reason: '思考中保持展开');
    expect(find.textContaining('思考中'), findsOneWidget);

    await tester.pumpWidget(streaming(true));
    await tester.pump();
    expect(find.text('正在推理的片段'), findsNothing, reason: '思考结束自动折叠');
    expect(find.text('正式回答▍'), findsOneWidget);
  });

  testWidgets('滚动到末尾能加载后面的消息', (tester) async {
    final controller = ui.ScrollController();
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: ui.SizedBox(
            height: 400,
            child: MessageList(
              messages: makeMessages(500),
              streamingText: '',
              isStreaming: false,
              controller: controller,
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // 初始时最后一条不存在（视口外）
    expect(find.text('消息 499'), findsNothing);

    // 跳到列表末尾
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();

    // 末尾消息应被构建
    expect(find.text('消息 499'), findsOneWidget, reason: '滚动到末尾时才构建末尾消息，这正是懒加载');
  });
}
