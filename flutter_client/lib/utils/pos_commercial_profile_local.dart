import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

const _key = 'pos_commercial_profile_json';

Future<Map<String, dynamic>> loadLocalCommercialProfile() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_key);
  if (raw == null || raw.isEmpty) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return {};
}

Future<void> saveLocalCommercialProfile(Map<String, dynamic> profile) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_key, jsonEncode(profile));
}

/// Bỏ hồ sơ thương mại lưu trên máy (tên công ty, MST, tài khoản, con dấu) khi máy chuyển sang cửa hàng khác.
Future<void> clearLocalCommercialProfile() async {
  await (await SharedPreferences.getInstance()).remove(_key);
}

/// Giờ máy chủ: UpdatedAt đọc từ PostgreSQL (Kind Unspecified) ra JSON KHÔNG có «Z» nhưng là giờ UTC —
/// DateTime.tryParse hiểu thành giờ máy (lệch 7 tiếng ở VN). Chuỗi không có múi giờ thì coi là UTC.
DateTime? parseServerUtc(Object? raw) {
  final s = (raw ?? '').toString().trim();
  if (s.isEmpty) return null;
  final hasZone = RegExp(r'(Z|z|[+-]\d{2}:?\d{2})$').hasMatch(s);
  return DateTime.tryParse(hasZone ? s : '${s}Z')?.toUtc();
}

/// Bản lưu trên máy từ kết quả PUT thành công: mốc lưu = UpdatedAt của máy chủ (UTC, có «Z»).
Map<String, dynamic> commercialProfileFromServer(Map<String, dynamic> saved) {
  final out = <String, dynamic>{...saved};
  final at = parseServerUtc(saved['updatedAt'] ?? saved['UpdatedAt']) ?? DateTime.now().toUtc();
  out['clientSavedAt'] = at.toIso8601String();
  return out;
}

/// Bản trên máy vừa lưu mà server còn dữ liệu cũ thì giữ bản máy.
Map<String, dynamic> mergeCommercialProfile(
  Map<String, dynamic> remote,
  Map<String, dynamic> local,
) {
  String pick(String a, String b) =>
      (remote[a] ?? remote[b] ?? '').toString().trim();
  final localAt = parseServerUtc(local['clientSavedAt']);
  final remoteAt = parseServerUtc(remote['updatedAt'] ?? remote['UpdatedAt']);
  final localWins = localAt != null &&
      (remoteAt == null || !remoteAt.isAfter(localAt));
  if (!localWins) {
    if (pick('companyName', 'CompanyName').isNotEmpty) return remote;
    if ((local['companyName'] ?? '').toString().trim().isEmpty &&
        (local['logoPngBase64'] ?? '').toString().trim().isEmpty) {
      return remote;
    }
  }
  final out = <String, dynamic>{...remote};
  for (final e in local.entries) {
    if (e.key == 'clientSavedAt') continue;
    final v = e.value?.toString().trim() ?? '';
    if (v.isNotEmpty) out[e.key] = e.value;
  }
  if (localAt != null) out['clientSavedAt'] = local['clientSavedAt'];
  return out;
}
