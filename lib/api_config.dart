import 'package:shared_preferences/shared_preferences.dart';

/// 真实大模型 API 配置（用户在设置页填写）。
class ApiConfig {
  final String baseUrl;
  final String apiKey;
  final String model;
  final bool useMock; // 数据来源：Mock 还是真实 API（与 API 配置一起持久化）

  const ApiConfig({
    this.baseUrl = '',
    this.apiKey = '',
    this.model = 'deepseek-flash',
    this.useMock = true,
  });

  bool get isValid => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  /// 脱敏显示：只显示 key 的前 4 和后 4 位。
  String get maskedKey {
    if (apiKey.isEmpty) return '（未配置）';
    if (apiKey.length <= 8) return '••••';
    return '${apiKey.substring(0, 4)}••••${apiKey.substring(apiKey.length - 4)}';
  }

  ApiConfig copyWith({
    String? baseUrl,
    String? apiKey,
    String? model,
    bool? useMock,
  }) {
    return ApiConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      useMock: useMock ?? this.useMock,
    );
  }
}

/// API 配置的持久化存储。
///
/// 设计说明：
/// - 用 shared_preferences 存明文 —— 这是 **Demo 作品集的权衡**：
///   方便演示和跨重启恢复，但真实生产 App 应用 Keychain/Keystore 存密钥。
/// - 编译期 dart-define 的值作为**默认值/回退**，用户在 App 内的配置覆盖它。
class ApiConfigStore {
  static const String _keyBaseUrl = 'api_config_base_url';
  static const String _keyApiKey = 'api_config_api_key';
  static const String _keyModel = 'api_config_model';
  static const String _keyUseMock = 'api_config_use_mock';

  final SharedPreferences _prefs;

  ApiConfigStore(this._prefs);

  /// 读取配置；未配置过的字段用 [defaults] 回退。
  ApiConfig load({required ApiConfig defaults}) {
    return ApiConfig(
      baseUrl: _prefs.getString(_keyBaseUrl) ?? defaults.baseUrl,
      apiKey: _prefs.getString(_keyApiKey) ?? defaults.apiKey,
      model: _prefs.getString(_keyModel) ?? defaults.model,
      useMock: _prefs.getBool(_keyUseMock) ?? defaults.useMock,
    );
  }

  /// 保存配置。空字符串也写入（允许用户清空编译期默认值）。
  Future<void> save(ApiConfig config) async {
    await _prefs.setString(_keyBaseUrl, config.baseUrl);
    await _prefs.setString(_keyApiKey, config.apiKey);
    await _prefs.setString(_keyModel, config.model);
    await _prefs.setBool(_keyUseMock, config.useMock);
  }

  Future<void> clear() async {
    await _prefs.remove(_keyBaseUrl);
    await _prefs.remove(_keyApiKey);
    await _prefs.remove(_keyModel);
    await _prefs.remove(_keyUseMock);
  }
}
