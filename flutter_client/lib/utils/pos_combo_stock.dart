import '../models/pos_product.dart';
import '../models/pos_sale_order.dart';
import 'pos_qty_rules.dart';

bool comboLineDeductsStock(PosComboLine cl) =>
    posProductTypeFromString(cl.componentProductType).tracksInventory && cl.trackStock;

/// Số combo có thể bán = min(tồn thành phần có kho / qty). Dịch vụ bỏ qua.
/// [allowFraction]: combo / món bán số lẻ giữ phần lẻ (còn 0,7 vẫn bán được 0,5) — làm tròn xuống
/// số nguyên trước đây báo «Hết hàng». Khớp PosQtyRules.CanMake phía máy chủ.
double computeComboSellableQty(List<PosComboLine> lines, {bool allowFraction = false}) {
  final stockLines = lines.where(comboLineDeductsStock).toList();
  if (stockLines.isEmpty) return double.infinity;
  var min = double.infinity;
  for (final cl in stockLines) {
    if (cl.qty <= 0) return 0;
    final canMake = cl.componentOnHandQty / cl.qty;
    if (canMake < min) min = canMake;
  }
  if (!min.isFinite) return 0;
  final v = allowFraction ? (min * 10000).floorToDouble() / 10000 : min.floorToDouble();
  return v.clamp(0, double.infinity);
}

/// Tồn hiển thị trên lưới bán cho combo/dịch vụ/hàng hóa.
double resolveProductSellableQty(PosProduct product) {
  // Món có định lượng: tồn theo NVL của định lượng «mọi size» (size khai riêng kiểm tra lúc thêm vào giỏ).
  if (product.hasRecipe && product.recipeLinesFor(null).isNotEmpty) {
    if (product.sellableQty != null) return product.sellableQty!;
    return computeComboSellableQty(product.recipeLinesFor(null),
        allowFraction: PosQtyRules.allowsDecimal(product));
  }
  if (product.productType == PosProductType.service) {
    return double.infinity;
  }
  if (product.productType == PosProductType.combo) {
    var fromComponents = product.sellableQty;
    fromComponents ??=
        computeComboSellableQty(product.comboStockLines, allowFraction: PosQtyRules.allowsDecimal(product));
    if (fromComponents >= 999999998) fromComponents = double.infinity;
    if (!product.comboTrackStock) {
      return fromComponents.isInfinite ? double.infinity : fromComponents;
    }
    if (fromComponents.isInfinite) return product.onHandQty;
    final capped = product.onHandQty < fromComponents
        ? product.onHandQty
        : fromComponents;
    return capped < 0 ? 0 : capped;
  }
  return product.onHandQty;
}

/// Tổng SL thành phần đã dùng trong giỏ (goods trực tiếp + combo bung ra).
Map<String, double> buildComponentReservation(Iterable<CartLineForStock> cartLines) {
  final map = <String, double>{};
  for (final line in cartLines) {
    if (line.productType == PosProductType.combo) {
      for (final cl in line.comboLines) {
        if (!comboLineDeductsStock(cl)) continue;
        map[cl.componentProductId] =
            (map[cl.componentProductId] ?? 0) + cl.qty * line.qty;
      }
    } else if (line.recipeLines.isNotEmpty) {
      for (final cl in line.recipeLines) {
        map[cl.componentProductId] =
            (map[cl.componentProductId] ?? 0) + cl.qty * line.qty;
      }
    } else if (line.productType.tracksInventory) {
      map[line.productId] = (map[line.productId] ?? 0) + line.qty * line.baseFactor;
    }
  }
  return map;
}

/// Chỉ phần tồn đã giữ bởi combo (không gồm hàng lẻ cùng SP).
Map<String, double> buildComboOnlyReservation(Iterable<CartLineForStock> cartLines) {
  final map = <String, double>{};
  for (final line in cartLines) {
    if (line.productType != PosProductType.combo) continue;
    for (final cl in line.comboLines) {
      if (!comboLineDeductsStock(cl)) continue;
      map[cl.componentProductId] =
          (map[cl.componentProductId] ?? 0) + cl.qty * line.qty;
    }
  }
  return map;
}

class CartLineForStock {
  const CartLineForStock({
    required this.productId,
    required this.productType,
    required this.qty,
    this.baseFactor = 1,
    this.comboLines = const [],
    this.recipeLines = const [],
    this.comboTrackStock = true,
  });

  final String productId;
  final PosProductType productType;
  final double qty;

  /// Hệ số quy về ĐVT gốc của dòng bán thẳng (thùng 24 lon → 24): tồn thành phần combo tính theo ĐVT gốc.
  final double baseFactor;
  final List<PosComboLine> comboLines;
  final List<PosComboLine> recipeLines;
  final bool comboTrackStock;
}

