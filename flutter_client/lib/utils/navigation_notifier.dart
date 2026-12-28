import 'package:flutter/foundation.dart';

import 'settings_hub_pending.dart';

/// Global navigation notifier - allows navigating from any screen.
class NavigationNotifier {
  /// True khi [MainLayout] đã mount và lắng nghe [navigateTo].
  static final ValueNotifier<bool> mainLayoutReady = ValueNotifier<bool>(false);

  /// Mobile: màn mở từ drawer (không phải tab bottom) — AppBar [MainLayout] đã có tiêu đề.
  static final ValueNotifier<bool> mobileDrawerModuleActive =
      ValueNotifier<bool>(false);

  /// Nhãn màn hình hiện tại (sidebar tab) — hiển thị trên màn lỗi fatal.
  static final ValueNotifier<String?> currentScreenLabel =
      ValueNotifier<String?>(null);

  static final ValueNotifier<String?> currentModuleCode =
      ValueNotifier<String?>(null);

  static void reportScreen(String label, {String? moduleCode}) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return;
    currentScreenLabel.value = trimmed;
    currentModuleCode.value = moduleCode;
    if (moduleCode != null && moduleCode.isNotEmpty) {
      debugPrint('📍 Screen: $trimmed ($moduleCode)');
    } else {
      debugPrint('📍 Screen: $trimmed');
    }
  }

  static final ValueNotifier<int?> navigateTo = ValueNotifier<int?>(null);
  /// Điều hướng theo [NavItem.moduleCode] — tránh lệch index khi thêm màn mới.
  static final ValueNotifier<String?> navigateToModule =
      ValueNotifier<String?>(null);
  /// Tab ban đầu khi mở Duyệt lịch làm việc: 0=ca, 1=NV, 2=đổi ca
  static final ValueNotifier<int> scheduleApprovalTab = ValueNotifier<int>(0);
  /// Tab Duyệt chấm công: 0=chỉnh CC, 1=mobile
  static final ValueNotifier<int> attendanceApprovalTab = ValueNotifier<int>(0);
  /// Tab Cài đặt chấm công mobile: 0=cài đặt, 1=vị trí, 2=thiết bị
  static final ValueNotifier<int?> mobileAttendanceSettingsTab =
      ValueNotifier<int?>(null);
  /// Bộ lọc trạng thái khi mở Duyệt chấm công (-1=tất cả, 0=chờ duyệt)
  static final ValueNotifier<int> attendanceApprovalStatusFilter =
      ValueNotifier<int>(-1);
  /// Tab Nghỉ phép khi mở từ Tổng quan (-1=mặc định, 1=chờ duyệt cho QL)
  static final ValueNotifier<int> leaveInitialTab = ValueNotifier<int>(-1);
  /// Lọc ứng lương: -1=không đổi, 0=pending, 1=approved, 2=rejected, 3=cancelled
  static final ValueNotifier<int> advanceRequestsStatusFilter =
      ValueNotifier<int>(-1);
  /// Lọc phiếu phạt: null=không đổi, '0'=chờ, '1'=duyệt, ...
  static final ValueNotifier<String?> penaltyTicketsFilterStatus =
      ValueNotifier<String?>(null);
  /// Lọc công việc từ Tổng quan (-1=không đổi, index [WorkTaskStatus])
  static final ValueNotifier<int> taskFilterStatusIndex = ValueNotifier<int>(-1);
  static final ValueNotifier<bool> taskFilterOverdueOnly =
      ValueNotifier<bool>(false);
  /// Bản ghi (id) cần mở sau khi bấm thông báo — ghi bằng [setHighlight], lấy bằng [takeHighlight].
  static final ValueNotifier<String?> notificationHighlightId =
      ValueNotifier<String?>(null);

  /// Màn (mã chức năng) mà [notificationHighlightId] dành cho; null = không rõ, màn nào lấy cũng được.
  static String? _highlightModule;

  /// Ghi bản ghi cần mở cho đúng màn [module]. Ghi màn trước rồi mới tới mã: màn đang nghe thấy mã là lấy ngay.
  static void setHighlight(String? id, String? module) {
    _highlightModule = module;
    notificationHighlightId.value = (id ?? '').isEmpty ? null : id;
  }

  /// Lấy bản ghi cần mở nếu nó dành cho màn [module], lấy xong thì xóa. Trước đây mã không ghi dành cho màn nào: bấm tin
  /// giao việc xong mà vào «Công tác phí» là app mở tờ công tác theo mã của việc → «Không tìm thấy hồ sơ».
  static String? takeHighlight(String module) {
    final id = notificationHighlightId.value;
    if (id == null || id.isEmpty) return null;
    if (_highlightModule != null && _highlightModule != module) return null;
    _highlightModule = null;
    notificationHighlightId.value = null;
    return id;
  }

  /// Ngày trên lịch cần xem sau khi bấm tin về ca của chính mình («Lịch mới ngày 02/01»): màn Ca làm việc mở đúng tuần có
  /// ngày đó. Ghi bằng [setScheduleDate] TRƯỚC khi mở màn, màn [module] lấy bằng [takeScheduleDate].
  static final ValueNotifier<DateTime?> scheduleDate = ValueNotifier<DateTime?>(null);
  static String? _scheduleDateModule;

  static void setScheduleDate(DateTime? day, [String? module]) {
    scheduleDate.value = null; // ngày cũ chưa màn nào lấy mà trùng ngày mới: không đổi giá trị thì không ai được báo
    _scheduleDateModule = module;
    scheduleDate.value = day;
  }

  /// Lấy ngày cần xem nếu nó dành cho màn [module], lấy xong thì xóa (lần sau tự vào lịch là tuần này).
  static DateTime? takeScheduleDate(String module) {
    final day = scheduleDate.value;
    if (day == null || _scheduleDateModule != module) return null;
    _scheduleDateModule = null;
    scheduleDate.value = null;
    return day;
  }

  /// Mở chi tiết hồ sơ công tác từ FCM / danh sách thông báo
  static void goToBusinessTripCase(String? caseId) {
    if (caseId != null && caseId.isNotEmpty) {
      setHighlight(caseId, 'BusinessTripExpense');
    }
    goToModule('BusinessTripExpense');
  }
  /// Mở chi tiết công việc và cuộn tới bình luận/báo cáo tiến độ
  static final ValueNotifier<bool> taskOpenComments = ValueNotifier<bool>(false);

  // ⚠ Số thứ tự menu CHỈ ĐÚNG cho 0–11. Từ 12 trở đi đã lệch (chèn «Đi trễ / Về sớm», «Báo cáo đi đường»
  // vào giữa danh sách) — luôn dùng goToModule('<mã chức năng>') thay vì goTo(<hằng số>).
  static const int home = 0;
  static const int notifications = 1;
  static const int dashboard = 2;
  static const int employees = 3;
  static const int deviceUsers = 4;
  static const int departments = 5;
  static const int leaves = 6;
  static const int salarySettings = 7;
  static const int attendance = 8;
  static const int workSchedule = 9;
  static const int attendanceSummary = 10;
  static const int attendanceByShift = 11;
  static const int attendanceApproval = 12;
  static const int scheduleApproval = 13;
  static const int payslip = 14;
  static const int payroll = 15;
  static const int mobileDeviceRegistration = 16;
  static const int mobileAttendance = 17;
  static const int meals = 18;
  static const int bonusPenalty = 19;
  static const int advanceRequests = 20;
  static const int cashTransaction = 21;
  static const int assetManagement = 22;
  static const int taskManagement = 23;
  static const int communication = 24;
  static const int kpi = 25;
  static const int production = 26;
  static const int feedback = 27;
  static const int fieldCheckIn = 28;
  // Báo cáo (khớp thứ tự _navItems trong main_layout.dart)
  static const int penaltyReport = 29;
  static const int cashReport = 30;
  static const int advanceReport = 31;
  static const int leaveReport = 32;
  static const int assetReport = 33;
  static const int agentLicenseKeys = 35;
  static const int settingsHub = 36;
  static const int settings = 37;
  static const int systemAdmin = 38;
  static const int penaltyTickets = 39;
  static const int notificationSettings = 40;
  static const int shiftSwap = 46;

  static final ValueNotifier<bool> goBackNotifier = ValueNotifier<bool>(false);

  /// Chuyển tab trong [PosMobileHubScreen] (0=Tổng quan … 4=Nhiều hơn).
  static final ValueNotifier<int?> posHubTab = ValueNotifier<int?>(null);

  /// POS bán hàng: trả true nếu đã xử lý nút Back (vd. về sơ đồ bàn).
  static Future<bool> Function()? posHandleSystemBack;

  /// Sau điều hướng tới Dashboard, mở [OvertimeScreen] (thông báo tăng ca).
  static final ValueNotifier<bool> pendingOpenOvertime =
      ValueNotifier<bool>(false);

  /// Intent mở form tạo từ Trợ lý AI (leave / advance / feedback / overtime / …).
  static final ValueNotifier<String?> pendingAiOpenCreate =
      ValueNotifier<String?>(null);

  /// Trả true nếu đúng intent đang chờ và đồng thời xóa cờ.
  static bool takePendingAiOpenCreate(String intent) {
    if (pendingAiOpenCreate.value != intent) return false;
    pendingAiOpenCreate.value = null;
    return true;
  }

  /// Mở màn Bán hàng và chọn sẵn khách này (vd. Check-in gym → «Bán / gia hạn gói»).
  static final ValueNotifier<String?> pendingSellCustomerId =
      ValueNotifier<String?>(null);

  /// Mở màn Đơn online QR sau khi vào POS (từ thông báo).
  static final ValueNotifier<bool> pendingOpenQrOnlineOrders =
      ValueNotifier<bool>(false);

  /// Mở đơn online cụ thể trên màn bán hàng (thanh toán / in).
  static final ValueNotifier<String?> pendingOpenQrOnlineDraftId =
      ValueNotifier<String?>(null);

  /// Bấm thông báo «món đã xong» / «Gửi thu ngân» / khách QR gọi: mở đúng đơn bàn (id đơn tạm) ở màn bán.
  static final ValueNotifier<String?> pendingOpenTableOrderId =
      ValueNotifier<String?>(null);

  /// Kèm [pendingOpenQrOnlineDraftId]: vào thẳng bước thanh toán.
  static final ValueNotifier<bool> pendingOpenQrOnlinePay =
      ValueNotifier<bool>(false);

  /// Báo giá cần mở chi tiết + sheet chăm sóc (bấm thông báo nhắc hẹn) — [MainLayout] đọc khi nhận 'PosQuoteDetail'.
  static String? pendingOpenPosQuoteId;

  static void goToPosQuoteCare(String quoteId) {
    pendingOpenPosQuoteId = quoteId;
    goToModule('PosQuoteDetail');
  }

  /// Đơn bán cần mở tờ hóa đơn (bấm thông báo đơn bán / cảnh báo chủ) — [MainLayout] đọc khi nhận 'PosSaleOrderDetail'.
  static String? pendingOpenPosSaleOrderId;

  static void goToPosSaleOrder(String orderId) {
    pendingOpenPosSaleOrderId = orderId;
    goToModule('PosSaleOrderDetail');
  }

  static void goTo(int screenIndex) {
    navigateTo.value = screenIndex;
    debugPrint('📍 Navigation requested to screen index: $screenIndex');
  }

  /// App SBOX Nhân Viên: khung nhân viên tự về tab Trang chủ (hub chỉ là tab Order).
  static VoidCallback? staffLeavePosHub;

  /// Thoát shell POS (5-tab) → trang chủ HRM khi đang trong MainLayout;
  /// app Staff → tab Trang chủ của khung nhân viên; app POS độc lập → tab Tổng quan hub.
  static void leavePosHubToAppHome() {
    if (mainLayoutReady.value) {
      goTo(home);
      return;
    }
    final staff = staffLeavePosHub;
    if (staff != null) {
      staff();
      return;
    }
    posHubTab.value = 0;
  }

  static void goToModule(String moduleCode) {
    navigateToModule.value = moduleCode;
    debugPrint('📍 Navigation requested to module: $moduleCode');
  }

  static void goBack() {
    goBackNotifier.value = !goBackNotifier.value;
    debugPrint('📍 Navigation back requested');
  }

  static void goToAttendance() => goTo(attendance);
  static void goToAdvanceRequests() => goToAdvanceRequestsNav();
  static void goToAttendanceCorrections({String? highlightId}) {
    goToAttendanceApproval(
      statusFilter: 0,
      tab: 0,
      highlightId: highlightId,
    );
  }

  /// Mở màn Duyệt chấm công (tab chỉnh CC hoặc Mobile, lọc trạng thái, highlight).
  static void goToAttendanceApproval({
    int statusFilter = -1,
    int tab = 0,
    String? highlightId,
  }) {
    attendanceApprovalTab.value = tab.clamp(0, 1);
    attendanceApprovalStatusFilter.value = statusFilter;
    setHighlight(highlightId, 'AttendanceApproval');
    goToModule('AttendanceApproval');
  }

  static void goToScheduleApproval({int tab = 0, String? highlightId}) {
    scheduleApprovalTab.value = tab.clamp(0, 3);
    if (highlightId != null && highlightId.isNotEmpty) {
      setHighlight(highlightId, 'ScheduleApproval');
    }
    goToModule('ScheduleApproval');
  }

  static void goToLeaves({String? highlightId, bool pendingOnly = false}) {
    leaveInitialTab.value = pendingOnly ? 1 : -1;
    setHighlight(highlightId, 'Leave');
    goToModule('Leave');
  }

  static void goToLeaveCreate() {
    pendingAiOpenCreate.value = 'leave';
    goToLeaves();
  }

  static void goToAdvanceRequestsNav({
    String? highlightId,
    bool pendingOnly = false,
  }) {
    advanceRequestsStatusFilter.value = pendingOnly ? 0 : -1;
    setHighlight(highlightId, 'AdvanceRequests');
    goToModule('AdvanceRequests');
  }

  static void goToAdvanceCreate() {
    pendingAiOpenCreate.value = 'advance';
    goToAdvanceRequestsNav();
  }

  static void goToFeedbackCreate() {
    pendingAiOpenCreate.value = 'feedback';
    goToModule('Feedback');
  }

  static void goToShiftSwapCreate() {
    pendingAiOpenCreate.value = 'shift_swap';
    goToShiftSwap();
  }

  static void goToOvertime({bool openCreate = false}) {
    if (openCreate) pendingAiOpenCreate.value = 'overtime';
    pendingOpenOvertime.value = true;
    goToModule('Dashboard');
  }

  static void goToBusinessTripCreate() {
    pendingAiOpenCreate.value = 'business_trip';
    goToModule('BusinessTripExpense');
  }

  static void goToMealRegister() {
    pendingAiOpenCreate.value = 'meal';
    goToModule('Meal');
  }

  static void goToAttendanceCorrectionCreate() {
    pendingAiOpenCreate.value = 'attendance_correction';
    goToAttendanceCorrections();
  }

  static void goToPenaltyTicketsNav({
    String? highlightId,
    String? filterStatus,
  }) {
    penaltyTicketsFilterStatus.value = filterStatus;
    setHighlight(highlightId, 'PenaltyTickets');
    goToModule('PenaltyTickets');
  }

  static void goToEmployeesHighlight(String? highlightId) {
    setHighlight(highlightId, 'Employee');
    goToModule('Employee');
  }

  static void goToTaskManagementNav({
    int? statusIndex,
    bool overdueOnly = false,
    String? highlightId,
  }) {
    taskFilterStatusIndex.value = statusIndex ?? -1;
    taskFilterOverdueOnly.value = overdueOnly;
    if (highlightId != null && highlightId.isNotEmpty) {
      setHighlight(highlightId, 'Task');
    }
    goToModule('Task');
  }

  static void goToOvertimeFromDashboard() {
    pendingOpenOvertime.value = true;
    goToModule('Dashboard');
  }

  static void goToMobileDeviceRegistration() =>
      goToModule('MobileDeviceRegistration');
  static void goToMobileAttendance() => goToModule('MobileAttendance');
  static void goToWorkSchedule() => goTo(workSchedule);
  static void goToNotifications() => goTo(notifications);
  static void goToEmployees() => goToModule('Employee');
  static void goToDepartments() => goTo(departments);
  static void goToTaskManagement() => goToModule('Task');
  static void goToAssetManagement() => goToModule('Asset');
  static void goToCashTransaction({String? highlightId}) {
    setHighlight(highlightId, 'CashTransaction');
    goToModule('CashTransaction');
  }
  static void goToCommunication() => goToModule('Communication');
  static void goToPayroll() => goToModule('Payroll');
  static void goToPayslip() => goToModule('Payslip');
  static void goToShiftSwap() => goToModule('ShiftSwap');

  /// Ưu tiên phiếu lương cá nhân khi có quyền Payslip.
  static void goToPayModule({required bool preferPayslip}) {
    if (preferPayslip) {
      goToPayslip();
    } else {
      goToPayroll();
    }
  }
  /// Thiết lập lương nằm ở nhóm Nhân sự (không còn trong Thiết lập).
  static void goToSalarySettings() => goToModule('SalarySettings');

  static void goToNotificationSettings() {
    SettingsHubPending.openCode('notifications');
    goToModule('SettingsHub');
  }
  static void goToBonusPenalty() => goToModule('BonusPenalty');
  static void goToAttendanceSummary() => goTo(attendanceSummary);
  static void goToAttendanceByShift() => goTo(attendanceByShift);
  static void goToKpi() => goToModule('KPI');
  static void goToDeviceSettings() {
    SettingsHubPending.openCode('device');
    goToModule('SettingsHub');
  }

  /// Reset intent điều hướng khi đổi phiên — tránh POS/HRM lẫn state cũ.
  static void resetForNewSession() {
    navigateTo.value = null;
    navigateToModule.value = null;
    posHubTab.value = null;
    pendingOpenOvertime.value = false;
    pendingOpenQrOnlineOrders.value = false;
    pendingOpenQrOnlineDraftId.value = null;
    pendingOpenQrOnlinePay.value = false;
    pendingAiOpenCreate.value = null;
    setHighlight(null, null);
    setScheduleDate(null);
    mobileDrawerModuleActive.value = false;
    currentScreenLabel.value = null;
    currentModuleCode.value = null;
    scheduleApprovalTab.value = 0;
    attendanceApprovalTab.value = 0;
    mobileAttendanceSettingsTab.value = null;
    attendanceApprovalStatusFilter.value = -1;
    leaveInitialTab.value = -1;
    advanceRequestsStatusFilter.value = -1;
    penaltyTicketsFilterStatus.value = null;
    taskFilterStatusIndex.value = -1;
    taskFilterOverdueOnly.value = false;
    taskOpenComments.value = false;
    posHandleSystemBack = null;
    SettingsHubPending.subIndex.value = null;
  }
}
