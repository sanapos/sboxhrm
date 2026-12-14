// Quyết định của màn bán khi máy chủ báo tiền chuyển khoản về (Tingee / loa MoMo).
//
// Tách thành hàm thuần để test được; màn bán chỉ đưa vào các kết quả khớp tab / giỏ.

/// Người / nguồn tạo lệnh chờ là khách tự quét QR tại bàn hoặc đơn online.
const String kGatewaySourceQrGuest = 'qr-guest';

/// Cờ trong `transferContent` của lệnh: máy chủ không cho tự chốt đơn.
const List<String> kGatewayNeedsCashierFlags = [
  '#PAY_DUP',
  '#PAY_NOCREDIT',
  '#PAY_UNVERIFIED',
];

/// Mọi cờ máy chủ ghi kèm nội dung chuyển khoản (bóc ra khi hiển thị).
const List<String> kGatewayContentFlags = [
  '#AUTO_OK',
  '#AUTO_DUP',
  '#AUTO_NONE',
  '#PAY_DUP',
  '#PAY_NOCREDIT',
  '#PAY_UNVERIFIED',
  '#PAY_TOPUP',
];

double? _num(dynamic raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw.toString().trim());
}

/// Các trường của sự kiện `tingeePaymentConfirmed` (máy chủ cũ thiếu `needsCashier` / `source` → null).
class GatewayPaymentEvent {
  const GatewayPaymentEvent({
    this.needsCashier,
    this.source,
    this.receivedAmount,
    this.externalOrderId = '',
    this.message = '',
  });

  factory GatewayPaymentEvent.fromMap(Map<String, dynamic> event) {
    final rawNeeds = event['needsCashier'] ?? event['NeedsCashier'];
    bool? needs;
    if (rawNeeds is bool) {
      needs = rawNeeds;
    } else if (rawNeeds != null) {
      final s = rawNeeds.toString().trim().toLowerCase();
      if (s == 'true') needs = true;
      if (s == 'false') needs = false;
    }
    final rawSource = event['source'] ?? event['Source'];
    return GatewayPaymentEvent(
      needsCashier: needs,
      source: rawSource?.toString().trim(),
      receivedAmount: _num(event['receivedAmount'] ?? event['ReceivedAmount']) ??
          _num(event['amount'] ?? event['Amount']),
      externalOrderId:
          (event['externalOrderId'] ?? event['ExternalOrderId'] ?? '').toString().trim(),
      message: (event['message'] ?? event['Message'] ?? '').toString().trim(),
    );
  }

  /// true = máy chủ muốn thu ngân tự xử lý (thiếu / trùng / đơn đã đóng / hết lượt / loa chưa xác thực…).
  final bool? needsCashier;

  /// `qr-guest`, `webhook` hoặc email người dùng POS đã tạo lệnh chờ.
  final String? source;

  /// Tổng tiền đã nhận cho lệnh (cộng dồn các lần chuyển bù); máy chủ cũ: số `amount`.
  final double? receivedAmount;
  final String externalOrderId;
  final String message;

  bool get isGuestQr => (source ?? '').toLowerCase() == kGatewaySourceQrGuest;
}

/// Có tự chốt đơn (và in hóa đơn) trên máy này không.
///
/// - [eligible]: kết quả kiểm cũ của màn bán (quyền thu tiền, đang chờ CK, sự kiện khớp hóa đơn đang mở…).
/// - [createdIntentHere]: chính máy này đã gửi lệnh chờ với mã `externalOrderId` của sự kiện.
///
/// Máy chủ cũ (thiếu `needsCashier` / `source`) → giữ hành vi cũ cho phần thiếu.
bool shouldAutoCheckoutOnGatewayEvent({
  required bool eligible,
  required GatewayPaymentEvent event,
  required bool createdIntentHere,
}) {
  if (!eligible) return false;
  if (event.needsCashier == true) return false;
  // Máy chủ cũ không báo nguồn → không biết máy nào tạo lệnh, giữ như cũ.
  if (event.source == null) return true;
  // Khách tự trả QR tại bàn / đơn online: không máy nào tạo lệnh, máy đang mở đơn chốt để có bill.
  if (event.isGuestQr) return true;
  return createdIntentHere;
}

/// Khách chuyển thiếu so với số cần thu ([expected] = số trên dòng CK / tổng giỏ).
bool gatewayEventUnderpaid(GatewayPaymentEvent event, double expected) {
  if (event.message.toLowerCase().startsWith('chuyển khoản thiếu')) return true;
  final got = event.receivedAmount;
  if (got == null || got <= 0) return false;
  return expected > 0 && got + 1 < expected;
}

/// Dòng lệnh chuyển khoản (`GET transfer-intents`) mà máy chủ không cho tự chốt.
/// DTO mới có `needsCashier`; máy chủ chưa có trường này thì xét cờ trong nội dung.
bool gatewayIntentNeedsCashier(Map<String, dynamic> row) {
  final raw = row['needsCashier'] ?? row['NeedsCashier'];
  if (raw is bool) return raw;
  if (raw != null) return raw.toString().trim().toLowerCase() == 'true';
  final content =
      (row['transferContent'] ?? row['TransferContent'] ?? '').toString().toUpperCase();
  return kGatewayNeedsCashierFlags.any(content.contains);
}

/// Nội dung chuyển khoản bỏ các cờ máy chủ (#AUTO_*, #PAY_*).
String stripGatewayContentFlags(String content) {
  var s = content;
  for (final f in kGatewayContentFlags) {
    s = s.replaceAll(RegExp(RegExp.escape(f), caseSensitive: false), '');
  }
  return s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
}
