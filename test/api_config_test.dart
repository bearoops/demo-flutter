import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:demo_flutter/api_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ApiConfig', () {
    test('isValid：baseUrl 和 apiKey 都非空才有效', () {
      expect(const ApiConfig().isValid, isFalse);
      expect(
        const ApiConfig(baseUrl: 'https://api.example.com').isValid,
        isFalse,
        reason: '缺 apiKey 无效',
      );
      expect(
        const ApiConfig(baseUrl: 'https://api.example.com', apiKey: 'sk-123').isValid,
        isTrue,
      );
      expect(
        const ApiConfig(baseUrl: '   ', apiKey: 'sk-123').isValid,
        isFalse,
        reason: '空白 baseUrl 无效',
      );
    });

    test('maskedKey 脱敏显示', () {
      expect(const ApiConfig().maskedKey, '（未配置）');
      expect(
        const ApiConfig(apiKey: 'sk-1234567890abcdef').maskedKey,
        'sk-1••••cdef',
      );
      expect(const ApiConfig(apiKey: 'short').maskedKey, '••••');
    });

    test('copyWith 只改指定字段', () {
      const original = ApiConfig(
        baseUrl: 'https://a.com',
        apiKey: 'key',
        model: 'model-x',
        useMock: false,
      );
      final updated = original.copyWith(model: 'model-y');
      expect(updated.baseUrl, 'https://a.com');
      expect(updated.apiKey, 'key');
      expect(updated.model, 'model-y');
      expect(updated.useMock, isFalse, reason: 'copyWith 应保留 useMock');
    });
  });

  group('ApiConfigStore 持久化', () {
    test('保存后新建实例仍能读到（跨重启）', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      await store.save(const ApiConfig(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test-1234',
        model: 'test-model',
      ));

      final prefsAfter = await SharedPreferences.getInstance();
      final loaded = ApiConfigStore(prefsAfter).load(
        defaults: const ApiConfig(),
      );
      expect(loaded.baseUrl, 'https://api.example.com/v1');
      expect(loaded.apiKey, 'sk-test-1234');
      expect(loaded.model, 'test-model');
    });

    test('未配置时用编译期默认值回退', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      final loaded = store.load(
        defaults: const ApiConfig(
          baseUrl: 'https://default.example.com',
          apiKey: 'default-key',
          model: 'default-model',
        ),
      );
      expect(loaded.baseUrl, 'https://default.example.com');
      expect(loaded.apiKey, 'default-key');
      expect(loaded.model, 'default-model');
    });

    test('保存空字符串可清空编译期默认值', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      await store.save(const ApiConfig(baseUrl: '', apiKey: '', model: 'deepseek-flash'));
      final loaded = store.load(
        defaults: const ApiConfig(
          baseUrl: 'https://default.example.com',
          apiKey: 'default-key',
        ),
      );
      expect(loaded.baseUrl, '', reason: '空字符串应覆盖默认值');
      expect(loaded.apiKey, '');
      expect(loaded.model, 'deepseek-flash');
    });

    test('useMock 默认 true，关闭后跨重启仍能读回 false', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      // 未配置时默认 Mock
      final initial = store.load(defaults: const ApiConfig());
      expect(initial.useMock, isTrue, reason: '首次启动默认 Mock，无需 Key');

      // 用户关掉 Mock，保存
      await store.save(const ApiConfig(
        baseUrl: 'https://api.example.com',
        apiKey: 'sk-test',
        useMock: false,
      ));

      final prefsAfter = await SharedPreferences.getInstance();
      final afterRestart = ApiConfigStore(prefsAfter)
          .load(defaults: const ApiConfig());
      expect(afterRestart.useMock, isFalse,
          reason: 'Mock 开关应随 API 配置一起持久化');
    });

    test('clear 会清掉 useMock，回退到默认值', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      await store.save(const ApiConfig(useMock: false));
      expect(store.load(defaults: const ApiConfig()).useMock, isFalse);

      await store.clear();
      expect(
        store.load(defaults: const ApiConfig()).useMock,
        isTrue,
        reason: 'clear 后应回退到默认 Mock',
      );
    });

    test('clear 恢复为默认值回退', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = ApiConfigStore(prefs);

      await store.save(const ApiConfig(baseUrl: 'https://a.com', apiKey: 'k'));
      await store.clear();
      final loaded = store.load(
        defaults: const ApiConfig(baseUrl: 'https://default.com', apiKey: 'd'),
      );
      expect(loaded.baseUrl, 'https://default.com');
      expect(loaded.apiKey, 'd');
    });
  });
}
