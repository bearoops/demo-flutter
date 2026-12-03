// 应用冒烟测试：验证主页面简洁 + 设置页承载次要配置。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:demo_flutter/main.dart';
import 'package:demo_flutter/settings_page.dart';

void main() {
  testWidgets('主页面能渲染并发送 Mock 流', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    // 主页面只保留核心对话界面
    expect(find.text('流式 AI 对话'), findsOneWidget);
    expect(find.byType(ui.TextField), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.byIcon(ui.Icons.settings), findsOneWidget);

    // 次要配置已移出主页面
    expect(find.text('模拟断流（D6）'), findsNothing);
    expect(find.text('切后台'), findsNothing);

    // 输入并发送
    final field = find.byType(ui.TextField);
    await tester.enterText(field, '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(find.text('（等待输入…）'), findsNothing);

    // 回归：点发送后键盘应收起 —— 输入框不应再持有 primary focus
    // 注意 unfocus() 后 primaryFocus 会回退到 FocusScopeNode 而非 null，
    // 所以断言"输入框的 focusNode 不是当前焦点"更准确
    final fieldNode = field.evaluate().single.widget as ui.TextField;
    expect(
      ui.FocusManager.instance.primaryFocus == fieldNode.focusNode,
      isFalse,
      reason: '点发送后输入框应失去焦点，键盘收起',
    );
  });

  testWidgets('输出中点停止，已生成内容被保留不消失', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    // 用较长延时，保证点停止时流还在输出中
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    final slider = find.byType(ui.Slider);
    await tester.tap(slider, warnIfMissed: false);
    await tester.drag(slider, const Offset(300, 0));
    await tester.tap(find.byIcon(ui.Icons.arrow_back));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试停止');
    await tester.tap(find.text('发送'));
    await tester.pump(const Duration(milliseconds: 1700)); // 延时调到 800ms，等 2 个 chunk 到达

    // 此时正在流式中，点停止
    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();

    // 关键断言：已生成内容仍在列表中（此前会消失，因为 MessageList 只在
    // isStreaming=true 时渲染 _output，而停止后半截内容没进 _messages）
    expect(
      find.textContaining('[已停止]'),
      findsOneWidget,
      reason: '点停止后应把半截内容转成正式消息保留',
    );
  });

  testWidgets('点击设置图标进入二级页面，次要配置都在那里', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('演示设置'), findsOneWidget);
    expect(find.text('模拟断流（D6）'), findsOneWidget);
    expect(find.text('模拟错误类型（D9）'), findsOneWidget);
    expect(find.text('输出延时（D7 切后台演示）'), findsOneWidget);
    expect(find.byType(ui.Slider), findsOneWidget);

    // 清空历史在列表下方，滚动后应可见
    await tester.scrollUntilVisible(
      find.text('清空历史会话（D8）'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    expect(find.text('清空历史会话（D8）'), findsOneWidget);

    // 真实 API 配置分区：继续往下滚
    await tester.scrollUntilVisible(
      find.text('模型名'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    expect(find.text('Base URL'), findsOneWidget);
    expect(find.text('API Key'), findsOneWidget);
    expect(find.text('模型名'), findsOneWidget);
  });

  testWidgets('设置页可切换 Mock 开关并返回主页面', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    final switches = find.byType(ui.SwitchListTile);
    expect(switches, findsNWidgets(2)); // Mock 模式 + 模拟断流
    await tester.tap(switches.first); // 关掉 Mock
    await tester.pumpAndSettle();

    // 返回按钮保存配置
    await tester.tap(find.byIcon(ui.Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('真实 API'), findsOneWidget, reason: '主页面状态条应反映新配置');
  });

  testWidgets('设置页可调整输出延时，设置页内即时生效', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    // 默认 60ms，提示为"适合快速演示"
    expect(find.textContaining('每 60ms 推送一段'), findsOneWidget);

    // 拖动滑块到最右（800ms）
    final slider = find.byType(ui.Slider);
    await tester.tap(slider, warnIfMissed: false);
    await tester.drag(slider, const Offset(300, 0));
    await tester.pumpAndSettle();

    // 设置页内应即时反映新值（本地副本 setState）
    expect(find.textContaining('推送一段'), findsOneWidget);
    expect(find.textContaining('切后台观察'), findsOneWidget,
        reason: '大延时应提示适合切后台演示');
  });

  testWidgets('设置页可填写真实 API 配置，脱敏摘要即时更新', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    // 滚到 API 配置区
    await tester.scrollUntilVisible(
      find.text('模型名'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );

    // 找到 API Key 输入框（obscureText=true 的那个）
    final keyField = find.widgetWithText(ui.TextField, 'API Key');
    expect(keyField, findsOneWidget);
    await tester.enterText(keyField, 'sk-abcdefghijklmnop');
    await tester.pumpAndSettle();

    // 脱敏摘要应即时更新：前4 + 后4
    expect(find.textContaining('sk-a••••mnop'), findsOneWidget,
        reason: 'API Key 应脱敏显示');

    // 返回后配置写回（通过重新打开设置页验证）
    await tester.tap(find.byIcon(ui.Icons.arrow_back));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('模型名'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    final keyFieldAgain = find.widgetWithText(ui.TextField, 'API Key');
    expect(keyFieldAgain, findsOneWidget);
    expect(tester.widget<ui.TextField>(keyFieldAgain).controller!.text,
        'sk-abcdefghijklmnop',
        reason: '返回后配置应写回并保留');
  });

  testWidgets('iPhone 16e 尺寸下主页面按钮不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.byIcon(ui.Icons.settings), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '主页面不应有布局溢出');
  });

  testWidgets('iPhone SE 尺寸（320px）下主页面按钮仍可见', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.byIcon(ui.Icons.settings), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
