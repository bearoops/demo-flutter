import 'package:shared_preferences/shared_preferences.dart';

import 'session_store.dart';

/// Web 端没有 sqflite 插件，继续使用 SharedPreferences 存会话与草稿。
Future<SessionStore> createPlatformSessionStore(SharedPreferences prefs) async =>
    SharedPrefsSessionStore(prefs);
