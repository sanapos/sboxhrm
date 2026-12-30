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

/// Đầu tên món trên tem in lại vì ghi chú / topping đổi sau khi đã dán. Không có chữ này thì quầy tưởng gọi thêm,
/// pha dư một ly (phiếu bếp cũng ghi «BỔ SUNG: » vì lý do đó).
const posCupRedoPrefix = 'SỬA: ';

/// Câu máy chủ tự ghi vào ghi chú đơn: đơn online, tọa độ khách, tiền cọc đặt chỗ, đơn tách, bán lúc mất mạng.
final _systemOrderNote = RegExp(
  r'\[ĐẶT NGOÀI GIỜ[^\]]*\]'
  r'|QR online — quán gọi lại xác nhận\.?'
  r'|GPS -?\d[\d.,-]*'
  r'|Cọc đã thu: [\d.,]+ ?đ'
  r'|^Tách từ \S+$'
  r'|Máy khác gọi thêm lúc mất mạng — tách từ [^,]+, chưa thu'
  r'|(?: ?\| ?)?Bán offline — cần xem lại: .*',
);

/// Ghi chú đơn đưa lên tem: chỉ phần quán hoặc khách gõ. Tem 50×30 mm không đủ chỗ cho câu máy chủ tự ghi và
/// quầy pha chế không cần. Cùng cách lọc với PosOrderNoteText.ForLabel phía API.
String cupOrderNote(String? orderNote) => (orderNote ?? '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim()
    .replaceAll(_systemOrderNote, '')
    .split(' · ')
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .join(' · ');

/// Ghi chú trên một tem: ghi chú món trước, rồi ghi chú cả đơn. Trước đây tem bỏ qua ô «Ghi chú đơn hàng» trong khi
/// đó là ô ghi chú duy nhất thấy ngay trên màn bán. Gõ trùng ở cả hai ô thì chỉ in một lần.
String? cupLabelNote({String? lineNote, String? orderNote}) {
  final line = (lineNote ?? '').trim();
  final order = cupOrderNote(orderNote);
  final both = [
    if (line.isNotEmpty) line,
    if (order.isNotEmpty && !line.toLowerCase().contains(order.toLowerCase())) order,
  ].join(' · ');
  return both.isEmpty ? null : both;
}

/// Khóa dòng giỏ để nhớ số tem đã in qua lần mở lại bàn. Giỏ máy bán không giữ Id dòng phía máy chủ
/// nên dùng hàng + biến thể + ĐVT; nhiều dòng cùng khóa thì chia lần lượt ([matchCupPrinted]).
String cupLineSignature({
  required String productId,
  String? variantId,
  String? unitLabel,
}) =>
    '${productId.trim().toLowerCase()}|${(variantId ?? '').trim().toLowerCase()}'
    '|${(unitLabel ?? '').trim().toLowerCase()}';

/// Khóa dòng kèm nội dung đã in trên tem (topping + ghi chú món). Bản nhớ của app cũ chỉ có [sig], không có nội dung.
String cupPrintedKey(String sig, String content) => '$sig\n$content';

/// Số tem đã in của một dòng và nội dung trên các tem đó. [content] khác nội dung hiện tại của dòng → tem đang dán
/// đã sai, phải in lại.
typedef CupPrinted = ({double qty, String? content});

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

/// Chia tổng tem đã in ([cupPrintedKey]) lại cho từng dòng giỏ, lần lượt theo thứ tự, không vượt SL dòng.
///
/// Tem in đúng nội dung đang có được chia trước. Còn dư tem của cùng món mà nội dung khác thì dòng đó đã đổi ghi chú /
/// topping sau khi in: trả kèm nội dung cũ để màn bán biết phải in lại.
List<CupPrinted> matchCupPrinted(
  Map<String, double> totals,
  List<({String sig, String content, double qty})> lines,
) {
  final left = Map<String, double>.from(totals);
  double take(String key, double want) {
    final have = left[key] ?? 0;
    if (have <= 0 || want <= 0) return 0;
    final n = math.min(have, want);
    left[key] = have - n;
    return n;
  }

  final out = <CupPrinted>[
    for (final l in lines) (qty: take(cupPrintedKey(l.sig, l.content), l.qty), content: l.content),
  ];
  // Bản nhớ của app cũ không ghi nội dung: coi như tem còn đúng, đừng in lại cả đơn đang mở ngay sau khi cập nhật app.
  for (var i = 0; i < lines.length; i++) {
    final more = take(lines[i].sig, lines[i].qty - out[i].qty);
    if (more > 0) out[i] = (qty: out[i].qty + more, content: lines[i].content);
  }
  for (var i = 0; i < lines.length; i++) {
    if (out[i].qty > 0) continue;
    final prefix = cupPrintedKey(lines[i].sig, '');
    final old = left.entries.where((e) => e.value > 0 && e.key.startsWith(prefix)).firstOrNull;
    if (old == null) continue;
    out[i] = (qty: take(old.key, lines[i].qty), content: old.key.substring(prefix.length));
  }
  return out;
}

/// Giỏ được dựng lại trong lúc đang in tem (đồng bộ / tải lại đơn sau báo bếp): dòng vừa in tem không còn trong
/// giỏ, số tem đã in ghi lên dòng cũ bị mất → lần báo sau in lại tem cũ («1/2, 2/2»). Chuyển tổng tem đã in
/// theo khóa ([printedTotals]) sang các dòng hiện tại cùng khóa, lần lượt, không vượt SL — giữ số lớn hơn.
List<CupPrinted> carryCupPrinted({
  required List<({String sig, String content, double qty, CupPrinted printed})> current,
  required Map<String, double> printedTotals,
}) {
  final dist = matchCupPrinted(
    printedTotals,
    [for (final c in current) (sig: c.sig, content: c.content, qty: c.qty)],
  );
  return [
    for (var i = 0; i < current.length; i++)
      () {
        final had = current[i].printed;
        final got = dist[i];
        final hadNow = had.content == null || had.content == current[i].content;
        final gotNow = got.content == current[i].content;
        if (got.qty <= 0 || (hadNow && !gotNow && had.qty > 0)) return had;
        if (hadNow && gotNow) return (qty: math.max(had.qty, got.qty), content: got.content);
        return got;
      }(),
  ];
}

/// Số tem coi là đã in khi dựng lại giỏ từ đơn (mở lại bàn / đồng bộ).
///
/// Máy chủ không lưu số tem đã in. Nguồn: (1) bản nhớ trong giỏ trước đó / trên máy ([saved], xem
/// [PosCupLabelPrintedStore]), (2) chế độ «Tự in tem khi báo bếp»: tem in cùng lúc báo bếp ⇒ số tem đã
/// in ≈ SL đã báo bếp ([kitchenSentQty] từ máy chủ — đúng cả khi mở bàn trên máy khác), mang nội dung lúc báo bếp
/// ([kitchenContent], null = không rõ, coi như chưa đổi).
CupPrinted restoredCupPrinted({
  required double qty,
  required String content,
  CupPrinted saved = (qty: 0, content: null),
  double kitchenSentQty = 0,
  String? kitchenContent,
  required bool cupPrintedWithKitchen,
}) {
  final cap = qty < 0 ? 0.0 : qty;
  final savedNow = saved.qty > 0 && (saved.content == null || saved.content == content);
  final sentNow = kitchenContent == null || kitchenContent == content;
  // Đổi ghi chú / topping mà chưa báo bếp lại thì tem còn mang nội dung cũ; đã bấm «Tem» in riêng thì tin bản nhớ.
  if (cupPrintedWithKitchen && (sentNow || !savedNow)) {
    final n = savedNow ? math.max(saved.qty, kitchenSentQty) : kitchenSentQty;
    return (qty: n.clamp(0.0, cap).toDouble(), content: sentNow ? content : kitchenContent);
  }
  return (qty: saved.qty.clamp(0.0, cap).toDouble(), content: savedNow ? content : saved.content);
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
