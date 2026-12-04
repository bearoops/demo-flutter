import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'api_config.dart';
import 'error_boundary.dart';
import 'l10n.dart';

/// 演示配置（主页面与设置页共享同一个实例）。
class DemoSettings {
  bool useMock;
  bool simulateDrop;
  FailureKind? simulateFailure;
  int chunkDelayMs; // Mock 输出延时（毫秒），越大越容易在输出时切后台
  ApiConfig apiConfig; // 真实 API 配置

  DemoSettings({
    this.useMock = true,
    this.simulateDrop = false,
    this.simulateFailure,
    this.chunkDelayMs = 60,
    ApiConfig? apiConfig,
  }) : apiConfig = apiConfig ?? const ApiConfig();
}

/// 二级设置页：承载所有演示配置与次要操作。
///
/// 设计动机：主页面只保留核心对话界面（输入、发送、消息列表），
/// 调试开关和演示配置放到二级页面，避免主界面杂乱。
class SettingsPage extends StatefulWidget {
  final DemoSettings settings;
  final Future<void> Function() onClearHistory;
  final String? retryStatus;
  final String? lifecycleStatus;
  final int messageCount;
  final bool storeReady;

  /// 当前生效的语言（用于和本地副本比较有没有改动）。
  final bool english;

  /// 语言切换回调：**只在点「保存」时**触发，与其它开关保持同一契约。
  final ValueChanged<bool>? onLanguageChanged;

