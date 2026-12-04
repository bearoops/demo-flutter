import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;
import 'package:demo_flutter/error_boundary.dart';
import 'package:demo_flutter/failure_view.dart';
import 'package:demo_flutter/l10n.dart';

void main() {
  FailureState makeFailure({
    required FailureKind kind,
    bool canRetry = true,
    bool canFallback = true,
    String? partial,
  }) {
    return FailureState(
      kind: kind,
      title: '测试错误标题',
      detail: '技术细节文本',
      suggestion: '测试建议',
      canRetry: canRetry,
      canFallback: canFallback,
      partialContent: partial,
      occurredAt: DateTime.now(),
    );
  }

  testWidgets('错误态 UI 渲染标题、建议与操作按钮', (tester) async {
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: FailureView(
            failure: makeFailure(kind: FailureKind.network),
            onRetry: () {},
            onFallback: () {},
          ),
        ),
      ),
    );

    expect(find.text('测试错误标题'), findsOneWidget);
    expect(find.text('测试建议'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('Mock 降级'), findsOneWidget);
  });

  testWidgets('不可重试的错误不显示重试按钮', (tester) async {
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: FailureView(
            failure: makeFailure(
              kind: FailureKind.auth,
              canRetry: false,
            ),
            onRetry: () {},
            onFallback: () {},
          ),
        ),
      ),
    );

    expect(find.text('重试'), findsNothing);
    expect(find.text('Mock 降级'), findsOneWidget);
  });

  testWidgets('半截内容可展开查看', (tester) async {
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: FailureView(
            failure: makeFailure(
              kind: FailureKind.network,
              partial: '已生成的半截内容',
            ),
            onRetry: () {},
            onFallback: () {},
          ),
        ),
      ),
    );

    expect(find.textContaining('已保留的半截内容'), findsOneWidget);
    expect(find.text('已生成的半截内容'), findsNothing); // 默认折叠

    await tester.tap(find.textContaining('已保留的半截内容'));
    await tester.pump();

    expect(find.text('已生成的半截内容'), findsOneWidget);
  });

  testWidgets('重试按钮点击触发回调', (tester) async {
    var retryCalled = false;
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: FailureView(
            failure: makeFailure(kind: FailureKind.network),
            onRetry: () => retryCalled = true,
            onFallback: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retryCalled, isTrue);
  });

  testWidgets('传了 strings 也直接渲染分类器给的标题与建议（M1）', (tester) async {
    // 回归点：以前 strings != null 时 View 会按 kind 重新映射，
    // 把「响应未正常结束」「已自动重试 3 次仍未成功」这类信息覆盖掉。
    await tester.pumpWidget(
      ui.MaterialApp(
        home: ui.Scaffold(
          body: FailureView(
            failure: FailureState(
              kind: FailureKind.network,
              title: '响应未正常结束',
              detail: '流在 [DONE] 之前结束',
              suggestion: '已自动重试 3 次仍未成功 · 检查网络后重试',
              canRetry: true,
              canFallback: true,
              occurredAt: DateTime.now(),
            ),
            onRetry: () {},
            onFallback: () {},
            strings: const AppStrings(isEnglish: false),
          ),
        ),
      ),
    );

    expect(find.text('响应未正常结束'), findsOneWidget);
    expect(
      find.textContaining('已自动重试 3 次仍未成功'),
      findsOneWidget,
    );
    expect(
      find.text('网络连接中断'),
      findsNothing,
      reason: '不应被 kind 对应的通用标题覆盖',
    );
    // 按钮文案仍来自 strings
    expect(find.text('重试'), findsOneWidget);
  });
}
