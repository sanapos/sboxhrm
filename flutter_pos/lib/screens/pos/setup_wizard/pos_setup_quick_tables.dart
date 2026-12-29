import '../../../models/pos_sell_industry.dart';
import '../../../services/api_service.dart';

/// Tạo nhanh «N bàn trong khu M» bằng API sơ đồ sẵn có (như nút «Tạo nhanh» trên Sơ đồ bàn).
abstract final class PosSetupQuickTables {
  /// Tiền tố mã từ tên khu: «Tầng 1» → «T1», «Khu A» → «KA» (cùng quy tắc màn Sơ đồ).
  static String codePrefix(String areaName) {
    final raw = areaName.trim();
    if (raw.isEmpty) return 'B';
    final digits = RegExp(r'\d+').allMatches(raw).map((m) => m.group(0)!).join();
    final letters = raw
        .replaceAll(RegExp(r'[^a-zA-ZÀ-ỹ]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase())
        .join();
    var prefix = '$letters$digits';
    if (prefix.isEmpty) prefix = raw.length <= 3 ? raw.toUpperCase() : raw.substring(0, 3).toUpperCase();
    if (prefix.length > 6) prefix = prefix.substring(0, 6);
    return prefix;
  }

  static PosResourceKind kindFor(PosSellProfile p) => switch (p) {
        PosSellProfile.salon => PosResourceKind.chair,
        PosSellProfile.roomHourly || PosSellProfile.hotel => PosResourceKind.room,
        _ => PosResourceKind.table,
      };

  static String kindLabel(PosResourceKind k) => switch (k) {
        PosResourceKind.chair => 'Ghế',
        PosResourceKind.room => 'Phòng',
        PosResourceKind.other => 'Ô',
        PosResourceKind.table => 'Bàn',
      };

  /// Mã / tên kế tiếp không trùng [usedCodes] (không phân biệt hoa thường).
  static List<({String code, String name})> plan({
    required String areaName,
    required int count,
    required PosResourceKind kind,
    required Set<String> usedCodes,
    int startNo = 1,
  }) {
    final prefix = codePrefix(areaName);
    final used = {for (final c in usedCodes) c.trim().toUpperCase()};
    final out = <({String code, String name})>[];
    var no = startNo < 1 ? 1 : startNo;
    var guard = 0;
    while (out.length < count && guard < 1000) {
      guard++;
      final code = '$prefix${no.toString().padLeft(2, '0')}';
      if (used.add(code.toUpperCase())) out.add((code: code, name: '${kindLabel(kind)} $no'));
      no++;
    }
    return out;
  }

  /// Tạo khu (dùng lại khu trùng tên) + [count] bàn. Trả số bàn đã tạo và lỗi cuối (nếu có).
  static Future<({int created, String? error})> create(
    ApiService api, {
    required String areaName,
    required int count,
    required PosResourceKind kind,
    int capacity = 4,
  }) async {
    final name = areaName.trim();
    if (name.isEmpty || count < 1) return (created: 0, error: 'Nhập tên khu và số lượng');

    final areasRes = await api.getPosServiceAreas();
    final areas = [
      if (areasRes['data'] is List)
        for (final e in (areasRes['data'] as List).whereType<Map>())
          PosServiceAreaDto.fromJson(Map<String, dynamic>.from(e)),
    ];
    String? areaId;
    for (final a in areas) {
      if (a.name.trim().toLowerCase() == name.toLowerCase()) areaId = a.id;
    }
    if (areaId == null) {
      final r = await api.createPosServiceArea({'name': name, 'sortOrder': areas.length, 'isActive': true});
      final d = r['data'];
      if (r['isSuccess'] != true || d is! Map) {
        return (created: 0, error: r['message']?.toString() ?? 'Không tạo được khu');
      }
      areaId = '${d['id'] ?? d['Id'] ?? ''}';
    }

    final resRes = await api.getPosServiceResources();
    final existing = <Map>[
      if (resRes['data'] is List) ...(resRes['data'] as List).whereType<Map>(),
    ];
    final used = {for (final r in existing) '${r['code'] ?? r['Code'] ?? ''}'};
    final inArea = existing.where((r) => '${r['areaId'] ?? r['AreaId'] ?? ''}' == areaId).length;
    var items = plan(areaName: name, count: count, kind: kind, usedCodes: used);

    const tileW = 120.0, tileH = 100.0, gap = 16.0;
    var created = 0;
    String? lastErr;
    var retries = 0;
    for (var i = 0; i < items.length; i++) {
      final slot = inArea + i;
      final body = <String, dynamic>{
        'areaId': areaId,
        'code': items[i].code,
        'name': items[i].name,
        'resourceKind': kind.apiValue,
        'capacity': capacity,
        'sortOrder': slot,
        'isActive': true,
        'layoutX': (slot % 4) * (tileW + gap),
        'layoutY': (slot ~/ 4) * (tileH + gap),
        'layoutW': tileW,
        'layoutH': tileH,
      };
      var r = await api.createPosServiceResource(body);
      // Mã trùng với bàn không xem được / máy khác vừa tạo → lấy số kế tiếp.
      while (r['isSuccess'] != true && '${r['message'] ?? ''}'.contains('đã tồn tại') && retries < 100) {
        retries++;
        used.addAll(items.map((e) => e.code));
        final next = plan(areaName: name, count: 1, kind: kind, usedCodes: used).first;
        items = [...items.take(i), next, ...items.skip(i + 1)];
        body['code'] = next.code;
        body['name'] = next.name;
        r = await api.createPosServiceResource(body);
      }
      if (r['isSuccess'] == true) {
        created++;
      } else {
        lastErr = r['message']?.toString();
        break;
      }
    }
    return (created: created, error: lastErr);
  }
}