  const SettingsPage({
    super.key,
    required this.settings,
    required this.onClearHistory,
    required this.messageCount,
    required this.storeReady,
    this.english = false,
    this.onLanguageChanged,
    this.retryStatus,
    this.lifecycleStatus,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // 本地副本：设置页内可连续调整多个配置，退出时不丢失
  late final DemoSettings _local;

  /// 语言也是本地副本：不点保存直接返回不会切换界面语言。
  late bool _localEnglish;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;

  @override
  void initState() {
    super.initState();
    _local = DemoSettings(
      useMock: widget.settings.useMock,
      simulateDrop: widget.settings.simulateDrop,
      simulateFailure: widget.settings.simulateFailure,
      chunkDelayMs: widget.settings.chunkDelayMs,
      apiConfig: widget.settings.apiConfig,
    );
    _localEnglish = widget.english;
    _baseUrlController = TextEditingController(text: _local.apiConfig.baseUrl);
    _apiKeyController = TextEditingController(text: _local.apiConfig.apiKey);
    _modelController = TextEditingController(text: _local.apiConfig.model);
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  /// 用户点「保存」时才把本地副本写回共享实例。
  void _saveAndPop() {
    widget.settings.useMock = _local.useMock;
    widget.settings.simulateDrop = _local.simulateDrop;
    widget.settings.simulateFailure = _local.simulateFailure;
    widget.settings.chunkDelayMs = _local.chunkDelayMs;
    widget.settings.apiConfig = ApiConfig(
      baseUrl: _baseUrlController.text.trim(),
      apiKey: _apiKeyController.text.trim(),
      model: _modelController.text.trim().isEmpty
          ? 'deepseek-flash'
          : _modelController.text.trim(),
      // 与上面的 useMock 保持一致，避免 apiConfig 里残留旧值 true
      useMock: widget.settings.useMock,
    );
    // 语言改动同样只在保存时生效（会同时落盘，重启后保持）。
    if (_localEnglish != widget.english) {
      widget.onLanguageChanged?.call(_localEnglish);
    }
    // 用返回值告诉主页面「配置已保存」，未保存的返回会带回 null。
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final isWeb = kIsWeb;
    final l10n = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
        // 返回键 / 系统返回都只退出，不保存；保存必须显式点右上角按钮。
        actions: [
          TextButton.icon(
            onPressed: _saveAndPop,
            icon: const Icon(Icons.save, size: 18),
            label: Text(l10n.save),
          ),
        ],
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _SectionTitle(l10n.language),
          SwitchListTile(
            title: Text(l10n.english),
            subtitle: Text(_localEnglish ? l10n.english : l10n.chinese),
            value: _localEnglish,
            onChanged: (v) => setState(() => _localEnglish = v),
          ),
          const Divider(height: 24),

          _SectionTitle(l10n.dataSources),
          SwitchListTile(
            title: Text(l10n.mockMode),
            subtitle: Text(l10n.mockSubtitle(_local.useMock)),
            value: _local.useMock,
            // Web 端也可切到真实 API：底层改用 package:http 流式读取。
            onChanged: (v) => setState(() => _local.useMock = v),
          ),

          const Divider(height: 24),

          _SectionTitle(l10n.failureDemo),
          SwitchListTile(
            title: Text(l10n.simulateDrop),
            subtitle: Text(l10n.simulateDropHint),
            value: _local.simulateDrop,
            onChanged: (v) => setState(() => _local.simulateDrop = v),
          ),
          ListTile(
            title: Text(l10n.simulateFailure),
            subtitle: Text(_local.simulateFailure?.name ?? l10n.none),
            trailing: const Icon(Icons.arrow_drop_down),
            onTap: () => _pickFailure(context),
          ),
          const Divider(height: 24),

          _SectionTitle(l10n.outputRhythm),
          ListTile(
            leading: const Icon(Icons.slow_motion_video_outlined),
            title: Text(l10n.outputDelay),
            subtitle: Text(l10n.delaySummary(_local.chunkDelayMs)),
          ),
          Slider(
            value: _local.chunkDelayMs.toDouble(),
            min: 30,
            max: 800,
            divisions: 15,
            label: '${_local.chunkDelayMs} ms',
            onChanged: (v) => setState(() => _local.chunkDelayMs = v.round()),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  l10n.fast,
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
                Text(
                  l10n.slow,
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              l10n.backgroundHint,
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),

          const Divider(height: 24),

          _SectionTitle(l10n.dataManagement),
          ListTile(
            title: Text(l10n.clearHistory),
            subtitle: Text(l10n.currentMessages(widget.messageCount)),
            leading: const Icon(Icons.delete_outline),
            onTap: () async {
              // 清空不可恢复，先弹确认框（与删除单条会话一致的交互）
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(l10n.clearHistoryTitle),
                  content: Text(l10n.clearHistoryBody),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: Text(l10n.cancel),
                    ),
                    ElevatedButton(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(l10n.delete),
                    ),
                  ],
                ),
              );
              if (confirmed != true || !context.mounted) return;
              await widget.onClearHistory();
              if (context.mounted) Navigator.of(context).pop();
            },
          ),

          const Divider(height: 24),

          _SectionTitle(l10n.realApiConfig),
          if (isWeb)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Text(
                '提示：浏览器直连需服务端允许 CORS，否则会请求失败。',
                style: TextStyle(fontSize: 12, color: Colors.orange.shade700),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextField(
              controller: _baseUrlController,
              decoration: InputDecoration(
                labelText: l10n.baseUrl,
                hintText: 'https://open.bigmodel.cn/api/paas/v4',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.url,
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextField(
              controller: _apiKeyController,
              decoration: InputDecoration(
                labelText: l10n.apiKey,
                hintText: 'sk-...',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              obscureText: true, // 输入时隐藏，避免肩窥
              onChanged: (_) => setState(() {}), // 更新下方脱敏摘要
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextField(
              controller: _modelController,
              decoration: InputDecoration(
                labelText: l10n.modelName,
                hintText: 'deepseek-flash',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              l10n.currentKey(
                ApiConfig(apiKey: _apiKeyController.text).maskedKey,
              ),
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '⚠️ Demo 将配置明文存本地，请勿填生产密钥；'
              '面试演示建议用专用测试 Key。',
              style: const TextStyle(fontSize: 11, color: Colors.orange),
            ),
          ),

          const Divider(height: 24),

          _SectionTitle(l10n.runStatus),
          _StatusTile(
            l10n.sessionStore,
            widget.storeReady ? l10n.storeReady : l10n.storeInitializing,
          ),
          if (widget.retryStatus != null)
            _StatusTile(l10n.retryStatus, widget.retryStatus!),
          if (widget.lifecycleStatus != null)
            _StatusTile(l10n.lifecycleStatus, widget.lifecycleStatus!),

          const SizedBox(height: 24),
          Text(
            l10n.settingsTip,
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Future<void> _pickFailure(BuildContext context) async {
    final l10n = AppL10n.of(context);
    final result = await showDialog<FailureKind?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.chooseFailure),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: Text(l10n.none),
          ),
          ...FailureKind.values.map(
            (k) => SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(k),
              child: Text(k.name),
            ),
          ),
        ],
      ),
    );
    if (context.mounted) {
      setState(() => _local.simulateFailure = result);
    }
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}

class _StatusTile extends StatelessWidget {
  final String label;
  final String value;
  const _StatusTile(this.label, this.value);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 80,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 12))),
      ],
    ),
  );
}