/// Kiểm tra đủ tồn khi thêm/tăng SL combo (tính cả thành phần đã dùng trong giỏ).
bool validateComboStock({
  required PosProduct combo,
  required double requiredComboQty,
  required Map<String, double> componentReserved,
}) {
  final lines = combo.comboStockLines;
  if (lines.isEmpty) return false;
  if (combo.comboTrackStock &&
      combo.onHandQty + 0.0001 < requiredComboQty) return false;
  final stockLines = lines.where(comboLineDeductsStock).toList();
  if (stockLines.isEmpty) return true;
  for (final cl in stockLines) {
    final need = cl.qty * requiredComboQty;
    final reserved = componentReserved[cl.componentProductId] ?? 0;
    if (cl.componentOnHandQty < reserved + need - 0.0001) return false;
  }
  return true;
}

String? comboStockErrorMessage({
  required PosProduct combo,
  required double requiredComboQty,
  required Map<String, double> componentReserved,
  String kindLabel = 'Combo',
}) {
  final lines = combo.comboStockLines;
  if (lines.isEmpty) {
    return '$kindLabel «${combo.name}» chưa có thành phần';
  }
  if (combo.comboTrackStock &&
      combo.onHandQty + 0.0001 < requiredComboQty) {
    return '$kindLabel «${combo.name}»: còn ${combo.onHandQty.toStringAsFixed(0)} combo, cần ${requiredComboQty.toStringAsFixed(requiredComboQty == requiredComboQty.roundToDouble() ? 0 : 2)}';
  }
  final stockLines = lines.where(comboLineDeductsStock).toList();
  if (stockLines.isEmpty) return null;
  for (final cl in stockLines) {
    final need = cl.qty * requiredComboQty;
    final reserved = componentReserved[cl.componentProductId] ?? 0;
    final avail = cl.componentOnHandQty - reserved;
    if (avail + 0.0001 < need) {
      final name = cl.componentProductName.isNotEmpty
          ? cl.componentProductName
          : 'thành phần';
      return '$kindLabel «${combo.name}»: «$name» không đủ (cần ${need.toStringAsFixed(need == need.roundToDouble() ? 0 : 2)}, còn ${avail.clamp(0, double.infinity).toStringAsFixed(0)})';
    }
  }
  return null;
}

/// Dòng phụ dưới tên combo trên giỏ (giống topping).
String formatComboComponentsSubtitle(
  List<PosComboLine> lines, {
  double comboQty = 1,
}) {
  if (lines.isEmpty) return '';
  return lines.map((cl) {
    final q = cl.qty * comboQty;
    final qStr = q == q.roundToDouble()
        ? q.toStringAsFixed(0)
        : q.toStringAsFixed(2);
    final name = cl.componentProductName.isNotEmpty
        ? cl.componentProductName
        : (cl.componentProductCode.isNotEmpty
            ? cl.componentProductCode
            : 'thành phần');
    return '$name ×$qStr';
  }).join(', ');
}

/// Bung combo thành dòng phiếu xuất kho / trừ tồn cục bộ.
List<PosSaleOrderLine> expandComboToWarehouseLines({
  required PosProduct combo,
  required double comboQty,
  String? lineNote,
}) {
  final lines = combo.comboLines;
  if (lines == null || lines.isEmpty) {
    return [
      PosSaleOrderLine(
        productId: combo.id,
        productName: combo.name,
        unitName: combo.baseUnitName,
        qty: comboQty,
        unitPrice: combo.basePrice,
        lineNote: lineNote,
      ),
    ];
  }
  return lines
      .where(comboLineDeductsStock)
      .map(
        (cl) => PosSaleOrderLine(
          productId: cl.componentProductId,
          productName: cl.componentProductName.isNotEmpty
              ? cl.componentProductName
              : cl.componentProductCode,
          unitName: combo.baseUnitName,
          qty: cl.qty * comboQty,
          unitPrice: cl.componentBasePrice,
          lineNote: lineNote != null && lineNote.isNotEmpty
              ? '$lineNote (combo: ${combo.name})'
              : 'Combo: ${combo.name}',
        ),
      )
      .toList();
}

List<PosComboLine> parseComboLinesFromJson(dynamic raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => PosComboLine.fromJson(Map<String, dynamic>.from(e)))
      .toList();
}

PosProduct applyComboSellableToProduct(PosProduct product) {
  if (product.hasRecipe && product.recipeLinesFor(null).isNotEmpty) {
    final sellable = product.sellableQty ??
        computeComboSellableQty(product.recipeLinesFor(null),
        allowFraction: PosQtyRules.allowsDecimal(product));
    return product.copyWith(onHandQty: sellable, sellableQty: sellable);
  }
  if (product.productType != PosProductType.combo) return product;
  var fromComponents = product.sellableQty ??
      computeComboSellableQty(product.comboStockLines,
          allowFraction: PosQtyRules.allowsDecimal(product));
  if (fromComponents >= 999999998) fromComponents = double.infinity;
  if (!product.comboTrackStock) {
    return product.copyWith(sellableQty: fromComponents);
  }
  final sellable = fromComponents.isInfinite
      ? product.onHandQty
      : (product.onHandQty < fromComponents
          ? product.onHandQty
          : fromComponents);
  return product.copyWith(sellableQty: sellable);
}
