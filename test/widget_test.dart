// 应用冒烟测试：验证主页面简洁 + 设置页承载次要配置。
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:demo_flutter/history_page.dart';
import 'package:demo_flutter/log_page.dart';
import 'package:demo_flutter/message_list.dart';
import 'package:demo_flutter/session_store.dart';
import 'package:demo_flutter/main.dart';
import 'package:demo_flutter/settings_page.dart';

void main() {
  // 语言偏好现在会落盘：每个用例前清一次，避免上一个用例存下的语言
  // （英文）污染后面的断言。需要预置数据的用例在体内再覆盖一次。
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('主页面能渲染并发送 Mock 流', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    // 主页面只保留核心对话界面
    expect(find.text('流式 AI 对话'), findsOneWidget);
    expect(find.byType(ui.TextField), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsNothing, reason: '空闲时单按钮只显示发送');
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
    await tester.scrollUntilVisible(
      slider,
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    await tester.tap(slider, warnIfMissed: false);
    await tester.drag(slider, const Offset(300, 0));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试停止');
    await tester.tap(find.text('发送'));
    await tester.pump(
      const Duration(milliseconds: 1700),
    ); // 延时调到 800ms，等 2 个 chunk 到达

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
    tester.view.physicalSize = const ui.Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
    expect(switches, findsNWidgets(3)); // 语言 + Mock 模式 + 模拟断流
    await tester.tap(switches.at(1)); // 关掉 Mock
    await tester.pumpAndSettle();

    // 保存按钮写回配置
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    // 状态条已移除，改为重开设置页检查开关值
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ui.SwitchListTile>(find.byType(ui.SwitchListTile).at(1))
          .value,
      isFalse,
      reason: '保存后 Mock 开关应为关闭',
    );
  });

  testWidgets('设置页可调整输出延时，设置页内即时生效', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    // 默认 60ms，提示为"适合快速演示"
    expect(find.textContaining('每 60ms 推送一段'), findsOneWidget);

    // 拖动滑块到最右（800ms）
    final slider = find.byType(ui.Slider);
    await tester.scrollUntilVisible(
      slider,
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    await tester.tap(slider, warnIfMissed: false);
    await tester.drag(slider, const Offset(300, 0));
    await tester.pumpAndSettle();

    // 设置页内应即时反映新值（本地副本 setState）
    expect(find.textContaining('推送一段'), findsOneWidget);
    expect(
      find.textContaining('切后台观察'),
      findsOneWidget,
      reason: '大延时应提示适合切后台演示',
    );
  });

  testWidgets('设置页可填写真实 API 配置，脱敏摘要即时更新', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
    expect(
      find.textContaining('sk-a••••mnop'),
      findsOneWidget,
      reason: 'API Key 应脱敏显示',
    );

    // 点保存后配置写回（通过重新打开设置页验证）
    await tester.tap(find.text('保存'));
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
    expect(
      tester.widget<ui.TextField>(keyFieldAgain).controller!.text,
      'sk-abcdefghijklmnop',
      reason: '返回后配置应写回并保留',
    );
  });

  testWidgets('iPhone 16e 尺寸下主页面按钮不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsNothing, reason: '空闲时单按钮只显示发送');
    expect(find.byIcon(ui.Icons.settings), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '主页面不应有布局溢出');
  });

  testWidgets('iPhone SE 尺寸（320px）下主页面按钮仍可见', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsNothing, reason: '空闲时单按钮只显示发送');
    expect(find.byIcon(ui.Icons.settings), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('错误后手动重试：半截内容只保留一条，不重复', (WidgetTester tester) async {
    // 清掉其它用例留下的会话，避免历史消息污染断言。
    SharedPreferences.setMockInitialValues({});

    // 用高一点的视口，保证消息气泡在懒加载列表的可见区域内。
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    // 设置页选择「模拟错误类型 = unknown」，让第一次请求必然失败。
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟错误类型（D9）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('unknown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试重试');
    await tester.tap(find.text('发送'));

    // 等自动重试耗尽（400 + 800 + 1600ms）并出现错误卡片。
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget, reason: '错误卡片应提供重试按钮');
    expect(find.textContaining('[生成中断]'), findsOneWidget);

    // 手动重试：应移除中断消息，最终只留一条完整回复。
    await tester.tap(find.text('重试'));
    // Mock 按 60ms/块输出，等它完整跑完，避免测试结束时还有 Timer。
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.textContaining('[生成中断]'),
      findsNothing,
      reason: '重试成功后不应再保留中断消息',
    );
    expect(
      find.textContaining('这是一段先生成的内容'),
      findsOneWidget,
      reason: '半截内容应只出现在最终回复里，不能出现两份',
    );
  });

  testWidgets('错误后 Mock 降级：半截快照被清掉，不与新回复叠加', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    // 模拟一次必然失败的请求（未知错误不可重试，直接进错误卡片）
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟错误类型（D9）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('unknown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试降级');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('[生成中断]'), findsOneWidget);

    // Mock 降级：应先清掉中断快照，再跑一次完整回复
    await tester.tap(find.text('Mock 降级'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.textContaining('[生成中断]'),
      findsNothing,
      reason: '降级后不应再保留中断快照',
    );
    expect(
      find.textContaining('这是一段先生成的内容'),
      findsNothing,
      reason: '半截内容不该残留在历史里（它没有被新回复覆盖）',
    );
    expect(
      find.textContaining('这是一段 Mock 流式回复'),
      findsOneWidget,
      reason: '降级后应有一条完整的 Mock 回复',
    );
  });

  testWidgets('出错后切英文再重试，中断快照依然能被清掉', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟错误类型（D9）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('unknown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试语言切换');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('[生成中断]'), findsOneWidget);

    // 报错后再切英文：快照里的前缀仍是中文，重试时不能靠当前语言去匹配
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.SwitchListTile).first); // English
    await tester.pumpAndSettle();
    // 语言也遵循「保存才生效」：设置页此时仍是中文
    expect(find.text('保存'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    // 英文续传 prompt 更长 → Mock 分块更多，多等一会儿把流跑完
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.textContaining('[生成中断]'),
      findsNothing,
      reason: '中文前缀的快照也应被识别并清掉',
    );
    expect(
      find.textContaining('[Interrupted]'),
      findsNothing,
      reason: '英文前缀同样不该出现',
    );
  });

  testWidgets('断网自动重试耗尽后，错误卡片显示重试次数（M1）', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    // network 是可重试错误 → 会走满 3 次自动重试后耗尽
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟错误类型（D9）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('network'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试耗尽提示');
    await tester.tap(find.text('发送'));
    // 等退避 400 + 800 + 1600ms 与 3 次失败请求跑完
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();

    expect(
      find.textContaining('已自动重试 3 次仍未成功'),
      findsOneWidget,
      reason: '耗尽提示以前被 View 层按 kind 映射覆盖掉了',
    );
    expect(
      find.text('网络连接中断'),
      findsOneWidget,
      reason: '标题直接来自分类器',
    );
  });

  testWidgets('设置页可切换英文界面', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(ui.SwitchListTile).first); // English
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('Streaming AI Chat'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Type a question and watch it stream'), findsOneWidget);
  });

  testWidgets('语言开关不保存直接返回则不生效（M2）', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.SwitchListTile).first); // 切到 English
    await tester.pumpAndSettle();
    // 设置页本身仍是中文：语言要保存后才应用
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('Save'), findsNothing);

    await tester.tap(find.byIcon(ui.Icons.arrow_back)); // 直接返回
    await tester.pumpAndSettle();

    expect(find.text('流式 AI 对话'), findsOneWidget, reason: '丢弃后仍是中文');
    expect(find.text('发送'), findsOneWidget);

    // 重新进入设置页，开关应回到关闭状态
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ui.SwitchListTile>(find.byType(ui.SwitchListTile).first).value,
      isFalse,
      reason: '未保存的语言改动不应保留',
    );
  });

  testWidgets('语言选择会落盘，重启后仍是英文（M2）', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.SwitchListTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('Streaming AI Chat'), findsOneWidget);

    // 模拟重启：换一个占位 widget 再挂回 MyApp，让 State 重新初始化
    await tester.pumpWidget(const ui.SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(
      find.text('Streaming AI Chat'),
      findsOneWidget,
      reason: '语言偏好应写入 SharedPreferences 并在冷启动读回',
    );
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('设置页返回不保存，只有点保存才生效', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.SwitchListTile).at(1)); // 关掉 Mock
    await tester.tap(find.byIcon(ui.Icons.arrow_back)); // 直接返回
    await tester.pumpAndSettle();

    // 状态条已移除，直接重新打开设置页确认开关仍是默认值。
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    final switchWidget = tester.widget<ui.SwitchListTile>(
      find.byType(ui.SwitchListTile).at(1),
    );
    expect(switchWidget.value, isTrue, reason: '丢弃后开关应恢复为 true');

    // 再次修改并点保存，这次才生效。
    await tester.tap(find.byType(ui.SwitchListTile).at(1));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ui.SwitchListTile>(find.byType(ui.SwitchListTile).at(1))
          .value,
      isFalse,
      reason: '点保存后配置才生效',
    );
  });

  testWidgets('新对话清空当前会话，历史列表可重新打开', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MyApp());
    await tester.enterText(find.byType(ui.TextField), '第一条会话');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('第一条会话'), findsOneWidget);

    await tester.tap(find.byIcon(ui.Icons.add_comment_outlined));
    await tester.pumpAndSettle();
    expect(find.text('第一条会话'), findsNothing, reason: '新对话只清空当前界面，不删除历史');

    await tester.tap(find.byIcon(ui.Icons.history));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);
    expect(find.textContaining('第一条会话'), findsWidgets);

    await tester.tap(find.byType(ui.ListTile).first);
    await tester.pumpAndSettle();
    expect(find.text('第一条会话'), findsOneWidget, reason: '从历史列表打开后应恢复该会话');
  });

  testWidgets('清空历史需确认：取消不清空，确认后才清空', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MyApp());

    // 先制造一条消息
    await tester.enterText(find.byType(ui.TextField), '待清空消息');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('待清空消息'), findsOneWidget);

    // 打开设置页，滚动到「清空历史会话」
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('清空历史会话（D8）'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );

    // 第一次：点清空 → 弹确认框 → 取消，消息仍在
    await tester.tap(find.text('清空历史会话（D8）'));
    await tester.pumpAndSettle();
    expect(find.text('清空所有历史会话？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(ui.AlertDialog), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget, reason: '取消清空应留在设置页');

    // 回到主页面确认消息没被清掉
    await tester.tap(find.byIcon(ui.Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('待清空消息'), findsOneWidget, reason: '取消确认后不应清空');

    // 第二次：点清空 → 确认 → 消息消失
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('清空历史会话（D8）'),
      200,
      scrollable: find.byType(ui.Scrollable).first,
    );
    await tester.tap(find.text('清空历史会话（D8）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除')); // 弹框确认按钮
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsNothing, reason: '确认清空后应返回主页面');
    expect(find.text('待清空消息'), findsNothing, reason: '确认后消息应被清空');
  });

  testWidgets('长按消息选择删除，消息从界面移除', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MyApp());

    await tester.enterText(find.byType(ui.TextField), '要删除的消息');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('要删除的消息'), findsOneWidget);

    // 长按用户消息气泡 → 删除
    await tester.longPress(
      find.byKey(const ui.ValueKey('message_bubble_longpress')).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('要删除的消息'), findsNothing, reason: '删除后该消息应从界面消失');
  });

  testWidgets('冷启动发现落盘快照时询问并续传', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final savedAt = DateTime(2026, 12, 3, 10, 0);
    final session = StoredSession(
      id: 'draft-session',
      updatedAt: savedAt,
      messages: [
        StoredMessage(role: 'user', content: '上一问', timestamp: savedAt),
      ],
    );
    final draft = StoredDraft(
      sessionId: 'draft-session',
      partialContent: '上次没写完的回复',
      wasStreaming: true,
      retryAttempt: 1,
      savedAt: savedAt,
    );
    SharedPreferences.setMockInitialValues({
      'chat_sessions_index': ['draft-session'],
      'chat_session_draft-session': jsonEncode(session.toJson()),
      'chat_stream_draft': jsonEncode(draft.toJson()),
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('恢复上次未完成的输出？'), findsOneWidget);

    await tester.tap(find.text('继续'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(
      find.textContaining('你好！你问的是「请从中断处继续」'),
      findsOneWidget,
      reason: '冷启动续传后应收到带续传 prompt 的 Mock 回复',
    );
  });

  testWidgets('切后台再回前台自动用 partial 续传', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MyApp());

    await tester.enterText(find.byType(ui.TextField), '切后台测试');
    await tester.tap(find.text('发送'));
    // 默认 60ms/块，500ms 时流还在进行。
    await tester.pump(const Duration(milliseconds: 500));

    tester.binding.handleAppLifecycleStateChanged(
      ui.AppLifecycleState.inactive,
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(
      ui.AppLifecycleState.inactive,
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.textContaining('你好！你问的是「请从中断处继续」'),
      findsOneWidget,
      reason: '回前台应真正重新发起续传，而不只是显示提示',
    );
  });

  testWidgets('Mock 模式发送后展示估算 token 用量', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MyApp());
    await tester.enterText(find.byType(ui.TextField), '统计测试');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(find.textContaining('≈'), findsOneWidget, reason: 'Mock 的用量应标注为估算值');
    expect(find.textContaining('tokens'), findsOneWidget);
  });

  testWidgets('关闭 Mock 且缺少 Base URL/Key 时发送被拦截并引导去设置', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(ui.Icons.settings));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.SwitchListTile).at(1)); // 关掉 Mock
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '测试');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('需要配置真实 API'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(MessageList), matching: find.text('测试')),
      findsNothing,
      reason: '拦截后不应把当前输入写成用户消息',
    );

    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget, reason: '点「去设置」应直接打开设置页');
  });

  testWidgets('微信大字体设置下文字缩放被锁定，按钮不变形', (tester) async {
    // 模拟微信「字体大小」把系统 textScaler 调到 2 倍
    await tester.pumpWidget(
      ui.MediaQuery(
        data: ui.MediaQueryData(textScaler: ui.TextScaler.linear(2.0)),
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();

    // MaterialApp.builder 用 withNoTextScaling 覆盖，App 内部应为 1.0
    final context = tester.element(find.text('流式 AI 对话'));
    expect(
      ui.MediaQuery.textScalerOf(context),
      ui.TextScaler.linear(1.0),
      reason: 'App 内必须锁定文字缩放，否则微信大字体下按钮会被撑变形',
    );
  });

  testWidgets('WebView 虚宽 MediaQuery 下，气泡按实际可用宽度不溢出', (tester) async {
    // 模拟微信 WebView：view 是 320px 窄屏，但 MediaQuery.size.width 被
    // 错误地报成 980px（虚拟宽度）。旧代码用 size.width*0.85=833px 做气泡
    // 上限，会撑出屏幕导致右侧被裁、整页可横向滚动。
    tester.view.physicalSize = const ui.Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ui.MediaQuery(
        data: const ui.MediaQueryData(size: ui.Size(980, 640)),
        child: const MyApp(),
      ),
    );
    await tester.enterText(
      find.byType(ui.TextField),
      '这是一条很长的消息用来验证气泡宽度不会撑破屏幕导致横向滚动和右侧内容被裁掉',
    );
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 直接测量气泡 RenderBox：宽度必须落在真实视口 320px 以内。
    // LayoutBuilder 用父级约束的 maxWidth，不会读取被污染的 MediaQuery.size。
    final screenWidth = tester.view.physicalSize.width;
    final oversized = tester
        .renderObjectList<RenderBox>(find.byType(ui.Container))
        .where((box) => box.size.width > screenWidth + 1)
        .toList();
    expect(oversized, isEmpty, reason: '气泡宽度应基于父级约束，不能按 MediaQuery 虚宽计算而溢出屏幕');
  });

  testWidgets('解析日志已移到二级页，主页面不再显示', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    // 主页面不应有解析日志标题与日志列表项
    expect(find.text('1. delta: 你好'), findsNothing, reason: '解析日志不应在主页面');

    // 点 AppBar 的日志图标打开二级页
    await tester.tap(find.byIcon(ui.Icons.article_outlined));
    await tester.pumpAndSettle();

    expect(find.byType(LogPage), findsOneWidget);
    expect(find.text('暂无解析日志，先发送一条消息试试'), findsOneWidget);
  });

  testWidgets('聊天式布局：输入框与按钮在消息列表下方', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.enterText(find.byType(ui.TextField), '布局测试');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 消息列表整体应位于输入框之上 —— 输入区固定在页面底部
    final listBottom = tester.getBottomLeft(find.byType(MessageList)).dy;
    final inputTop = tester.getTopLeft(find.byType(ui.TextField)).dy;
    expect(
      listBottom,
      lessThanOrEqualTo(inputTop),
      reason: '消息列表应在输入框上方，输入区固定在底部',
    );
  });

  testWidgets('键盘弹出时输入框仍在屏内，消息列表收缩', (tester) async {
    tester.view.physicalSize = const ui.Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    final normalInputBottom = tester
        .getBottomRight(find.byType(ui.TextField))
        .dy;

    // 模拟键盘占用底部 300px（Scaffold 默认 resizeToAvoidBottomInset=true）
    await tester.pumpWidget(
      ui.MediaQuery(
        data: ui.MediaQueryData(
          viewInsets: const ui.EdgeInsets.only(bottom: 300),
        ),
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();

    final withKeyboardInputBottom = tester
        .getBottomRight(find.byType(ui.TextField))
        .dy;
    expect(
      withKeyboardInputBottom,
      lessThan(normalInputBottom),
      reason: '键盘弹出后输入区应上移，不被键盘遮挡',
    );
    expect(withKeyboardInputBottom, lessThan(800), reason: '输入框应仍在屏幕可见范围内');
  });

  testWidgets('流式输出时上翻历史不会被拽回底部，可一键跳到最新（M5）', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 预置一个长会话，让列表一定超出一屏
    final savedAt = DateTime(2026, 12, 3, 10);
    final longSession = StoredSession(
      id: 'long-session',
      updatedAt: savedAt,
      messages: [
        for (var i = 0; i < 30; i++)
          StoredMessage(
            role: i.isEven ? 'user' : 'assistant',
            content: '历史消息 $i',
            timestamp: savedAt,
          ),
      ],
    );
    SharedPreferences.setMockInitialValues({
      'chat_sessions_index': ['long-session'],
      'chat_session_long-session': jsonEncode(longSession.toJson()),
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('历史消息 29'), findsOneWidget, reason: '默认应定位在最新一条');

    // 发消息：主动发送会拉回最新，开始流式输出
    await tester.enterText(find.byType(ui.TextField), '继续问');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 输出过程中上翻历史
    await tester.drag(find.byType(ui.ListView), const ui.Offset(0, 600));
    await tester.pump();
    expect(
      find.byTooltip('跳到最新'),
      findsOneWidget,
      reason: '离开底部后应出现「跳到最新」入口',
    );
    expect(find.text('历史消息 29'), findsNothing, reason: '应已滚离底部');

    // 后续 chunk 继续到达，但不能把视图拽回底部
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.text('历史消息 29'),
      findsNothing,
      reason: '上翻状态下流式输出不应强行滚到底',
    );
    expect(find.byTooltip('跳到最新'), findsOneWidget);

    // 点「跳到最新」：回到最新一条，按钮消失
    await tester.tap(find.byTooltip('跳到最新'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byTooltip('跳到最新'), findsNothing);
    expect(find.textContaining('这是一段 Mock 流式回复'), findsOneWidget);
  });

  testWidgets('贴在底部时流式输出自动跟随，不显示跳转按钮（M5）', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(ui.TextField), '你好');
    await tester.tap(find.text('发送'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.byTooltip('跳到最新'),
      findsNothing,
      reason: '一直在底部就不需要跳转入口',
    );
    expect(find.textContaining('这是一段 Mock 流式回复'), findsOneWidget);
  });

  testWidgets('草稿指向哪个会话就续回哪个会话（M6）', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final t1 = DateTime(2026, 12, 1, 10);
    final t2 = DateTime(2026, 12, 3, 10);
    final sessionA = StoredSession(
      id: 'session-a',
      updatedAt: t1,
      messages: [
        StoredMessage(role: 'user', content: '会话A 的问题', timestamp: t1),
      ],
    );
    final sessionB = StoredSession(
      id: 'session-b',
      updatedAt: t2,
      messages: [
        StoredMessage(role: 'user', content: '会话B 的问题', timestamp: t2),
      ],
    );
    final draft = StoredDraft(
      sessionId: 'session-a', // 半截内容属于更早的 A 会话
      partialContent: 'A 会话没写完的回复',
      wasStreaming: true,
      retryAttempt: 1,
      savedAt: t1,
    );
    SharedPreferences.setMockInitialValues({
      'chat_sessions_index': ['session-a', 'session-b'],
      'chat_session_session-a': jsonEncode(sessionA.toJson()),
      'chat_session_session-b': jsonEncode(sessionB.toJson()),
      'chat_stream_draft': jsonEncode(draft.toJson()),
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('恢复上次未完成的输出？'), findsOneWidget);

    await tester.tap(find.text('继续'));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();

    expect(
      find.text('会话A 的问题'),
      findsOneWidget,
      reason: '应载入草稿所属的 A 会话',
    );
    expect(
      find.text('会话B 的问题'),
      findsNothing,
      reason: '不能续到最近的 B 会话里',
    );
  });

  testWidgets('草稿所属会话已不存在时丢弃草稿，不续到别的会话（M6）', (tester) async {
    tester.view.physicalSize = const ui.Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final t = DateTime(2026, 12, 3, 10);
    final session = StoredSession(
      id: 'session-b',
      updatedAt: t,
      messages: [StoredMessage(role: 'user', content: '会话B 的问题', timestamp: t)],
    );
    final orphanDraft = StoredDraft(
      sessionId: 'deleted-session',
      partialContent: '孤儿半截内容',
      wasStreaming: true,
      retryAttempt: 0,
      savedAt: t,
    );
    SharedPreferences.setMockInitialValues({
      'chat_sessions_index': ['session-b'],
      'chat_session_session-b': jsonEncode(session.toJson()),
      'chat_stream_draft': jsonEncode(orphanDraft.toJson()),
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(
      find.text('恢复上次未完成的输出？'),
      findsNothing,
      reason: '孤儿草稿不应弹续传确认',
    );
    expect(find.text('会话B 的问题'), findsOneWidget, reason: '仍正常载入最近会话');
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('chat_stream_draft'),
      isNull,
      reason: '孤儿草稿应被清除',
    );
  });
}
