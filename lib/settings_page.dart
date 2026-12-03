import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'api_config.dart';
import 'error_boundary.dart';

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

  const SettingsPage({
    super.key,
    required this.settings,
    required this.onClearHistory,
    required this.messageCount,
    required this.storeReady,
    this.retryStatus,
    this.lifecycleStatus,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // 本地副本：设置页内可连续调整多个配置，退出时不丢失
  late final DemoSettings _local;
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
    // Web 端只跑 Mock：不把「真实 API」状态写回去。
    widget.settings.useMock = kIsWeb ? true : _local.useMock;
    widget.settings.simulateDrop = _local.simulateDrop;
    widget.settings.simulateFailure = _local.simulateFailure;
    widget.settings.chunkDelayMs = _local.chunkDelayMs;
    widget.settings.apiConfig = ApiConfig(
      baseUrl: _baseUrlController.text.trim(),
      apiKey: _apiKeyController.text.trim(),
      model: _modelController.text.trim().isEmpty
          ? 'glm-4-flash'
          : _modelController.text.trim(),
    );
    // 用返回值告诉主页面「配置已保存」，未保存的返回会带回 null。
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final isWeb = kIsWeb;
    return Scaffold(
      appBar: AppBar(
        title: const Text('演示设置'),
        // 返回键 / 系统返回都只退出，不保存；保存必须显式点右上角按钮。
        actions: [
          TextButton.icon(
            onPressed: _saveAndPop,
            icon: const Icon(Icons.save, size: 18),
            label: const Text('保存'),
          ),
        ],
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _SectionTitle('数据来源'),
          SwitchListTile(
            title: const Text('Mock 模式'),
            subtitle: Text(isWeb
                ? 'Web 端仅支持 Mock：浏览器没有 dart:io HttpClient，也不在页面里暴露 API Key'
                : (_local.useMock
                    ? '本地逐字推送，无需 API Key'
                    : '真实 API：${_local.apiConfig.baseUrl.isEmpty ? '未配置' : _local.apiConfig.baseUrl}')),
            value: isWeb ? true : _local.useMock,
            // Web 端锁定为 Mock，不允许切到真实 API。
            onChanged: isWeb ? null : (v) => setState(() => _local.useMock = v),
          ),
          if (isWeb)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                '需要演示真实大模型请求，请在 iOS / Android 上运行。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),

          const Divider(height: 24),

          _SectionTitle('故障演示'),
          SwitchListTile(
            title: const Text('模拟断流（D6）'),
            subtitle: const Text('第 3 个 chunk 处断网，验证重试续传'),
            value: _local.simulateDrop,
            onChanged: (v) => setState(() => _local.simulateDrop = v),
          ),
          ListTile(
            title: const Text('模拟错误类型（D9）'),
            subtitle: Text(_local.simulateFailure?.name ?? '不模拟'),
            trailing: const Icon(Icons.arrow_drop_down),
            onTap: () => _pickFailure(context),
          ),
          const Divider(height: 24),

          _SectionTitle('输出节奏'),
          ListTile(
            leading: const Icon(Icons.slow_motion_video_outlined),
            title: const Text('输出延时（D7 切后台演示）'),
            subtitle: Text(
              '每 ${_local.chunkDelayMs}ms 推送一段 · '
              '${_delayHint(_local.chunkDelayMs)}',
            ),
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
              children: const [
                Text('30ms 快', style: TextStyle(fontSize: 11, color: Colors.grey)),
                Text('800ms 慢', style: TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              '提示：调大延时后发送一条消息，趁逐字输出时用系统手势真机切后台，'
              '再切回即可验证状态恢复。',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),

          const Divider(height: 24),

          _SectionTitle('数据管理'),
          ListTile(
            title: const Text('清空历史会话（D8）'),
            subtitle: Text('当前 ${widget.messageCount} 条消息'),
            leading: const Icon(Icons.delete_outline),
            onTap: () {
              widget.onClearHistory();
              Navigator.of(context).pop();
            },
          ),

          const Divider(height: 24),

          _SectionTitle('真实 API 配置'),
          if (isWeb)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Text(
                'Web 端不提供真实 API 配置。浏览器环境没有 dart:io HttpClient，'
                '直连还会遇到 CORS 与 Key 暴露问题；请改用 Mock，'
                '或在 iOS / Android 上运行真实 API 演示。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextField(
                controller: _baseUrlController,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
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
                decoration: const InputDecoration(
                  labelText: 'API Key',
                  hintText: '填入你的 API Key',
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
                decoration: const InputDecoration(
                  labelText: '模型名',
                  hintText: 'glm-4-flash',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '当前 Key：${ApiConfig(apiKey: _apiKeyController.text).maskedKey}',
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
          ],

          const Divider(height: 24),

          _SectionTitle('运行状态'),
          _StatusTile('会话持久化', widget.storeReady ? '已启用' : '初始化中…'),
          if (widget.retryStatus != null) _StatusTile('断流重试', widget.retryStatus!),
          if (widget.lifecycleStatus != null) _StatusTile('生命周期', widget.lifecycleStatus!),

          const SizedBox(height: 24),
          const Text(
            '提示：修改配置后返回对话页即可生效。',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  /// 给用户一个直观的引导：多慢才够时间切后台。
  String _delayHint(int ms) {
    if (ms < 100) return '适合快速演示';
    if (ms < 250) return '可在输出中切后台';
    return '慢速，方便切后台观察';
  }

  Future<void> _pickFailure(BuildContext context) async {
    final result = await showDialog<FailureKind?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择错误类型'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('不模拟'),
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
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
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
              child: Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            Expanded(child: Text(value, style: const TextStyle(fontSize: 12))),
          ],
        ),
      );
}
