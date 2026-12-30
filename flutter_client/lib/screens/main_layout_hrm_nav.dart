import 'package:flutter/material.dart';
import '../l10n/app_tr.dart';
import '../utils/hrm_shell_hooks.dart';
import '../utils/settings_hub_hrm_hook.dart';
import 'main_layout.dart';
import 'overview/overview_entry.dart';
import 'system_admin_screen.dart' deferred as system_admin;
import '../widgets/deferred_screen.dart';
import '../widgets/hrm_page_chrome.dart';
import 'comm/comm_hub_screen.dart' deferred as comm_hub;
import 'hrm_screens.dart' deferred as hrm_screens;

/// Thư viện các màn HRM — bản web chỉ tải khi mở lần đầu (xem [DeferredLib]).
final DeferredLib hrmScreensLib = DeferredLib(hrm_screens.loadLibrary);

Widget _hrm(String key) =>
    DeferredScreen.lib(hrmScreensLib, builder: () => hrm_screens.hrmScreenFor(key));

/// Gắn mọi lối vào phần HRM nạp trễ mà khung chung gọi tới (Thiết lập, Tổng quan, tăng ca, sổ nhân sự — tài chính).
///
/// Phải nằm trong chính tệp khai `deferred as hrm_screens`: bản web nhớ «đã nạp» riêng cho từng nơi khai, nên tệp khác
/// khai lại cùng thư viện rồi chờ [hrmScreensLib] sẽ hỏng với «Deferred library hrm_screens was not loaded».
void attachHrmScreens() {
  settingsHubHrmPage = (index) => hrmSettingsHubIndexes.contains(index)
      ? DeferredScreen.lib(
          hrmScreensLib,
          key: ValueKey('hrm-settings-$index'),
          builder: () => hrm_screens.hrmSettingsHubPage(index) ?? const SizedBox(),
        )
      : null;
  hrmOverviewScreen =
      () => DeferredScreen.lib(hrmScreensLib, builder: () => hrm_screens.buildHrmOverview());
  hrmOvertimePage = () => DeferredScreen.lib(
        hrmScreensLib,
        key: const ValueKey('hrm-overtime'),
        builder: () => hrm_screens.buildHrmOvertimePage(),
      );
  hrmCashHubScreen = () => DeferredScreen.lib(
        hrmScreensLib,
        key: const ValueKey('hrm-cash-hub'),
        builder: () => hrm_screens.buildHrmCashHub(),
      );
  hrmOverviewPeopleSheet = (context, {required title, subtitle, required rows, onTapRow}) async {
    if (!await _loadHrmFor(context) || !context.mounted) return;
    hrm_screens.showHrmOverviewPeopleSheet(context, title: title, subtitle: subtitle, rows: rows, onTapRow: onTapRow);
  };
  hrmLatePenaltySheet = (context, {required lateRows, required canApprove, required api, onOpenPenalties}) async {
    if (!await _loadHrmFor(context) || !context.mounted) return;
    await hrm_screens.showHrmLatePenaltySheet(
      context,
      lateRows: lateRows,
      canApprove: canApprove,
      api: api,
      onOpenPenalties: onOpenPenalties,
    );
  };
}

/// Bảng chi tiết trên Tổng quan nằm trong phần HRM nạp trễ: tải xong mới mở; mất mạng thì báo thay vì im lặng.
Future<bool> _loadHrmFor(BuildContext context) async {
  try {
    await hrmScreensLib.ensure();
    return true;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(tr('Không tải được màn hình (mạng chập chờn).'))));
    }
    return false;
  }
}

