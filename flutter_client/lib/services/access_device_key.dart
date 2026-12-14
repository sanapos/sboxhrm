import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Khóa máy truy cập (`sbox_access_device_key`) dùng CHUNG giữa các app SBOX trên một máy
/// (POS / KDS / BOSS / Nhân Viên / HRM) — một máy nhiều app chỉ tính một suất «thiết bị truy cập».
///
/// - Android: mỗi app khai provider chỉ-đọc trả khóa của nó cho app SBOX khác (SboxDeviceKeyShare.kt). App hỏi các
///   app anh em đang cài rồi chọn khóa NHỎ NHẤT theo thứ tự chuỗi → mọi app hội tụ về cùng một khóa.
/// - iOS: `identifierForVendor` (giống nhau giữa các app cùng nhà phát triển).
/// - Web / Windows: như cũ (khóa ngẫu nhiên lưu trong máy).
///
/// Khóa cũ của app này / app anh em gửi lên máy chủ dạng `aliasKeys` khi đăng nhập / làm mới phiên để máy chủ gộp
/// các dòng cũ (máy đã cài trước đây đang chiếm nhiều suất).
class AccessDeviceKey {
  AccessDeviceKey._();

  /// Hợp đồng với nhóm khác: nơi đọc khóa máy hiện tại.
  static const prefKey = 'sbox_access_device_key';

  /// Khóa cũ của chính app này chưa báo máy chủ gộp.
  static const pendingAliasesPrefKey = 'sbox_access_device_key_aliases';

  static const _channel = MethodChannel('com.sboxhrm/device_key_share');
  static const _maxAliases = 10;

  /// Đã hỏi app anh em trong lần chạy này (làm mới phiên không hỏi lại mỗi lần — tránh đánh thức app khác).
  static bool _siblingsAsked = false;
  static List<String> _lastSiblings = const [];

  static String _generate() {
    final r = Random.secure();
    return '${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}'
        '${r.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0')}';
  }

  static Future<List<String>> _siblingKeys({required bool refresh}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return const [];
    if (_siblingsAsked && !refresh) return _lastSiblings;
    try {
      final raw = await _channel.invokeListMethod<String>('siblingKeys').timeout(const Duration(seconds: 4));
      _lastSiblings = [
        for (final k in raw ?? const <String>[])
          if (k.trim().isNotEmpty && k.trim().length <= 80) k.trim(),
      ];
      _siblingsAsked = true;
    } catch (e) {
      // Bản Android chưa có kênh (flutter_pos) / lỗi → coi như không có app anh em.
      debugPrint('AccessDeviceKey.siblingKeys: $e');
    }
    return _lastSiblings;
  }

  static Future<String?> _iosVendorKey() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      final id = (await DeviceInfoPlugin().iosInfo).identifierForVendor?.trim() ?? '';
      // Máy chưa mở khóa lần đầu sau khởi động có thể trả rỗng / toàn số 0 → giữ khóa cũ.
      if (id.isEmpty || id.replaceAll(RegExp('[0-]'), '').isEmpty) return null;
      return 'ios-${id.toLowerCase()}';
    } catch (e) {
      debugPrint('AccessDeviceKey.iosVendorKey: $e');
      return null;
    }
  }

  /// Khóa máy hiện tại + khóa cũ cần gộp. [refreshSiblings]: hỏi lại app anh em (đăng nhập luôn hỏi lại).
  static Future<({String key, List<String> aliases})> resolve({bool refreshSiblings = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final own = (prefs.getString(prefKey) ?? '').trim();
    final pending = <String>[...?prefs.getStringList(pendingAliasesPrefKey)];

    String target;
    var siblings = const <String>[];
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS)) {
      target = own.isNotEmpty ? own : _generate();
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      target = await _iosVendorKey() ?? (own.isNotEmpty ? own : _generate());
    } else {
      siblings = await _siblingKeys(refresh: refreshSiblings);
      final all = <String>{if (own.isNotEmpty) own, ...siblings}.toList()..sort();
      target = all.isEmpty ? _generate() : all.first;
    }

    if (own.isNotEmpty && own != target && !pending.contains(own)) pending.add(own);
    pending.removeWhere((k) => k == target || k.isEmpty);
    while (pending.length > _maxAliases) {
      pending.removeAt(0);
    }
    if (own != target) await prefs.setString(prefKey, target);
    await prefs.setStringList(pendingAliasesPrefKey, pending);

    final aliases = <String>{...pending, ...siblings.where((k) => k != target)}.take(_maxAliases).toList();
    return (key: target, aliases: aliases);
  }

  /// Máy chủ đã nhận khóa cũ (đăng nhập / làm mới phiên thành công) → thôi gửi.
  static Future<void> clearPendingAliases() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(pendingAliasesPrefKey);
    } catch (_) {}
  }
}
