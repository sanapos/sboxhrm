import '../services/api_service.dart';
import '../widgets/api_action.dart';
import '../widgets/notification_overlay.dart';

/// Duyệt luôn phiếu phạt vừa tạo. Duyệt hỏng thì phiếu vẫn còn, nằm chờ ở màn Phiếu phạt: nói rõ để người tạo khỏi
/// tưởng đã trừ lương.
Future<bool> approveNewPenalty(ApiService api, String ticketId) async {
  final res = await api.approvePenaltyTicket(ticketId);
  if (res['isSuccess'] == true) return true;
  appNotification.showWarning(
      title: 'Đã tạo phiếu phạt, chưa duyệt được', message: '${apiReason(res)}\nMở Phiếu phạt để duyệt lại.');
  return false;
}
