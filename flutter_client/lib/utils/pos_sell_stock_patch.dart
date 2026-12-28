import '../models/pos_product.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import 'pos_combo_stock.dart';
import 'pos_qty_rules.dart';

/// Một dòng điều chỉnh tồn — khớp logic server (SP / biến thể / ĐVT quy đổi).
class PosSellStockLineDelta {
  final String productId;
  final String? variantId;
  final double qty;
  final bool addBack;

  const PosSellStockLineDelta({
    required this.productId,
    this.variantId,
    required this.qty,
    this.addBack = false,
  });
}

double _stockDeltaInBase(PosProductVariant? variant, double qtyInUnit) {
  if (variant != null && variantIsBaseUnitOnly(variant)) {
    final rate = parseVariantConversionRate(variant.attributeJson);
    return qtyInUnit * (rate > 0 ? rate : 1);
  }
  return qtyInUnit;
}

/// Số lượng của [line] quy về ĐVT gốc của [product].
double posStockLineInBase(PosProduct product, PosSellStockLineDelta line) =>
    _stockDeltaInBase(product.variants?.where((v) => v.id == line.variantId).firstOrNull, line.qty);

PosProductVariant _variantWithQty(PosProductVariant v, double qty) {
  return PosProductVariant(
    id: v.id,
    skuCode: v.skuCode,
    barcode: v.barcode,
    name: v.name,
    attributeJson: v.attributeJson,
    costPrice: v.costPrice,
    basePrice: v.basePrice,
    onHandQty: qty,
    isActive: v.isActive,
  );
}

/// Áp dụng một dòng tồn lên bản sao [product] (bán = trừ, trả/nhập = cộng).
PosProduct applyPosSellStockLine(PosProduct product, PosSellStockLineDelta line) {
  if (line.qty <= 0 || line.productId != product.id) return product;

  final sign = line.addBack ? 1.0 : -1.0;
  PosProductVariant? variant;
  if (line.variantId != null && line.variantId!.isNotEmpty) {
    variant = product.variants?.where((v) => v.id == line.variantId).firstOrNull;
  }

  if (variant != null && variantIsBaseUnitOnly(variant)) {
    final baseDelta = _stockDeltaInBase(variant, line.qty);
    final next = (product.onHandQty + sign * baseDelta).clamp(0.0, double.infinity);
    return product.copyWith(onHandQty: next);
  }

  if (variant != null && product.variants != null) {
    final variants = product.variants!.map((v) {
      if (v.id != variant!.id) return v;
      final next = (v.onHandQty + sign * line.qty).clamp(0.0, double.infinity);
      return _variantWithQty(v, next);
    }).toList();
    return product.copyWithVariants(variants);
  }

  final next = (product.onHandQty + sign * line.qty).clamp(0.0, double.infinity);
  return product.copyWith(onHandQty: next);
}

PosProduct applyPosSellStockLines(
  PosProduct product,
  Iterable<PosSellStockLineDelta> lines,
) {
  var p = product;
  for (final line in lines) {
    if (line.productId != product.id) continue;
    p = applyPosSellStockLine(p, line);
  }

  // Combo / món định lượng dùng hàng vừa bán: sửa cả tồn thành phần của nó.
  return _withComponentStock(p, (cl) {
    double? onHand;
    for (final line in lines) {
      if (line.productId != cl.componentProductId || line.qty <= 0) continue;
      onHand = (onHand ?? cl.componentOnHandQty) + (line.addBack ? line.qty : -line.qty);
    }
    return onHand?.clamp(0.0, double.infinity);
  });
}

/// Máy chủ báo tồn mới của thành phần combo / nguyên liệu ([stocks]: id chữ thường → tồn) → tính lại số còn bán của
/// combo và món định lượng dùng nó. Món không dùng thành phần nào trong đó thì trả lại chính nó.
PosProduct applyPosComponentStocks(PosProduct product, Map<String, double> stocks) => stocks.isEmpty
    ? product
    : _withComponentStock(product, (cl) => stocks[cl.componentProductId.toLowerCase()]);

