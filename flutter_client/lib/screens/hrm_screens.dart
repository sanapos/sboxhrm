import 'package:flutter/widgets.dart';

import 'advance_report_screen.dart';
import 'analytics_reports_hrm_screen.dart';
import 'asset_management_screen.dart';
import 'asset_report_screen.dart';
import 'attendance_approval_v2/aa_hub_screen.dart';
import 'attendance_by_shift_screen.dart';
import 'attendance_report_screen.dart';
import 'attendance_screen.dart';
import 'attendance_summary_screen.dart';
import 'business_trip_expense_screen.dart';
import 'business_trip_report_screen.dart';
import 'department_screen.dart';
import 'device_users_screen.dart';
import 'employees_screen.dart';
import 'feedback_screen.dart';
import 'hr_finance/hr_finance_hub_screen.dart';
import 'kpi_screen.dart';
import 'late_early_report_screen.dart';
import 'leave_report_screen.dart';
import 'leave_screen.dart';
import 'meal_tracking_screen.dart';
import 'mobile_attendance_screen.dart';
import 'mobile_devices_v2/md_hub_screen.dart';
import 'payroll_screen.dart';
import 'payslip_screen.dart';
import 'penalty_report_screen.dart';
import 'production_output_screen.dart';
import 'salary_settings_screen.dart';
import 'schedule_approval_screen.dart';
import 'shift_hub/shift_hub_screen.dart';
import 'shift_swap_screen.dart';
import 'overtime_screen.dart';
import 'overview/overview_router_screen.dart';
import 'staff_map/staff_map_screen.dart';
import 'travel_hours_report_screen.dart';
import 'work/work_hub_screen.dart';

export 'overview/business_overview_hrm_sheets.dart' show showHrmOverviewPeopleSheet, showHrmLatePenaltySheet;
export 'settings_hub_pages_hrm.dart' show hrmSettingsHubPage;

/// Màn hình của các mục điều hướng HRM (khoá trùng `hrmNavItems`).
///
/// Tệp này luôn được nạp `deferred`: trên web nó thành tệp JS riêng, nên màn đăng nhập và quầy bán hàng không
/// phải tải mã chấm công / lương / nhân sự. Đừng `import` thẳng tệp này từ phần khung chung.
Widget hrmScreenFor(String key) => switch (key) {
      'Employee' => const EmployeesScreen(),
      'DeviceUser' => const DeviceUsersScreen(),
      'Department' => const DepartmentScreen(),
      'Leave' => const LeaveScreen(),
      'Overtime' => const OvertimeScreen(),
      'SalarySettings' => const SalarySettingsScreen(),
      'Attendance' => const AttendanceScreen(),
      'WorkSchedule' => const ShiftHubScreen(),
      'AttendanceSummary' => const AttendanceSummaryScreen(),
      'AttendanceByShift' => const AttendanceByShiftScreen(),
      'LateEarlyReport' => const LateEarlyReportScreen(),
      'TravelHoursReport' => const TravelHoursReportScreen(),
      'AttendanceApproval' => const AttendanceApprovalHubScreen(),
      'ScheduleApproval' => const ShiftHubEntry(tab: 'inbox', module: 'ScheduleApproval', fallback: ScheduleApprovalScreen()),
      'Payslip' => const PayslipScreen(),
      'Payroll' => const PayrollScreen(),
      'MobileDeviceRegistration' => const MobileDevicesHubScreen(),
      'MobileAttendance' => const MobileAttendanceScreen(),
      'Meal' => const MealTrackingScreen(),
      'BonusPenalty' => const HrFinanceHubScreen(initialTab: HrFinTab.rewards),
      'AdvanceRequests' => const HrFinanceHubScreen(initialTab: HrFinTab.advances),
      'BusinessTripExpense' => const BusinessTripExpenseScreen(),
      'Asset' => const AssetManagementScreen(),
      'Task' => const WorkHubScreen(),
      'KPI' => const KpiScreen(),
      'Production' => const ProductionOutputScreen(),
      'Feedback' => const FeedbackScreen(),
      'FieldCheckIn' => const StaffMapScreen(),
      'AttendanceReport' => const AttendanceReportScreen(),
      'PenaltyReport' => const PenaltyReportScreen(),
      'AdvanceReport' => const AdvanceReportScreen(),
      'BusinessTripReport' => const BusinessTripReportScreen(),
      'LeaveReport' => const LeaveReportScreen(),
      'AssetReport' => const AssetReportScreen(),
      'PenaltyTickets' => const HrFinanceHubScreen(initialTab: HrFinTab.rewards, initialRewardKind: 'penalty'),
      'ShiftSwap' => const ShiftHubEntry(tab: 'inbox', module: 'ShiftSwap', fallback: ShiftSwapScreen()),
      'HrAnalyticsReport' => const AnalyticsReportsScreen(),
      _ => const SizedBox.shrink(),
    };

Widget buildHrmOverview() => const OverviewRouterScreen();

Widget buildHrmOvertimePage() => const OvertimeScreen();

Widget buildHrmCashHub() => const HrFinanceHubScreen(initialTab: HrFinTab.cash);
