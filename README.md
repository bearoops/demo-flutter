# 流式 AI 对话 Demo（Flutter）

> 一个用 Flutter 实现的**流式 AI 对话客户端**——输入问题后逐字显示大模型回复。
> 定位：**AI 客户端岗位求职作品集**，覆盖 JD 高频要求（SSE 流式渲染、断流重试、切后台恢复、失效边界处理），一套代码跑 iOS / Android。
>
> 进度：对应 [第 1 个月执行计划](../../ios-career-upgrade/plans/第1个月执行计划.md) 的 **D2（SSE 解析）** 已完成，D3–D10 进行中。

---

## 当前功能（D2 已完成）

- ✅ **SSE 流式接收**：`dart:io HttpClient` 手动解析，完全控制连接生命周期
- ✅ **逐字上屏**：`StreamBuilder` 驱动，delta 到达即追加到输出
- ✅ **双模式**：Mock（本地逐字推送，无需 API Key）/ 真实大模型 API 一键切换
- ✅ **解析日志**：界面实时列出每个 chunk，便于演示与调试
- ⏳ 待实现：断流重试（D6）、切后台恢复（D7）、会话持久化（D8）、失效边界 UI（D9）、长列表优化 + 双端验证（D10）

## 快速开始

```bash
export PATH="$HOME/flutter/bin:$PATH"
cd /Users/issuser/Documents/Repo11/demo-flutter
flutter pub get
flutter run
```

默认进入 **Mock 模式**——输入任意文字点「发送」，即可看到逐字输出，无需配置 API Key。

### 接入真实大模型 API

通过 `--dart-define` 传入配置（**Key 不写入代码**）：

```bash
flutter run \
  --dart-define=LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4 \
  --dart-define=LLM_API_KEY=你的key \
  --dart-define=LLM_MODEL=glm-4-flash
```

兼容任何 OpenAI 格式的流式接口（智谱 GLM / DeepSeek / OpenAI 等），只需改 `LLM_BASE_URL` 和 `LLM_MODEL`。

## 演示脚本（面试用）

1. 输入「用 Dart 写一个冒泡排序」→ 逐字输出（流式渲染）
2. 中途切到后台 → 回来，对话完整恢复（切后台恢复）⏳
3. 断开网络 → 提示重试 → 恢复网络 → 内容接续（断流重试）⏳
4. 触发错误态 → 展示 fallback UI（失效边界）⏳
5. 展示历史会话列表（状态管理）⏳
6. 切到 Android 模拟器 → 同一份代码再演示一次（跨端）⏳

> ⏳ 标记的功能在 D3–D10 实现后补齐。当前 D2 版本可演示第 1 步。

## 技术栈

| 层 | 选型 |
|---|---|
| 框架 | Flutter 3.50 / Dart 3.14 |
| 状态管理 | `setState`（D2 最小验证）→ 后续换 `Provider` |
| SSE 解析 | `dart:io HttpClient` + `utf8.decoder` 手动分帧 |
| 流式渲染 | `StreamController` + `StreamBuilder` |
| 平台 | iOS 模拟器为主，Android 双端验证（D10） |

## 项目结构

```
lib/
├── main.dart          # 验证界面：输入 → 逐字输出 + 解析日志
└── sse_client.dart    # SSE 解析核心 + 真实/Mock 客户端
test/
├── sse_client_test.dart  # 8 个单元测试（含半行分块场景）
└── widget_test.dart      # UI 冒烟测试
docs/
└── D2-SSE解析.md       # D2 设计决策与验收记录
```

## 验证

```bash
flutter analyze                         # 静态分析
flutter test                            # 全部测试（当前 9 个通过）
flutter test test/sse_client_test.dart  # 仅 SSE 解析测试
```

## 为什么用 Flutter 做

- **补跨端缺口**：JD 词频显示跨端（Flutter/RN）出现在约 10/21 的 AI 客户端岗位中
- **一套代码双端演示**：面试时可在 iOS + Android 各跑一次，直接回应「跨端经验」要求
- **迁移 iOS 经验**：状态管理≈MVVM、生命周期≈scenePhase、列表≈UITableView，十年 iOS 能力可直接复用

## 相关文档

- [D2 SSE 解析实现说明](docs/D2-SSE解析.md)
- [第 1 个月执行计划](../../ios-career-upgrade/plans/第1个月执行计划.md)
- [转岗计划 v2.0 · Flutter 学习路径](../../ios-career-upgrade/plans/转岗计划-AI客户端主线与出海副线.md)
- [投递记录表](../../ios-career-upgrade/jobs/投递记录表.md)