/// Danh mục vừa đồng bộ: chép tồn của [now] sang món đang nằm trong giỏ; giá, tên, topping của dòng giữ nguyên.
PosProduct copyPosSellStock(PosProduct p, PosProduct now) {
  if (identical(p, now)) return p;
  final byId = {for (final v in now.variants ?? const <PosProductVariant>[]) v.id: v.onHandQty};
  List<PosComboLine>? filled(List<PosComboLine>? lines) => lines?.isNotEmpty == true ? lines : null;
  return p.copyWith(
    onHandQty: now.onHandQty,
    reservedQty: now.reservedQty,
    sellableQty: now.sellableQty,
    comboLines: filled(now.comboLines),
    recipeLines: filled(now.recipeLines),
    stockNeeds: filled(now.stockNeeds),
    variants: p.variants?.map((v) => byId.containsKey(v.id) ? _variantWithQty(v, byId[v.id]!) : v).toList(),
  );
}

/// Tồn theo từng ĐVT / biến thể của dòng giỏ tính lại theo [now] (dựng từ món vừa đồng bộ), giá đang bán giữ nguyên.
List<PosProductUnitView> copyPosSellViewStock(List<PosProductUnitView> views, List<PosProductUnitView> now) {
  final byKey = {for (final v in now) v.viewKey: v.onHandQty};
  return [
    for (final v in views)
      PosProductUnitView(
        viewKey: v.viewKey,
        label: v.label,
        variantId: v.variantId,
        unitId: v.unitId,
        displayCode: v.displayCode,
        basePrice: v.basePrice,
        costPrice: v.costPrice,
        onHandQty: byKey[v.viewKey] ?? v.onHandQty,
      ),
  ];
}

/// Các món trong phản hồi danh mục bán (id chữ thường → món), kèm số bán được của combo. Món nào hỏng dữ liệu thì chỉ bỏ món đó.
Map<String, PosProduct> parsePosSellProducts(Object? items) {
  final out = <String, PosProduct>{};
  for (final e in items is List ? items.whereType<Map>() : const <Map>[]) {
    try {
      final p = applyComboSellableToProduct(PosProduct.fromJson(Map<String, dynamic>.from(e)));
      out[p.id.toLowerCase()] = p;
    } catch (_) {}
  }
  return out;
}

/// «componentStocks» của lệnh hỏi phần thay đổi danh mục; máy chủ bản cũ không gửi → rỗng.
Map<String, double> parsePosComponentStocks(dynamic raw) => {
      if (raw is List)
        for (final e in raw)
          if (e is Map && e['qty'] is num) '${e['id']}'.toLowerCase(): (e['qty'] as num).toDouble(),
    };

/// [next] trả tồn mới của một thành phần, null = không đổi.
PosProduct _withComponentStock(PosProduct p, double? Function(PosComboLine line) next) {
  var changed = false;
  List<PosComboLine>? patch(List<PosComboLine>? lines) => lines?.map((cl) {
        final onHand = next(cl);
        if (onHand == null || onHand == cl.componentOnHandQty) return cl;
        changed = true;
        return cl.copyWith(componentOnHandQty: onHand);
      }).toList();
  final combo = patch(p.comboLines), recipe = patch(p.recipeLines), needs = patch(p.stockNeeds);
  if (!changed) return p;
  final out = p.copyWith(comboLines: combo, recipeLines: recipe, stockNeeds: needs);
  final fraction = PosQtyRules.allowsDecimal(p);
  final base = out.recipeLinesFor(null);
  if (base.isNotEmpty) {
    final can = computeComboSellableQty(base, allowFraction: fraction);
    return out.copyWith(onHandQty: can, sellableQty: can);
  }
  if (p.productType != PosProductType.combo) return out; // chỉ khai định lượng theo size: kiểm lúc thêm vào giỏ
  final can = computeComboSellableQty(out.comboStockLines, allowFraction: fraction);
  return out.copyWith(sellableQty: p.comboTrackStock && p.onHandQty < can ? p.onHandQty : can);
}

List<PosSellStockLineDelta> mergeStockLineDeltas(
  Iterable<PosSellStockLineDelta> lines,
) {
  final map = <String, PosSellStockLineDelta>{};
  for (final line in lines) {
    if (line.qty <= 0) continue;
    final key = '${line.productId}|${line.variantId ?? ''}|${line.addBack}';
    final existing = map[key];
    if (existing == null) {
      map[key] = line;
    } else {
      map[key] = PosSellStockLineDelta(
        productId: line.productId,
        variantId: line.variantId,
        qty: existing.qty + line.qty,
        addBack: line.addBack,
      );
    }
  }
  return map.values.toList();
}
