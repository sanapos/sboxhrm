/// Mã phương thức tiếng Anh (đơn tạo qua API / import / dữ liệu cũ) → nhãn tiếng Việt.
/// Nhãn đã là tiếng Việt hoặc tên tài khoản nhận tiền thì giữ nguyên.
String posPaymentMethodVi(String? method) {
  final m = (method ?? '').trim();
  // Nhiều hình thức: «Cash + BankTransfer» → «Tiền mặt + Chuyển khoản».
  if (m.contains('+')) {
    return m.split('+').map((e) => posPaymentMethodVi(e)).join(' + ');
  }
  switch (m.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '')) {
    case 'cash':
      return 'Tiền mặt';
    case 'transfer':
    case 'banktransfer':
    case 'bank':
      return 'Chuyển khoản';
    case 'card':
    case 'creditcard':
      return 'Thẻ';
    case 'debt':
    case 'credit':
      return 'Công nợ';
    case 'mixed':
      return 'Tiền mặt + CK';
  }
  return m;
}

/// Hình thức thanh toán hiển thị của đơn bán: đơn thu chưa đủ ghi thêm «Công nợ»
/// (khách chưa trả gì → «Công nợ»; trả một phần → «Tiền mặt + Công nợ»).
/// Đơn lưu phương thức của tiền đã thu — «Công nợ» chỉ là nhãn, không lưu.
String posPaymentLabel(String? method, {required double paid, required double due}) {
  final m = posPaymentMethodVi(method);
  if (due <= 0.5) return m.isEmpty ? 'Tiền mặt' : m;
  if (paid <= 0.5) return 'Công nợ';
  return '${m.isEmpty ? 'Tiền mặt' : m} + Công nợ';
}

/// Như [posPaymentLabel] cho bản ghi JSON (danh sách đơn, lịch sử mua, báo cáo).
String posPaymentLabelOf(Map<String, dynamic> o) {
  double n(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
  final paid = n(o['paidAmount'] ?? o['PaidAmount']);
  final hasDue = o.containsKey('balanceDue') || o.containsKey('BalanceDue');
  final total = n(o['payableTotal'] ?? o['PayableTotal'] ?? o['total'] ?? o['Total']);
  final due = hasDue ? n(o['balanceDue'] ?? o['BalanceDue']) : total - paid;
  final status = '${o['status'] ?? o['Status'] ?? ''}'.toLowerCase();
  // Đơn tạm / đã hủy: không phải công nợ.
  if (status == '0' || status == 'draft' || status == '2' || status == 'cancelled') {
    return posPaymentMethodVi('${o['paymentMethod'] ?? o['PaymentMethod'] ?? ''}');
  }
  return posPaymentLabel('${o['paymentMethod'] ?? o['PaymentMethod'] ?? ''}', paid: paid, due: due);
}

/// Phần tiền đã thu KHÔNG phải tiền mặt (chuyển khoản / VietQR / thẻ / ví…) của đơn — hủy đơn không tự hoàn
/// phần này, thu ngân phải hoàn cho khách ngoài app. Đơn chỉ lưu chuỗi phương thức («Tiền mặt + Chuyển khoản»),
/// không lưu số theo từng phương thức: [exact] = true khi mọi phần đều không phải tiền mặt (số = [paid]),
/// false thì [paid] là mức tối đa. null = không có phần nào ngoài tiền mặt / công nợ, hoặc chưa thu.
({String methods, double amount, bool exact})? posNonCashPaidOf(String? method, {required double paid}) {
  if (paid <= 0.5) return null;
  final parts = posPaymentMethodVi(method)
      .split('+')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  bool isCash(String p) => p.toLowerCase() == 'tiền mặt';
  bool isDebt(String p) => p.toLowerCase() == 'công nợ';
  final nonCash = [for (final p in parts) if (!isCash(p) && !isDebt(p)) p];
  if (nonCash.isEmpty) return null;
  final hasCash = parts.any(isCash);
  return (methods: nonCash.join(' + '), amount: paid, exact: !hasCash);
}
