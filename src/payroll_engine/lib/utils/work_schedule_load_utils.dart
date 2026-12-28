import '../payroll_api.dart';
import 'paged_loading.dart';
import 'paid_leave_schedule_utils.dart';

/// Tải đủ lịch làm việc trong kỳ (lặp trang) — một trang 1.000 dòng không đủ cho
/// cửa hàng đông nhân viên xếp cả tháng.
Future<List<Map<String, dynamic>>> loadAllWorkSchedules(
  PayrollApi api, {
  required DateTime fromDate,
  required DateTime toDate,
  bool mine = false,
  int pageSize = 1000,
}) async {
  if (mine) {
    // Lịch của chính mình: một người, một kỳ — một trang là đủ.
    return extractWorkScheduleItems(await api.getMyWorkSchedules(
        fromDate: fromDate, toDate: toDate, pageSize: pageSize));
  }
  return extractWorkScheduleItems(await loadAllPages(
      (page, size) => api.getWorkSchedules(
          page: page, pageSize: size, fromDate: fromDate, toDate: toDate),
      pageSize: pageSize));
}

/// Như [loadAllWorkSchedules] nhưng trả về dạng response API (`isSuccess` / `data`) —
/// thay thẳng cho `getWorkSchedules(...)` ở chỗ đang đọc bằng [extractWorkScheduleItems].
Future<Map<String, dynamic>> loadAllWorkSchedulesResponse(
  PayrollApi api, {
  required DateTime fromDate,
  required DateTime toDate,
  bool mine = false,
}) async =>
    {
      'isSuccess': true,
      'data': await loadAllWorkSchedules(api,
          fromDate: fromDate, toDate: toDate, mine: mine),
    };
