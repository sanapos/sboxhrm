/// Một dòng hàng đã đối chiếu với danh mục (API `pos/doc-lines/resolve` / `parse-excel`).
///
/// Dùng chung cho nhập mua, trả NCC, kiểm kho, xuất hủy, chuyển kho: màn soạn chứng từ nhận
/// danh sách này từ hộp «Nhập hàng loạt» rồi tự thêm vào phiếu.
class PosDocLineResolved {
  const PosDocLineResolved({
    required this.row,
    required this.code,
    required this.ok,
    this.error,
    this.warning,
    this.productId,
    this.productCode,
    this.productName,
    this.variantId,
    this.variantName,
    this.unitId,
    this.unitName = '',
    this.conversionRate = 1,
    this.baseUnitName = '',
    this.qty = 0,
    this.price,
    this.discount,
    this.vatRate,
    this.lotNo,
    this.mfgDate,
    this.expiryDate,
    this.serials = const [],
    this.note,
    this.costPrice = 0,
    this.lastPurchasePrice,
    this.onHand = 0,
    this.tracksInventory = true,
    this.hasSerial = false,
    this.tracksExpiry = false,
  });

  /// Số dòng nguồn: dòng Excel, hoặc thứ tự dòng (từ 1) khi dán.
  final int row;
  final String code;
  final bool ok;
  final String? error;
  final String? warning;
  final String? productId;
  final String? productCode;
  final String? productName;
  final String? variantId;
  final String? variantName;
  final String? unitId;
  final String unitName;
  final double conversionRate;
  final String baseUnitName;
  final double qty;
  final double? price;
  final double? discount;
  final double? vatRate;
  final String? lotNo;
  final DateTime? mfgDate;
  final DateTime? expiryDate;
  final List<String> serials;
  final String? note;
  final double costPrice;
  final double? lastPurchasePrice;
  final double onHand;
  final bool tracksInventory;
  final bool hasSerial;
  final bool tracksExpiry;

  bool get hasWarning => (warning ?? '').trim().isNotEmpty;
  bool get hasError => !ok;

  /// Tên hiển thị: «Tên hàng - Biến thể».
  String get displayName {
    final n = (productName ?? '').trim();
    final v = (variantName ?? '').trim();
    if (v.isEmpty) return n;
    if (n.isEmpty) return v;
    return '$n - $v';
  }

  /// Số lượng quy về đơn vị cơ bản.
  double get baseQty => qty * (conversionRate == 0 ? 1 : conversionRate);

  static String? _str(dynamic v) {
    if (v == null) return null;
    final s = v.toString();
    return s.trim().isEmpty ? null : s;
  }

  static double? _numOrNull(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return double.tryParse(s) ?? double.tryParse(s.replaceAll(',', '.'));
  }

  static bool _bool(dynamic v, {bool fallback = false}) {
    if (v == null) return fallback;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = v.toString().trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
    return fallback;
  }

  static DateTime? _date(dynamic v) {
    final s = _str(v);
    if (s == null) return null;
    final d = DateTime.tryParse(s);
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day);
  }

  static int _int(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString().trim() ?? '') ?? 0;
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  factory PosDocLineResolved.fromJson(Map<String, dynamic> j) {
    final rawSerials = j['serials'];
    return PosDocLineResolved(
      row: _int(j['row']),
      code: j['code']?.toString() ?? '',
      ok: _bool(j['ok']),
      error: _str(j['error']),
      warning: _str(j['warning']),
      productId: _str(j['productId']),
      productCode: _str(j['productCode']),
      productName: _str(j['productName']),
      variantId: _str(j['variantId']),
      variantName: _str(j['variantName']),
      unitId: _str(j['unitId']),
      unitName: j['unitName']?.toString() ?? '',
      conversionRate: _numOrNull(j['conversionRate']) ?? 1,
      baseUnitName: j['baseUnitName']?.toString() ?? '',
      qty: _numOrNull(j['qty']) ?? 0,
      price: _numOrNull(j['price']),
      discount: _numOrNull(j['discount']),
      vatRate: _numOrNull(j['vatRate']),
      lotNo: _str(j['lotNo']),
      mfgDate: _date(j['mfgDate']),
      expiryDate: _date(j['expiryDate']),
      serials: rawSerials is List
          ? [
              for (final s in rawSerials)
                if (s != null && s.toString().trim().isNotEmpty) s.toString().trim(),
            ]
          : const [],
      note: _str(j['note']),
      costPrice: _numOrNull(j['costPrice']) ?? 0,
      lastPurchasePrice: _numOrNull(j['lastPurchasePrice']),
      onHand: _numOrNull(j['onHand']) ?? 0,
      tracksInventory: _bool(j['tracksInventory'], fallback: true),
      hasSerial: _bool(j['hasSerial']),
      tracksExpiry: _bool(j['tracksExpiry']),
    );
  }

  Map<String, dynamic> toJson() => {
        'row': row,
        'code': code,
        'ok': ok,
        if (error != null) 'error': error,
        if (warning != null) 'warning': warning,
        'productId': productId,
        'productCode': productCode,
        'productName': productName,
        'variantId': variantId,
        'variantName': variantName,
        'unitId': unitId,
        'unitName': unitName,
        'conversionRate': conversionRate,
        'baseUnitName': baseUnitName,
        'qty': qty,
        'price': price,
        'discount': discount,
        'vatRate': vatRate,
        'lotNo': lotNo,
        'mfgDate': mfgDate == null ? null : _ymd(mfgDate!),
        'expiryDate': expiryDate == null ? null : _ymd(expiryDate!),
        'serials': serials,
        'note': note,
        'costPrice': costPrice,
        'lastPurchasePrice': lastPurchasePrice,
        'onHand': onHand,
        'tracksInventory': tracksInventory,
        'hasSerial': hasSerial,
        'tracksExpiry': tracksExpiry,
      };

  /// Danh sách dòng từ `data` của API (`{lines: [...]}` hoặc mảng trực tiếp).
  static List<PosDocLineResolved> listFromData(dynamic data) {
    final raw = data is Map ? (data['lines'] ?? data['rows']) : data;
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) PosDocLineResolved.fromJson(Map<String, dynamic>.from(e)),
    ];
  }
}
