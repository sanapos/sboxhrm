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

  /// Mã / tên kế tiếp, không trùng [usedCodes] của cửa hàng và [usedNames] trong khu (không phân biệt hoa thường).
  ///
  /// [naming] là chữ quán tự đặt: «VIP» → VIP 1, VIP 2; «A» → A1, A2; gõ sẵn số thì đếm tiếp từ số đó
  /// («Phòng 101» → Phòng 101, Phòng 102). Trước đây tên luôn là Bàn / Phòng / Ghế / Ô + số, muốn đặt khác phải sửa
  /// từng bàn sau khi tạo.
  static List<({String code, String name})> plan({
    required String areaName,
    required int count,
    required PosResourceKind kind,
    required Set<String> usedCodes,
    Set<String> usedNames = const {},
    String naming = '',
    int startNo = 1,
  }) {
    final typed = naming.trim().replaceAll(RegExp(r'\s+'), ' ');
    final own = typed.isNotEmpty;
    final numbered = RegExp(r'^(.*?)(\d{1,4})$').firstMatch(typed);
    // Chữ đứng trước số: chữ cái lẻ («A», «Bàn A») và dấu («B-») viết liền số, còn lại cách ra.
    final head = numbered?.group(1) ??
        (!own
            ? '${kindLabel(kind)} '
            : RegExp(r'(^|\s)\p{L}$|[^\p{L}\p{N}]$', unicode: true).hasMatch(typed)
                ? typed
                : '$typed ');
    final digits = numbered?.group(2) ?? '';
    // Tên riêng có dãy mã riêng: «Tầng 1» đã có T101…T108 thì VIP vẫn đếm từ 1, không nhảy sang VIP 9.
    final prefix = codePrefix(own ? '$areaName $head' : areaName);
    final used = {for (final c in usedCodes) c.trim().toUpperCase()};
    final names = {for (final n in usedNames) n.trim().toLowerCase()};
    String codeOf(int n) => '$prefix${n.toString().padLeft(2, '0')}';
    final out = <({String code, String name})>[];
    var no = digits.isNotEmpty && startNo <= 1 ? int.parse(digits) : (startNo < 1 ? 1 : startNo);
    for (var guard = 0; out.length < count && guard < 1000; guard++, no++) {
      final name = '$head${no.toString().padLeft(digits.length, '0')}';
      if (names.contains(name.toLowerCase())) continue;
      var codeNo = no;
      while (own && used.contains(codeOf(codeNo).toUpperCase())) {
        codeNo++;
      }
      if (used.add(codeOf(codeNo).toUpperCase())) out.add((code: codeOf(codeNo), name: name));
    }
    return out;
  }

  /// Tạo khu (dùng lại khu trùng tên) + [count] bàn. Trả số bàn đã tạo và lỗi cuối (nếu có).
  static Future<({int created, String? error})> create(
    ApiService api, {
    required String areaName,
    required int count,
    required PosResourceKind kind,
    String naming = '',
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
    final inArea = [
      for (final r in existing)
        if ('${r['areaId'] ?? r['AreaId'] ?? ''}' == areaId) '${r['name'] ?? r['Name'] ?? ''}',
    ];
    var items = plan(
        areaName: name, count: count, kind: kind, usedCodes: used, usedNames: inArea.toSet(), naming: naming);

    const tileW = 120.0, tileH = 100.0, gap = 16.0;
    var created = 0;
    String? lastErr;
    var retries = 0;
    for (var i = 0; i < items.length; i++) {
      final slot = inArea.length + i;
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
      // Mã trùng với bàn không xem được / máy khác vừa tạo → lấy số kế tiếp (tên riêng thì giữ tên, đổi mã).
      while (r['isSuccess'] != true && '${r['message'] ?? ''}'.contains('đã tồn tại') && retries < 100) {
        retries++;
        used.addAll(items.map((e) => e.code));
        final others = [...items.take(i), ...items.skip(i + 1)];
        final next = plan(
            areaName: name, count: 1, kind: kind, usedCodes: used, naming: naming,
            usedNames: {...inArea, for (final e in others) e.name}).first;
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
