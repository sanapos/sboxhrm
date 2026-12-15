/// Theo dõi tem ly (hàng chờ / số tem đã in) — tách khỏi màn bán để kiểm thử.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In tem thành công cho đơn [printedOrderNo] → phiếu tem treo nào được coi là đã xử lý.
///
/// Chỉ cùng MÃ ĐƠN (khác rỗng). Trước đây xóa cả khi «cùng bàn»: mọi đơn mang đi đều có nhãn «Bàn»
/// nên tem lỗi của đơn mang đi A bị xóa khi đơn mang đi B in tem thành công; mã đơn rỗng cũng bị
/// coi là trùng.
bool cupPendingClearedByPrint({
  required String? pendingOrderNo,
  required String? printedOrderNo,
}) {
  final printed = (printedOrderNo ?? '').trim();
  if (printed.isEmpty) return false;
  return (pendingOrderNo ?? '').trim() == printed;
}

/// Khóa dòng giỏ để nhớ số tem đã in qua lần mở lại bàn. Giỏ máy bán không giữ Id dòng phía máy chủ
/// nên dùng hàng + biến thể + ĐVT; nhiều dòng cùng khóa thì chia lần lượt ([distributeCupPrinted]).
String cupLineSignature({
  required String productId,
  String? variantId,
  String? unitLabel,
}) =>
    '${productId.trim().toLowerCase()}|${(variantId ?? '').trim().toLowerCase()}'
    '|${(unitLabel ?? '').trim().toLowerCase()}';

/// Tổng số tem đã in theo khóa (cộng các dòng cùng khóa).
Map<String, double> aggregateCupPrinted(
  Iterable<({String sig, double printed})> lines,
) {
  final out = <String, double>{};
  for (final l in lines) {
    if (l.printed <= 0) continue;
    out[l.sig] = (out[l.sig] ?? 0) + l.printed;
  }
  return out;
}

/// Chia tổng tem đã in (theo khóa) lại cho từng dòng giỏ, lần lượt theo thứ tự, không vượt SL dòng.
List<double> distributeCupPrinted(
  Map<String, double> totals,
  List<({String sig, double qty})> lines,
) {
  final left = Map<String, double>.from(totals);
  return [
    for (final l in lines)
      () {
        final have = left[l.sig] ?? 0;
        if (have <= 0 || l.qty <= 0) return 0.0;
        final take = math.min(have, l.qty);
        left[l.sig] = have - take;
        return take;
      }(),
  ];
}

/// Giỏ được dựng lại trong lúc đang in tem (đồng bộ / tải lại đơn sau báo bếp): dòng vừa in tem không còn trong
/// giỏ, số tem đã in ghi lên dòng cũ bị mất → lần báo sau in lại tem cũ («1/2, 2/2»). Chuyển tổng tem đã in
/// theo khóa ([printedTotals]) sang các dòng hiện tại cùng khóa, lần lượt, không vượt SL — giữ số lớn hơn.
List<double> carryCupPrinted({
  required List<({String sig, double qty, double printed})> current,
  required Map<String, double> printedTotals,
}) {
  final dist = distributeCupPrinted(
    printedTotals,
    [for (final c in current) (sig: c.sig, qty: c.qty)],
  );
  return [
    for (var i = 0; i < current.length; i++) math.max(current[i].printed, dist[i]),
  ];
}

/// Số tem coi là đã in khi dựng lại giỏ từ đơn (mở lại bàn / đồng bộ).
///
/// Máy chủ không lưu số tem đã in. Nguồn: (1) bộ nhớ giỏ trước đó, (2) bản nhớ trên máy
/// ([PosCupLabelPrintedStore]), (3) chế độ «Tự in tem khi báo bếp»: tem in cùng lúc báo bếp ⇒ số tem đã
/// in ≈ SL đã báo bếp ([kitchenSentQty] từ máy chủ — đúng cả khi mở bàn trên máy khác).
double restoredCupPrintedQty({
  required double qty,
  double inMemory = 0,
  double saved = 0,
  double kitchenSentQty = 0,
  required bool cupPrintedWithKitchen,
}) {
  var v = math.max(inMemory, saved);
  if (cupPrintedWithKitchen) v = math.max(v, kitchenSentQty);
  return v.clamp(0.0, qty < 0 ? 0.0 : qty).toDouble();
}

/// Nhớ số tem đã in theo đơn trên máy (SharedPreferences) — giỏ dựng lại từ máy chủ không in trùng tem.
abstract final class PosCupLabelPrintedStore {
  static const _kKey = 'pos_cup_label_printed_v1';
  static const _keepFor = Duration(days: 3);
  static const _maxOrders = 300;

  static Future<Map<String, dynamic>> _all(SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(_kKey);
      if (raw == null || raw.isEmpty) return {};
      final m = jsonDecode(raw);
      return m is Map ? Map<String, dynamic>.from(m) : {};
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, double>> load(String? orderId) async {
    final id = (orderId ?? '').trim().toLowerCase();
    if (id.isEmpty) return const {};
    try {
      final prefs = await SharedPreferences.getInstance();
      final entry = (await _all(prefs))[id];
      if (entry is! Map || entry['lines'] is! Map) return const {};
      return {
        for (final e in (entry['lines'] as Map).entries)
          if (e.value is num) e.key.toString(): (e.value as num).toDouble(),
      };
    } catch (e) {
      debugPrint('PosCupLabelPrintedStore.load: $e');
      return const {};
    }
  }

  static Future<void> save(String? orderId, Map<String, double> totals) async {
    final id = (orderId ?? '').trim().toLowerCase();
    if (id.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final all = await _all(prefs);
      final now = DateTime.now();
      all.removeWhere((k, v) {
        final at = v is Map ? DateTime.tryParse('${v['at']}') : null;
        return at == null || now.difference(at) > _keepFor;
      });
      if (totals.isEmpty) {
        all.remove(id);
      } else {
        all[id] = {'at': now.toIso8601String(), 'lines': totals};
      }
      if (all.length > _maxOrders) {
        final keys = all.keys.toList()
          ..sort((a, b) => '${(all[a] as Map)['at']}'.compareTo('${(all[b] as Map)['at']}'));
        for (final k in keys.take(all.length - _maxOrders)) {
          all.remove(k);
        }
      }
      await prefs.setString(_kKey, jsonEncode(all));
    } catch (e) {
      debugPrint('PosCupLabelPrintedStore.save: $e');
    }
  }
}
