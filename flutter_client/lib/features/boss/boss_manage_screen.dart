import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../screens/account_management_screen.dart';
import '../../screens/advance_requests_screen.dart';
import '../../screens/attendance_approval_v2/aa_hub_screen.dart';
import '../../screens/attendance_by_shift_screen.dart';
import '../../screens/attendance_summary_screen.dart';
import '../../screens/cash_report_screen.dart';
import '../../screens/cash_transaction_screen.dart';
import '../../screens/department_screen.dart';
import '../../screens/device_users_screen.dart';
import '../../screens/employees_screen.dart';
import '../../screens/feedback_screen.dart';
import '../../screens/late_early_report_screen.dart';
import '../../screens/hr_finance/hr_finance_hub_screen.dart';
import '../../screens/leave_screen.dart';
import '../../screens/payroll_screen.dart';
import '../../screens/payslip_screen.dart';
import '../../screens/penalty_tickets_screen.dart';
import '../../screens/salary_settings_screen.dart';
import '../../screens/pos/pos_customer_debt_report_screen.dart';
import '../../screens/pos/pos_customers_screen.dart';
import '../../screens/pos/pos_price_lists_screen.dart';
import '../../screens/pos/pos_qr_online_orders_screen.dart';
import '../../screens/pos/pos_split_report_screens.dart';
import '../../screens/pos_products_screen.dart';
import '../../screens/pos_sale_order_list_screen.dart';
import '../../screens/pos_sale_return_list_screen.dart';
import '../../screens/pos_supplier_list_screen.dart';
import '../../screens/role_permissions_screen.dart';
import '../../screens/settings_hub_screen.dart';
import '../../screens/shift_hub/shift_hub_screen.dart';
import '../../screens/staff/staff_nav.dart';
import '../../screens/warehouse/wh_mobile_nav.dart';
import '../../screens/work/work_hub_screen.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/permission_navigation.dart';
import '../../utils/store_role_helper.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';
import '../../widgets/warehouse/wh_doc_type.dart';
import 'boss_cashier_shifts_screen.dart';
import 'boss_quick_products_screen.dart';
import 'boss_staff_today_screen.dart';
import 'boss_vouchers_screen.dart';
import 'boss_icon_badge.dart';

/// Một ô chức năng của tab «Quản lý». [moduleCode] quyết định ẩn / hiện theo gói dịch vụ và quyền.
class _BossTool {
  const _BossTool(this.moduleCode, this.title, this.icon, this.onOpen);

  final String moduleCode;
  final String title;
  final IconData icon;
  final void Function(BuildContext context) onOpen;
}

void _pushPos(BuildContext context, Widget child) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: child)));

