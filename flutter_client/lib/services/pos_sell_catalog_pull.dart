import '../models/pos_product.dart';
import '../utils/pos_sell_stock_patch.dart';
import 'api_service.dart';
import 'pos_sell_catalog_cache.dart';

/// Cập nhật danh mục trên máy khi lưới món đang đóng (điện thoại ở giỏ hàng hay sơ đồ bàn, máy ngang đang thu tiền). Lưới mở thì tự làm.
/// Trước đây lưới đóng là không ai làm: mất mạng rồi mở «Chọn món» thì hiện số còn bán của lần mở trước, kể cả món chính máy này vừa gọi.
class PosSellCatalogPull {
  PosSellCatalogPull(this._api);

  final ApiService _api;

  /// Nhiều hơn thế này thì máy chủ chỉ trả một phần: để lưới món tải lại đủ.
  static const _max = 500;

  /// Mốc có nhiều thay đổi quá: thôi hỏi từ mốc đó.
  DateTime? _tooMany;

  /// Vá các món đổi từ lần trước và trả danh mục đã vá (món mới, món ngừng bán để lưới món lo). null = máy chưa có danh mục hoặc nhiều thay
  /// đổi quá; rỗng = không hỏi được máy chủ.
  Future<List<PosProduct>?> run(String storeId) async {
    final cache = PosSellCatalogCache.instance, branch = ApiService.currentBranchId ?? '';
    final synced = storeId.isEmpty ? null : (await cache.read(storeId))?.syncedAt;
    if (synced == null) return null;
    final last = cache.patchedAt, from = last != null && last.isAfter(synced) ? last : synced;
    if (_tooMany == from) return null;
    // Lùi 5 giây: tránh sót món ghi đúng lúc máy chủ chụp mốc.
    final res = await _api.getPosSellProducts(page: 1, pageSize: _max, updatedSince: from.subtract(const Duration(seconds: 5)));
    final data = res['data'];
    if (res['isSuccess'] != true || data is! Map || branch != (ApiService.currentBranchId ?? '')) return const [];
    final raw = data['items'] as List? ?? const [];
    if (raw.length >= _max) {
      _tooMany = from;
      return null;
    }
    final now = await cache.read(storeId);
    if (now?.syncedAt != synced) return now?.items ?? const []; // lưới món vừa mở và tải xong bản mới hơn
    final changed = parsePosSellProducts(raw), stocks = parsePosComponentStocks(data['componentStocks']);
    if (changed.isNotEmpty || stocks.isNotEmpty) {
      cache.patchMemoryProducts(storeId, null, (p) => changed[p.id.toLowerCase()] ?? applyPosComponentStocks(p, stocks));
      cache.patchedAt = DateTime.tryParse('${data['serverTime'] ?? ''}') ?? last;
    }
    return (await cache.read(storeId))?.items ?? const [];
  }
}
