/// POS Hàng hóa — models & enums (KiotViet-style).

import '../utils/api_datetime.dart';

List<String> parsePosStringList(dynamic raw) {
  if (raw is List) {
    return raw
        .map((e) => e.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }
  if (raw is String && raw.trim().isNotEmpty) {
    return raw
        .split(RegExp(r'[;\n]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }
  return const [];
}

bool _areaAxisFromJson(Map<String, dynamic> json, String camel, String pascal) {
  if (!json.containsKey(camel) && !json.containsKey(pascal)) return true;
  return json[camel] == true || json[pascal] == true;
}

/// Ghép ghi chú dòng hàng từ chip đã chọn + ghi chú tự nhập.
String? joinPosLineNoteParts({
  required Iterable<String> selectedQuickNotes,
  String? extraNote,
}) {
  final parts = <String>[];
  for (final n in selectedQuickNotes) {
    final t = n.trim();
    if (t.isNotEmpty && !parts.contains(t)) parts.add(t);
  }
  final extra = extraNote?.trim() ?? '';
  if (extra.isNotEmpty) {
    for (final seg in extra.split(RegExp(r'[;\n]'))) {
      final t = seg.trim();
      if (t.isNotEmpty && !parts.contains(t)) parts.add(t);
    }
  }
  return parts.isEmpty ? null : parts.join('; ');
}

/// Tách ghi chú dòng thành chip đã chọn và phần ghi chú khác.
({Set<String> selected, String extra}) splitPosLineNote(
  String? lineNote,
  List<String> quickNotes,
) {
  final selected = <String>{};
  final extraParts = <String>[];
  if (lineNote == null || lineNote.trim().isEmpty) {
    return (selected: selected, extra: '');
  }
  final quickLower = {for (final q in quickNotes) q.toLowerCase(): q};
  for (final seg in lineNote.split(RegExp(r'[;\n]'))) {
    final t = seg.trim();
    if (t.isEmpty) continue;
    final hit = quickLower[t.toLowerCase()];
    if (hit != null) {
      selected.add(hit);
    } else {
      extraParts.add(t);
    }
  }
  return (selected: selected, extra: extraParts.join('; '));
}

/// Gộp chip catalog + ghi chú đã học, tối đa [max] mục.
List<String> mergePosQuickNotes(
  Iterable<String> primary,
  Iterable<String> extra, {
  int max = 30,
}) {
  final out = <String>[];
  final seen = <String>{};
  for (final n in [...primary, ...extra]) {
    final t = n.trim();
    if (t.isEmpty) continue;
    final key = t.toLowerCase();
    if (!seen.add(key)) continue;
    out.add(t);
    if (out.length >= max) break;
  }
  return out;
}

class PosCatalogItem {
  final String id;
  final String name;
  final String? parentId;
  final int sortOrder;
  final int productCount;

  PosCatalogItem({
    required this.id,
    required this.name,
    this.parentId,
    this.sortOrder = 0,
    this.productCount = 0,
  });

  factory PosCatalogItem.fromJson(Map<String, dynamic> json) {
    return PosCatalogItem(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      parentId: (json['parentId'] ?? json['ParentId'])?.toString(),
      sortOrder: (json['sortOrder'] ?? json['SortOrder'] as num?)?.toInt() ?? 0,
      productCount:
          (json['productCount'] ?? json['ProductCount'] as num?)?.toInt() ?? 0,
    );
  }
}

enum PosProductType { goods, service, combo, material, topping }

/// Gửi API theo `index` — chỉ THÊM vào cuối, không chèn giữa.
/// [menu] = «Theo thực đơn»: nhóm (thứ tự nhóm) rồi thứ tự món trong nhóm, như màn bán hàng.
enum PosProductSortBy { name, code, price, stock, createdAt, menu }

enum PosStockFilter { all, belowMin, outOfStock, aboveMax }

enum PosStockoutFilter { all, within7Days, within30Days }

extension PosProductTypeX on PosProductType {
  int get apiValue => index;

  bool get tracksInventory =>
      this == PosProductType.goods ||
      this == PosProductType.material ||
      this == PosProductType.topping;

  bool get isSellableOnPos =>
      this == PosProductType.goods ||
      this == PosProductType.service ||
      this == PosProductType.combo;

  String get codePrefix => switch (this) {
        PosProductType.service => 'DV',
        PosProductType.combo => 'CB',
        PosProductType.material => 'NVL',
        PosProductType.topping => 'TP',
        PosProductType.goods => 'HH',
      };
}

PosProductType posProductTypeFromString(String? raw) {
  final r = (raw ?? '').trim().toLowerCase();
  if (r == '1' || r == 'service') return PosProductType.service;
  if (r == '2' || r == 'combo') return PosProductType.combo;
  if (r == '3' || r == 'material' || r == 'nvl') return PosProductType.material;
  if (r == '4' || r == 'topping') return PosProductType.topping;
  return PosProductType.goods;
}

String posProductTypeLabel(PosProductType t) {
  return switch (t) {
    PosProductType.service => 'Dịch vụ',
    PosProductType.combo => 'Combo',
    PosProductType.material => 'Nguyên vật liệu',
    PosProductType.topping => 'Topping',
    PosProductType.goods => 'Hàng hóa',
  };
}

bool _posJsonFlag(dynamic value, {required bool fallback}) {
  if (value == null) return fallback;
  if (value is bool) return value;
  if (value is num) return value != 0;
  final s = '$value'.trim().toLowerCase();
  if (s == 'true' || s == '1' || s == 't' || s == 'yes') return true;
  if (s == 'false' || s == '0' || s == 'f' || s == 'no') return false;
  return fallback;
}

class PosProductUnit {
  final String id;
  final String unitName;
  final double conversionRate;
  final double basePrice;
  final bool isDirectSale;
  final bool isBaseUnit;

  /// Mã vạch riêng của đơn vị (mã thùng…). Đơn vị cơ bản dùng mã vạch của hàng.
  final String? barcode;

  PosProductUnit({
    required this.id,
    required this.unitName,
    this.conversionRate = 1,
    this.basePrice = 0,
    this.isDirectSale = true,
    this.isBaseUnit = false,
    this.barcode,
  });

  factory PosProductUnit.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosProductUnit(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      unitName: (json['unitName'] ?? json['UnitName'] ?? '').toString(),
      conversionRate: n(json['conversionRate'] ?? json['ConversionRate']),
      basePrice: n(json['basePrice'] ?? json['BasePrice']),
      isDirectSale: _posJsonFlag(
          json['isDirectSale'] ?? json['IsDirectSale'],
          fallback: true),
      isBaseUnit: _posJsonFlag(
          json['isBaseUnit'] ?? json['IsBaseUnit'],
          fallback: false),
      barcode: () {
        final b = (json['barcode'] ?? json['Barcode'])?.toString().trim() ?? '';
        return b.isEmpty ? null : b;
      }(),
    );
  }

  Map<String, dynamic> toUpsertJson() => {
        'unitName': unitName,
        'conversionRate': conversionRate,
        'basePrice': basePrice,
        'isDirectSale': isDirectSale,
        // Không gửi = máy chủ giữ nguyên mã vạch đơn vị.
        if (barcode != null) 'barcode': barcode,
      };
}

class PosProductAttribute {
  final String attributeId;
  final String attributeName;
  final String value;

  PosProductAttribute({
    required this.attributeId,
    required this.attributeName,
    required this.value,
  });

  factory PosProductAttribute.fromJson(Map<String, dynamic> json) {
    return PosProductAttribute(
      attributeId: (json['attributeId'] ?? json['AttributeId'] ?? '').toString(),
      attributeName:
          (json['attributeName'] ?? json['AttributeName'] ?? '').toString(),
      value: (json['value'] ?? json['Value'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toInputJson() => {
        'attributeId': attributeId.isEmpty ? null : attributeId,
        'attributeName': attributeName,
        'value': value,
      };
}

class PosStockTransaction {
  final String id;
  final String productId;
  final String? variantId;
  final String? variantName;
  final String? unitName;
  final String productName;
  final String productCode;
  final String transactionType;
  final double qtyChange;
  final double qtyAfter;
  final String? referenceNo;
  final String? note;
  final String? stockReceiptId;
  final String? saleOrderId;
  final String? stockIssueId;
  final String? stockCountId;
  final String? purchaseReturnId;
  final double? unitCost;
  final double? lineAmount;
  final String? partnerName;
  final String? createdBy;
  final DateTime? createdAt;

  /// Chi nhánh của dòng (cửa hàng có chi nhánh).
  final String? branchId;
  final String? branchName;

  /// Tồn của chi nhánh sau dòng — chỉ có khi đang xem một chi nhánh và thẻ kho chi nhánh đủ để tính.
  final double? branchQtyAfter;

  PosStockTransaction({
    required this.id,
    required this.productId,
    this.variantId,
    this.variantName,
    this.unitName,
    required this.productName,
    required this.productCode,
    required this.transactionType,
    this.qtyChange = 0,
    this.qtyAfter = 0,
    this.referenceNo,
    this.note,
    this.stockReceiptId,
    this.saleOrderId,
    this.stockIssueId,
    this.stockCountId,
    this.purchaseReturnId,
    this.unitCost,
    this.lineAmount,
    this.partnerName,
    this.createdBy,
    this.createdAt,
    this.branchId,
    this.branchName,
    this.branchQtyAfter,
  });

  factory PosStockTransaction.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosStockTransaction(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      productId: (json['productId'] ?? json['ProductId'] ?? '').toString(),
      variantId: (json['variantId'] ?? json['VariantId'])?.toString(),
      variantName: json['variantName'] ?? json['VariantName'] as String?,
      unitName: json['unitName'] ?? json['UnitName'] as String?,
      productName: (json['productName'] ?? json['ProductName'] ?? '').toString(),
      productCode: (json['productCode'] ?? json['ProductCode'] ?? '').toString(),
      transactionType:
          (json['transactionType'] ?? json['TransactionType'] ?? '').toString(),
      qtyChange: n(json['qtyChange'] ?? json['QtyChange']),
      qtyAfter: n(json['qtyAfter'] ?? json['QtyAfter']),
      referenceNo: json['referenceNo'] ?? json['ReferenceNo'] as String?,
      note: json['note'] ?? json['Note'] as String?,
      stockReceiptId:
          (json['stockReceiptId'] ?? json['StockReceiptId'])?.toString(),
      saleOrderId: (json['saleOrderId'] ?? json['SaleOrderId'])?.toString(),
      stockIssueId:
          (json['stockIssueId'] ?? json['StockIssueId'])?.toString(),
      stockCountId:
          (json['stockCountId'] ?? json['StockCountId'])?.toString(),
      purchaseReturnId:
          (json['purchaseReturnId'] ?? json['PurchaseReturnId'])?.toString(),
      unitCost: json['unitCost'] != null || json['UnitCost'] != null
          ? n(json['unitCost'] ?? json['UnitCost'])
          : null,
      lineAmount: json['lineAmount'] != null || json['LineAmount'] != null
          ? n(json['lineAmount'] ?? json['LineAmount'])
          : null,
      partnerName: json['partnerName'] ?? json['PartnerName'] as String?,
      createdBy: json['createdBy'] ?? json['CreatedBy'] as String?,
      createdAt: parseApiUtcDateTime(json['createdAt'] ?? json['CreatedAt']),
      branchId: (json['branchId'] ?? json['BranchId'])?.toString(),
      branchName: (json['branchName'] ?? json['BranchName'])?.toString(),
      branchQtyAfter: json['branchQtyAfter'] != null || json['BranchQtyAfter'] != null
          ? n(json['branchQtyAfter'] ?? json['BranchQtyAfter'])
          : null,
    );
  }
}


class PosProductToppingOption {
  final String id;
  final String toppingProductId;
  final String toppingProductName;
  final double extraPrice;
  final int sortOrder;

  PosProductToppingOption({
    required this.id,
    required this.toppingProductId,
    required this.toppingProductName,
    this.extraPrice = 0,
    this.sortOrder = 0,
  });

  factory PosProductToppingOption.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosProductToppingOption(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      toppingProductId:
          (json['toppingProductId'] ?? json['ToppingProductId'] ?? '').toString(),
      toppingProductName: (json['toppingProductName'] ??
              json['ToppingProductName'] ??
              json['toppingName'] ??
              json['ToppingName'] ??
              '')
          .toString(),
      extraPrice: n(json['extraPrice'] ?? json['ExtraPrice']),
      sortOrder: (json['sortOrder'] ?? json['SortOrder'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toInputJson() => {
        'toppingProductId': toppingProductId,
        'extraPrice': extraPrice,
        'sortOrder': sortOrder,
      };
}

/// Nhóm topping dùng chung gắn vào hàng hóa.
class PosProductToppingGroup {
  final String id;
  final String name;
  final int sortOrder;
  final List<PosProductToppingOption> items;
  /// Số món đang gắn nhóm (danh sách nhóm topping).
  final int linkedProductCount;

  const PosProductToppingGroup({
    required this.id,
    required this.name,
    this.sortOrder = 0,
    this.items = const [],
    this.linkedProductCount = 0,
  });

  factory PosProductToppingGroup.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] ?? json['Items'];
    return PosProductToppingGroup(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      sortOrder: (json['sortOrder'] ?? json['SortOrder'] as num?)?.toInt() ?? 0,
      linkedProductCount:
          ((json['linkedProductCount'] ?? json['LinkedProductCount']) as num?)?.toInt() ?? 0,
      items: rawItems is List
          ? rawItems
              .whereType<Map>()
              .map((e) => PosProductToppingOption.fromJson(
                  Map<String, dynamic>.from(e)))
              .toList()
          : const [],
    );
  }
}

class PosProduct {
  final String id;
  final String productCode;
  final String? barcode;
  final String name;
  final String? categoryId;
  final String? categoryName;
  final String? categoryPath;
  final String? brandId;
  final String? brandName;
  final String? storageLocationId;
  final String? storageLocationName;
  final String? supplierId;
  final String? supplierName;
  final PosProductType productType;
  final String? description;
  final String? imageUrl;
  final double costPrice;
  final double basePrice;
  final double vatRate;
  final bool vatExempt;
  final double onHandQty;
  final double reservedQty;
  final double minStockQty;
  final double maxStockQty;
  final double? weight;
  final String weightUnit;
  final double? lengthCm;
  final double? widthCm;
  final double? heightCm;
  final String baseUnitName;
  final bool isDirectSale;
  final bool isFavorite;
  final int sortOrder;
  final bool isActive;
  /// Báo hết / tạm khóa trong ngày KD — qua ngày tự mở bán lại.
  final bool isDailySoldOut;
  final int variantCount;
  final List<PosProductVariant>? variants;
  final double? avgDailySales;
  final DateTime? estimatedStockoutDate;
  final List<PosProductUnit>? units;
  final List<PosProductAttribute>? attributes;
  final List<String> saleQuickNotes;
  final List<PosComboLine>? comboLines;
  /// Định lượng NVL (hàng hóa / dịch vụ). Không hiện trên hóa đơn.
  final List<PosComboLine>? recipeLines;
  final double? sellableQty;

  /// Combo có món chế biến: bán 1 combo trừ kho những gì (nguyên liệu của món chế biến + thành phần giữ tồn riêng).
  /// null = combo thường, [comboLines] đã đủ.
  final List<PosComboLine>? stockNeeds;

  /// Hàng bị trừ kho khi bán 1 combo — kiểm tồn / trừ tồn combo dùng danh sách này, không dùng thẳng [comboLines].
  List<PosComboLine> get comboStockLines => stockNeeds ?? comboLines ?? const [];
  final int? warrantyMonths;
  final bool requiresSerial;
  /// Máy in phiếu bếp gán riêng cho món (null = theo thiết lập máy in chung).
  final String? defaultPrinterId;
  final String? defaultPrinterName;
  /// % giá trị dòng (sau giảm giá) tích vào điểm cho khách — VD 20% hộp thịt 100k = 20.000đ. null = theo mức chung cửa hàng.
  final double? loyaltyPercent;
  final bool allowDecimalQty;
  final bool allowAreaQty;
  /// Hiện ô chiều dài khi nhập số lượng theo kích thước.
  final bool areaLength;
  /// Hiện ô chiều rộng khi nhập số lượng theo kích thước.
  final bool areaWidth;
  /// Hiện ô chiều cao khi nhập số lượng theo kích thước.
  final bool areaHeight;
  /// Kích thước chọn nhanh khi nhập Dài·Rộng·Cao (cài trong form hàng hóa).
  final List<double> areaQuickSizes;
  final bool trackExpiry;
  final int expiryWarningDays;
  final String serviceBillingMode;
  final int? minBillMinutes;
  final int? billRoundMinutes;
  final int? graceMinutes;
  final int? roundAfterMinutes;
  final int? defaultDurationMinutes;
  final int sessionPackCount;
  final double openingFee;
  final int? openingMinutes;
  /// Khung giờ đặc biệt cộng / trừ giá (JSON, xem PosServiceBillingCalc.parseTimeSurcharges).
  final String? timeSurchargesJson;
  final int sessionPackValidDays;
  /// Gym: khung giờ được vào tập của thẻ / gói khi bán («06:00-16:00»). Null = mọi giờ.
  final String? gymAccessHours;
  /// Gói giờ bán trước (phút) — > 0: đếm ngược, hết giờ báo + tính quá giờ.
  final int timePackageMinutes;
  /// Dịch vụ tính giờ dùng cho phần quá giờ.
  final String? overtimeProductId;
  /// Báo trước khi hết gói (phút).
  final int timeAlertBeforeMinutes;
  /// Hàng gia công / sản xuất theo đơn — báo giá nhập rộng × cao (mm) + số bộ.
  final bool isMadeToOrder;
  /// Hàng gia công tính giá theo m²: [basePrice] là đơn giá / m².
  final bool priceByArea;
  /// Giá tối thiểu mỗi bộ khi tính theo m².
  final double? minPricePerSet;
  /// Mã PLU in trong tem cân (EAN-13 đầu 20–29); null = chưa gán.
  final String? scalePlu;
  /// Hàng cân / đóng gói tại quầy: số ngày dùng được kể từ ngày đóng gói.
  final int? packShelfLifeDays;
  final bool isTopping;
  final bool allowToppings;
  /// Tự mở popup topping (nhóm) khi thêm món vào giỏ.
  final bool autoOpenToppingPopup;
  /// Khi bán combo: hiện thành phần dưới tên (kiểu topping).
  final bool showComboComponentsOnSell;
  /// Combo trừ kho hàng hóa/NVL khi bán. Tắt = không quản lý kho (gói DV).
  final bool comboTrackStock;
  /// Topping: bật = quản lý tồn (phụ kiện bán kèm); tắt = bán không trừ tồn chính topping (quán nước tự làm).
  final bool toppingTrackStock;
  /// None | PercentOfLine | FixedPerUnit | PercentOfCatalog
  final String commissionMode;
  final double commissionPercent;
  final double commissionFixed;
  /// Gói nhiều buổi / combo liệu trình: hoa hồng tính cho NV làm từng buổi (lúc trừ buổi).
  final bool commissionPerSession;
  /// Gói PT (hoa hồng mỗi buổi): % doanh thu cho NV bán gói lúc bán.
  final double sellerCommissionPercent;
  /// Tùy chọn thêm gắn trực tiếp (giống ghi chú nhanh + giá).
  final List<PosProductToppingOption> toppingOptions;
  final List<String> toppingGroupIds;
  final List<PosProductToppingGroup> toppingGroups;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  PosProduct({
    required this.id,
    required this.productCode,
    this.barcode,
    required this.name,
    this.categoryId,
    this.categoryName,
    this.categoryPath,
    this.brandId,
    this.brandName,
    this.storageLocationId,
    this.storageLocationName,
    this.supplierId,
    this.supplierName,
    this.productType = PosProductType.goods,
    this.description,
    this.imageUrl,
    this.costPrice = 0,
    this.basePrice = 0,
    this.vatRate = 8,
    this.vatExempt = false,
    this.onHandQty = 0,
    this.reservedQty = 0,
    this.minStockQty = 0,
    this.maxStockQty = 0,
    this.weight,
    this.weightUnit = 'g',
    this.lengthCm,
    this.widthCm,
    this.heightCm,
    this.baseUnitName = 'Cái',
    this.isDirectSale = true,
    this.isFavorite = false,
    this.sortOrder = 0,
    this.isActive = true,
    this.isDailySoldOut = false,
    this.variantCount = 0,
    this.variants,
    this.avgDailySales,
    this.estimatedStockoutDate,
    this.units,
    this.attributes,
    this.saleQuickNotes = const [],
    this.comboLines,
    this.recipeLines,
    this.sellableQty,
    this.stockNeeds,
    this.warrantyMonths,
    this.requiresSerial = false,
    this.defaultPrinterId,
    this.defaultPrinterName,
    this.loyaltyPercent,
    this.allowDecimalQty = false,
    this.allowAreaQty = false,
    this.areaLength = true,
    this.areaWidth = true,
    this.areaHeight = true,
    this.areaQuickSizes = const [],
    this.trackExpiry = false,
    this.expiryWarningDays = 30,
    this.serviceBillingMode = 'Flat',
    this.minBillMinutes,
    this.billRoundMinutes,
    this.graceMinutes,
    this.roundAfterMinutes,
    this.defaultDurationMinutes,
    this.sessionPackCount = 0,
    this.openingFee = 0,
    this.openingMinutes,
    this.timeSurchargesJson,
    this.sessionPackValidDays = 0,
    this.gymAccessHours,
    this.timePackageMinutes = 0,
    this.overtimeProductId,
    this.timeAlertBeforeMinutes = 5,
    this.isMadeToOrder = false,
    this.priceByArea = false,
    this.minPricePerSet,
    this.scalePlu,
    this.packShelfLifeDays,
    this.isTopping = false,
    this.allowToppings = false,
    this.autoOpenToppingPopup = true,
    this.showComboComponentsOnSell = false,
    this.comboTrackStock = true,
    this.toppingTrackStock = true,
    this.commissionMode = 'None',
    this.commissionPercent = 0,
    this.commissionFixed = 0,
    this.commissionPerSession = false,
    this.sellerCommissionPercent = 0,
    this.toppingOptions = const [],
    this.toppingGroupIds = const [],
    this.toppingGroups = const [],
    this.createdAt,
    this.updatedAt,
  });

  /// Có nhóm topping với ít nhất 1 mục.
  bool get hasToppingGroups =>
      toppingGroups.any((g) => g.items.isNotEmpty);

  /// Gộp item từ mọi nhóm topping (unique theo productId).
  List<PosProductToppingOption> get toppingGroupItems {
    final seen = <String>{};
    final out = <PosProductToppingOption>[];
    for (final g in toppingGroups) {
      for (final i in g.items) {
        if (seen.add(i.toppingProductId)) out.add(i);
      }
    }
    return out;
  }

  bool get hasRecipe =>
      recipeLines != null && recipeLines!.isNotEmpty;

  /// Định lượng khi bán size [variantId] / đơn vị bán [unitId] (size khai bằng đơn vị «L»): dòng khai riêng cho
  /// biến thể, rồi cho đơn vị; chưa khai riêng (hoặc bán không chọn size) → dòng «mọi size».
  /// Khớp máy chủ (PosSaleStockHelper.RecipeFor).
  List<PosComboLine> recipeLinesFor(String? variantId, [String? unitId]) {
    final all = recipeLines ?? const <PosComboLine>[];
    if (variantId != null && variantId.isNotEmpty) {
      final own = all.where((l) => l.variantId == variantId).toList();
      if (own.isNotEmpty) return own;
    }
    if (unitId != null && unitId.isNotEmpty) {
      final own = all.where((l) => l.unitId == unitId).toList();
      if (own.isNotEmpty) return own;
    }
    return all.where((l) => l.variantId == null && l.unitId == null).toList();
  }

  /// Cột tồn kho: dịch vụ và combo tắt quản lý tồn gói hiện "—", không hiện 999.
  /// «Thẻ 30 ngày» / «10 buổi · hạn 60 ngày» — hiện trong danh sách hàng (spa / gym).
  String? get sessionPackLabel {
    if (sessionPackCount <= 0) return null;
    if (sessionPackCount >= 9999) {
      return 'Thẻ ${sessionPackValidDays > 0 ? sessionPackValidDays : 30} ngày · không giới hạn buổi';
    }
    return '$sessionPackCount buổi${sessionPackValidDays > 0 ? ' · hạn $sessionPackValidDays ngày' : ''}';
  }

  bool get showsWarehouseStock {
    if (productType == PosProductType.service) return false;
    if (productType == PosProductType.combo) return comboTrackStock;
    if (productType == PosProductType.topping) return toppingTrackStock;
    return true;
  }

  /// Hàng có giữ tồn kho thật (cảnh báo hết hàng / tồn thấp, sửa nhanh tồn): như [PosProductType.tracksInventory]
  /// nhưng topping tắt «Quản lý tồn kho» thì không.
  bool get tracksStock =>
      productType.tracksInventory &&
      !(productType == PosProductType.topping && !toppingTrackStock);

  bool get isTimedService {
    final m = serviceBillingMode.toLowerCase();
    return productType == PosProductType.service &&
        (m == 'perhour' ||
            m == 'perminute' ||
            m == 'perblock' ||
            m == 'perday');
  }

  bool get isSessionPack => sessionPackCount > 0;

  bool get hasCommission {
    final m = commissionMode.toLowerCase();
    if (m == 'none' || m.isEmpty) return false;
    return commissionPercent > 0 || commissionFixed > 0 || m != 'none';
  }

  /// Chiều hiện khi bán / báo giá theo cài đặt từng hàng; chọn chưa đủ 2 chiều thì hiện cả 3.
  bool get _areaAxesValid =>
      [areaLength, areaWidth, areaHeight].where((v) => v).length >= 2;
  bool get showAreaLength => allowAreaQty && (!_areaAxesValid || areaLength);
  bool get showAreaWidth => allowAreaQty && (!_areaAxesValid || areaWidth);
  bool get showAreaHeight => allowAreaQty && (!_areaAxesValid || areaHeight);

  /// Dạng lưu máy chủ: «0.2;0.4;0.6».
  String get areaQuickSizesRaw => areaQuickSizes.map((v) => v.toString()).join(';');

  factory PosProduct.fromJson(Map<String, dynamic> json) {
    DateTime? dt(dynamic v) => parseApiUtcDateTime(v);

    double numVal(dynamic v) {
      if (v == null) return 0;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString()) ?? 0;
    }

    return PosProduct(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      productCode: (json['productCode'] ?? json['ProductCode'] ?? '').toString(),
      barcode: json['barcode'] ?? json['Barcode'] as String?,
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      categoryId: (json['categoryId'] ?? json['CategoryId'])?.toString(),
      categoryName: json['categoryName'] ?? json['CategoryName'] as String?,
      categoryPath: json['categoryPath'] ?? json['CategoryPath'] as String?,
      brandId: (json['brandId'] ?? json['BrandId'])?.toString(),
      brandName: json['brandName'] ?? json['BrandName'] as String?,
      storageLocationId:
          (json['storageLocationId'] ?? json['StorageLocationId'])?.toString(),
      storageLocationName:
          json['storageLocationName'] ?? json['StorageLocationName'] as String?,
      supplierId: (json['supplierId'] ?? json['SupplierId'])?.toString(),
      supplierName: json['supplierName'] ?? json['SupplierName'] as String?,
      productType: posProductTypeFromString(
          (json['productType'] ?? json['ProductType'])?.toString()),
      description: json['description'] ?? json['Description'] as String?,
      imageUrl: json['imageUrl'] ?? json['ImageUrl'] as String?,
      costPrice: numVal(json['costPrice'] ?? json['CostPrice']),
      basePrice: numVal(json['basePrice'] ?? json['BasePrice']),
      vatRate: numVal(json['vatRate'] ?? json['VatRate']),
      vatExempt: json['vatExempt'] == true || json['VatExempt'] == true,
      onHandQty: numVal(json['onHandQty'] ?? json['OnHandQty']),
      reservedQty: numVal(json['reservedQty'] ?? json['ReservedQty']),
      minStockQty: numVal(json['minStockQty'] ?? json['MinStockQty']),
      maxStockQty: numVal(json['maxStockQty'] ?? json['MaxStockQty']),
      weight: json['weight'] != null || json['Weight'] != null
          ? numVal(json['weight'] ?? json['Weight'])
          : null,
      weightUnit: (json['weightUnit'] ?? json['WeightUnit'] ?? 'g').toString(),
      lengthCm: json['lengthCm'] != null || json['LengthCm'] != null
          ? numVal(json['lengthCm'] ?? json['LengthCm'])
          : null,
      widthCm: json['widthCm'] != null || json['WidthCm'] != null
          ? numVal(json['widthCm'] ?? json['WidthCm'])
          : null,
      heightCm: json['heightCm'] != null || json['HeightCm'] != null
          ? numVal(json['heightCm'] ?? json['HeightCm'])
          : null,
      baseUnitName:
          (json['baseUnitName'] ?? json['BaseUnitName'] ?? 'Cái').toString(),
      isDirectSale: json['isDirectSale'] == true || json['IsDirectSale'] == true,
      isFavorite: json['isFavorite'] == true || json['IsFavorite'] == true,
      sortOrder: (json['sortOrder'] ?? json['SortOrder'] as num?)?.toInt() ?? 0,
      isActive: json['isActive'] != false && json['IsActive'] != false,
      isDailySoldOut:
          json['isDailySoldOut'] == true || json['IsDailySoldOut'] == true,
      variantCount: (json['variantCount'] ?? json['VariantCount'] as num?)?.toInt() ?? 0,
      variants: json['variants'] != null || json['Variants'] != null
          ? ((json['variants'] ?? json['Variants']) as List)
              .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
              .toList()
          : null,
      avgDailySales: json['avgDailySales'] != null || json['AvgDailySales'] != null
          ? numVal(json['avgDailySales'] ?? json['AvgDailySales'])
          : null,
      estimatedStockoutDate: dt(
          json['estimatedStockoutDate'] ?? json['EstimatedStockoutDate']),
      units: json['units'] != null || json['Units'] != null
          ? ((json['units'] ?? json['Units']) as List)
              .map((e) => PosProductUnit.fromJson(e as Map<String, dynamic>))
              .toList()
          : null,
      attributes: json['attributes'] != null || json['Attributes'] != null
          ? ((json['attributes'] ?? json['Attributes']) as List)
              .map((e) => PosProductAttribute.fromJson(e as Map<String, dynamic>))
              .toList()
          : null,
      saleQuickNotes: parsePosStringList(
          json['saleQuickNotes'] ?? json['SaleQuickNotes']),
      comboLines: json['comboLines'] != null || json['ComboLines'] != null
          ? ((json['comboLines'] ?? json['ComboLines']) as List)
              .whereType<Map>()
              .map((e) => PosComboLine.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : null,
      recipeLines: json['recipeLines'] != null || json['RecipeLines'] != null
          ? ((json['recipeLines'] ?? json['RecipeLines']) as List)
              .whereType<Map>()
              .map((e) => PosComboLine.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : null,
      sellableQty: json['sellableQty'] != null || json['SellableQty'] != null
          ? numVal(json['sellableQty'] ?? json['SellableQty'])
          : null,
      stockNeeds: json['stockNeeds'] is List
          ? (json['stockNeeds'] as List)
              .whereType<Map>()
              .map((e) => PosComboLine.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : null,
      warrantyMonths: json['warrantyMonths'] != null || json['WarrantyMonths'] != null
          ? (json['warrantyMonths'] ?? json['WarrantyMonths'] as num?)?.toInt()
          : null,
      requiresSerial:
          json['requiresSerial'] == true || json['RequiresSerial'] == true,
      defaultPrinterId: (json['defaultPrinterId'] ?? json['DefaultPrinterId'])?.toString(),
      defaultPrinterName: (json['defaultPrinterName'] ?? json['DefaultPrinterName'])?.toString(),
      loyaltyPercent: (json['loyaltyPercent'] ?? json['LoyaltyPercent']) is num
          ? ((json['loyaltyPercent'] ?? json['LoyaltyPercent']) as num).toDouble()
          : null,
      allowDecimalQty:
          json['allowDecimalQty'] == true || json['AllowDecimalQty'] == true,
      allowAreaQty:
          json['allowAreaQty'] == true || json['AllowAreaQty'] == true,
      areaLength: _areaAxisFromJson(json, 'allowAreaLength', 'AllowAreaLength'),
      areaWidth: _areaAxisFromJson(json, 'allowAreaWidth', 'AllowAreaWidth'),
      areaHeight: _areaAxisFromJson(json, 'allowAreaHeight', 'AllowAreaHeight'),
      areaQuickSizes: parseAreaQuickSizes(json['areaQuickSizes'] ?? json['AreaQuickSizes']),
      trackExpiry: json['trackExpiry'] == true || json['TrackExpiry'] == true,
      expiryWarningDays:
          (json['expiryWarningDays'] ?? json['ExpiryWarningDays'] as num?)?.toInt() ?? 30,
      serviceBillingMode:
          (json['serviceBillingMode'] ?? json['ServiceBillingMode'] ?? 'Flat')
              .toString(),
      minBillMinutes:
          (json['minBillMinutes'] ?? json['MinBillMinutes'] as num?)?.toInt(),
      billRoundMinutes:
          (json['billRoundMinutes'] ?? json['BillRoundMinutes'] as num?)
              ?.toInt(),
      graceMinutes:
          (json['graceMinutes'] ?? json['GraceMinutes'] as num?)?.toInt(),
      roundAfterMinutes:
          (json['roundAfterMinutes'] ?? json['RoundAfterMinutes'] as num?)
              ?.toInt(),
      defaultDurationMinutes: (json['defaultDurationMinutes'] ??
              json['DefaultDurationMinutes'] as num?)
          ?.toInt(),
      sessionPackCount:
          (json['sessionPackCount'] ?? json['SessionPackCount'] as num?)
                  ?.toInt() ??
              0,
      openingFee: numVal(json['openingFee'] ?? json['OpeningFee']),
      openingMinutes:
          (json['openingMinutes'] ?? json['OpeningMinutes'] as num?)?.toInt(),
      timeSurchargesJson:
          (json['timeSurchargesJson'] ?? json['TimeSurchargesJson'])?.toString(),
      sessionPackValidDays:
          (json['sessionPackValidDays'] ?? json['SessionPackValidDays'] as num?)
                  ?.toInt() ??
              0,
      gymAccessHours: (json['gymAccessHours'] ?? json['GymAccessHours'])?.toString(),
      timePackageMinutes:
          (json['timePackageMinutes'] ?? json['TimePackageMinutes'] as num?)?.toInt() ?? 0,
      overtimeProductId: (json['overtimeProductId'] ?? json['OvertimeProductId'])?.toString(),
      timeAlertBeforeMinutes:
          (json['timeAlertBeforeMinutes'] ?? json['TimeAlertBeforeMinutes'] as num?)?.toInt() ?? 5,
      isMadeToOrder:
          json['isMadeToOrder'] == true || json['IsMadeToOrder'] == true,
      priceByArea: json['priceByArea'] == true || json['PriceByArea'] == true,
      minPricePerSet: () {
        final v = json['minPricePerSet'] ?? json['MinPricePerSet'];
        final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
        return d != null && d > 0 ? d : null;
      }(),
      scalePlu: (json['scalePlu'] ?? json['ScalePlu'])?.toString(),
      packShelfLifeDays: (json['packShelfLifeDays'] ?? json['PackShelfLifeDays'] as num?)?.toInt(),
      isTopping: json['isTopping'] == true || json['IsTopping'] == true,
      allowToppings:
          json['allowToppings'] == true || json['AllowToppings'] == true,
      autoOpenToppingPopup: json['autoOpenToppingPopup'] != false &&
          json['AutoOpenToppingPopup'] != false,
      showComboComponentsOnSell:
          json['showComboComponentsOnSell'] == true ||
              json['ShowComboComponentsOnSell'] == true,
      comboTrackStock: json['comboTrackStock'] == true ||
          json['ComboTrackStock'] == true,
      // Thiếu trường (API cũ) = bật, như trước khi có công tắc.
      toppingTrackStock: (json['toppingTrackStock'] ?? json['ToppingTrackStock']) != false,
      commissionMode:
          (json['commissionMode'] ?? json['CommissionMode'] ?? 'None')
              .toString(),
      commissionPercent:
          numVal(json['commissionPercent'] ?? json['CommissionPercent']),
      commissionFixed:
          numVal(json['commissionFixed'] ?? json['CommissionFixed']),
      commissionPerSession: json['commissionPerSession'] == true || json['CommissionPerSession'] == true,
      sellerCommissionPercent:
          ((json['sellerCommissionPercent'] ?? json['SellerCommissionPercent']) as num?)?.toDouble() ?? 0,
      toppingOptions: () {
        final raw = json['toppingOptions'] ?? json['ToppingOptions'];
        if (raw is! List) return const <PosProductToppingOption>[];
        return raw
            .whereType<Map>()
            .map((e) => PosProductToppingOption.fromJson(
                Map<String, dynamic>.from(e)))
            .toList();
      }(),
      toppingGroupIds: () {
        final raw = json['toppingGroupIds'] ?? json['ToppingGroupIds'];
        if (raw is! List) return const <String>[];
        return raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
      }(),
      toppingGroups: () {
        final raw = json['toppingGroups'] ?? json['ToppingGroups'];
        if (raw is! List) return const <PosProductToppingGroup>[];
        return raw
            .whereType<Map>()
            .map((e) => PosProductToppingGroup.fromJson(
                Map<String, dynamic>.from(e)))
            .toList();
      }(),
      createdAt: dt(json['createdAt'] ?? json['CreatedAt']),
      updatedAt: dt(json['updatedAt'] ?? json['UpdatedAt']),
    );
  }

  Map<String, dynamic> toUpsertJson({
    String? imageBase64,
    String? imageUrl,
    List<Map<String, dynamic>>? attributes,
  }) {
    return {
      'productCode': productCode.trim().isEmpty ? null : productCode.trim(),
      'barcode': barcode?.trim().isEmpty == true ? null : barcode?.trim(),
      'name': name.trim(),
      'categoryId': categoryId,
      'brandId': brandId,
      'storageLocationId': storageLocationId,
      'supplierId': supplierId,
      'productType': productType.apiValue,
      'description': description?.trim(),
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      if (imageBase64 != null && imageBase64.isNotEmpty)
        'imageBase64': imageBase64,
      'costPrice': costPrice,
      'basePrice': basePrice,
      'vatRate': vatExempt ? 0 : vatRate,
      'vatExempt': vatExempt,
      'onHandQty': onHandQty,
      'reservedQty': reservedQty,
      'minStockQty': minStockQty,
      'maxStockQty': maxStockQty,
      'weight': weight,
      'weightUnit': weightUnit,
      'lengthCm': lengthCm,
      'widthCm': widthCm,
      'heightCm': heightCm,
      'baseUnitName': baseUnitName,
      'isDirectSale': isDirectSale,
      'isFavorite': isFavorite,
      'sortOrder': sortOrder,
      if (saleQuickNotes.isNotEmpty) 'saleQuickNotes': saleQuickNotes,
      if (attributes != null) 'attributes': attributes,
      if (warrantyMonths != null && warrantyMonths! > 0) 'warrantyMonths': warrantyMonths,
      if (requiresSerial) 'requiresSerial': true,
      'loyaltyPercent': (loyaltyPercent ?? 0) > 0 ? loyaltyPercent : null,
      if (allowDecimalQty) 'allowDecimalQty': true,
      if (allowAreaQty) 'allowAreaQty': true,
      'allowAreaLength': areaLength,
      'allowAreaWidth': areaWidth,
      'allowAreaHeight': areaHeight,
      if (areaQuickSizes.isNotEmpty) 'areaQuickSizes': areaQuickSizesRaw,
      if (trackExpiry) 'trackExpiry': true,
      if (trackExpiry) 'expiryWarningDays': expiryWarningDays,
      'serviceBillingMode': serviceBillingMode,
      if (minBillMinutes != null) 'minBillMinutes': minBillMinutes,
      if (billRoundMinutes != null) 'billRoundMinutes': billRoundMinutes,
      if (graceMinutes != null) 'graceMinutes': graceMinutes,
      if (roundAfterMinutes != null) 'roundAfterMinutes': roundAfterMinutes,
      if (defaultDurationMinutes != null)
        'defaultDurationMinutes': defaultDurationMinutes,
      'sessionPackCount': sessionPackCount,
      'openingFee': openingFee,
      if (openingMinutes != null) 'openingMinutes': openingMinutes,
      if (timeSurchargesJson != null) 'timeSurchargesJson': timeSurchargesJson,
      'sessionPackValidDays': sessionPackValidDays,
      if (gymAccessHours != null) 'gymAccessHours': gymAccessHours,
      'timePackageMinutes': timePackageMinutes,
      if (overtimeProductId != null) 'overtimeProductId': overtimeProductId,
      'timeAlertBeforeMinutes': timeAlertBeforeMinutes,
      'isMadeToOrder': isMadeToOrder,
      'priceByArea': priceByArea,
      if (minPricePerSet != null) 'minPricePerSet': minPricePerSet,
      'scalePlu': scalePlu,
      'packShelfLifeDays': packShelfLifeDays,
      'isTopping': isTopping,
      'allowToppings': allowToppings && !isTopping,
      'autoOpenToppingPopup': autoOpenToppingPopup,
      'showComboComponentsOnSell': showComboComponentsOnSell,
      'comboTrackStock': comboTrackStock,
      'toppingTrackStock': toppingTrackStock,
      'commissionMode': commissionMode,
      'commissionPercent': commissionPercent,
      'commissionFixed': commissionFixed,
      'commissionPerSession': commissionPerSession,
      'sellerCommissionPercent': sellerCommissionPercent,
      if (allowToppings && !isTopping)
        'toppings': toppingOptions.map((t) => t.toInputJson()).toList(),
      'toppingGroupIds': toppingGroupIds,
    };
  }

  bool get hasWarranty => (warrantyMonths ?? 0) > 0;

  bool get needsSerialCapture =>
      productType == PosProductType.goods && requiresSerial;

  bool get needsWarrantyRegistration =>
      productType == PosProductType.goods && (requiresSerial || hasWarranty);

  PosProduct copyWith({
    String? scalePlu,
    String? id,
    String? productCode,
    String? barcode,
    String? name,
    String? categoryId,
    String? brandId,
    String? storageLocationId,
    String? supplierId,
    PosProductType? productType,
    String? description,
    String? imageUrl,
    double? costPrice,
    double? basePrice,
    double? vatRate,
    bool? vatExempt,
    double? onHandQty,
    double? reservedQty,
    double? minStockQty,
    double? maxStockQty,
    double? weight,
    String? weightUnit,
    double? lengthCm,
    double? widthCm,
    double? heightCm,
    String? baseUnitName,
    bool? isDirectSale,
    bool? isFavorite,
    int? sortOrder,
    bool? isDailySoldOut,
    List<PosProductVariant>? variants,
    List<PosProductUnit>? units,
    List<PosComboLine>? comboLines,
    List<PosComboLine>? recipeLines,
    double? sellableQty,
    List<PosComboLine>? stockNeeds,
    List<String>? saleQuickNotes,
    bool? allowDecimalQty,
    bool? allowAreaQty,
    bool? areaLength,
    bool? areaWidth,
    bool? areaHeight,
    List<double>? areaQuickSizes,
  }) {
    return PosProduct(
      id: id ?? this.id,
      productCode: productCode ?? this.productCode,
      barcode: barcode ?? this.barcode,
      name: name ?? this.name,
      categoryId: categoryId ?? this.categoryId,
      categoryName: categoryName,
      categoryPath: categoryPath,
      brandId: brandId ?? this.brandId,
      brandName: brandName,
      storageLocationId: storageLocationId ?? this.storageLocationId,
      storageLocationName: storageLocationName,
      supplierId: supplierId ?? this.supplierId,
      supplierName: supplierName,
      productType: productType ?? this.productType,
      description: description ?? this.description,
      imageUrl: imageUrl ?? this.imageUrl,
      costPrice: costPrice ?? this.costPrice,
      basePrice: basePrice ?? this.basePrice,
      vatRate: vatRate ?? this.vatRate,
      vatExempt: vatExempt ?? this.vatExempt,
      onHandQty: onHandQty ?? this.onHandQty,
      reservedQty: reservedQty ?? this.reservedQty,
      minStockQty: minStockQty ?? this.minStockQty,
      maxStockQty: maxStockQty ?? this.maxStockQty,
      weight: weight ?? this.weight,
      weightUnit: weightUnit ?? this.weightUnit,
      lengthCm: lengthCm ?? this.lengthCm,
      widthCm: widthCm ?? this.widthCm,
      heightCm: heightCm ?? this.heightCm,
      baseUnitName: baseUnitName ?? this.baseUnitName,
      isDirectSale: isDirectSale ?? this.isDirectSale,
      isFavorite: isFavorite ?? this.isFavorite,
      sortOrder: sortOrder ?? this.sortOrder,
      isDailySoldOut: isDailySoldOut ?? this.isDailySoldOut,
      requiresSerial: this.requiresSerial,
      loyaltyPercent: loyaltyPercent,
      allowDecimalQty: allowDecimalQty ?? this.allowDecimalQty,
      allowAreaQty: allowAreaQty ?? this.allowAreaQty,
      areaLength: areaLength ?? this.areaLength,
      areaWidth: areaWidth ?? this.areaWidth,
      areaHeight: areaHeight ?? this.areaHeight,
      areaQuickSizes: areaQuickSizes ?? this.areaQuickSizes,
      trackExpiry: this.trackExpiry,
      warrantyMonths: this.warrantyMonths,
      defaultPrinterId: defaultPrinterId,
      defaultPrinterName: defaultPrinterName,
      units: units ?? this.units,
      variants: variants ?? this.variants,
      comboLines: comboLines ?? this.comboLines,
      recipeLines: recipeLines ?? this.recipeLines,
      sellableQty: sellableQty ?? this.sellableQty,
      stockNeeds: stockNeeds ?? this.stockNeeds,
      saleQuickNotes: saleQuickNotes ?? this.saleQuickNotes,
      serviceBillingMode: this.serviceBillingMode,
      minBillMinutes: this.minBillMinutes,
      billRoundMinutes: this.billRoundMinutes,
      graceMinutes: this.graceMinutes,
      roundAfterMinutes: this.roundAfterMinutes,
      defaultDurationMinutes: this.defaultDurationMinutes,
      sessionPackCount: this.sessionPackCount,
      openingFee: this.openingFee,
      openingMinutes: this.openingMinutes,
      timeSurchargesJson: this.timeSurchargesJson,
      sessionPackValidDays: this.sessionPackValidDays,
      gymAccessHours: this.gymAccessHours,
      timePackageMinutes: this.timePackageMinutes,
      overtimeProductId: this.overtimeProductId,
      timeAlertBeforeMinutes: this.timeAlertBeforeMinutes,
      isTopping: this.isTopping,
      allowToppings: this.allowToppings,
      autoOpenToppingPopup: this.autoOpenToppingPopup,
      showComboComponentsOnSell: this.showComboComponentsOnSell,
      comboTrackStock: this.comboTrackStock,
      toppingTrackStock: this.toppingTrackStock,
      commissionMode: this.commissionMode,
      commissionPercent: this.commissionPercent,
      commissionFixed: this.commissionFixed,
      commissionPerSession: this.commissionPerSession,
      sellerCommissionPercent: this.sellerCommissionPercent,
      isMadeToOrder: this.isMadeToOrder,
      priceByArea: this.priceByArea,
      minPricePerSet: this.minPricePerSet,
      scalePlu: scalePlu ?? this.scalePlu,
      packShelfLifeDays: this.packShelfLifeDays,
      toppingOptions: this.toppingOptions,
      toppingGroupIds: this.toppingGroupIds,
      toppingGroups: this.toppingGroups,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  PosProduct copyWithVariants(List<PosProductVariant> variants) =>
      copyWith(variants: variants);

  Map<String, dynamic> toSellCacheJson() => {
        'id': id,
        'productCode': productCode,
        'barcode': barcode,
        'name': name,
        'categoryId': categoryId,
        'categoryName': categoryName,
        'productType': productType.name,
        'costPrice': costPrice,
        'basePrice': basePrice,
        'vatRate': vatRate,
        'vatExempt': vatExempt,
        'onHandQty': onHandQty,
        'reservedQty': reservedQty,
        'imageUrl': imageUrl,
        'baseUnitName': baseUnitName,
        'isDirectSale': isDirectSale,
        'isFavorite': isFavorite,
        // Thiếu số thứ tự: mở lại app thì món vừa bán (tải mới, có số) bị xếp sau mọi món đọc từ máy (số 0).
        'sortOrder': sortOrder,
        'isDailySoldOut': isDailySoldOut,
        'requiresSerial': requiresSerial,
        if (loyaltyPercent != null) 'loyaltyPercent': loyaltyPercent,
        'allowDecimalQty': allowDecimalQty,
        'allowAreaQty': allowAreaQty,
        'allowAreaLength': areaLength,
        'allowAreaWidth': areaWidth,
        'allowAreaHeight': areaHeight,
        'areaQuickSizes': areaQuickSizesRaw,
        'isMadeToOrder': isMadeToOrder,
        'priceByArea': priceByArea,
        'minPricePerSet': minPricePerSet,
        'scalePlu': scalePlu,
        'packShelfLifeDays': packShelfLifeDays,
        'variantCount': variantCount,
        'saleQuickNotes': saleQuickNotes,
        'isTopping': isTopping,
        'allowToppings': allowToppings,
        'autoOpenToppingPopup': autoOpenToppingPopup,
        'showComboComponentsOnSell': showComboComponentsOnSell,
        'comboTrackStock': comboTrackStock,
        'toppingTrackStock': toppingTrackStock,
        // Dịch vụ tính giờ / gói buổi / thẻ tập / hoa hồng: thiếu → mở lại app (danh mục đọc từ đệm)
        // thẻ tập bị coi là hàng thường (bán không cần khách), đồng hồ dịch vụ tính giờ không chạy.
        'serviceBillingMode': serviceBillingMode,
        if (minBillMinutes != null) 'minBillMinutes': minBillMinutes,
        if (billRoundMinutes != null) 'billRoundMinutes': billRoundMinutes,
        if (graceMinutes != null) 'graceMinutes': graceMinutes,
        if (roundAfterMinutes != null) 'roundAfterMinutes': roundAfterMinutes,
        if (defaultDurationMinutes != null) 'defaultDurationMinutes': defaultDurationMinutes,
        'sessionPackCount': sessionPackCount,
        'sessionPackValidDays': sessionPackValidDays,
        if (gymAccessHours != null) 'gymAccessHours': gymAccessHours,
        'openingFee': openingFee,
        if (openingMinutes != null) 'openingMinutes': openingMinutes,
        if (timeSurchargesJson != null) 'timeSurchargesJson': timeSurchargesJson,
        'timePackageMinutes': timePackageMinutes,
        if (overtimeProductId != null) 'overtimeProductId': overtimeProductId,
        'timeAlertBeforeMinutes': timeAlertBeforeMinutes,
        'commissionMode': commissionMode,
        'commissionPercent': commissionPercent,
        'commissionFixed': commissionFixed,
        'commissionPerSession': commissionPerSession,
        'sellerCommissionPercent': sellerCommissionPercent,
        if (toppingOptions.isNotEmpty)
          'toppingOptions': toppingOptions
              .map((t) => {
                    'id': t.id,
                    'toppingProductId': t.toppingProductId,
                    'toppingProductName': t.toppingProductName,
                    'extraPrice': t.extraPrice,
                    'sortOrder': t.sortOrder,
                  })
              .toList(),
        if (toppingGroupIds.isNotEmpty) 'toppingGroupIds': toppingGroupIds,
        if (toppingGroups.isNotEmpty)
          'toppingGroups': toppingGroups
              .map((g) => {
                    'id': g.id,
                    'name': g.name,
                    'sortOrder': g.sortOrder,
                    'items': g.items
                        .map((t) => {
                              'id': t.id,
                              'toppingProductId': t.toppingProductId,
                              'toppingProductName': t.toppingProductName,
                              'extraPrice': t.extraPrice,
                              'sortOrder': t.sortOrder,
                            })
                        .toList(),
                  })
              .toList(),
        'updatedAt': updatedAt?.toUtc().toIso8601String(),
        // Combo không giới hạn (toàn dịch vụ) là vô cực: JSON không ghi được, cả danh mục không lưu xuống máy.
        if (sellableQty?.isFinite == true) 'sellableQty': sellableQty,
        if (stockNeeds != null)
          'stockNeeds': stockNeeds!.map((c) => {
                'componentProductId': c.componentProductId,
                'componentProductName': c.componentProductName,
                'componentProductType': c.componentProductType,
                'qty': c.qty,
                'componentOnHandQty': c.componentOnHandQty,
              }).toList(),
        if (recipeLines != null)
          'recipeLines': recipeLines!.map((c) => {
                'componentProductId': c.componentProductId,
                'componentProductCode': c.componentProductCode,
                'componentProductName': c.componentProductName,
                'qty': c.qty,
                'componentOnHandQty': c.componentOnHandQty,
                'componentBasePrice': c.componentBasePrice,
                'componentUnitName': c.componentUnitName,
                if (c.variantId != null) 'variantId': c.variantId,
                if (c.unitId != null) 'unitId': c.unitId,
              }).toList(),
        if (comboLines != null)
          'comboLines': comboLines!.map((c) => {
                'componentProductId': c.componentProductId,
                'componentProductCode': c.componentProductCode,
                'componentProductName': c.componentProductName,
                'qty': c.qty,
                'componentOnHandQty': c.componentOnHandQty,
                'componentBasePrice': c.componentBasePrice,
                'componentUnitName': c.componentUnitName,
                // Giữ loại thành phần + cờ tồn kho: thiếu thì đọc lại từ đệm ra trackStock=false cho mọi dòng
                // (loại rỗng) hoặc khiến combo có dịch vụ báo «không đủ tồn» sau khi khởi động lại.
                'componentProductType': c.componentProductType,
                'trackStock': c.trackStock,
                if (c.variantId != null) 'variantId': c.variantId,
                if (c.unitId != null) 'unitId': c.unitId,
              }).toList(),
        if (units != null)
          'units': units!.map((u) => {
                'id': u.id,
                'unitName': u.unitName,
                'conversionRate': u.conversionRate,
                'basePrice': u.basePrice,
                'isDirectSale': u.isDirectSale,
                'isBaseUnit': u.isBaseUnit,
                if (u.barcode != null) 'barcode': u.barcode, // quét mã thùng / lốc lúc mất mạng
              }).toList(),
        if (variants != null)
          'variants': variants!.map((v) => {
                'id': v.id,
                'skuCode': v.skuCode,
                'barcode': v.barcode,
                'name': v.name,
                'attributeJson': v.attributeJson,
                'costPrice': v.costPrice,
                'basePrice': v.basePrice,
                'onHandQty': v.onHandQty,
                'isActive': v.isActive,
              }).toList(),
      };
}

class PosComboLine {
  final String id;
  final String componentProductId;
  final String componentProductCode;
  final String componentProductName;
  final double qty;
  final double componentOnHandQty;
  final double componentBasePrice;
  final String componentUnitName;
  final String componentProductType;
  final String commissionMode;
  final double commissionPercent;
  final double commissionFixed;
  final bool trackStock;

  /// Định lượng: size (biến thể) dùng dòng này; null = mọi size.
  final String? variantId;

  /// Định lượng: đơn vị bán dùng dòng này (size khai bằng đơn vị «L»); null = mọi đơn vị.
  final String? unitId;

  /// Khóa size của dòng định lượng: «v:<biến thể>», «u:<đơn vị>», null = mọi size.
  String? get sizeKey => variantId != null ? 'v:$variantId' : unitId != null ? 'u:$unitId' : null;

  PosComboLine({
    required this.id,
    required this.componentProductId,
    this.componentProductCode = '',
    this.componentProductName = '',
    this.qty = 1,
    this.componentOnHandQty = 0,
    this.componentBasePrice = 0,
    this.componentUnitName = '',
    this.componentProductType = '',
    this.commissionMode = 'None',
    this.commissionPercent = 0,
    this.commissionFixed = 0,
    this.trackStock = true,
    this.variantId,
    this.unitId,
  });

  factory PosComboLine.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosComboLine(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      componentProductId:
          (json['componentProductId'] ?? json['ComponentProductId'] ?? '')
              .toString(),
      componentProductCode:
          (json['componentProductCode'] ?? json['ComponentProductCode'] ?? '')
              .toString(),
      componentProductName:
          (json['componentProductName'] ?? json['ComponentProductName'] ?? '')
              .toString(),
      qty: n(json['qty'] ?? json['Qty']),
      componentOnHandQty:
          n(json['componentOnHandQty'] ?? json['ComponentOnHandQty']),
      componentBasePrice:
          n(json['componentBasePrice'] ?? json['ComponentBasePrice']),
      componentUnitName:
          (json['componentUnitName'] ?? json['ComponentUnitName'] ?? '')
              .toString(),
      componentProductType:
          (json['componentProductType'] ?? json['ComponentProductType'] ?? '')
              .toString(),
      commissionMode:
          (json['commissionMode'] ?? json['CommissionMode'] ?? 'None')
              .toString(),
      commissionPercent:
          n(json['commissionPercent'] ?? json['CommissionPercent']),
      commissionFixed: n(json['commissionFixed'] ?? json['CommissionFixed']),
      // Máy chủ tính theo thành phần hiện tại (topping tắt «Quản lý tồn kho» → false); bản cũ không gửi → theo loại.
      trackStock: posProductTypeFromString(
                  (json['componentProductType'] ??
                          json['ComponentProductType'] ??
                          '')
                      .toString())
              .tracksInventory &&
          (json['trackStock'] ?? json['TrackStock']) != false,
      variantId: () {
        final v = (json['variantId'] ?? json['VariantId'])?.toString();
        return v == null || v.isEmpty ? null : v;
      }(),
      unitId: () {
        final v = (json['unitId'] ?? json['UnitId'])?.toString();
        return v == null || v.isEmpty ? null : v;
      }(),
    );
  }

  PosComboLine copyWith({double? qty, double? componentOnHandQty, bool? trackStock, String? variantId, String? unitId, bool clearVariant = false}) =>
      PosComboLine(
        id: id,
        componentProductId: componentProductId,
        componentProductCode: componentProductCode,
        componentProductName: componentProductName,
        qty: qty ?? this.qty,
        componentOnHandQty: componentOnHandQty ?? this.componentOnHandQty,
        componentBasePrice: componentBasePrice,
        componentUnitName: componentUnitName,
        componentProductType: componentProductType,
        commissionMode: commissionMode,
        commissionPercent: commissionPercent,
        commissionFixed: commissionFixed,
        trackStock: trackStock ?? this.trackStock,
        variantId: clearVariant ? null : (variantId ?? this.variantId),
        unitId: clearVariant ? null : (unitId ?? this.unitId),
      );
}

class PosStockReceiptLine {
  final String productId;
  final String productCode;
  final String productName;
  final double qty;
  final double costPrice;
  final double lineTotal;

  PosStockReceiptLine({
    required this.productId,
    this.productCode = '',
    required this.productName,
    this.qty = 0,
    this.costPrice = 0,
    this.lineTotal = 0,
  });

  factory PosStockReceiptLine.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosStockReceiptLine(
      productId: (json['productId'] ?? json['ProductId'] ?? '').toString(),
      productCode:
          (json['productCode'] ?? json['ProductCode'] ?? '').toString(),
      productName: (json['productName'] ?? json['ProductName'] ?? '').toString(),
      qty: n(json['qty'] ?? json['Qty']),
      costPrice: n(json['costPrice'] ?? json['CostPrice']),
      lineTotal: n(json['lineTotal'] ?? json['LineTotal']),
    );
  }
}

class PosProductVariant {
  final String id;
  final String skuCode;
  final String? barcode;
  final String name;
  final String? attributeJson;
  final double costPrice;
  final double basePrice;
  final double onHandQty;
  final bool isActive;

  PosProductVariant({
    required this.id,
    required this.skuCode,
    this.barcode,
    required this.name,
    this.attributeJson,
    this.costPrice = 0,
    this.basePrice = 0,
    this.onHandQty = 0,
    this.isActive = true,
  });

  factory PosProductVariant.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return PosProductVariant(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      skuCode: (json['skuCode'] ?? json['SkuCode'] ?? '').toString(),
      barcode: json['barcode'] ?? json['Barcode'] as String?,
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      attributeJson: json['attributeJson'] ?? json['AttributeJson'] as String?,
      costPrice: n(json['costPrice'] ?? json['CostPrice']),
      basePrice: n(json['basePrice'] ?? json['BasePrice']),
      onHandQty: n(json['onHandQty'] ?? json['OnHandQty']),
      isActive: json['isActive'] != false && json['IsActive'] != false,
    );
  }

  Map<String, dynamic> toUpsertJson() => {
        if (skuCode.trim().isNotEmpty) 'skuCode': skuCode.trim(),
        'barcode': barcode?.trim(),
        'name': name.trim(),
        'attributeJson': attributeJson,
        'costPrice': costPrice,
        'basePrice': basePrice,
        'onHandQty': onHandQty,
      };
}

class PosStockReceipt {
  final String id;
  final String receiptNo;
  final String? supplierId;
  final String? supplierName;
  final String? note;
  final double totalQty;
  final double totalCost;
  final DateTime createdAt;
  final String? createdBy;
  final List<PosStockReceiptLine> lines;

  PosStockReceipt({
    required this.id,
    required this.receiptNo,
    this.supplierId,
    this.supplierName,
    this.note,
    this.totalQty = 0,
    this.totalCost = 0,
    required this.createdAt,
    this.createdBy,
    this.lines = const [],
  });

  factory PosStockReceipt.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    final rawLines = json['lines'] ?? json['Lines'];
    return PosStockReceipt(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      receiptNo: (json['receiptNo'] ?? json['ReceiptNo'] ?? '').toString(),
      supplierId: (json['supplierId'] ?? json['SupplierId'])?.toString(),
      supplierName: json['supplierName'] ?? json['SupplierName'] as String?,
      note: json['note'] ?? json['Note'] as String?,
      totalQty: n(json['totalQty'] ?? json['TotalQty']),
      totalCost: n(json['totalCost'] ?? json['TotalCost']),
      createdAt: parseApiUtcDateTime(json['createdAt'] ?? json['CreatedAt']) ??
          DateTime.now(),
      createdBy: json['createdBy'] ?? json['CreatedBy'] as String?,
      lines: rawLines is List
          ? rawLines
              .map((e) =>
                  PosStockReceiptLine.fromJson(e as Map<String, dynamic>))
              .toList()
          : [],
    );
  }
}

/// «0.2;0.4;0,6» (hoặc list số) → [0.2, 0.4, 0.6]; bỏ giá trị sai / trùng.
List<double> parseAreaQuickSizes(dynamic raw) {
  final parts = raw is List
      ? raw.map((e) => e.toString())
      : (raw?.toString() ?? '').split(RegExp(r'[;\s|]+'));
  final out = <double>[];
  for (final part in parts) {
    final v = double.tryParse(part.trim().replaceAll(',', '.'));
    if (v != null && v > 0 && !out.contains(v)) out.add(v);
  }
  return out;
}