final _sections = <(String, List<_BossTool>)>[
  (
    'Bán hàng & khách hàng',
    [
      _BossTool('PosSaleOrders', 'Đơn hàng', Icons.receipt_long_rounded,
          (c) => _pushPos(c, const PosSaleOrderListScreen())),
      _BossTool('PosSaleReturns', 'Trả hàng bán', Icons.assignment_return_rounded,
          (c) => _pushPos(c, const PosSaleReturnListScreen())),
      _BossTool('PosCustomers', 'Khách hàng', Icons.people_rounded,
          (c) => _pushPos(c, const PosCustomersScreen())),
      _BossTool('PosQrOrder', 'Đơn online', Icons.shopping_bag_rounded,
          (c) => _pushPos(c, const PosQrOnlineOrdersScreen())),
    ],
  ),
  (
    'Tiền & công nợ',
    [
      _BossTool('CashTransaction', 'Phiếu thu chi', Icons.receipt_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const _BossVouchersPage()))),
      _BossTool('CashTransaction', 'Sổ quỹ', Icons.account_balance_wallet_rounded,
          (c) => openStaffPage(c, title: 'Sổ quỹ thu chi', child: const CashTransactionScreen())),
      _BossTool('PosReportDebt', 'Công nợ khách', Icons.request_quote_rounded,
          (c) => _pushPos(c, const PosCustomerDebtReportScreen())),
      _BossTool('PosReportDebt', 'Công nợ tổng hợp', Icons.account_balance_rounded,
          (c) => _pushPos(c, const PosDebtCombinedReportScreen())),
      // Chỉ xem: ca nào lệch quỹ, ai mở / đóng, tiền đầu ca – máy tính – đếm.
      _BossTool('PosCashierShift', 'Ca thu ngân', Icons.point_of_sale_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const BossCashierShiftsScreen()))),
      _BossTool('CashReport', 'Báo cáo thu chi', Icons.bar_chart_rounded,
          (c) => openStaffPage(c, title: 'Báo cáo thu chi', child: const CashReportScreen())),
    ],
  ),
  (
    'Hàng hóa & kho',
    [
      _BossTool('PosProducts', 'Hàng hóa', Icons.inventory_2_rounded,
          (c) => _pushPos(c, const PosProductsScreen())),
      // Sửa giá bán, báo hết món hôm nay, ngừng bán — ngay trên điện thoại, không mở form hàng hóa.
      _BossTool('PosProducts', 'Giá & hết món nhanh', Icons.bolt_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const BossQuickProductsScreen()))),
      _BossTool('PosProducts', 'Bảng giá', Icons.price_change_rounded,
          (c) => _pushPos(c, const PosPriceListsScreen())),
      _BossTool('PosPurchaseReceipts', 'Nhập hàng', Icons.local_shipping_rounded,
          (c) => WhMobileNav.openList(c, WhDocType.purchaseReceipt)),
      _BossTool('PosPurchaseReceipts', 'Nhà cung cấp', Icons.storefront_rounded,
          (c) => _pushPos(c, const PosSupplierListScreen())),
    ],
  ),
  (
    'Chấm công & lương',
    [
      _BossTool('Attendance', 'Hôm nay', Icons.how_to_reg_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const BossStaffTodayScreen()))),
      _BossTool('AttendanceSummary', 'Tổng hợp chấm công', Icons.table_chart_rounded,
          (c) => openStaffPage(c, title: 'Tổng hợp chấm công', child: const AttendanceSummaryScreen())),
      _BossTool('AttendanceByShift', 'Tổng hợp theo ca', Icons.view_timeline_rounded,
          (c) => openStaffPage(c, title: 'Tổng hợp chấm công theo ca', child: const AttendanceByShiftScreen())),
      // Đi trễ / về sớm theo ca trong thiết lập lương — cùng số với bảng công và phiếu phạt.
      _BossTool('LateEarlyReport', 'Đi trễ / Về sớm', Icons.alarm_rounded,
          (c) => openStaffPage(c, title: 'Đi trễ / Về sớm', child: const LateEarlyReportScreen())),
      _BossTool('PenaltyTickets', 'Phiếu phạt', Icons.gavel_rounded,
          (c) => openStaffPage(c, title: 'Phiếu phạt', child: const PenaltyTicketsScreen())),
      _BossTool('Payroll', 'Bảng lương', Icons.payments_rounded,
          (c) => openStaffPage(c, title: 'Bảng lương', child: const PayrollScreen())),
      // Phiếu đã chốt + nhân viên xác nhận đúng / khiếu nại.
      _BossTool('Payslip', 'Phiếu lương', Icons.receipt_long_rounded,
          (c) => openStaffPage(c, title: 'Phiếu lương', child: const PayslipScreen())),
      _BossTool('AttendanceApproval', 'Duyệt chấm công', Icons.fact_check_rounded,
          (c) => openStaffPage(c, title: 'Duyệt chấm công', child: const AttendanceApprovalHubScreen())),
    ],
  ),
  (
    'Nhân viên',
    [
      _BossTool('WorkSchedule', 'Xếp lịch', Icons.calendar_month_rounded,
          (c) => openStaffPage(c, title: 'Xếp lịch', child: const ShiftHubScreen(initialTab: 'board'))),
      _BossTool('Task', 'Công việc', Icons.task_alt_rounded,
          (c) => openStaffPage(c, title: 'Công việc', child: const WorkHubScreen())),
      _BossTool('Employee', 'Hồ sơ', Icons.badge_rounded,
          (c) => openStaffPage(c, title: 'Hồ sơ nhân viên', child: const EmployeesScreen())),
      _BossTool('Leave', 'Nghỉ phép', Icons.event_busy_rounded,
          (c) => openStaffPage(c, title: 'Nghỉ phép', child: const LeaveScreen())),
      _BossTool('AdvanceRequests', 'Ứng lương', Icons.savings_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const AdvanceRequestsScreen()))),
      _BossTool('BonusPenalty', 'Thưởng phạt', Icons.emoji_events_rounded,
          (c) => openStaffPage(c, title: 'Thưởng phạt', child: const HrFinanceHubScreen(initialTab: HrFinTab.rewards))),
    ],
  ),
  (
    'Cửa hàng',
    [
      _BossTool('UserManagement', 'Tài khoản', Icons.manage_accounts_rounded,
          (c) => openStaffPage(c, title: 'Tài khoản nhân viên', child: const AccountManagementScreen())),
      _BossTool('Role', 'Phân quyền', Icons.security_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const RolePermissionsScreen()))),
      _BossTool('SettingsHub', 'Thiết lập', Icons.tune_rounded,
          (c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const SettingsHubScreen()))),
    ],
  ),
];

