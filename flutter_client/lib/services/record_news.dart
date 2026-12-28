import 'dart:async';

import 'signalr_service.dart';

/// Màn đang mở tự tải lại khi có tin về đúng loại bản ghi nó đang hiện: đơn vừa được duyệt hết ghi «Chờ duyệt»,
/// đơn nhân viên vừa gửi hiện ngay. Loạt tin tới sát nhau (duyệt nhiều đơn) chỉ tải một lần.
class RecordNews {
  RecordNews(Set<String> kinds, void Function() reload) {
    _sub = SignalRService().onNewNotification.listen((n) {
      if (!kinds.contains('${n['relatedEntityType'] ?? ''}')) return;
      _wait?.cancel();
      _wait = Timer(const Duration(milliseconds: 400), reload);
    });
  }

  /// Ca, nghỉ, đổi ca, tăng ca.
  static const shifts = {'Leave', 'ShiftSwap', 'ScheduleRegistration', 'WorkSchedule', 'Shift', 'Overtime'};

  /// Ứng lương, thưởng phạt, phụ cấp, khiếu nại, thu chi, phiếu lương.
  static const money = {'AdvanceRequest', 'PenaltyTicket', 'Allowance', 'Benefit', 'HrFinanceDispute', 'CashTransaction', 'Payslip'};

  late final StreamSubscription<Map<String, dynamic>> _sub;
  Timer? _wait;

  void cancel() {
    _wait?.cancel();
    _sub.cancel();
  }
}
