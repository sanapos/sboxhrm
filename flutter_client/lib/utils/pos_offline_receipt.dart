/// Hóa đơn in ngay lúc mất mạng, dựng từ giỏ hàng theo đúng cách máy chủ trả đơn: [goodsTotal] chỉ là tiền hàng sau
/// giảm giá, thuế và phí nằm ở trường riêng (mẫu in tự cộng — PosSaleOrder.payableTotal, PosReceiptMoney).
/// Trước đây ghi luôn số khách phải trả vào `total`: quán có VAT thì TỔNG CỘNG in ra cộng thuế hai lần, phụ thu không
/// có dòng riêng, giảm giá món bị ghi thành hai dòng.
Map<String, dynamic> posOfflineReceiptJson({
  required String offlineNo,
  required DateTime soldAt,
  required double subTotal,
  required double goodsTotal,
  required double orderDiscount,
  double? discountPercent,
  double voucherDiscount = 0,
  double pointsDiscount = 0,
  required double vat,
  required double surcharge,
  double? surchargePercent,
  required double deliveryFee,
  required double paid,
  required List<Map<String, dynamic>> lines,
  String? cashier,
  String? customerName,
  String? customerPhone,
  String? orderNote,
  String? areaName,
  String? tableName,
}) {
  const mark = 'HÓA ĐƠN OFFLINE (mất mạng) — chưa đồng bộ máy chủ';
  bool has(String? s) => (s ?? '').trim().isNotEmpty;
  final payable = goodsTotal + vat + surcharge + deliveryFee;
  return {
    'id': 'offline-$offlineNo',
    'orderNo': offlineNo,
    'status': 'Completed',
    'saleDate': soldAt.toUtc().toIso8601String(),
    'subTotal': subTotal,
    'discount': orderDiscount,
    if (discountPercent != null) 'discountPercent': discountPercent,
    'voucherDiscount': voucherDiscount,
    'pointsDiscount': pointsDiscount,
    'total': goodsTotal,
    'vatAmount': vat,
    'surchargeAmount': surcharge,
    if (surchargePercent != null) 'surchargePercent': surchargePercent,
    'deliveryFee': deliveryFee,
    // Khách đưa dư là tiền thối, không phải tiền thu (máy chủ cũng cắt như vậy).
    'paidAmount': paid > payable ? payable : paid,
    'paymentMethod': 'Tiền mặt',
    if (has(cashier)) 'soldByName': cashier!.trim(),
    'customerName': customerName,
    if (has(customerPhone)) 'customerPhone': customerPhone!.trim(),
    'note': has(orderNote) ? '${orderNote!.trim()} · $mark' : mark,
    if (has(areaName)) 'serviceAreaName': areaName,
    if (has(tableName)) 'serviceResourceName': tableName,
    'lines': lines,
  };
}