/// Nhóm «Khác» thu gọn ở cuối tab Quản lý: việc kho ít dùng trên điện thoại, máy chấm công, ý kiến nhân viên
/// (trước nằm lẫn giữa các nhóm chính, màn Quản lý dài và rối).
final _otherTools = <_BossTool>[
  _BossTool('PosDamageIssues', 'Xuất hủy', Icons.delete_forever_rounded,
      (c) => WhMobileNav.openList(c, WhDocType.damageIssue)),
  _BossTool('PosStockCounts', 'Kiểm kho', Icons.fact_check_rounded,
      (c) => WhMobileNav.openList(c, WhDocType.stockCount)),
  _BossTool('PosInternalUseIssues', 'Dùng nội bộ', Icons.build_rounded,
      (c) => WhMobileNav.openList(c, WhDocType.internalUseIssue)),
  _BossTool('PosPurchaseReturns', 'Trả hàng nhập', Icons.assignment_return_rounded,
      (c) => WhMobileNav.openList(c, WhDocType.purchaseReturn)),
  _BossTool('DeviceUser', 'Nhân sự chấm công', Icons.fingerprint_rounded,
      (c) => openStaffPage(c, title: 'Nhân sự chấm công', child: const DeviceUsersScreen())),
  _BossTool('Feedback', 'Ý kiến', Icons.forum_rounded,
      (c) => openStaffPage(c, title: 'Ý kiến nhân viên', child: const FeedbackScreen())),
];

/// Thiết lập SBOX mở khi có quyền một trong các mục thiết lập, không chỉ quyền riêng của hub (như menu app chính).
bool _canOpen(BuildContext context, String moduleCode, {required bool listen}) {
  if (moduleCode != 'SettingsHub') return staffCanOpen(context, moduleCode, listen: listen);
  final user = (listen ? context.watch<AuthProvider>() : context.read<AuthProvider>()).user;
  return PermissionNavigation.canAccessModule(
    moduleCode,
    allowedModules: user?.allowedModules,
    perm: listen ? context.watch<PermissionProvider>() : context.read<PermissionProvider>(),
    role: user?.role,
  );
}

/// Màn không có ô riêng nhưng được nút trong màn khác mở tới (vd «Thiết lập lương» ở Bảng lương).
final _linkedTools = <_BossTool>[
  _BossTool('SalarySettings', 'Thiết lập lương', Icons.price_change_rounded,
      (c) => openStaffPage(c, title: 'Thiết lập lương', child: const SalarySettingsScreen())),
  _BossTool('Department', 'Phòng ban', Icons.business_rounded,
      (c) => openStaffPage(c, title: 'Phòng ban', child: const DepartmentScreen())),
  _BossTool('ScheduleApproval', 'Duyệt lịch làm việc', Icons.assignment_turned_in_rounded,
      (c) => openStaffPage(c, title: 'Duyệt lịch làm việc', child: const ShiftHubScreen(initialTab: 'inbox'))),
];

