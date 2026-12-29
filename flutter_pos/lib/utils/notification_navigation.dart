import 'navigation_notifier.dart';

/// Loại thực thể của thông báo, viết liền không dấu cách («PosKitchenReady» → «poskitchenready»).
String? normalizeNotificationEntityType(String? raw) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty || s.toLowerCase() == 'notification') return null;
  return s.replaceAll(RegExp(r'[\s_-]+'), '').toLowerCase();
}

/// Thông báo cần mở một bàn ở màn bán: «món đã xong», «Gửi thu ngân», đơn QR bàn (id = đơn tạm của bàn);
/// khách QR gọi nhân viên / thanh toán (id = bàn → chỉ mở màn bán / sơ đồ).
bool isPosTableNotification(String? entityKey) => const {
      'poskitchenready',
      'pospaymentrequest',
      'posqrtableorder',
      'postablecall',
    }.contains(entityKey);

/// Ghi yêu cầu mở bàn: màn bán (PosSellScreen) mở đúng bàn khi đang hiện / vừa mở; hub POS chuyển sang tab Bán.
void requestOpenPosTableFromNotification(String? entityKey, String? relatedEntityId) {
  if (entityKey != 'postablecall' && relatedEntityId != null && relatedEntityId.isNotEmpty) {
    NavigationNotifier.pendingOpenTableOrderId.value = relatedEntityId;
  }
  NavigationNotifier.posHubTab.value = 2;
}
