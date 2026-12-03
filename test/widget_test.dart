// 应用冒烟测试：验证 SSE 验证页能正常渲染并响应输入。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:demo_flutter/main.dart';

void main() {
  testWidgets('SSE 验证页能渲染并发送 Mock 流', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    // 验证页面基本结构
    expect(find.text('流式 AI 对话 · D9 失效边界'), findsOneWidget);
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
}