/// Các mục điều hướng chỉ có ở SBOX HRM (chấm công, nghỉ phép, lương, nhân sự, tài sản, công việc…).
/// `lib/main.dart` gắn vào `hrmNavItemFor`; bản SBOX Bán Hàng không gắn nên 34 mục này — và toàn bộ màn
/// hình chúng dựng — không được biên dịch vào gói (Apple 2.5.19).
final Map<String, NavItem> hrmNavItems = {
  'SystemAdmin': NavItem(
    icon: Icons.admin_panel_settings_outlined,
    activeIcon: Icons.admin_panel_settings,
    label: 'Quản trị hệ thống',
    subtitle: 'Server',
    screen: DeferredScreen(
      load: system_admin.loadLibrary,
      builder: () => system_admin.SystemAdminScreen(),
    ),
    group: 'Cài đặt',
    showInSidebar: true,
    themeColor: HrmPageChrome.primaryNavy,
    adminOnly: true,
    moduleCode: 'SystemAdmin',
  ),
  'Employee': NavItem(
        icon: Icons.people_outline,
        activeIcon: Icons.people,
        label: 'Hồ sơ nhân sự',
        subtitle: 'Hồ sơ NV',
        screen: _hrm('Employee'),
        group: 'Hồ sơ nhân sự',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Employee',
      ),
  'DeviceUser': NavItem(
        icon: Icons.badge_outlined,
        activeIcon: Icons.badge,
        label: 'Nhân sự chấm công',
        subtitle: 'User máy CC',
        screen: _hrm('DeviceUser'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'DeviceUser',
      ),
  'Department': NavItem(
        icon: Icons.business_outlined,
        activeIcon: Icons.business,
        label: 'Phòng ban',
        subtitle: 'Phòng ban',
        screen: _hrm('Department'),
        group: 'Hồ sơ nhân sự',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Department',
      ),
  'Leave': NavItem(
        icon: Icons.event_busy_outlined,
        activeIcon: Icons.event_busy,
        label: 'Nghỉ phép',
        subtitle: 'Đơn nghỉ',
        // Màn riêng (số ngày phép còn lại, đơn nghỉ) — không gộp vào Ca làm việc để hai mục khác nhau.
        screen: _hrm('Leave'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Leave',
      ),
  'Overtime': NavItem(
        icon: Icons.more_time_outlined,
        activeIcon: Icons.more_time,
        label: 'Tăng ca',
        subtitle: 'Đơn tăng ca',
        // Duyệt / tạo đơn tăng ca — trước chỉ mở được từ một ô trên Tổng quan khi có đơn chờ.
        screen: _hrm('Overtime'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Overtime',
      ),
  'SalarySettings': NavItem(
        icon: Icons.price_change_outlined,
        activeIcon: Icons.price_change,
        label: 'Thiết lập lương',
        subtitle: 'Cấu hình lương',
        screen: _hrm('SalarySettings'),
        group: 'Hồ sơ nhân sự',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'SalarySettings',
      ),
  'Attendance': NavItem(
        icon: Icons.access_time_outlined,
        activeIcon: Icons.access_time_filled,
        label: 'Chấm công thô',
        subtitle: 'Log máy CC',
        screen: _hrm('Attendance'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Attendance',
      ),
  'WorkSchedule': NavItem(
        icon: Icons.calendar_month_outlined,
        activeIcon: Icons.calendar_month,
        label: 'Ca làm việc',
        subtitle: 'Lịch, đăng ký, nghỉ, đổi ca',
        screen: _hrm('WorkSchedule'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'WorkSchedule',
      ),
  'AttendanceSummary': NavItem(
        icon: Icons.summarize_outlined,
        activeIcon: Icons.summarize,
        label: 'Tổng hợp chấm công',
        subtitle: 'Tổng hợp công',
        screen: _hrm('AttendanceSummary'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AttendanceSummary',
      ),
  'AttendanceByShift': NavItem(
        icon: Icons.schedule_outlined,
        activeIcon: Icons.schedule,
        label: 'Tổng hợp chấm công theo ca',
        homeLabel: 'Chấm công theo ca',
        subtitle: 'Công theo ca',
        screen: _hrm('AttendanceByShift'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AttendanceByShift',
      ),
  'LateEarlyReport': NavItem(
        icon: Icons.timer_off_outlined,
        activeIcon: Icons.timer_off,
        label: 'Đi trễ / Về sớm',
        subtitle: 'Trễ / sớm',
        screen: _hrm('LateEarlyReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'LateEarlyReport',
      ),
  'TravelHoursReport': NavItem(
        icon: Icons.directions_car_outlined,
        activeIcon: Icons.directions_car,
        label: 'Báo cáo đi đường',
        subtitle: 'Giờ đi đường',
        screen: _hrm('TravelHoursReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'TravelHoursReport',
      ),
  'AttendanceApproval': NavItem(
        icon: Icons.fact_check_outlined,
        activeIcon: Icons.fact_check,
        label: 'Duyệt chấm công',
        subtitle: 'Duyệt CC',
        screen: _hrm('AttendanceApproval'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AttendanceApproval',
      ),
  'ScheduleApproval': NavItem(
        icon: Icons.assignment_turned_in_outlined,
        activeIcon: Icons.assignment_turned_in,
        label: 'Duyệt lịch làm việc',
        subtitle: 'Duyệt lịch',
        screen: _hrm('ScheduleApproval'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'ScheduleApproval',
      ),
  'Payslip': NavItem(
        icon: Icons.receipt_long_outlined,
        activeIcon: Icons.receipt_long,
        label: 'Phiếu lương',
        subtitle: 'Phiếu lương',
        screen: _hrm('Payslip'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Payslip',
      ),
  'Payroll': NavItem(
        icon: Icons.payments_outlined,
        activeIcon: Icons.payments,
        label: 'Tổng hợp lương',
        subtitle: 'Bảng lương',
        screen: _hrm('Payroll'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Payroll',
      ),
  'MobileDeviceRegistration': NavItem(
        icon: Icons.app_registration_outlined,
        activeIcon: Icons.app_registration,
        label: 'Đăng ký chấm công Mobile',
        homeLabel: 'Đăng ký chấm công',
        subtitle: 'Đăng ký TB',
        screen: _hrm('MobileDeviceRegistration'),
        group: 'Chấm công',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'MobileDeviceRegistration',
      ),
  'MobileAttendance': NavItem(
        icon: Icons.phone_android_outlined,
        activeIcon: Icons.phone_android,
        label: 'Chấm công Mobile',
        subtitle: 'Chấm trên ĐT',
        screen: _hrm('MobileAttendance'),
        group: 'Chấm công',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'MobileAttendance',
      ),
  'Meal': NavItem(
        icon: Icons.restaurant_outlined,
        activeIcon: Icons.restaurant,
        label: 'Chấm cơm',
        subtitle: 'Suất ăn',
        screen: _hrm('Meal'),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Meal',
      ),
  'BonusPenalty': NavItem(
        icon: Icons.card_giftcard_outlined,
        activeIcon: Icons.card_giftcard,
        label: 'Thưởng phạt',
        subtitle: 'Thưởng, phạt thủ công',
        screen: _hrm('BonusPenalty'),
        group: 'Tài chính',
        showInSidebar: true,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'BonusPenalty',
      ),
  'AdvanceRequests': NavItem(
        icon: Icons.money_outlined,
        activeIcon: Icons.money,
        label: 'Ứng lương',
        subtitle: 'Ứng lương',
        screen: _hrm('AdvanceRequests'),
        group: 'Tài chính',
        showInSidebar: true,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AdvanceRequests',
      ),
  'BusinessTripExpense': NavItem(
        icon: Icons.flight_takeoff_outlined,
        activeIcon: Icons.flight_takeoff,
        label: 'Công tác phí',
        subtitle: 'Công tác phí',
        screen: _hrm('BusinessTripExpense'),
        group: 'Tài chính',
        showInSidebar: true,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'BusinessTripExpense',
      ),
  'Asset': NavItem(
        icon: Icons.inventory_2_outlined,
        activeIcon: Icons.inventory_2,
        label: 'Tài sản',
        subtitle: 'Tài sản',
        screen: _hrm('Asset'),
        group: 'Quản lý Vận hành',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Asset',
      ),
  'Task': NavItem(
        icon: Icons.task_alt_outlined,
        activeIcon: Icons.task_alt,
        label: 'Công việc',
        subtitle: 'Công việc',
        screen: _hrm('Task'),
        group: 'Quản lý Vận hành',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Task',
      ),
  'Communication': NavItem(
        icon: Icons.campaign_outlined,
        activeIcon: Icons.campaign,
        label: 'Truyền thông',
        subtitle: 'Thông báo',
        screen: DeferredScreen(
          load: comm_hub.loadLibrary,
          builder: () => comm_hub.CommHubScreen(),
        ),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Communication',
      ),
  'KPI': NavItem(
        icon: Icons.trending_up_outlined,
        activeIcon: Icons.trending_up,
        label: 'KPI',
        subtitle: 'KPI',
        screen: _hrm('KPI'),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'KPI',
      ),
  'Production': NavItem(
        icon: Icons.precision_manufacturing_outlined,
        activeIcon: Icons.precision_manufacturing,
        label: 'Sản lượng',
        subtitle: 'Sản lượng',
        screen: _hrm('Production'),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Production',
      ),
  'Feedback': NavItem(
        icon: Icons.feedback_outlined,
        activeIcon: Icons.feedback,
        label: 'Phản ánh / Ý kiến',
        subtitle: 'Góp ý',
        screen: _hrm('Feedback'),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'Feedback',
      ),
  'FieldCheckIn': NavItem(
        icon: Icons.map_outlined,
        activeIcon: Icons.map,
        label: 'Bản đồ nhân sự',
        subtitle: 'Vị trí & lộ trình NV',
        screen: _hrm('FieldCheckIn'),
        group: 'Quản lý Vận hành',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'FieldCheckIn',
      ),
  'AttendanceReport': NavItem(
        icon: Icons.fact_check_outlined,
        activeIcon: Icons.fact_check,
        label: 'Báo cáo chấm công',
        subtitle: 'Vắng / trễ',
        screen: _hrm('AttendanceReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AttendanceReport',
      ),
  'PenaltyReport': NavItem(
        icon: Icons.receipt_long_outlined,
        activeIcon: Icons.receipt_long,
        label: 'Báo cáo phạt',
        subtitle: 'Phiếu phạt',
        screen: _hrm('PenaltyReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'PenaltyReport',
      ),
  'AdvanceReport': NavItem(
        icon: Icons.money_outlined,
        activeIcon: Icons.money,
        label: 'Báo cáo ứng lương',
        subtitle: 'Ứng lương',
        screen: _hrm('AdvanceReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AdvanceReport',
      ),
  'BusinessTripReport': NavItem(
        icon: Icons.flight_takeoff_outlined,
        activeIcon: Icons.flight_takeoff,
        label: 'Báo cáo công tác phí',
        subtitle: 'Công tác',
        screen: _hrm('BusinessTripReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'BusinessTripReport',
      ),
  'LeaveReport': NavItem(
        icon: Icons.event_busy_outlined,
        activeIcon: Icons.event_busy,
        label: 'Báo cáo nghỉ phép',
        subtitle: 'Nghỉ phép',
        screen: _hrm('LeaveReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'LeaveReport',
      ),
  'AssetReport': NavItem(
        icon: Icons.inventory_2_outlined,
        activeIcon: Icons.inventory_2,
        label: 'Báo cáo tài sản',
        subtitle: 'Tài sản',
        screen: _hrm('AssetReport'),
        group: 'Báo cáo kinh doanh',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'AssetReport',
      ),
  'PenaltyTickets': NavItem(
        icon: Icons.receipt_long_outlined,
        activeIcon: Icons.receipt_long,
        label: 'Phiếu phạt',
        subtitle: 'Phạt tự động',
        screen: _hrm('PenaltyTickets'),
        group: 'Tài chính',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'PenaltyTickets',
      ),
  'ShiftSwap': NavItem(
        icon: Icons.swap_horiz_outlined,
        activeIcon: Icons.swap_horiz,
        label: 'Đổi ca làm việc',
        subtitle: 'Đổi ca',
        screen: _hrm('ShiftSwap'),
        group: 'Chấm công',
        showInSidebar: false,
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'ShiftSwap',
      ),
  'HrAnalyticsReport': NavItem(
        icon: Icons.insert_chart_outlined,
        activeIcon: Icons.insert_chart,
        label: 'Báo cáo phân tích',
        subtitle: 'Chuyên cần, phép, KPI, điều hành',
        screen: _hrm('HrAnalyticsReport'),
        group: 'Báo cáo nhân sự',
        themeColor: HrmPageChrome.primaryNavy,
        moduleCode: 'HrAnalyticsReport',
      ),
};