/// Mở màn theo mã chức năng: các màn dùng chung nhờ khung app mở màn khác qua [NavigationNotifier],
/// app BOSS không có MainLayout nên [BossShell] chuyển yêu cầu về đây.
void openBossModule(BuildContext context, String moduleCode) {
  void toast(String m) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr(m))));
  _BossTool? tool;
  for (final t in [for (final s in _sections) ...s.$2, ..._otherTools, ..._linkedTools]) {
    if (t.moduleCode == moduleCode) {
      tool = t;
      break;
    }
  }
  if (tool == null) return toast('Chức năng này chưa có trên SBOX BOSS.');
  if (!_canOpen(context, moduleCode, listen: false)) {
    return toast('Chưa có trong gói dịch vụ hoặc chưa được cấp quyền.');
  }
  tool.onOpen(context);
}

/// SBOX BOSS — tab «Quản lý»: lối vào các màn điều hành có sẵn (hàng hóa, kho, nhân viên, cửa hàng, tiền).
/// Mục nào gói dịch vụ / quyền không có thì tự ẩn.
class BossManageScreen extends StatelessWidget {
  const BossManageScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final perm = context.watch<PermissionProvider>();
    final auth = context.watch<AuthProvider>();
    // Danh sách gói rỗng = chưa tải được (mất mạng lúc đăng nhập), không phải gói không có gì.
    final modulesMissing = auth.user?.allowedModules?.isEmpty ?? true;
    if (perm.loadFailed || (modulesMissing && !StoreRoleHelper.bypassesPackageFilter(auth.user?.role))) {
      return SboxEmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Không tải được quyền',
        message: 'Kiểm tra kết nối rồi thử lại.',
        action: SboxButton(
          label: 'Thử lại',
          onPressed: () {
            auth.refreshAllowedModules();
            perm.loadPermissions(role: auth.user?.role);
          },
        ),
      );
    }
    if (!perm.isLoaded) return const SboxLoading();
    final visible = [
      for (final s in _sections)
        (s.$1, [for (final t in s.$2) if (_canOpen(context, t.moduleCode, listen: true)) t]),
    ].where((s) => s.$2.isNotEmpty).toList();
    final others = [for (final t in _otherTools) if (_canOpen(context, t.moduleCode, listen: true)) t];
    if (visible.isEmpty && others.isEmpty) {
      return const SboxEmptyState(
        icon: Icons.lock_outline_rounded,
        title: 'Chưa có trong gói dịch vụ',
        message: 'Gói dịch vụ của cửa hàng chưa có chức năng này. Liên hệ đại lý để nâng cấp gói.',
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(SboxSpace.lg, SboxSpace.lg, SboxSpace.lg, 96),
      children: [
        for (final s in visible) ...[
          SboxCard(
            padding: const EdgeInsets.fromLTRB(SboxSpace.sm, SboxSpace.md, SboxSpace.sm, SboxSpace.sm),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(left: SboxSpace.sm, bottom: SboxSpace.sm),
                child: Text(tr(s.$1), style: SboxType.titleSmStyle()),
              ),
              _ToolGrid(tools: s.$2),
            ]),
          ),
          const SizedBox(height: SboxSpace.md),
        ],
        if (others.isNotEmpty) _OtherToolsCard(tools: others),
      ],
    );
  }
}

/// «Khác» — thu gọn mặc định, bấm tiêu đề để mở lưới chức năng.
class _OtherToolsCard extends StatelessWidget {
  const _OtherToolsCard({required this.tools});

  final List<_BossTool> tools;

