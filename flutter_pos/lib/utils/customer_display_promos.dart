import '../models/customer_display_models.dart';
import '../models/pos_product.dart';
import '../services/api_service.dart';
import '../services/pos_sell_catalog_cache.dart';
import 'customer_display_media.dart';

/// Số ảnh sản phẩm tối đa trên màn khách (danh sách tự chọn lẫn chiếu chung).
const int customerDisplayMaxProducts = CustomerDisplayConfig.maxProducts;

/// Sản phẩm chiếu được: đang bán và có ảnh.
bool customerDisplayCanShow(PosProduct p) => p.isActive && (p.imageUrl ?? '').trim().isNotEmpty;

List<PosProduct> _parseProducts(Map<String, dynamic> res) {
  if (res['isSuccess'] != true || res['data'] is! Map) return const [];
  final data = res['data'] as Map;
  final items = data['items'] ?? data['Items'];
  if (items is! List) return const [];
  return [
    for (final e in items)
      if (e is Map) PosProduct.fromJson(Map<String, dynamic>.from(e)),
  ];
}

/// Tìm sản phẩm theo [ids], giữ đúng thứ tự đã chọn. Món đã xóa / ngừng bán / không có ảnh bị bỏ qua.
/// [cached]: thực đơn đã có trên máy; thiếu món nào mới hỏi máy chủ món đó.
Future<List<PosProduct>> resolveCustomerDisplayProducts(
  List<String> ids, {
  required List<PosProduct> cached,
  required Future<PosProduct?> Function(String id) fetch,
}) async {
  final byId = {for (final p in cached) p.id.toLowerCase(): p};
  final found = await Future.wait([
    for (final id in ids)
      if (byId[id.toLowerCase()] case final p?)
        Future<PosProduct?>.value(p)
      else
        fetch(id).then<PosProduct?>((p) => p, onError: (_) => null),
  ]);
  return [
    for (final p in found)
      if (p != null && customerDisplayCanShow(p)) p,
  ];
}

Future<List<PosProduct>> _cachedMenu(String? storeId) async {
  final id = (storeId ?? '').trim();
  if (id.isEmpty) return const [];
  try {
    return (await PosSellCatalogCache.instance.read(id))?.items ?? const [];
  } catch (_) {
    return const [];
  }
}

/// Các sản phẩm cửa hàng đã chọn để chiếu.
Future<List<PosProduct>> loadCustomerDisplayProducts(
  ApiService api,
  List<String> ids, {
  String? storeId,
}) async {
  if (ids.isEmpty) return const [];
  return resolveCustomerDisplayProducts(
    ids,
    cached: await _cachedMenu(storeId),
    fetch: (id) async {
      final res = await api.getPosProduct(id);
      final data = res['data'];
      if (res['isSuccess'] != true || data is! Map) return null;
      return PosProduct.fromJson(Map<String, dynamic>.from(data));
    },
  );
}

/// Ảnh sản phẩm cho màn khách: đã chọn danh sách → chỉ những món đó, theo thứ tự chọn;
/// chưa chọn → chiếu chung các món đầu thực đơn có ảnh.
Future<List<CustomerDisplayPromoItem>> loadCustomerDisplayProductPromos(
  ApiService api,
  CustomerDisplayConfig cfg, {
  String? storeId,
}) async {
  if (!cfg.useProductImages) return const [];
  List<PosProduct> products;
  if (cfg.productIds.isNotEmpty) {
    products = await loadCustomerDisplayProducts(api, cfg.productIds, storeId: storeId);
  } else {
    products = await _cachedMenu(storeId);
    if (products.isEmpty) {
      products = _parseProducts(await api.getPosProducts(
        pageSize: 60,
        isDirectSale: true,
        sortBy: PosProductSortBy.menu,
        sortDesc: false,
      ));
    }
  }
  final out = <CustomerDisplayPromoItem>[];
  for (final p in products) {
    final url = resolveCustomerDisplayMediaUrl(api, p.imageUrl);
    if (url.isEmpty) continue;
    // Ảnh hàng hóa kèm tên + giá (màn phụ hiện chú thích dưới ảnh).
    out.add(CustomerDisplayPromoItem(
      title: p.name,
      imageUrl: url,
      price: p.basePrice > 0 ? p.basePrice : null,
    ));
    if (out.length >= customerDisplayMaxProducts) break;
  }
  return out;
}
