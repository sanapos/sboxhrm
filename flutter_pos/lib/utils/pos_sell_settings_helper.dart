import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/pos_sell_industry.dart';
import '../services/api_service.dart';
import '../screens/main_layout.dart' show ScreenRefreshNotifier;

/// Load / save chung cho các màn thiết lập ngành / màn phụ / hủy-trả.
///
/// Lưu KHÔNG ghi đè thay đổi của máy khác: lúc lưu tải bản mới nhất trên máy chủ, lấy phần màn này đã sửa
/// (so bản màn đã tải [load] với bản đang sửa — từng trường, từng khóa gốc của ExtraJson) áp lên bản mới nhất
/// rồi mới gửi. Trước đây mọi màn gửi nguyên bộ thiết lập + nguyên ExtraJson → máy cầm bản cũ lưu là trả lại
/// thiết lập máy khác vừa đổi. Cùng khóa bị 2 máy sửa cùng lúc thì máy lưu sau thắng.
class PosSellSettingsHelper {
  PosSellSettingsHelper(this._api);

  final ApiService _api;

  /// Bản máy chủ mà màn này đang sửa (lần [load] / lưu gần nhất của helper này) — gốc để tính phần đã sửa.
  PosStoreSellSettingsDto? _base;

  /// Ngành lần tải / lưu gần nhất — cho màn tĩnh (hub báo cáo…) lọc mục theo ngành không cần gọi API.
  static PosSellProfile? lastProfile;

  /// Cửa hàng đang có dữ liệu của chức năng nào — màn tĩnh (hub báo cáo, lọc loại hàng) hiện mục theo dữ liệu thật
  /// chứ không chỉ theo tên ngành: cafe đổi sang bán lẻ vẫn còn báo cáo NVL; khách sạn đổi ngành vẫn có sổ lưu trú.
  /// null = chưa tải (hiện theo ngành như cũ).
  static Map<String, bool>? lastUsage;

  /// Có dữ liệu chức năng [key] (fnbItems, timedProducts, dayProducts, packProducts, sessionBalances, shipments,
  /// reservations, stayGuests).
  static bool usageHas(String key) => lastUsage?[key] == true;

  /// Tải [lastUsage] (lỗi / máy chủ cũ thì giữ nguyên).
  static Future<void> refreshUsage(ApiService api) async {
    try {
      final res = await api.getPosFeatureUsage();
      if (res['isSuccess'] == true && res['data'] is Map) {
        lastUsage = {
          for (final e in (res['data'] as Map).entries) e.key.toString(): e.value == true,
        };
      }
    } catch (_) {}
  }

  Future<({PosStoreSellSettingsDto? settings, String? error})> load() async {
    final res = await _api.getPosSellSettings();
    if (res['isSuccess'] == true && res['data'] is Map) {
      final s = PosStoreSellSettingsDto.fromJson(
        Map<String, dynamic>.from(res['data'] as Map),
      );
      lastProfile = s.sellProfile;
      _base = s;
      unawaited(refreshUsage(_api));
      return (settings: s, error: null);
    }
    return (
      settings: null,
      error: res['message']?.toString() ?? 'Không tải được thiết lập',
    );
  }

