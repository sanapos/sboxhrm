/// Giỏ bàn sửa lúc mất mạng, có mạng lại mà bàn đang mở (giữ khóa) trên máy khác: máy chủ không cho lưu đè.
/// Màn bán báo rõ phần chưa lưu và tự gửi lại (máy chủ gộp 3 chiều theo bản nền) khi máy kia nhả / hết hạn giữ bàn.
class PosOfflineCartLock {
  PosOfflineCartLock._();

  /// Khóa gộp dòng: món + biến thể + ghi chú. Bỏ topping vì chuỗi JSON topping máy chủ trả và máy tự dựng có thể
  /// khác định dạng — so sánh theo nó sẽ ra «chưa lưu» giả.
  static String lineKey(String productId, String? variantId, String? note) =>
      '${productId.toLowerCase()}|${(variantId ?? '').toLowerCase()}|${(note ?? '').trim()}';

  /// Món trên giỏ máy này nhiều hơn bản đồng bộ lần cuối với máy chủ ([baseLines] — dạng JSON dòng đơn) =
  /// phần gọi thêm chưa lên máy chủ. Không có bản nền → cả giỏ là chưa lưu.
  static List<({String name, double qty})> unsavedExtras(
    List<({String productId, String? variantId, String? note, String name, double qty})> local,
    List<Map<String, dynamic>>? baseLines,
  ) {
    final base = <String, double>{};
    for (final b in baseLines ?? const <Map<String, dynamic>>[]) {
      final pid = (b['productId'] ?? b['ProductId'])?.toString();
      if (pid == null || pid.isEmpty) continue;
      final k = lineKey(pid, (b['variantId'] ?? b['VariantId'])?.toString(),
          (b['lineNote'] ?? b['LineNote'])?.toString());
      final q = b['qty'] ?? b['Qty'];
      base[k] = (base[k] ?? 0) + (q is num ? q.toDouble() : double.tryParse('$q') ?? 0);
    }
    final order = <String>[];
    final names = <String, String>{};
    final mine = <String, double>{};
    for (final l in local) {
      final k = lineKey(l.productId, l.variantId, l.note);
      if (!mine.containsKey(k)) order.add(k);
      names.putIfAbsent(k, () => l.name);
      mine[k] = (mine[k] ?? 0) + l.qty;
    }
    final out = <({String name, double qty})>[];
    for (final k in order) {
      final extra = (mine[k] ?? 0) - (base[k] ?? 0);
      if (extra > 0.0001) out.add((name: names[k] ?? '', qty: extra));
    }
    return out;
  }

  static String qtyText(double q) =>
      q == q.roundToDouble() ? q.toStringAsFixed(0) : q.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');

  /// «Phở bò ×2, Trà đá ×1» — tối đa [max] món, còn lại «… và N món khác».
  static String describe(Iterable<({String name, double qty})> lines, {int max = 6}) {
    final list = lines.toList();
    final shown = list.take(max).map((l) => '${l.name} ×${qtyText(l.qty)}').join(', ');
    return list.length > max ? '$shown … và ${list.length - max} món khác' : shown;
  }
}
