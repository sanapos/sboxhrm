import 'package:flutter/foundation.dart';
import '../utils/notification_category_utils.dart';
import '../utils/notification_group_settings.dart';
import 'api_service.dart';

/// In-memory cache of per-user notification category preferences (from API).
class NotificationPreferencesCache {
  NotificationPreferencesCache._();
  static final NotificationPreferencesCache instance =
      NotificationPreferencesCache._();

  final Map<String, bool> _byCode = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get isLoaded => _loaded;

  Future<void> ensureLoaded([ApiService? api]) async {
    if (_loaded) return;
    if (_loading != null) {
      await _loading;
      return;
    }
    _loading = refresh(api ?? ApiService());
    try {
      await _loading;
    } finally {
      _loading = null;
    }
  }

  Future<void> refresh(ApiService api) async {
    _byCode.clear();
    try {
      final result = await api.getNotificationPreferences();
      if (result['isSuccess'] == true && result['data'] is List) {
        _byCode.addAll(NotificationGroupSettings.mergePreferences(result['data'] as List));
      }
    } catch (e) {
      debugPrint('NotificationPreferencesCache.refresh failed: $e');
    }
    _loaded = true;
    await NotificationGroupSettings.syncFromCategoryMap(_byCode);
  }

  /// [prefs]: danh sách đầy đủ, không chỉ loại vừa đổi (nhiều loại có thể gộp về một mã).
  void applyFromPreferenceList(List<Map<String, dynamic>> prefs) {
    _byCode.addAll(NotificationGroupSettings.mergePreferences(prefs));
    _loaded = true;
    // ignore: discarded_futures
    NotificationGroupSettings.syncFromCategoryMap(_byCode);
  }

  void clear() {
    _byCode.clear();
    _loaded = false;
  }

  bool isCategoryEnabled({
    String? categoryCode,
    String? relatedEntityType,
  }) {
    final code = NotificationCategoryUtils.resolveCategory(
      categoryCode: categoryCode,
      relatedEntityType: relatedEntityType,
    );
    return _byCode[code] ?? true;
  }
}