  /// [base] = bản màn đã tải để sửa (mặc định: bản helper này tải / lưu gần nhất). Không có gốc → gửi nguyên
  /// bản như trước.
  Future<({PosStoreSellSettingsDto? settings, String? error, int? status})>
      save(
    PosStoreSellSettingsDto s, {
    bool applyDefaults = false,
    bool quietRefresh = true,
    PosStoreSellSettingsDto? base,
  }) async {
    final original = base ?? _base;
    var body = s.toSaveBody(applyProfileDefaults: applyDefaults);
    if (original != null) {
      final latestRes = await _api.getPosSellSettings();
      final latest = latestRes['isSuccess'] == true && latestRes['data'] is Map
          ? PosStoreSellSettingsDto.fromJson(
              Map<String, dynamic>.from(latestRes['data'] as Map))
          : null;
      body = mergeSaveBody(
        base: original.toSaveBody(applyProfileDefaults: applyDefaults),
        edited: body,
        latest: latest?.toSaveBody(applyProfileDefaults: applyDefaults),
      );
    }
    final res = await _api.updatePosSellSettings(body);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final next = PosStoreSellSettingsDto.fromJson(
        Map<String, dynamic>.from(res['data'] as Map),
      );
      lastProfile = next.sellProfile;
      _base = next;
      if (quietRefresh) {
        ScreenRefreshNotifier.refreshPosSellIndustry();
      }
      return (settings: next, error: null, status: null);
    }
    return (
      settings: null,
      error: res['message']?.toString() ?? 'Không lưu được',
      status: res['statusCode'] is int ? res['statusCode'] as int : null,
    );
  }

  /// Thân lưu = [latest] (bản mới nhất trên máy chủ) + phần [edited] khác [base]: từng trường; ExtraJson theo
  /// từng khóa gốc. «SP tính giờ mặc định» chỉ gửi khi màn này đổi (không thì máy chủ giữ nguyên).
  /// [latest] null (không tải được) → gửi [edited] như cũ.
  @visibleForTesting
  static Map<String, dynamic> mergeSaveBody({
    required Map<String, dynamic> base,
    required Map<String, dynamic> edited,
    Map<String, dynamic>? latest,
  }) {
    const hourlyKey = 'defaultHourlyProductId';
    const hourlyFlag = 'setDefaultHourlyProductId';
    final hourlyChanged = (base[hourlyKey] ?? '') != (edited[hourlyKey] ?? '');
    final out = <String, dynamic>{};
    if (latest == null) {
      out.addAll(edited);
    } else {
      out.addAll(latest);
      for (final e in edited.entries) {
        if (e.key == 'extraJson' || e.key == hourlyKey || e.key == hourlyFlag) continue;
        if (!_jsonEq(base[e.key], e.value) || !latest.containsKey(e.key)) {
          out[e.key] = e.value;
        }
      }
      // Không suy cờ từ bản mới nhất: luôn theo màn đang lưu.
      out['applyProfileDefaults'] = edited['applyProfileDefaults'];
      final extra = mergeExtraJson(
        base: base['extraJson'] as String?,
        edited: edited['extraJson'] as String?,
        latest: latest['extraJson'] as String?,
      );
      if (extra == null) {
        out.remove('extraJson');
      } else {
        out['extraJson'] = extra;
      }
    }
    out.remove(hourlyKey);
    out.remove(hourlyFlag);
    if (hourlyChanged) {
      out[hourlyKey] = edited[hourlyKey];
      out[hourlyFlag] = true;
    }
    return out;
  }

  /// ExtraJson: khóa gốc [edited] khác [base] (thêm / sửa / xóa) áp lên [latest]; khóa khác theo [latest].
  /// JSON hỏng → dùng [edited] như cũ.
  @visibleForTesting
  static String? mergeExtraJson({String? base, String? edited, String? latest}) {
    Map<String, dynamic>? parse(String? raw) {
      if (raw == null || raw.trim().isEmpty) return <String, dynamic>{};
      try {
        final v = jsonDecode(raw);
        return v is Map ? Map<String, dynamic>.from(v) : null;
      } catch (_) {
        return null;
      }
    }

    if (edited == null) return latest;
    final b = parse(base);
    final e = parse(edited);
    final l = parse(latest);
    if (b == null || e == null || l == null) return edited;
    var changed = false;
    for (final key in {...b.keys, ...e.keys}) {
      if (_jsonEq(b[key], e[key]) && b.containsKey(key) == e.containsKey(key)) continue;
      changed = true;
      if (e.containsKey(key)) {
        l[key] = e[key];
      } else {
        l.remove(key);
      }
    }
    if (!changed) return latest ?? edited;
    return jsonEncode(l);
  }

  /// So sánh giá trị JSON không phụ thuộc thứ tự khóa (8 == 8.0).
  static bool _jsonEq(dynamic a, dynamic b) {
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final k in a.keys) {
        if (!b.containsKey(k) || !_jsonEq(a[k], b[k])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonEq(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }
}
