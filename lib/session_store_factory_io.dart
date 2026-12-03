import 'package:shared_preferences/shared_preferences.dart';

import 'session_store.dart';
import 'sqlite_session_store.dart';

/// 移动端 / 桌面端：SQLite 优先，并一次性迁移旧的 SharedPreferences 数据。
///
/// 在没有 sqflite 插件的环境（例如 widget test）里回退到 SharedPreferences，
/// 保证测试与浏览器之外的嵌入式运行不会直接崩掉。
Future<SessionStore> createPlatformSessionStore(SharedPreferences prefs) async {
  try {
    final sqlite = await SqliteSessionStore.open();

    // 首次切库：SQLite 为空时把旧会话 / 草稿搬过来，然后清掉旧 key。
    // API 配置仍留在 SharedPreferences，不在迁移范围内。
    if ((await sqlite.loadAllSessions()).isEmpty) {
      final legacy = SharedPrefsSessionStore(prefs);
      for (final session in await legacy.loadAllSessions()) {
        await sqlite.saveSession(session);
      }
      final draft = await legacy.loadDraft();
      if (draft != null) await sqlite.saveDraft(draft);
      await legacy.clearAll();
    }

    return sqlite;
  } catch (e) {
    // 没有插件 / 数据库路径不可用 / 测试环境不支持时，静默降级。
    // SQLite 的读写逻辑本身由 sqlite_session_store_test.dart 覆盖。
    // ignore: avoid_print
    print('[SessionStore] SQLite 不可用，回退 SharedPreferences: $e');
    return SharedPrefsSessionStore(prefs);
  }
}
