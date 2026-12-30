import '../services/api_service.dart';

/// Đơn tạm mở trong MỘT lượt gọi: máy chủ giành quyền sửa rồi trả luôn đơn đọc lại sau khi khóa.
///
/// Trước đây mở một bàn đang dùng phải tải đơn → tải lại → giành quyền → tải lại → kiểm lại, mỗi bước chờ một vòng
/// mạng; món chỉ hiện ở gần cuối.
class PosDraftOpened {
  const PosDraftOpened({required this.order, required this.lock, required this.readOnly, this.message});

  /// Như `GET /api/pos/sales/{id}`.
  final Map<String, dynamic> order;

  /// Trạng thái khóa (`isLocked`, `lockedByDeviceId`…).
  final Map<String, dynamic> lock;

  /// Máy khác đang giữ quyền sửa — chỉ xem.
  final bool readOnly;

  /// Lý do máy chủ không cho sửa.
  final String? message;
}

/// Trả null khi không gộp được: máy chủ bản cũ, đơn đã thu / hủy, thiếu quyền, mạng chập chờn. Nơi gọi đi tiếp từng bước
/// như trước — các bước đó tự báo lỗi / tự chữa.
Future<PosDraftOpened?> openPosDraftOnce(
  ApiService api,
  String orderId, {
  required String deviceId,
  required String deviceName,
  bool force = false,
  bool takeOver = false,
}) async {
  final res = await api.lockPosSaleDraft(
    orderId,
    deviceId: deviceId,
    deviceName: deviceName,
    force: force,
    takeOver: takeOver,
    withOrder: true,
    // Kết nối giữ sẵn có thể đã chết (đổi Wi-Fi) — không để thu ngân chờ lâu, đường cũ mở kết nối khác.
    timeout: const Duration(seconds: 8),
  );
  final refused = res['isSuccess'] != true;
  if (refused && res['statusCode'] != 409) return null;
  if (res['data'] is! Map) return null;
  final lock = Map<String, dynamic>.from(res['data'] as Map);
  final order = lock.remove('order');
  if (order is! Map || order['status'] != 'Draft') return null;
  final holder = (lock['lockedByDeviceId'] ?? '').toString().trim().toLowerCase();
  final byOther = lock['isLocked'] == true && holder.isNotEmpty && holder != deviceId.trim().toLowerCase();
  return PosDraftOpened(order: Map<String, dynamic>.from(order), lock: lock, readOnly: refused || byOther,
      message: refused ? res['message']?.toString() : null);
}
