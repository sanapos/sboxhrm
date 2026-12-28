import '../models/pos_product.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import 'pos_sell_stock_patch.dart';
import 'pos_sell_unit_views.dart';

/// Phần kho máy này đã lấy mà máy chủ chưa biết: đơn thu lúc mất mạng chưa gửi lên, món gọi thêm ở bàn đã rời.
/// Danh mục trên máy là số của máy chủ nên số còn bán phải trừ thêm phần này. Trước đây mất mạng bán 4 trong 5 phần vẫn báo còn 5,
/// bán lố thì có mạng lại máy chủ không nhận món.
class PosLocalStock {
  PosLocalStock({Iterable<PosSellStockLineDelta> taken = const [], Iterable<PosSellStockLineDelta> freed = const []})
      : taken = mergeStockLineDeltas(taken),
        freed = mergeStockLineDeltas(freed);

  /// Giỏ chưa gửi: [cart] là hàng cả giỏ lấy, [reserved] là phần máy chủ đã giữ chỗ cho hóa đơn này → chỉ phần gọi thêm.
  factory PosLocalStock.beyond(Iterable<PosSellStockLineDelta> cart, Iterable<PosSellStockLineDelta> reserved) {
    String key(PosSellStockLineDelta l) => '${l.productId}|${l.variantId ?? ''}';
    final known = {for (final l in mergeStockLineDeltas(reserved)) key(l): l.qty};
    return PosLocalStock(taken: [
      for (final l in mergeStockLineDeltas(cart))
        PosSellStockLineDelta(productId: l.productId, variantId: l.variantId, qty: l.qty - (known[key(l)] ?? 0)),
    ]);
  }

  factory PosLocalStock.sum(Iterable<PosLocalStock> parts) =>
      PosLocalStock(taken: parts.expand((s) => s.taken), freed: parts.expand((s) => s.freed));

  factory PosLocalStock.fromJson(Object? raw) {
    List<PosSellStockLineDelta> lines(String name) => [
          if (raw is Map)
            for (final l in (raw[name] as List? ?? const []).whereType<Map>())
              PosSellStockLineDelta(
                productId: '${l['id']}',
                variantId: l['variant']?.toString(),
                qty: (l['qty'] as num?)?.toDouble() ?? 0,
              ),
        ];
    return PosLocalStock(taken: lines('taken'), freed: lines('freed'));
  }

  static final none = PosLocalStock();

  /// Hàng đã rời kho.
  final List<PosSellStockLineDelta> taken;

  /// Phần máy chủ còn giữ chỗ cho hóa đơn tạm đã thu xong: đã nằm trong [taken] nên không trừ lần nữa.
  final List<PosSellStockLineDelta> freed;

  bool get isEmpty => taken.isEmpty;

  late final Set<String> _ids = {for (final l in taken) l.productId};

  /// Hai bản cùng dấu thì số còn bán như nhau.
  late final String signature =
      [taken, freed].map((lines) => lines.map((l) => '${l.productId}|${l.variantId ?? ''}|${l.qty}').join(',')).join('/');

  Map<String, Object?> toJson() => {
        for (final (name, lines) in [('taken', taken), ('freed', freed)])
          if (lines.isNotEmpty)
            name: [
              for (final l in lines) {'id': l.productId, if (l.variantId != null) 'variant': l.variantId, 'qty': l.qty},
            ],
      };

  /// Món [p] với số còn lại trên máy này; không dính hàng nào thì trả chính nó. Chỉ để hiện số và kiểm tồn: món đưa vào giỏ phải là
  /// bản gốc, kẻo trừ hai lần.
  PosProduct of(PosProduct p) {
    bool uses(List<PosComboLine>? lines) => lines?.any((l) => _ids.contains(l.componentProductId)) ?? false;
    if (isEmpty || !(_ids.contains(p.id) || uses(p.comboLines) || uses(p.recipeLines) || uses(p.stockNeeds))) return p;
    final left = applyPosSellStockLines(p, taken);
    final back = freed.where((l) => l.productId == p.id).fold(0.0, (a, l) => a + posStockLineInBase(p, l));
    return back <= 0 ? left : left.copyWith(reservedQty: (p.reservedQty - back).clamp(0.0, double.infinity));
  }

  /// Như [of], kèm tồn theo từng ĐVT / biến thể (giá, tên giữ nguyên).
  ({PosProduct product, List<PosProductUnitView> views}) sellable(PosProduct p, List<PosProductUnitView> views) {
    final left = of(p);
    return (
      product: left,
      views: identical(left, p) ? views : copyPosSellViewStock(views, buildPosSellUnitViewsFromProduct(left)),
    );
  }
}