  @override
  Widget build(BuildContext context) => SboxCard(
        padding: EdgeInsets.zero,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: SboxSpace.lg),
            childrenPadding: const EdgeInsets.fromLTRB(SboxSpace.sm, 0, SboxSpace.sm, SboxSpace.sm),
            shape: const RoundedRectangleBorder(borderRadius: SboxRadius.lgAll),
            collapsedShape: const RoundedRectangleBorder(borderRadius: SboxRadius.lgAll),
            title: Text(tr('Khác'), style: SboxType.titleSmStyle()),
            subtitle: Text(
              tools.map((t) => tr(t.title)).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SboxType.captionStyle(),
            ),
            children: [_ToolGrid(tools: tools)],
          ),
        ),
      );
}

class _ToolGrid extends StatelessWidget {
  const _ToolGrid({required this.tools});

  final List<_BossTool> tools;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / 84).floor().clamp(4, 8);
        return Wrap(children: [
          for (final t in tools) SizedBox(width: c.maxWidth / cols, child: _ToolTile(tool: t)),
        ]);
      });
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({required this.tool, this.singleLine = false});

  final _BossTool tool;

  /// Hàng lối tắt: tên một dòng, không chừa chỗ dòng hai (thừa khoảng trống dưới thẻ).
  final bool singleLine;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      tr(tool.title),
      textAlign: TextAlign.center,
      maxLines: singleLine ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      textWidthBasis: TextWidthBasis.longestLine,
      style: const TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w500, color: SboxColors.text),
    );
    return InkWell(
      borderRadius: SboxRadius.mdAll,
      onTap: () => tool.onOpen(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: SboxSpace.sm),
        child: Column(children: [
          BossIconBadge(tool.icon),
          const SizedBox(height: 6),
          if (singleLine)
            FittedBox(fit: BoxFit.scaleDown, child: label)
          else
            // Ô hẹp hơn 86 điểm (điện thoại, chữ lớn) thì thu nhỏ vừa ô, không cắt đuôi «món nha…».
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(32),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topCenter,
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 86), child: label),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Lối tắt 4 việc hay dùng ở tab Tổng quan. Mục ngoài gói dịch vụ / quyền tự ẩn.
class BossQuickActions extends StatelessWidget {
  const BossQuickActions({super.key});

  static const _titles = ['Đơn hàng', 'Hàng hóa', 'Khách hàng', 'Sổ quỹ'];

  @override
  Widget build(BuildContext context) {
    context.watch<PermissionProvider>();
    final tools = [
      for (final title in _titles)
        for (final s in _sections)
          for (final t in s.$2)
            if (t.title == title && _canOpen(context, t.moduleCode, listen: true)) t,
    ];
    if (tools.isEmpty) return const SizedBox.shrink();
    return SboxCard(
      padding: const EdgeInsets.symmetric(horizontal: SboxSpace.sm, vertical: SboxSpace.xs),
      child: Row(children: [for (final t in tools) Expanded(child: _ToolTile(tool: t, singleLine: true))]),
    );
  }
}

/// Phiếu thu chi mở từ tab «Quản lý», nút ＋ tạo phiếu rồi tải lại danh sách.
class _BossVouchersPage extends StatefulWidget {
  const _BossVouchersPage();

  @override
  State<_BossVouchersPage> createState() => _BossVouchersPageState();
}

class _BossVouchersPageState extends State<_BossVouchersPage> {
  int _tick = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: SboxColors.page,
        appBar: AppBar(
          backgroundColor: SboxColors.bar,
          foregroundColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.white,
          title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(tr('Phiếu thu chi'))),
        ),
        body: BossVouchersScreen(refreshTick: _tick),
        floatingActionButton: ScrollAwareFab(builder: (context, compact) => FloatingActionButton(
          mini: compact,
          tooltip: tr('Tạo phiếu'),
          backgroundColor: SboxColors.action,
          foregroundColor: SboxColors.onAction,
          onPressed: () async {
            if (await showBossCreateSheet(context) && mounted) setState(() => _tick++);
          },
          child: const Icon(Icons.add_rounded),
        )),
      );
}
