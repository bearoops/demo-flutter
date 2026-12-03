// 应用冒烟测试：验证 SSE 验证页能正常渲染并响应输入。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:demo_flutter/main.dart';

void main() {
  testWidgets('SSE 验证页能渲染并发送 Mock 流', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    // 验证页面基本结构
    expect(find.text('流式 AI 对话'), findsOneWidget);
    expect(find.byType(ui.TextField), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);

    // 输入文字并发送（Mock 模式默认开启）
    await tester.enterText(find.byType(ui.TextField), '你好');
    await tester.tap(find.text('发送'));
    // 等待异步流（Mock 用真实 Future.delayed，pumpAndSettle 会持续 pump 直到无 pending timer）
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 输出区不再显示占位符
    expect(find.text('（等待输入…）'), findsNothing);
  });

  testWidgets('iPhone 16e 尺寸下按钮不溢出，清空历史按钮可见', (WidgetTester tester) async {
    // 回归测试：修复前 Row 里 4 个按钮在窄屏溢出 51px，垃圾桶按钮被挤出屏幕
    tester.view.physicalSize = const ui.Size(393, 852); // iPhone 16e 实际逻辑尺寸
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    // 所有操作按钮都应存在
    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.text('切后台(D7)'), findsOneWidget);
    expect(find.byIcon(ui.Icons.delete_outline), findsOneWidget,
        reason: '清空历史按钮在窄屏下也必须可见');

    // 关键断言：没有溢出错误（修复前会抛 FlutterError: RIGHT OVERFLOWED BY 51 PIXELS）
    final exception = tester.takeException();
    expect(exception, isNull,
        reason: 'iPhone 16e 尺寸下不应有布局溢出');
  });

  testWidgets('iPhone SE 尺寸（320px）下所有按钮仍可见', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MyApp());

    expect(find.text('发送'), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    expect(find.text('切后台(D7)'), findsOneWidget);
    expect(find.byIcon(ui.Icons.delete_outline), findsOneWidget,
        reason: '最小屏宽下清空历史按钮也必须可见');
  });
}
