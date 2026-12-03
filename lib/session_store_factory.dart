import 'package:shared_preferences/shared_preferences.dart';

import 'session_store.dart';
import 'session_store_factory_io.dart' if (dart.library.html) 'session_store_factory_web.dart';

/// 按平台创建会话存储实现。
///
/// 移动端 / 桌面端用 SQLite，Web 用 SharedPreferences。
Future<SessionStore> createSessionStore(SharedPreferences prefs) =>
    createPlatformSessionStore(prefs);
