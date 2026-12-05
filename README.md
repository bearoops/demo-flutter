# 流式 AI 对话 Demo（Flutter）

**在线演示**：<https://bearoops.github.io/demo-flutter/>（GitHub Pages，从 `main` 分支 `/docs` 发布；首次部署可能需等待几分钟生效）

> 一个用 Flutter 实现的**流式 AI 对话客户端**——输入问题后逐字显示大模型回复。
> 定位：**AI 客户端岗位求职作品集**，覆盖 JD 高频要求（SSE 流式渲染、断流重试、切后台恢复、失效边界处理），一套代码跑 iOS / Android / Web（三端均可真实 API）。
>
> 进度：**第 1 个月 Demo 全部任务已完成**（D2/D6/D7/D8/D9/D10）。对应 [第 1 个月执行计划](../ios-career-upgrade/plans/第1个月执行计划.md)。
> ⚠️ 平台验证：代码跨平台 + Web 构建通过；**Android 需本机装 SDK、iOS 真机需在正常终端构建**（当前工具沙箱限制），详见 [D10 文档](dev-docs/D10-长列表与双端验证.md)。Web 端也支持真实 API，实现见 [Web 端真实 API](#web-端真实-api条件导入)。

---

## 当前功能

- ✅ **SSE 流式接收**：IO 用 `dart:io HttpClient`、Web 用 `package:http` 流式读取，共用同一套解析逻辑
- ✅ **逐字上屏**：`Stream<String>` 订阅后把 delta 直接追加进 `StringBuffer` 并 `setState`，由 `ListView.builder` 渲染；不做额外缓冲，到达即上屏
- ✅ **思考过程折叠**：推理模型的 `reasoning_content` 通过独立回调分流，生成时展开、正文开始 / 流结束时自动折叠成「思考过程」区块；与正文用底色和左边框区分，历史消息也保留该区块（可手动展开）
- ✅ **Markdown 渲染与消息操作**：助手回复用 `flutter_markdown` 渲染标题 / 列表 / 代码块（纯文本回复走轻量 `Text`）；长按任意消息气泡弹出「复制 / 删除」菜单
- ✅ **Token 用量展示**：真实 API 请求 `stream_options.include_usage`，把 prompt / completion / total tokens 随消息落盘并显示；Mock 模式用字符数估算并显示「≈」
- ✅ **多轮上下文**：把历史 user/assistant 消息一起发给模型，支持连续追问；按字符预算裁剪旧消息，避免请求体无限增长
- ✅ **双模式**：Mock（本地逐字推送，无需 API Key）/ 真实大模型 API 一键切换；三端均可使用
- ✅ **解析日志**：每个 chunk 记录到二级页面（AppBar 的日志图标），主页面保持聊天软件的干净布局
- ✅ **断流重试**：指数退避最多 3 次，重试时把已收内容作为上下文续传，**内容不丢不重复**（每轮从原始请求重建，多次重试只有一组续传上下文）；校验 `[DONE]` 结束帧，15s 无数据自动超时；界面可一键模拟断网
- ✅ **切后台恢复（D7）**：切后台把流式快照（partial / 重试次数）落盘，回前台自动用 partial 重新发起续传；进程被杀后冷启动会询问是否从快照继续
- ✅ **会话持久化（D8）**：移动端 / 桌面端用 SQLite（`sqflite`）落盘，**杀进程重启后历史仍在**；消息级增量写入（追加一条消息只写一行，不重写整条会话）；Web 回退 SharedPreferences；存储层抽象可替换，首次启动自动迁移旧数据（含 v1 整包表 → v2 消息表 → v3 思考列）
- ✅ **多会话管理**：顶栏「新对话」清空当前界面但保留历史，「历史会话」列表可打开 / 删除任意会话
- ✅ **中英双语**：设置页顶部可切换中文 / English（保存后生效、重启保持），主界面、设置、历史、错误态与 Mock 回复同步切换
- ✅ **失效边界（D9）**：6 类错误分类（网络/限流/认证/服务/审核/未知），按类型决定**该不该重试**；错误态 UI 含重试/Mock 降级/半截内容展开；界面可模拟任意错误类型
- ✅ **长列表（D10）**：`ListView.builder` 懒加载，测试证明 500 条消息仅构建 <60 个 widget；贴底时自动跟随，上翻历史时不再被拽回底部（显示「跳到最新」按钮）
- ⚠️ **双端**：代码无平台依赖 + Web 构建通过；iOS 真机/Android 需用户环境验证（见 D10 文档）

## 快速开始

```bash
export PATH="$HOME/flutter/bin:$PATH"
cd demo-flutter          # 本仓库根目录
flutter pub get
flutter run
```

默认进入 **Mock 模式**——输入任意文字点「发送」，即可看到逐字输出，无需配置 API Key。

Web 预览用 `flutter run -d chrome`，默认 Mock；可在设置页切换到真实 API（注意 CORS 与 Key 暴露，见下方）。

### 发布 Web 演示到 GitHub Pages

站点是**项目页**（`https://bearoops.github.io/demo-flutter/`），部署源是本仓库 `main` 分支的 `/docs`。重新生成演示包：

```bash
export PATH="$HOME/flutter/bin:$PATH"
cd demo-flutter          # 本仓库根目录

# base-href 必须是 /demo-flutter/，否则资源路径会指到站点根路径而 404
flutter build web --release --base-href /demo-flutter/
rsync -av --delete --exclude='.DS_Store' build/web/ docs/
git add docs/ && git commit -m "chore: 更新 Web 演示包"
```

> 设计文档放在 `dev-docs/`，不随 Web 包发布——`docs/` 已被 GitHub Pages 占用为发布目录。

### 接入真实大模型 API

右上角 ⚙️ → 关闭 Mock → 填写 Base URL / API Key / 模型名 → 点右上角「保存」生效，配置会本地持久化，重启 App 保留；直接返回不保存。Key 输入框下方有脱敏摘要（`sk-a••••mnop`）便于确认填的是哪把 Key。

> 如果关闭了 Mock 但没填 Base URL / API Key，点发送会直接拦截并弹出「去设置」引导，不会把当前输入写成一条用户消息。

兼容任何 OpenAI 格式的流式接口（智谱 GLM / DeepSeek / OpenAI 等）。

> ⚠️ **安全权衡**：Demo 用 `shared_preferences` 明文存配置，方便演示跨重启恢复；真实生产 App 应用 Keychain/Keystore 存密钥。面试请用专用测试 Key，不要填生产密钥。

## 界面结构

**主页面**：聊天软件式布局——消息列表占满中间（无调试标签），底部固定的输入框与单个控制按钮（空闲时「发送」，流式中自动切换为「停止」）。当前模式可在设置页查看。
**解析日志页**（AppBar 日志图标）：逐条列出每个 SSE chunk，演示解析过程时打开。
**设置页**（右上角 ⚙️）：所有演示配置与次要操作——语言（中 / English，落盘持久化）、Mock 模式、真实 API 配置（Base URL / Key / 模型，本地持久化）、模拟断流(D6)、模拟错误(D9)、输出延时(D7，放慢输出以便切后台)、清空历史(D8，需弹框确认)、运行状态。右上角「保存」按钮才写入配置，返回键 / 系统返回都会丢弃本次修改（语言同理）。

> 这样设计的原因：主页面是"作品展示面"，要保持干净；调试开关放在二级页面，演示时先展示主界面，需要演示故障处理时再进设置页配置。

## 演示脚本（面试用）

1. 输入「用 Dart 写一个冒泡排序」→ 逐字输出（流式渲染）✅
2. 点右上角 ⚙️ → 打开「模拟断流」→ 保存 → 发送 → 第 3 个 chunk 中断 → 显示 `重试 1/3` → 自动续传，**已显示内容不丢失** ✅
3. 设置页把输出延时调到 400–800ms → 保存 → 发送 → 趁输出时用真手势切后台 → 回前台自动从中断处续传 ✅
4. **完全退出 App 再重启 → 上次对话自动恢复**（会话持久化）✅
5. 设置页「模拟错误」选 `rateLimit` 或 `auth` → 保存 → 错误卡片区分「可重试」与「只能降级」，可展开半截内容；选 `network` 会看到「已自动重试 3 次仍未成功」✅
6. 点顶栏「新对话」→ 再点「历史会话」→ 打开刚才的对话，验证多会话切换 ✅
7. 滚动长对话（500 条）→ 流畅懒加载；在 Web/iOS/Android 各跑一次（跨端）⚠️
8. 设置页切到 English → 保存 → 全界面英文；重启 App 仍是英文（不保存直接返回则不生效）✅

> ⚠️ **iOS 真机注意**：debug 模式拔线后无法从主屏幕启动（Flutter 限制），验证第 4 步「重启恢复」必须用 `flutter run --profile` 或 `--release` 安装，详见 [D8 文档](dev-docs/D8-会话持久化.md)。
> ⚠️ 第 7 步的 Android/iOS 真机运行需你本地环境（SDK + 正常终端），代码层面已验证跨平台。前 6 步在模拟器可直接演示。

## 技术栈

| 层 | 选型 |
|---|---|
| 框架 | Flutter 3.50 / Dart 3.14 |
| 状态管理 | `setState` + delta 直接追加（不引入状态管理库，Demo 规模用不上） |
| SSE 传输 | IO: `dart:io HttpClient` / Web: `package:http StreamedRequest` |
| SSE 解析 | `utf8.decoder` + 手动分帧，三端共用 |
| 流式渲染 | `Stream` 订阅 + `StringBuffer` 累积 + `setState`；消息列表用 `ListView.builder` 懒加载 |
| Markdown | `flutter_markdown`，长按气泡复制 / 删除消息 |
| 持久化 | `sqflite` SQLite（会话元数据 + 消息表 + 草稿，消息级增量写），`shared_preferences`（API 配置 / 语言偏好 / Web 回退） |
| 国际化 | 轻量 `AppStrings` + `InheritedWidget`，设置页一键切中英，选择落盘 |
| 平台 | 三端均可真实 API（Web 走 `package:http` 流式读取）；Web 已发布，iOS 模拟器验证，Android 需本地 SDK（见 D10） |

## 项目结构

```
lib/
├── main.dart          # 验证界面：聊天式布局 + 底部输入区
├── chat_context.dart  # P0-1：历史消息组装 + system prompt + 上下文裁剪
├── sse_client.dart    # SSE 解析核心 + 真实/Mock 客户端
├── retry_client.dart  # D6：指数退避重试 + 上下文续传 + 断网模拟
├── l10n.dart          # 中英双语文案 + InheritedWidget
├── lifecycle.dart     # D7：生命周期状态机 + 会话快照
├── session_store.dart # D8：会话 / 草稿存储抽象与数据模型
├── sqlite_session_store.dart # SQLite 实现（消息级增量写 + v1→v2 迁移）
├── session_store_factory.dart # 按平台选择 SQLite / SharedPreferences
├── api_config.dart    # 真实 API 配置 + shared_preferences 持久化
├── error_boundary.dart # D9：错误分类 + FailureState + 演示客户端
├── failure_view.dart  # D9：错误态 UI 组件
├── message_list.dart  # D10 + Markdown：懒加载列表、长按气泡复制/删除
├── log_page.dart      # 解析日志二级页（chunk 可观测面）
├── settings_page.dart # 二级设置页：演示配置与次要操作
└── history_page.dart  # 历史会话列表：打开 / 删除已保存会话
test/                       # 用例总数见 dev-docs/待办问题清单.md 的基线
├── chat_context_test.dart # 上下文组装 / 预算裁剪 / 状态前缀剥离
├── api_config_test.dart  # API 配置持久化 / 脱敏 / 回退
├── sse_client_test.dart  # SSE 分帧 / 结束帧 / 心跳 / 空闲超时 / usage
├── llm_sse_client_web_test.dart # Web 客户端对本地 HTTP Server 的集成测试
├── retry_client_test.dart # 退避 / 抖动 / 续传上下文 / 耗尽 / 错误分类
├── lifecycle_test.dart    # 切后台快照 / 回前台续传 / 边界状态
├── session_store_test.dart # SharedPrefs 持久化（含 usage）
├── sqlite_session_store_test.dart # SQLite 消息级增量写 / v1→v2 迁移
├── error_boundary_test.dart # 错误分类 + 中英文案
├── failure_view_test.dart  # 错误态 UI 与恢复动作
├── message_list_test.dart  # 懒加载 / Markdown / 长按复制删除 / token
└── widget_test.dart      # UI 冒烟 + 端到端回归（重试 / 降级 / 语言 / 持久化）
docs/                   # GitHub Pages 发布目录（Web 构建产物）
├── index.html
├── main.dart.js
├── flutter_bootstrap.js
├── flutter_service_worker.js / version.json
├── assets/ canvaskit/ icons/
└── manifest.json 等
dev-docs/               # 开发设计文档（不发布）
├── D2-SSE解析.md       # D2 设计决策与验收记录
├── D6-断流重试.md      # D6 设计决策与验收记录
├── D7-切后台恢复.md    # D7 设计决策与验收记录
├── D8-会话持久化.md    # D8 设计决策与验收记录
├── D9-失效边界.md      # D9 设计决策与验收记录
├── D10-长列表与双端验证.md # D10 设计决策与验收记录
├── 待办问题清单.md      # 审计与验收记录（含当前测试基线）
└── 优化与修复建议.md    # 代码审计发现的问题、优先级与修复记录
```

## 验证

```bash
flutter analyze                         # 静态分析
flutter test                            # 全部测试（当前 168 个通过，基线见 dev-docs/待办问题清单.md）
flutter test test/chat_context_test.dart # 仅多轮上下文测试
flutter test test/sse_client_test.dart  # 仅 SSE 解析测试
flutter test test/retry_client_test.dart # 仅断流重试测试
flutter test test/lifecycle_test.dart   # 仅切后台恢复测试
flutter test test/session_store_test.dart # 仅 SharedPrefs 持久化测试
flutter test test/sqlite_session_store_test.dart # 仅 SQLite 存储测试
flutter test test/error_boundary_test.dart # 仅错误分类测试
flutter test test/api_config_test.dart  # 仅 API 配置测试
```

## Web 端真实 API（条件导入）

Web 和移动端**共用一套 UI、解析与重试逻辑**，只有底层 HTTP 客户端按平台切换：

| 平台 | 实现 | 说明 |
|---|---|---|
| iOS / Android / 桌面 | `dart:io HttpClient` | 完全控制连接生命周期、强制关闭 |
| Web | `package:http` 的 `Client.send()` | `StreamedResponse.stream` 分块读取 |

通过 `sse_client.dart` 的条件导出自动选择，SSE 帧解析（`parseSseTextStream`）、`[DONE]` 校验、空闲超时、错误分类与重试全部共用同一份代码——**平台差异被压缩到 HTTP 传输层**。网络异常也做了平台自适应：IO 用原生 `HttpException`/`SocketException`，Web 用等价自定义类型，保证错误分类逻辑一致。

验证：`flutter build web --release` 通过；Web 客户端有本地 HTTP Server 集成测试，覆盖分块 delta、`[DONE]`、非 200 状态码。

### Web 直连的真实限制

1. **CORS**：浏览器直连大模型需服务端允许跨域，部分厂商默认不允许；设置页在 Web 下有提示。若供应商不支持 CORS，需加一层轻量代理（Cloudflare Worker / Vercel Function）。
2. **Key 暴露**：浏览器端填写的 Key 存在前端，公开部署时不要填生产密钥——Demo 请用专用测试 Key。

需要在浏览器演示真实 API 时，用 `flutter run -d chrome`，在设置页关闭 Mock 并填写配置即可。

## 为什么用 Flutter 做

- **补跨端缺口**：JD 词频显示跨端（Flutter/RN）出现在约 10/21 的 AI 客户端岗位中
- **一套代码双端演示**：面试时可在 iOS + Android 各跑一次，直接回应「跨端经验」要求
- **迁移 iOS 经验**：状态管理≈MVVM、生命周期≈scenePhase、列表≈UITableView，十年 iOS 能力可直接复用

## 相关文档

- **[待办问题清单（审计）](dev-docs/待办问题清单.md)** —— 当前已知问题、优先级与验收标准
- [D2 SSE 解析实现说明](dev-docs/D2-SSE解析.md)
- [D6 断流重试实现说明](dev-docs/D6-断流重试.md)
- [D7 切后台恢复实现说明](dev-docs/D7-切后台恢复.md)
- [D8 会话持久化实现说明](dev-docs/D8-会话持久化.md)
- [D9 失效边界实现说明](dev-docs/D9-失效边界.md)
- [D10 长列表与双端验证说明](dev-docs/D10-长列表与双端验证.md)
- [第 1 个月执行计划](../ios-career-upgrade/plans/第1个月执行计划.md)
- [转岗计划 v2.0 · Flutter 学习路径](../ios-career-upgrade/plans/转岗计划-AI客户端主线与出海副线.md)
- [投递记录表](../ios-career-upgrade/jobs/投递记录表.md)
