/// Logic thuần theo dõi tem ly (hàng chờ / số tem đã in) — tách khỏi màn bán để kiểm thử.
library;

/// In tem thành công cho đơn [printedOrderNo] → phiếu tem treo nào được coi là đã xử lý.
///
/// Chỉ cùng MÃ ĐƠN (khác rỗng). Trước đây xóa cả khi «cùng bàn»: mọi đơn mang đi đều có nhãn «Bàn»
/// nên tem lỗi của đơn mang đi A bị xóa khi đơn mang đi B in tem thành công; mã đơn rỗng cũng bị
/// coi là trùng.
bool cupPendingClearedByPrint({
  required String? pendingOrderNo,
  required String? printedOrderNo,
}) {
  final printed = (printedOrderNo ?? '').trim();
  if (printed.isEmpty) return false;
  return (pendingOrderNo ?? '').trim() == printed;
}
