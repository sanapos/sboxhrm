import '../models/pos_product.dart';
import '../services/pos_sell_catalog_cache.dart';
import 'vn_search.dart';

/// Danh mục bán đã lưu trên máy, dùng khi không gọi được máy chủ: quét mã và gõ tìm vẫn ra hàng để bán lúc mất mạng.
class PosSavedCatalog {
  PosSavedCatalog._();

  static Future<List<PosProduct>> items() async {
    final cache = PosSellCatalogCache.instance, store = cache.lastStoreId ?? '';
    return store.isEmpty ? const [] : (await cache.read(store))?.items ?? const [];
  }

  /// Một mã vạch có thể quét ra 8 / 12 / 13 / 14 số, chỉ khác số 0 ở đầu (như PosGtin trên máy chủ).
  static Set<String> codeForms(String code) {
    final c = code.trim().toLowerCase();
    final out = {c};
    if (RegExp(r'^\d{7,14}$').hasMatch(c)) {
      final bare = _noZeros(c);
      for (final len in const [8, 12, 13, 14]) {
        if (bare.isNotEmpty && len >= bare.length) out.add(bare.padLeft(len, '0'));
      }
    }
    return out;
  }

  static String _noZeros(String s) => s.replaceFirst(RegExp(r'^0+'), '');

  /// Hàng đúng mã, theo thứ tự máy chủ tra: biến thể → đơn vị (thùng / lốc) → hàng → mã cân.
  static ({PosProduct product, String? variantId, String? unitId, String? unitLabel})? byCode(List<PosProduct> items, String code) {
    final q = code.trim().toLowerCase();
    if (q.isEmpty) return null;
    final forms = codeForms(q);
    bool same(String? barcode) => (barcode ?? '').isNotEmpty && forms.contains(barcode!.trim().toLowerCase());
    for (final p in items) {
      for (final v in p.variants ?? const <PosProductVariant>[]) {
        if (v.isActive && (v.skuCode.toLowerCase() == q || same(v.barcode))) {
          return (product: p, variantId: v.id, unitId: null, unitLabel: null);
        }
      }
    }
    for (final p in items) {
      for (final u in p.units ?? const <PosProductUnit>[]) {
        if (same(u.barcode)) return (product: p, variantId: null, unitId: u.id, unitLabel: u.unitName);
      }
    }
    for (final p in items) {
      if (p.productCode.toLowerCase() == q || same(p.barcode)) return (product: p, variantId: null, unitId: null, unitLabel: null);
    }
    final plu = RegExp(r'^\d{1,6}$').hasMatch(q) ? _noZeros(q) : '';
    for (final p in items) {
      if (plu.isNotEmpty && _noZeros((p.scalePlu ?? '').trim()) == plu) return (product: p, variantId: null, unitId: null, unitLabel: null);
    }
    return null;
  }

  /// Tên / mã / mã vạch có chứa chữ đang gõ, không phân biệt dấu.
  static List<PosProduct> search(List<PosProduct> items, String text, {int limit = 30}) {
    final q = vnFold(text.trim());
    if (q.isEmpty) return const [];
    return items
        .where((p) => vnFold(p.name).contains(q) || vnFold(p.productCode).contains(q) || vnFold(p.barcode).contains(q))
        .take(limit)
        .toList();
  }
}
