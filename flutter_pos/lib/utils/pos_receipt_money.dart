import '../models/pos_sale_order.dart';

/// Các dòng tiền giữa «Tổng tiền hàng» và «Tổng cộng» của hóa đơn bán — dùng chung cho mẫu in V2 và đường in
/// không mẫu (ESC/POS, Sunmi) để mọi dòng in ra cộng trừ khớp tổng.
///
/// Máy chủ lưu: SubTotal = Σ(thành tiền dòng + giảm giá dòng); Total = Σ thành tiền dòng − giảm giá đơn − voucher
/// − đổi điểm; trả hàng trừ tiền hoàn (đã chia giảm giá) vào cả SubTotal lẫn Total. Trước đây hóa đơn chỉ in
/// «Tổng tiền hàng» (SubTotal) và «Chiết khấu» (giảm giá đơn) → đơn có giảm dòng / voucher / điểm hoặc đã trả hàng
/// thì Tổng tiền hàng − Chiết khấu ≠ TỔNG CỘNG.
///
/// [goods] − [lineDiscount] − [orderDiscount] − [voucher] − [points] − [returned] = order.total.
class PosReceiptMoney {
  const PosReceiptMoney({
    required this.goods,
    required this.lineDiscount,
    required this.orderDiscount,
    required this.voucher,
    required this.points,
    required this.returned,
  });

  /// Tổng tiền hàng gốc (trước giảm dòng, trước trả hàng) — khớp tổng các dòng hàng in (SL gốc).
  final double goods;
  final double lineDiscount;
  final double orderDiscount;
  final double voucher;
  final double points;

  /// Tiền hàng đã trả lại (tiền hoàn, đã chia giảm giá đơn) — in lại hóa đơn đã trả một phần.
  final double returned;

  factory PosReceiptMoney.of(PosSaleOrder o) {
    double pos(double v) => v > 0 ? v : 0;
    return PosReceiptMoney(
      goods: o.grossSubTotal,
      lineDiscount: o.lines.fold<double>(0, (s, l) => s + pos(l.discountAmount)),
      orderDiscount: pos(o.discount),
      voucher: pos(o.voucherDiscount),
      points: pos(o.pointsDiscount),
      returned: pos(o.returnedAmount),
    );
  }

  /// Tiền hàng sau mọi giảm trừ (= order.total khi dữ liệu nhất quán).
  double get net => goods - lineDiscount - orderDiscount - voucher - points - returned;
}
