import 'dart:math';
import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import '../services/api_service.dart';
import '../models/hrm.dart';
import '../models/employee.dart';
import '../utils/app_error_utils.dart';
import '../utils/responsive_helper.dart';
import '../utils/branch_filter_helper.dart';
import '../widgets/loading_widget.dart';
import '../widgets/empty_state.dart';
import '../widgets/notification_overlay.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../widgets/hrm_fab_clearance.dart';
import '../widgets/app_scroll_safe.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/shift_swap_panel.dart';
import '../widgets/shift_swap_ui.dart';
import 'main_layout.dart';
import '../utils/staffing_quota_utils.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/employee_label.dart';
// =====================================================
// DUYỆT LỊCH LÀM VIỆC
// =====================================================
// Tab 0: Chờ duyệt — hàng đợi đăng ký, duyệt nhanh từng mục / theo ngày
// Tab 1: Lưới ca — ma trận NV × 7 ngày theo từng ca (+ định mức)
// Tab 2: Phân bổ nhân viên — thống kê cân bằng ca
// Tab 3: Đổi ca
// =====================================================

class _EmployeeSummary {
  final String employeeId;
  final int totalRegistered;
  final int approved;
  final int pending;
  final int rejected;
  final int scheduledShifts;

  _EmployeeSummary({
    required this.employeeId,
    required this.totalRegistered,
    required this.approved,
    required this.pending,
    required this.rejected,
    required this.scheduledShifts,
  });
}

class ScheduleApprovalScreen extends StatefulWidget {
  const ScheduleApprovalScreen({super.key, this.chainOnly = false});

  /// Mở từ Ca làm việc → Thiết lập → «Duyệt lịch nhiều cấp»: chỉ tab Chờ duyệt (chuỗi duyệt, hoàn tác).
  /// Lưới ca / Phân bổ / Đổi ca đã có ở Bảng xếp ca và Cần duyệt của Ca làm việc.
  final bool chainOnly;

  @override
  State<ScheduleApprovalScreen> createState() => _ScheduleApprovalScreenState();
}

class _ScheduleApprovalScreenState extends State<ScheduleApprovalScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _apiService = ApiService();
  late TabController _tabController;

  List<WorkSchedule> _schedules = [];
  List<ScheduleRegistration> _registrations = [];
  List<Shift> _shifts = [];
  List<Employee> _employees = [];
  List<Map<String, dynamic>> _staffingQuotas = [];
  bool _isLoading = true;
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  List<Map<String, dynamic>> _branches = [];
  final GlobalKey<ShiftSwapPanelState> _swapPanelKey = GlobalKey();
  int _swapPendingCount = 0;

  DateTime _selectedWeekStart = _getWeekStart(DateTime.now());
  String? _selectedStatusFilter;
  bool _showOverviewPanel = true;

  String _effectiveUserId(Employee e) => e.id;

  static DateTime _getWeekStart(DateTime date) {
    final d = date.subtract(Duration(days: date.weekday - 1));
    return DateTime(d.year, d.month, d.day);
  }

  @override
  void initState() {
    super.initState();
    final initialTab = widget.chainOnly ? 0 : NavigationNotifier.scheduleApprovalTab.value.clamp(0, 3);
    NavigationNotifier.scheduleApprovalTab.value = 0;
    _tabController = TabController(
      length: widget.chainOnly ? 1 : 4,
      vsync: this,
      initialIndex: initialTab,
    );
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging && mounted) setState(() {});
    });
    _loadInitialData();
    _loadSwapPendingCount();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  // ==================== DATA LOADING ====================
  Future<void> _loadInitialData() async {
    setState(() => _isLoading = true);
    try {
      await Future.wait([
        _loadShifts(),
        _loadEmployees(),
        _loadSchedules(),
        _loadRegistrations(),
        _loadStaffingQuotas(),
      ]);
    } catch (e) {
      debugPrint('ScheduleApproval loadInitialData: $e');
      if (mounted) {
        appNotification.showError(
            title: 'Không tải được dữ liệu',
            message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadShifts() async {
    try {
      final shifts = await _apiService.getShifts();
      if (!mounted) return;
      setState(() {
        _shifts = shifts.map((s) => Shift.fromJson(s)).toList();
        _shifts.sort((a, b) {
          final aTime = a.startTime.replaceAll(RegExp(r'[^0-9:]'), '');
          final bTime = b.startTime.replaceAll(RegExp(r'[^0-9:]'), '');
          return aTime.compareTo(bTime);
        });
      });
    } catch (e) {
      debugPrint('ScheduleApproval loadShifts: $e');
    }
  }

  Future<void> _loadEmployees() async {
    try {
      final employees = await _apiService.getEmployeesForSelect();
      if (!mounted) return;
      setState(() {
        _employees = employees.map((e) => Employee.fromJson(e)).toList();
      });
    } catch (e) {
      debugPrint('ScheduleApproval loadEmployees: $e');
      return;
    }
    // Load branches after employees
    try {
      final br = await _apiService.getBranchesForSelect();
      final bd = br['data'];
      if (bd is List && mounted) {
        setState(() => _branches =
            bd.map((b) => Map<String, dynamic>.from(b as Map)).toList());
      }
    } catch (_) {}
  }

  Future<void> _loadSchedules() async {
    try {
      final fromDate = _selectedWeekStart;
      final toDate = _selectedWeekStart.add(const Duration(days: 6));
      final result =
          await _apiService.getWorkSchedules(
              fromDate: fromDate, toDate: toDate, pageSize: 500);
      if (!mounted) return;
      if (result['isSuccess'] == true && result['data'] != null) {
        final data = result['data'];
        final items = data is List ? data : (data['items'] ?? []);
        setState(() {
          _schedules = (items as List)
              .whereType<Map>()
              .map((s) => WorkSchedule.fromJson(Map<String, dynamic>.from(s)))
              .toList();
        });
      }
    } catch (e) {
      debugPrint('ScheduleApproval loadSchedules: $e');
    }
  }

  List<ScheduleRegistration> get _filteredRegistrations {
    switch (_selectedStatusFilter) {
      case 'Pending':
        return _registrations
            .where((r) => r.status == ScheduleRegistrationStatus.pending)
            .toList();
      case 'Approved':
        return _registrations
            .where((r) => r.status == ScheduleRegistrationStatus.approved)
            .toList();
      case 'Rejected':
        return _registrations
            .where((r) => r.status == ScheduleRegistrationStatus.rejected)
            .toList();
      default:
        return _registrations;
    }
  }

  void _mergeRegistrationUpdate(dynamic data) {
    if (data is! Map) return;
    try {
      final updated =
          ScheduleRegistration.fromJson(Map<String, dynamic>.from(data));
      final idx = _registrations.indexWhere((r) => r.id == updated.id);
      if (idx >= 0) {
        _registrations[idx] = updated;
      } else {
        _registrations.add(updated);
      }
    } catch (e) {
      debugPrint('ScheduleApproval mergeRegistration: $e');
    }
  }

  int _toInt(dynamic value, [int fallback = 0]) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  String _registrationApprovalMessage(Map<String, dynamic> data,
      {required bool approved}) {
    final ScheduleRegistration reg;
    try {
      reg = ScheduleRegistration.fromJson(data);
    } catch (_) {
      return approved ? 'Đã duyệt đăng ký' : 'Đã từ chối đăng ký';
    }
    if (!approved || reg.status == ScheduleRegistrationStatus.rejected) {
      return 'Đã từ chối đăng ký';
    }
    if (reg.status == ScheduleRegistrationStatus.approved) {
      return 'Đã duyệt đăng ký';
    }
    final current = data['currentApprovalStep'] ?? data['CurrentApprovalStep'];
    final total =
        data['totalApprovalLevels'] ?? data['TotalApprovalLevels'] ?? 1;
    if (current != null) {
      return 'Đã duyệt bước $current/$total — chờ cấp tiếp theo';
    }
    return 'Đã ghi nhận duyệt — đang chờ cấp tiếp theo';
  }

  Future<void> _loadRegistrations() async {
    try {
      final fromDate = _selectedWeekStart;
      final toDate = _selectedWeekStart.add(const Duration(days: 6));
      final result = await _apiService.getScheduleRegistrations(
        pageSize: 500,
        fromDate: fromDate,
        toDate: toDate,
      );
      if (!mounted) return;
      if (result['isSuccess'] == true && result['data'] != null) {
        final data = result['data'];
        final items = data is List ? data : (data['items'] ?? []);
        setState(() {
          _registrations = (items as List)
              .whereType<Map>()
              .map((r) => ScheduleRegistration.fromJson(
                  Map<String, dynamic>.from(r)))
              .toList();
        });
      }
    } catch (e) {
      debugPrint('ScheduleApproval loadRegistrations: $e');
    }
  }

  Future<void> _loadSwapPendingCount() async {
    try {
      final result = await _apiService.getShiftSwapsPendingApproval();
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        setState(() {
          _swapPendingCount = parseShiftSwapList(result['data']).length;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadStaffingQuotas() async {
    try {
      final result = await _apiService.getStaffingQuotas();
      if (!mounted) return;
      if (result['isSuccess'] == true && result['data'] != null) {
        setState(() {
          _staffingQuotas = List<Map<String, dynamic>>.from(result['data']);
        });
      }
    } catch (e) {
      debugPrint('Load staffing quotas error: $e');
    }
  }

  // ==================== COMPUTED HELPERS ====================
  Map<String, dynamic>? _getQuotaForShift(String shiftId, {String? department}) {
    return StaffingQuotaUtils.pickQuotaForDepartment(
      _staffingQuotas,
      shiftId,
      department: department,
    );
  }

  Map<String, int> _uniqueEmployeeCountsByDept(String shiftId, DateTime day) {
    final seen = <String>{};
    final counts = <String, int>{};
    void add(String userId) {
      if (userId.isEmpty || !seen.add(userId)) return;
      final dept = (_findEmployee(userId).department ?? '').trim();
      counts[dept] = (counts[dept] ?? 0) + 1;
    }

    final dateStr = DateFormat('yyyy-MM-dd').format(day);
    for (final s in _schedules) {
      if (s.shiftId == shiftId &&
          DateFormat('yyyy-MM-dd').format(s.date) == dateStr &&
          !s.isDayOff) {
        add(s.employeeUserId);
      }
    }
    for (final r in _registrations) {
      if (r.shiftId == shiftId &&
          DateFormat('yyyy-MM-dd').format(r.date) == dateStr &&
          !r.isDayOff) {
        add(r.employeeUserId);
      }
    }
    return counts;
  }

  ShiftDayStaffingStatus _evaluateShiftDayStaffing(String shiftId, DateTime day) {
    return StaffingQuotaUtils.evaluateShiftDay(
      quotas: _staffingQuotas,
      shiftId: shiftId,
      date: day,
      countByDepartment: _uniqueEmployeeCountsByDept(shiftId, day),
    );
  }

  int _scheduledCount(String? shiftId, DateTime date) {
    if (shiftId == null) return 0;
    final dateStr = DateFormat('yyyy-MM-dd').format(date);
    return _schedules
        .where((s) =>
            s.shiftId == shiftId &&
            DateFormat('yyyy-MM-dd').format(s.date) == dateStr &&
            !s.isDayOff)
        .length;
  }

  int _pendingCountForShiftDay(String? shiftId, DateTime date) {
    if (shiftId == null) return 0;
    final dateStr = DateFormat('yyyy-MM-dd').format(date);
    return _registrations
        .where((r) =>
            r.shiftId == shiftId &&
            DateFormat('yyyy-MM-dd').format(r.date) == dateStr &&
            r.status == ScheduleRegistrationStatus.pending &&
            !r.isDayOff)
        .length;
  }

  List<ScheduleRegistration> _regsForShiftDay(String? shiftId, DateTime date) {
    final dateStr = DateFormat('yyyy-MM-dd').format(date);
    return _registrations
        .where((r) =>
            r.shiftId == shiftId &&
            DateFormat('yyyy-MM-dd').format(r.date) == dateStr)
        .toList();
  }

  Color _getQuotaColor(int count, Map<String, dynamic>? quota, DateTime date) {
    if (quota == null) return SboxColors.slate500;
    return StaffingQuotaUtils.colorForStatus(
      StaffingQuotaUtils.statusForCount(quota, date, count),
    );
  }

  Map<String, _EmployeeSummary> _computeEmployeeSummaries() {
    final Map<String, _EmployeeSummary> result = {};
    final Map<String, Map<String, int>> regCounts = {};

    for (var reg in _registrations) {
      final eid = reg.employeeUserId;
      regCounts.putIfAbsent(
          eid, () => {'total': 0, 'approved': 0, 'pending': 0, 'rejected': 0});
      regCounts[eid]!['total'] = (regCounts[eid]!['total'] ?? 0) + 1;
      switch (reg.status) {
        case ScheduleRegistrationStatus.approved:
          regCounts[eid]!['approved'] = (regCounts[eid]!['approved'] ?? 0) + 1;
          break;
        case ScheduleRegistrationStatus.pending:
          regCounts[eid]!['pending'] = (regCounts[eid]!['pending'] ?? 0) + 1;
          break;
        case ScheduleRegistrationStatus.rejected:
          regCounts[eid]!['rejected'] = (regCounts[eid]!['rejected'] ?? 0) + 1;
          break;
      }
    }

    final Map<String, int> scheduleCounts = {};
    for (var s in _schedules) {
      if (!s.isDayOff) {
        scheduleCounts[s.employeeUserId] =
            (scheduleCounts[s.employeeUserId] ?? 0) + 1;
      }
    }

    final allIds = <String>{...regCounts.keys, ...scheduleCounts.keys};
    for (var eid in allIds) {
      final rc = regCounts[eid] ?? {};
      result[eid] = _EmployeeSummary(
        employeeId: eid,
        totalRegistered: rc['total'] ?? 0,
        approved: rc['approved'] ?? 0,
        pending: rc['pending'] ?? 0,
        rejected: rc['rejected'] ?? 0,
        scheduledShifts: scheduleCounts[eid] ?? 0,
      );
    }
    return result;
  }

  int _getPendingCount() => _pendingRegistrations.length;

  List<ScheduleRegistration> get _pendingRegistrations {
    var list = _registrations
        .where((r) => r.status == ScheduleRegistrationStatus.pending)
        .toList();
    if (_selectedBranchId != null) {
      list = list
          .where((r) =>
              BranchFilterHelper.inBranch(_findEmployee(r.employeeUserId).branchId, _selectedBranchId))
          .toList();
    }
    list.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return a.createdAt.compareTo(b.createdAt);
    });
    return list;
  }

  String _shiftLabel(ScheduleRegistration reg) {
    if (reg.isDayOff) return 'Nghỉ phép';
    if (reg.shiftName.isNotEmpty) return reg.shiftName;
    for (final s in _shifts) {
      if (s.id == reg.shiftId) return s.name;
    }
    return 'Ca làm việc';
  }

  String _pendingDateGroupLabel(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(date.year, date.month, date.day);
    final diff = d.difference(today).inDays;
    final formatted = trDate('EEEE, dd/MM/yyyy', date);
    if (diff == 0) return 'Hôm nay — $formatted';
    if (diff == 1) return 'Ngày mai — $formatted';
    if (diff == -1) return 'Hôm qua — $formatted';
    return formatted;
  }

  bool get _canApprove =>
      Provider.of<PermissionProvider>(context, listen: false)
          .canApprove('ScheduleApproval');
  bool get _canDelete => Provider.of<PermissionProvider>(context, listen: false)
      .canDelete('ScheduleApproval');

  Employee _findEmployee(String empId) {
    try {
      return _employees
          .firstWhere((e) => e.id == empId || _effectiveUserId(e) == empId);
    } catch (_) {
      return Employee.empty();
    }
  }

  // ==================== NAVIGATION ====================
  void _previousWeek() {
    setState(() {
      _selectedWeekStart = _selectedWeekStart.subtract(const Duration(days: 7));
    });
    _loadSchedules();
    _loadRegistrations();
  }

  void _nextWeek() {
    setState(() {
      _selectedWeekStart = _selectedWeekStart.add(const Duration(days: 7));
    });
    _loadSchedules();
    _loadRegistrations();
  }

  void _goToThisWeek() {
    setState(() {
      _selectedWeekStart = _getWeekStart(DateTime.now());
    });
    _loadSchedules();
    _loadRegistrations();
  }

  int _getWeekNumber(DateTime date) {
    final firstDayOfYear = DateTime(date.year, 1, 1);
    return ((date.difference(firstDayOfYear).inDays + firstDayOfYear.weekday) /
            7)
        .ceil();
  }

  String _formatTime(String timeString) {
    final parts = timeString.split(':');
    return parts.length >= 2 ? '${parts[0]}:${parts[1]}' : timeString;
  }

  // ==================== BUILD ====================
  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    final onSwapTab = _tabController.index == 3;
    final canCreateSwap =
        Provider.of<PermissionProvider>(context, listen: false)
            .canCreate('ShiftSwap');
    final showSwapFab = isMobile && onSwapTab;
    return Scaffold(
      backgroundColor: SboxColors.slate50,
      appBar: AppBar(
        backgroundColor: SboxColors.appBarBg(Colors.white),
        elevation: 0,
        toolbarHeight: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            indicatorColor: HrmPageChrome.primaryNavy,
            labelColor: HrmPageChrome.primaryNavy,
            unselectedLabelColor: SboxColors.slate500,
            labelStyle:
                const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            unselectedLabelStyle: const TextStyle(fontSize: 12),
            labelPadding: const EdgeInsets.symmetric(horizontal: 10),
            tabs: [
              Tab(
                height: 44,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.pending_actions, size: 16),
                  const SizedBox(width: 4),
                  Text(tr('Chờ duyệt')),
                  if (_getPendingCount() > 0) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                          color: HrmPageChrome.chipLight,
                          borderRadius: BorderRadius.circular(10)),
                      child: Text(tr('${_getPendingCount()}'),
                          style: const TextStyle(
                              fontSize: 9,
                              color: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                              fontWeight: FontWeight.bold)),
                    ),
                  ],
                ]),
              ),
              if (!widget.chainOnly) ...[
              Tab(
                height: 44,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.grid_view, size: 16),
                  SizedBox(width: 4),
                  Text(tr('Lưới ca')),
                ]),
              ),
              Tab(
                height: 44,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.people, size: 16),
                  SizedBox(width: 4),
                  Text(tr('Phân bổ')),
                ]),
              ),
              Tab(
                height: 44,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.swap_horiz, size: 16),
                  const SizedBox(width: 4),
                  Text(tr('Đổi ca')),
                  if (_swapPendingCount > 0) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                          color: HrmPageChrome.chipSoft,
                          borderRadius: BorderRadius.circular(10)),
                      child: Text(tr('$_swapPendingCount'),
                          style: const TextStyle(
                              fontSize: 9,
                              color: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                              fontWeight: FontWeight.bold)),
                    ),
                  ],
                ]),
              ),
              ],
            ],
          ),
        ),
      ),
      body: _isLoading
          ? const LoadingWidget()
          : HrmFabClearance(
              fabVisible: showSwapFab,
              extendedFab: false,
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildPendingQueueTab(),
                  if (!widget.chainOnly) ...[
                  _buildShiftOverviewTab(),
                  _buildEmployeeDistributionTab(),
                  Column(
                    children: [
                      Expanded(
                        child: ShiftSwapPanel(
                          key: _swapPanelKey,
                          embedded: true,
                        ),
                      ),
                    ],
                  ),
                  ],
                ],
              ),
            ),
      floatingActionButton: onSwapTab
          ? FloatingActionButton(
              heroTag: 'schedule_approval_swap_fab',
              tooltip: tr('Thao tác'),
              backgroundColor: SboxColors.isBoss ? SboxColors.action : HrmPageChrome.primaryNavy,
              foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
              onPressed: () {
                final acts = <HrmTopBarAction>[
                  if (canCreateSwap)
                    HrmTopBarAction(
                      icon: Icons.add,
                      label: 'Yêu cầu đổi ca',
                      primary: true,
                      onPressed: () {
                        _swapPanelKey.currentState?.showCreateDialog();
                        _loadSwapPendingCount();
                      },
                    ),
                  HrmTopBarAction(
                    icon: Icons.help_outline,
                    label: 'Hướng dẫn',
                    onPressed: () => showShiftSwapFlowHelpDialog(context),
                  ),
                ];
                if (acts.length == 1) {
                  acts.first.onPressed?.call();
                  return;
                }
                showPageTopActionsSheet(context, acts);
              },
              child: const Icon(Icons.apps_rounded, size: 26),
            )
          : null,
    );
  }

  // ==================== WEEK SELECTOR ====================
  Widget _buildScheduleOverview({
    bool hideStatusFilter = false,
    Widget? stats,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: HrmCollapsibleOverview(
        expanded: _showOverviewPanel,
        onToggle: () =>
            setState(() => _showOverviewPanel = !_showOverviewPanel),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildWeekSelector(hideStatusFilter: hideStatusFilter),
            if (stats != null) ...[
              const SizedBox(height: 8),
              stats,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWeekSelector({bool hideStatusFilter = false}) {
    final weekEnd = _selectedWeekStart.add(const Duration(days: 6));
    final weekNumber = _getWeekNumber(_selectedWeekStart);
    final dateFormat = DateFormat('dd/MM');
    final isMobile = Responsive.isMobile(context);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      padding:
          EdgeInsets.symmetric(horizontal: isMobile ? 10 : 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: isMobile
          ? Column(children: [
              Row(children: [
                Expanded(
                    child: OutlinedButton.icon(
                  onPressed: _previousWeek,
                  icon: const Icon(Icons.chevron_left, size: 18),
                  label: Text(trAs('Trước', 'Tuần trước'), style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: SboxColors.slate500,
                      side: const BorderSide(color: SboxColors.slate200),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 8)),
                )),
                const SizedBox(width: 6),
                Expanded(
                    child: FilledButton.icon(
                  onPressed: _goToThisWeek,
                  icon: const Icon(Icons.today, size: 16),
                  label: Text(tr('Tuần này'), style: TextStyle(fontSize: 12)),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: HrmPageChrome.primaryNavy,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 8)),
                )),
                const SizedBox(width: 6),
                Expanded(
                    child: OutlinedButton.icon(
                  onPressed: _nextWeek,
                  icon: Text(trAs('Sau', 'Tuần sau'), style: TextStyle(fontSize: 12)),
                  label: const Icon(Icons.chevron_right, size: 18),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: SboxColors.slate500,
                      side: const BorderSide(color: SboxColors.slate200),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 8)),
                )),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                      color: SboxColors.warningSoft,
                      borderRadius: BorderRadius.circular(10)),
                  child: Text(tr('Tuần $weekNumber (${dateFormat.format(_selectedWeekStart)} - ${dateFormat.format(weekEnd)})'),
                    style: const TextStyle(
                        color: SboxColors.slate900,
                        fontWeight: FontWeight.w600,
                        fontSize: 13),
                    textAlign: TextAlign.center,
                  ),
                )),
                if (!hideStatusFilter) ...[
                  const SizedBox(width: 8),
                  Expanded(child: _buildStatusFilterDropdown()),
                ],
              ]),
              if (BranchFilterHelper.showBranchFilter(_branches)) ...[
                const SizedBox(height: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: SboxColors.slate50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: SboxColors.slate200),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.account_tree_outlined,
                          size: 16, color: SboxColors.slate500),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String?>(
                            key: const ValueKey('branch_\$_selectedBranchId'),
                            value: _selectedBranchId,
                            isExpanded: true,
                            isDense: true,
                            style: const TextStyle(
                                fontSize: 13, color: SboxColors.slate900),
                            icon: const Icon(Icons.keyboard_arrow_down,
                                size: 18, color: SboxColors.slate400),
                            items: [
                              DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text(tr('T\u1ea5t c\u1ea3 chi nh\u00e1nh'),
                                      style: TextStyle(fontSize: 13))),
                              ..._branches.map((b) => DropdownMenuItem<String?>(
                                  value: b['id']?.toString(),
                                  child: Text(trLabel(b['name']?.toString() ?? ''),
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13)))),
                            ],
                            onChanged: (v) =>
                                setState(() => _selectedBranchId = v),
                          ),
                        ),
                      ),
                      if (_selectedBranchId != null)
                        InkWell(
                          onTap: () => setState(() => _selectedBranchId = BranchFilterHelper.viewBranchId),
                          borderRadius: BorderRadius.circular(14),
                          child: const Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(Icons.close,
                                size: 14, color: SboxColors.slate400),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ])
          : Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                  OutlinedButton.icon(
                    onPressed: _previousWeek,
                    icon: const Icon(Icons.chevron_left, size: 18),
                    label: Text(tr('Tuần trước')),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: SboxColors.slate500,
                        side: const BorderSide(color: SboxColors.slate200),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8)),
                  ),
                  FilledButton.icon(
                    onPressed: _goToThisWeek,
                    icon: const Icon(Icons.today, size: 18),
                    label: Text(tr('Tuần này')),
                    style: ElevatedButton.styleFrom(
                        backgroundColor: HrmPageChrome.primaryNavy,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8)),
                  ),
                  OutlinedButton.icon(
                    onPressed: _nextWeek,
                    icon: Text(tr('Tuần sau')),
                    label: const Icon(Icons.chevron_right, size: 18),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: SboxColors.slate500,
                        side: const BorderSide(color: SboxColors.slate200),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8)),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                        color: SboxColors.warningSoft,
                        borderRadius: BorderRadius.circular(10)),
                    child: Text(tr('Tuần $weekNumber (${dateFormat.format(_selectedWeekStart)} - ${dateFormat.format(weekEnd)})'),
                      style: const TextStyle(
                          color: SboxColors.slate900,
                          fontWeight: FontWeight.w600,
                          fontSize: 13),
                    ),
                  ),
                  if (!hideStatusFilter)
                    SizedBox(width: 180, child: _buildStatusFilterDropdown()),
                  if (BranchFilterHelper.showBranchFilter(_branches))
                    SizedBox(
                      width: 180,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: SboxColors.slate50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SboxColors.slate200),
                        ),
                        child: Row(children: [
                          const Icon(Icons.account_tree_outlined,
                              size: 14, color: SboxColors.slate500),
                          const SizedBox(width: 6),
                          Expanded(
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String?>(
                                key: const ValueKey('branch_\$_selectedBranchId'),
                                value: _selectedBranchId,
                                isExpanded: true,
                                isDense: true,
                                style: const TextStyle(
                                    fontSize: 12, color: SboxColors.slate900),
                                icon: const Icon(Icons.keyboard_arrow_down,
                                    size: 16, color: SboxColors.slate400),
                                items: [
                                  DropdownMenuItem<String?>(
                                      value: null,
                                      child: Text(tr('T\u1ea5t c\u1ea3 CN'),
                                          style: TextStyle(fontSize: 12))),
                                  ..._branches.map((b) =>
                                      DropdownMenuItem<String?>(
                                          value: b['id']?.toString(),
                                          child: Text(
                                              trLabel(b['name']?.toString() ?? ''),
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                  fontSize: 12)))),
                                ],
                                onChanged: (v) =>
                                    setState(() => _selectedBranchId = v),
                              ),
                            ),
                          ),
                          if (_selectedBranchId != null)
                            InkWell(
                              onTap: () =>
                                  setState(() => _selectedBranchId = BranchFilterHelper.viewBranchId),
                              borderRadius: BorderRadius.circular(14),
                              child: const Padding(
                                padding: EdgeInsets.all(2),
                                child: Icon(Icons.close,
                                    size: 13, color: SboxColors.slate400),
                              ),
                            ),
                        ]),
                      ),
                    ),
                ]),
    );
  }

  Widget _buildStatusFilterDropdown() {
    return DropdownButtonFormField<String>(
      key: ValueKey('status_filter_${_selectedStatusFilter ?? 'all'}'),
      initialValue: _selectedStatusFilter,
      isExpanded: true,
      decoration: InputDecoration(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: SboxColors.slate200)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: SboxColors.slate200)),
        filled: true,
        fillColor: SboxColors.slate50,
        prefixIcon:
            const Icon(Icons.filter_list, size: 18, color: HrmPageChrome.chipLight),
        isDense: true,
      ),
      hint: Text(tr('Tất cả'), style: TextStyle(fontSize: 13)),
      style: const TextStyle(color: SboxColors.slate900, fontSize: 13),
      items: [
        DropdownMenuItem<String>(value: null, child: Text(tr('Tất cả'))),
        DropdownMenuItem<String>(value: 'Pending', child: Text(tr('Chờ duyệt'))),
        DropdownMenuItem<String>(value: 'Approved', child: Text(tr('Đã duyệt'))),
        DropdownMenuItem<String>(value: 'Rejected', child: Text(tr('Từ chối'))),
      ],
      onChanged: (value) {
        setState(() => _selectedStatusFilter = value);
      },
    );
  }

  // ==================== TAB 0: CHỜ DUYỆT ====================
  Widget _buildPendingQueueTab() {
    final pending = _pendingRegistrations;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildScheduleOverview(hideStatusFilter: true),
        if (pending.isNotEmpty) _buildPendingBulkBar(pending),
        Expanded(
          child: pending.isEmpty
              ? const EmptyState(
                  icon: Icons.task_alt,
                  title: 'Không có đăng ký chờ duyệt',
                  description:
                      'Mọi đăng ký trong tuần này đã được xử lý. Chọn tuần khác hoặc xem tab Lưới ca.',
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: _buildPendingGroupedSections(pending),
                ),
        ),
      ],
    );
  }

  Widget _buildPendingBulkBar(List<ScheduleRegistration> pending) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            HrmPageChrome.chipLight.withValues(alpha: 0.12),
            SboxColors.warningSoft.withValues(alpha: 0.5),
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: HrmPageChrome.chipLight.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.hourglass_top, color: HrmPageChrome.chipDark, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('${pending.length} đăng ký chờ duyệt'),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: SboxColors.warningText,
                  ),
                ),
                Text(tr('Tuần ${_getWeekNumber(_selectedWeekStart)} · ${DateFormat('dd/MM').format(_selectedWeekStart)} – ${DateFormat('dd/MM').format(_selectedWeekStart.add(const Duration(days: 6)))}'),
                  style: const TextStyle(fontSize: 11, color: SboxColors.warningText),
                ),
              ],
            ),
          ),
          if (_canApprove)
            FilledButton.icon(
              onPressed: () => _approveAllForShift(pending),
              icon: const Icon(Icons.done_all, size: 16),
              label: Text(tr('Duyệt tất cả')),
              style: FilledButton.styleFrom(
                backgroundColor: HrmPageChrome.primaryNavy,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildPendingGroupedSections(
      List<ScheduleRegistration> pending) {
    final groups = <String, List<ScheduleRegistration>>{};
    for (final r in pending) {
      final key = DateFormat('yyyy-MM-dd').format(r.date);
      groups.putIfAbsent(key, () => []).add(r);
    }
    final keys = groups.keys.toList()..sort();

    final widgets = <Widget>[];
    for (final key in keys) {
      final regs = groups[key]!;
      final date = regs.first.date;
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr(_pendingDateGroupLabel(date)),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: SboxColors.slate900,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: HrmPageChrome.chipLight.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  tr('${regs.length}'),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    color: HrmPageChrome.chipDark,
                  ),
                ),
              ),
              if (_canApprove && regs.length > 1) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => _approveAllForShift(regs),
                  style: TextButton.styleFrom(
                    foregroundColor: HrmPageChrome.primaryNavy,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(tr('Duyệt nhóm'), style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ),
        ),
      );
      for (final reg in regs) {
        widgets.add(_buildPendingCard(reg));
      }
    }
    return widgets;
  }

  Widget _buildPendingCard(ScheduleRegistration reg) {
    final employee = _findEmployee(reg.employeeUserId);
    final shiftLabel = _shiftLabel(reg);
    final dateLabel = DateFormat('dd/MM/yyyy').format(reg.date);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: HrmPageChrome.primaryNavy,
              child: Text(
                tr(employee.firstName.isNotEmpty
                    ? employee.firstName[0].toUpperCase()
                    : '?'),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    trName(employee.fullName),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                      color: SboxColors.slate900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _pendingMetaChip(Icons.badge_outlined, employee.employeeCode),
                      _pendingMetaChip(
                        reg.isDayOff ? Icons.beach_access : Icons.schedule,
                        shiftLabel,
                        accent: reg.isDayOff
                            ? SboxColors.danger
                            : HrmPageChrome.primaryNavy,
                      ),
                      _pendingMetaChip(Icons.calendar_today, dateLabel),
                    ],
                  ),
                  if (reg.note != null && reg.note!.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      trLabel(reg.note!.trim()),
                      style: const TextStyle(
                        fontSize: 12,
                        color: SboxColors.slate500,
                        fontStyle: FontStyle.italic,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (employee.department != null &&
                      employee.department!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      trLabel(employee.department!),
                      style: const TextStyle(
                        fontSize: 11,
                        color: SboxColors.slate400,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_canApprove) ...[
              const SizedBox(width: 8),
              Column(
                children: [
                  _pendingActionBtn(
                    icon: Icons.check_rounded,
                    color: SboxColors.success,
                    tooltip: tr('Duyệt'),
                    onTap: () => _approveRegistration(reg.id),
                  ),
                  const SizedBox(height: 6),
                  _pendingActionBtn(
                    icon: Icons.close_rounded,
                    color: SboxColors.danger,
                    tooltip: tr('Từ chối'),
                    onTap: () => _rejectRegistration(reg.id),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pendingMetaChip(IconData icon, String label, {Color? accent}) {
    final c = accent ?? SboxColors.slate500;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: c),
          const SizedBox(width: 4),
          Text(
            tr(label),
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c),
          ),
        ],
      ),
    );
  }

  Widget _pendingActionBtn({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 36,
            height: 36,
            child: Icon(icon, color: Colors.white, size: 20),
          ),
        ),
      ),
    );
  }

  // ==================== TAB 1: LƯỚI CA ====================
  Widget _buildShiftOverviewTab() {
    final visibleRegs = _filteredRegistrations;
    // Collect shifts that have registrations or schedules
    final shiftIdsWithActivity = <String>{};
    for (var r in visibleRegs) {
      if (r.shiftId != null) shiftIdsWithActivity.add(r.shiftId!);
    }
    for (var s in _schedules) {
      if (s.shiftId != null && !s.isDayOff) {
        shiftIdsWithActivity.add(s.shiftId!);
      }
    }

    final activeShifts =
        _shifts.where((s) => shiftIdsWithActivity.contains(s.id)).toList();
    final hasDayOffRegs = visibleRegs.any((r) => r.isDayOff);

    final pendingCount = _getPendingCount();

    return Column(
      children: [
        _buildScheduleOverview(),
        if (pendingCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: SboxColors.warningSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFED7AA)),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _tabController.animateTo(0),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.lightbulb_outline,
                          size: 18, color: HrmPageChrome.chipDark),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(tr('$pendingCount đăng ký chờ duyệt — chuyển sang tab Chờ duyệt để xử lý nhanh'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: SboxColors.warningText,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right,
                          size: 18, color: HrmPageChrome.chipDark),
                    ],
                  ),
                ),
              ),
            ),
          ),
        Expanded(
          child: activeShifts.isEmpty && !hasDayOffRegs
              ? const EmptyState(
                  icon: Icons.dashboard,
                  title: 'Chưa có đăng ký nào',
                  description: 'Không có đăng ký lịch làm việc trong tuần này')
              : ListView.builder(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  itemCount: activeShifts.length + (hasDayOffRegs ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index < activeShifts.length) {
                      return _buildShiftPanel(activeShifts[index]);
                    } else {
                      return _buildDayOffPanel();
                    }
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildShiftPanel(Shift shift) {
    final isMobile = Responsive.isMobile(context);
    final quota = _getQuotaForShift(shift.id);
    final maxEmp = _toInt(quota?['maxEmployees']);
    final minEmp = _toInt(quota?['minEmployees']);
    final warnThreshold = _toInt(quota?['warningThreshold'], 2);
    final days =
        List.generate(7, (i) => _selectedWeekStart.add(Duration(days: i)));
    final visibleRegs = _filteredRegistrations;

    final allPending = visibleRegs
        .where((r) =>
            r.shiftId == shift.id &&
            r.status == ScheduleRegistrationStatus.pending)
        .toList();
    final allProcessed = visibleRegs
        .where((r) =>
            r.shiftId == shift.id &&
            r.status != ScheduleRegistrationStatus.pending)
        .toList();
    final allForShift =
        visibleRegs.where((r) => r.shiftId == shift.id).toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: allPending.isNotEmpty,
          tilePadding: EdgeInsets.symmetric(
              horizontal: isMobile ? 10 : 14, vertical: 2),
          childrenPadding: EdgeInsets.zero,
          leading: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: HrmPageChrome.primaryNavy,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.schedule, color: Colors.white, size: 18),
          ),
          title: Text(
            trLabel(shift.name),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 16,
              color: SboxColors.slate900,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  tr('${_formatTime(shift.startTime)} – ${_formatTime(shift.endTime)}'),
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
                ),
                if (allPending.isNotEmpty)
                  _buildCountBadge(
                      '${allPending.length} chờ', HrmPageChrome.chipLight),
                if (allProcessed.isNotEmpty)
                  _buildCountBadge(
                      '${allProcessed.length} đã xử lý',
                      HrmPageChrome.primaryNavy),
                if (quota != null)
                  _buildCountBadge('Định biên $minEmp–$maxEmp', HrmPageChrome.primaryNavy),
                if (_shiftActionsAvailable(
                    allPending, allProcessed, allForShift))
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                        minWidth: 32, minHeight: 32),
                    icon: const Icon(Icons.more_horiz,
                        size: 20, color: SboxColors.slate500),
                    onPressed: () => _showShiftActionsSheet(
                      allPending: allPending,
                      allProcessed: allProcessed,
                      allForShift: allForShift,
                    ),
                  ),
              ],
            ),
          ),
          children: [
            if (isMobile)
              ..._buildMobileDaySections(
                  shift, days, quota, maxEmp, minEmp, warnThreshold)
            else
              _buildDesktopShiftTable(
                  shift, days, quota, maxEmp, warnThreshold),
          ],
        ),
      ),
    );
  }

  bool _shiftActionsAvailable(
    List<ScheduleRegistration> allPending,
    List<ScheduleRegistration> allProcessed,
    List<ScheduleRegistration> allForShift,
  ) =>
      (_canApprove &&
          (allPending.isNotEmpty || allProcessed.isNotEmpty)) ||
      (_canDelete && allForShift.isNotEmpty);

  Future<void> _showShiftActionsSheet({
    required List<ScheduleRegistration> allPending,
    required List<ScheduleRegistration> allProcessed,
    required List<ScheduleRegistration> allForShift,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_canApprove && allPending.isNotEmpty) ...[
              ListTile(
                leading: const Icon(Icons.done_all,
                    color: HrmPageChrome.primaryNavy),
                title: Text(tr('Duyệt tất cả ca này')),
                onTap: () {
                  Navigator.pop(ctx);
                  _approveAllForShift(allPending);
                },
              ),
              ListTile(
                leading:
                    const Icon(Icons.close, color: SboxColors.danger),
                title: Text(tr('Từ chối tất cả')),
                onTap: () {
                  Navigator.pop(ctx);
                  _rejectAllForShift(allPending);
                },
              ),
            ],
            if (_canApprove && allProcessed.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.undo, color: HrmPageChrome.chipLight),
                title: Text(tr('Hoàn duyệt tất cả')),
                onTap: () {
                  Navigator.pop(ctx);
                  _undoAllApprovals(allProcessed);
                },
              ),
            if (_canDelete && allForShift.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.delete_outline,
                    color: SboxColors.danger),
                title: Text(tr('Xóa tất cả đăng ký')),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteAllRegistrations(allForShift);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDayOffPanel() {
    final dayOffRegs = _filteredRegistrations.where((r) => r.isDayOff).toList();
    if (dayOffRegs.isEmpty) return const SizedBox.shrink();
    dayOffRegs.sort((a, b) => a.date.compareTo(b.date));
    final pending = dayOffRegs
        .where((r) => r.status == ScheduleRegistrationStatus.pending)
        .toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: const BoxDecoration(
            color: SboxColors.warningSoft,
            borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
            border: Border(bottom: BorderSide(color: SboxColors.slate200)),
          ),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                  color: HrmPageChrome.chipLight,
                  borderRadius: BorderRadius.circular(10)),
              child:
                  const Icon(Icons.beach_access, color: Colors.white, size: 18),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Text(tr('Đăng ký nghỉ phép'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 14))),
            if (pending.isNotEmpty && _canApprove) ...[
              _buildCountBadge(
                  '${pending.length} chờ', HrmPageChrome.chipLight),
              const SizedBox(width: 6),
              _batchBtn('Duyệt tất cả', Icons.check, HrmPageChrome.primaryNavy,
                  () => _approveAllForShift(pending),
                  filled: true),
            ],
          ]),
        ),
        ...dayOffRegs.map((reg) {
          final emp = _findEmployee(reg.employeeUserId);
          return _buildRegRow(reg, emp);
        }),
      ]),
    );
  }

  // === WEEK QUOTA STRIP: 7 mini boxes showing scheduled/max per day ===
  Widget _buildWeekQuotaStrip(Shift shift, List<DateTime> days,
      Map<String, dynamic>? quota, int maxEmp, int minEmp, int warnThreshold) {
    final today = DateTime.now();
    final dateFormat = DateFormat('d/M');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: SboxColors.slate100))),
      child: Row(
        children: List.generate(7, (i) {
          final day = days[i];
          final scheduled = _scheduledCount(shift.id, day);
          final pending = _pendingCountForShiftDay(shift.id, day);
          final total = scheduled + pending;
          final (_, maxForDay) = quota != null
              ? StaffingQuotaUtils.limitsForDate(quota, day)
              : (0, 0);
          final isToday = day.year == today.year &&
              day.month == today.month &&
              day.day == today.day;
          final isSunday = i == 6;

          Color dotColor;
          if (quota != null) {
            dotColor = _getQuotaColor(total, quota, day);
          } else {
            dotColor = scheduled > 0
                ? SboxColors.success
                : SboxColors.slate200;
          }

          return Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
              decoration: BoxDecoration(
                color: isToday
                    ? HrmPageChrome.primaryNavy.withValues(alpha: 0.08)
                    : dotColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isToday
                      ? HrmPageChrome.primaryNavy.withValues(alpha: 0.4)
                      : dotColor.withValues(alpha: 0.25),
                  width: isToday ? 1.5 : 1,
                ),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(trWeekday(i + 1),
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: isToday
                          ? HrmPageChrome.primaryNavy
                          : isSunday
                              ? SboxColors.danger
                              : SboxColors.slate500,
                    )),
                Text(tr(dateFormat.format(day)),
                    style: TextStyle(
                        fontSize: 9,
                        color: isToday
                            ? HrmPageChrome.primaryNavy
                            : SboxColors.slate400)),
                const SizedBox(height: 4),
                Text(
                  tr(quota != null && maxForDay > 0
                      ? '$total/$maxForDay'
                      : '$scheduled'),
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: dotColor),
                ),
                if (quota != null && maxForDay > 0) ...[
                  const SizedBox(height: 3),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: SizedBox(
                      height: 4,
                      child: LinearProgressIndicator(
                        value: (total / maxForDay).clamp(0.0, 1.0),
                        backgroundColor: SboxColors.slate200,
                        valueColor: AlwaysStoppedAnimation(dotColor),
                      ),
                    ),
                  ),
                ],
                if (pending > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(tr('+$pending'),
                        style: const TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: HrmPageChrome.chipLight)),
                  ),
              ]),
            ),
          );
        }),
      ),
    );
  }

  // === MOBILE: Per-day sections ===
  List<Widget> _buildMobileDaySections(Shift shift, List<DateTime> days,
      Map<String, dynamic>? quota, int maxEmp, int minEmp, int warnThreshold) {
    final widgets = <Widget>[];
    final dateFormat = DateFormat('dd/MM');
    final today = DateTime.now();

    for (int i = 0; i < 7; i++) {
      final day = days[i];
      final regs = _regsForShiftDay(shift.id, day);
      final scheduled = _scheduledCount(shift.id, day);
      final pending = regs
          .where((r) => r.status == ScheduleRegistrationStatus.pending)
          .toList();
      final isToday = day.year == today.year &&
          day.month == today.month &&
          day.day == today.day;

      if (regs.isEmpty && scheduled == 0) continue;

      final projected = scheduled + pending.length;
      final (_, maxForDay) = quota != null
          ? StaffingQuotaUtils.limitsForDate(quota, day)
          : (0, 0);
      final overQuota =
          quota != null && maxForDay > 0 && projected > maxForDay;

      widgets.add(Container(
        decoration: BoxDecoration(
          border: const Border(bottom: BorderSide(color: SboxColors.slate100)),
          color:
              isToday ? HrmPageChrome.primaryNavy.withValues(alpha: 0.03) : null,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Day header with quota bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: isToday
                  ? HrmPageChrome.primaryNavy.withValues(alpha: 0.05)
                  : SboxColors.slate50,
              border:
                  const Border(bottom: BorderSide(color: SboxColors.slate100)),
            ),
            child: Row(children: [
              Text('${i == 6 ? tr('Chủ nhật') : trWeekday(i + 1, long: true)} ${dateFormat.format(day)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isToday
                        ? HrmPageChrome.primaryNavy
                        : SboxColors.slate900,
                  )),
              const Spacer(),
              if (quota != null && maxForDay > 0) ...[
                _buildMiniQuotaChip(projected, quota, day),
                const SizedBox(width: 6),
              ],
              if (pending.isNotEmpty)
                _buildCountBadge(
                    '${pending.length} chờ', HrmPageChrome.chipLight),
              if (pending.length > 1 && _canApprove) ...[
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => _approveAllForShift(pending),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                        color: HrmPageChrome.primaryNavy,
                        borderRadius: BorderRadius.circular(6)),
                    child: Text(tr('Duyệt'),
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ]),
          ),
          // Over-quota warning
          if (overQuota)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: SboxColors.danger.withValues(alpha: 0.08),
              child: Row(children: [
                const Icon(Icons.warning_amber_rounded,
                    size: 14, color: SboxColors.danger),
                const SizedBox(width: 6),
                Expanded(
                    child: Text(tr('Nếu duyệt hết: $projected/$maxEmp → vượt ${projected - maxEmp} người'),
                  style: const TextStyle(
                      fontSize: 11,
                      color: SboxColors.danger,
                      fontWeight: FontWeight.w500),
                )),
              ]),
            ),
          // Employee rows
          ...regs.map((reg) {
            final emp = _findEmployee(reg.employeeUserId);
            return _buildRegRow(reg, emp);
          }),
          // Người được xếp lịch trực tiếp (không qua đăng ký) — trước đây ngày chỉ có tiêu đề, trống trơn.
          ..._directSchedules(shift.id, day, regs).map(_buildScheduledRow),
        ]),
      ));
    }
    return widgets;
  }

  List<WorkSchedule> _directSchedules(
      String? shiftId, DateTime day, List<ScheduleRegistration> regs) {
    if (shiftId == null) return const [];
    final dateStr = DateFormat('yyyy-MM-dd').format(day);
    final registered = regs.map((r) => r.employeeUserId).toSet();
    return _schedules
        .where((s) =>
            s.shiftId == shiftId &&
            !s.isDayOff &&
            DateFormat('yyyy-MM-dd').format(s.date) == dateStr &&
            !registered.contains(s.employeeUserId))
        .toList();
  }

  Widget _buildScheduledRow(WorkSchedule s) {
    final emp = _findEmployee(s.employeeUserId);
    // Hồ sơ NV trước («Họ Tên»); employeeName của lịch đảo thứ tự («Bảy Nhân viên QA»).
    final empName = '${emp.lastName} ${emp.firstName}'.trim();
    final name = empName.isNotEmpty ? empName : s.employeeName;
    final code = s.employeeCode.trim().isNotEmpty ? s.employeeCode : emp.employeeCode;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(children: [
        const Icon(Icons.event_available, size: 18, color: SboxColors.success),
        const SizedBox(width: 8),
        Expanded(
          child: Text(name.isEmpty ? code : name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: SboxColors.slate900)),
        ),
        Text(tr('Đã xếp lịch'),
            style: const TextStyle(fontSize: 11, color: SboxColors.success, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _buildMiniQuotaChip(
      int count, Map<String, dynamic> quota, DateTime date) {
    final (_, maxForDay) = StaffingQuotaUtils.limitsForDate(quota, date);
    final color = _getQuotaColor(count, quota, date);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(tr('$count/$maxForDay'),
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.bold, color: color)),
    );
  }

  Widget _buildRegRow(ScheduleRegistration reg, Employee employee) {
    final dateStr = trDate('EEE dd/MM', reg.date);
    Color statusBg, statusText;
    IconData statusIcon;
    String statusLabel;
    switch (reg.status) {
      case ScheduleRegistrationStatus.approved:
        statusBg = SboxColors.success.withValues(alpha: 0.08);
        statusText = SboxColors.success;
        statusIcon = Icons.check_circle;
        statusLabel = 'Đã duyệt';
        break;
      case ScheduleRegistrationStatus.rejected:
        statusBg = SboxColors.danger.withValues(alpha: 0.08);
        statusText = SboxColors.danger;
        statusIcon = Icons.cancel;
        statusLabel = 'Từ chối';
        break;
      default:
        statusBg = HrmPageChrome.chipLight.withValues(alpha: 0.08);
        statusText = HrmPageChrome.chipLight;
        statusIcon = Icons.hourglass_empty;
        statusLabel = 'Chờ duyệt';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: SboxColors.slate100))),
      child: Row(children: [
        CircleAvatar(
          radius: 14,
          backgroundColor: HrmPageChrome.primaryNavy,
          child: Text(
            tr(employee.firstName.isNotEmpty
                ? employee.firstName[0].toUpperCase()
                : '?'),
            style: const TextStyle(
                color: Colors.white, fontWeight: FontWeight.bold, fontSize: 10),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(trName(employee.fullName),
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: SboxColors.slate900)),
          Row(children: [
            if (MediaQuery.sizeOf(context).width >= 768) Text(tr(employee.employeeCode),
                style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
            if (reg.isDayOff) ...[
              const SizedBox(width: 6),
              Text(tr('• $dateStr'),
                  style:
                      const TextStyle(fontSize: 11, color: SboxColors.slate500)),
            ],
            if (reg.note != null && reg.note!.isNotEmpty) ...[
              const SizedBox(width: 6),
              Flexible(
                  child: Text('• ${trLabel(reg.note!)}',
                      style: const TextStyle(
                          fontSize: 11,
                          color: SboxColors.slate400,
                          fontStyle: FontStyle.italic),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis)),
            ],
          ]),
        ])),
        const SizedBox(width: 6),
        if (reg.status == ScheduleRegistrationStatus.pending)
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (_canApprove) ...[
              _actionIcon(Icons.check, SboxColors.success,
                  () => _approveRegistration(reg.id), 'Duyệt'),
              const SizedBox(width: 5),
              _actionIcon(Icons.close, SboxColors.danger,
                  () => _rejectRegistration(reg.id), 'Từ chối'),
            ],
            if (_canDelete) ...[
              const SizedBox(width: 5),
              _actionIcon(Icons.delete_outline, SboxColors.slate500,
                  () => _deleteRegistration(reg.id), 'Xóa'),
            ],
          ])
        else
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                  color: statusBg, borderRadius: BorderRadius.circular(6)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(statusIcon, size: 12, color: statusText),
                const SizedBox(width: 3),
                Text(tr(statusLabel),
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: statusText)),
              ]),
            ),
            if (_canApprove) ...[
              const SizedBox(width: 5),
              _actionIcon(Icons.undo, HrmPageChrome.chipLight,
                  () => _undoRegistrationApproval(reg.id), 'Hoàn duyệt')
            ],
            if (_canDelete) ...[
              const SizedBox(width: 5),
              _actionIcon(Icons.delete_outline, SboxColors.danger,
                  () => _deleteRegistration(reg.id), 'Xóa')
            ],
          ]),
      ]),
    );
  }

  // === DESKTOP: Shift table matrix ===
  Widget _buildDesktopShiftTable(Shift shift, List<DateTime> days,
      Map<String, dynamic>? quota, int maxEmp, int warnThreshold) {
    final dateFormat = DateFormat('d/M');
    final today = DateTime.now();

    final visibleRegs = _filteredRegistrations;
    // Collect unique employees for this shift
    final Set<String> employeeIds = {};
    for (var reg in visibleRegs.where((r) => r.shiftId == shift.id)) {
      employeeIds.add(reg.employeeUserId);
    }
    final employees = employeeIds.map((id) => _findEmployee(id)).toList();
    if (employees.isEmpty) return const SizedBox.shrink();

    // Build lookup: empId_dateKey → ScheduleRegistration
    final Map<String, ScheduleRegistration> regLookup = {};
    for (var reg in visibleRegs.where((r) => r.shiftId == shift.id)) {
      regLookup[
              '${reg.employeeUserId}_${DateFormat('yyyy-MM-dd').format(reg.date)}'] =
          reg;
    }

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Table(
        border: TableBorder.all(
            color: SboxColors.slate200,
            width: 1,
            borderRadius: BorderRadius.circular(10)),
        columnWidths: {
          0: const FlexColumnWidth(2.2),
          for (int i = 1; i <= 7; i++) i: const FlexColumnWidth(1),
          8: const FlexColumnWidth(1.3)
        },
        children: [
          // HEADER ROW with quota indicators
          TableRow(
            decoration: const BoxDecoration(color: SboxColors.slate100),
            children: [
              _buildTableHeaderCell('NHÂN VIÊN'),
              ...List.generate(7, (i) {
                final day = days[i];
                final isToday = day.year == today.year &&
                    day.month == today.month &&
                    day.day == today.day;
                final isSunday = i == 6;
                final scheduled = _scheduledCount(shift.id, day);
                final pending = _pendingCountForShiftDay(shift.id, day);
                final total = scheduled + pending;
                final (_, maxForDay) = quota != null
                    ? StaffingQuotaUtils.limitsForDate(quota, day)
                    : (0, 0);
                final qColor = quota != null
                    ? _getQuotaColor(total, quota, day)
                    : SboxColors.slate500;

                return TableCell(
                    child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                  decoration: isToday
                      ? BoxDecoration(
                          color:
                              HrmPageChrome.primaryNavy.withValues(alpha: 0.08))
                      : null,
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(trWeekday(i + 1, long: true).toUpperCase(),
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isToday
                                    ? HrmPageChrome.primaryNavy
                                    : isSunday
                                        ? SboxColors.danger
                                        : SboxColors.slate500)),
                        Text(tr(dateFormat.format(day)),
                            style: TextStyle(
                                fontSize: 9,
                                color: isToday
                                    ? HrmPageChrome.primaryNavy
                                    : SboxColors.slate400)),
                        const SizedBox(height: 4),
                        // Quota chip
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: qColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            tr(quota != null && maxForDay > 0
                                ? '$total/$maxForDay'
                                : '$scheduled'),
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: qColor),
                          ),
                        ),
                        if (pending > 0)
                          Text(tr('+$pending chờ'),
                              style: const TextStyle(
                                  fontSize: 8,
                                  color: HrmPageChrome.chipLight,
                                  fontWeight: FontWeight.w600)),
                        // Per-day batch approve button
                        if (pending > 0 && _canApprove) ...[
                          const SizedBox(height: 3),
                          InkWell(
                            onTap: () {
                              final dayRegs = visibleRegs
                                  .where((r) =>
                                      r.shiftId == shift.id &&
                                      r.status ==
                                          ScheduleRegistrationStatus.pending &&
                                      DateFormat('yyyy-MM-dd').format(r.date) ==
                                          DateFormat('yyyy-MM-dd').format(day))
                                  .toList();
                              _approveAllForShift(dayRegs);
                            },
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                  color: HrmPageChrome.primaryNavy,
                                  borderRadius: BorderRadius.circular(4)),
                              child: Text(tr('Duyệt $pending'),
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 8,
                                      fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ],
                      ]),
                ));
              }),
              _buildTableHeaderCell('TỔNG NV'),
            ],
          ),
          // EMPLOYEE ROWS
          ...employees.map((employee) {
            final empRegs = visibleRegs
                .where((r) =>
                    r.shiftId == shift.id && r.employeeUserId == employee.id)
                .toList();
            final approvedCount = empRegs
                .where((r) => r.status == ScheduleRegistrationStatus.approved)
                .length;
            final pendingCount = empRegs
                .where((r) => r.status == ScheduleRegistrationStatus.pending)
                .length;

            return TableRow(children: [
              _buildEmployeeNameCell(employee),
              ...List.generate(7, (dayIdx) {
                final dateKey = DateFormat('yyyy-MM-dd').format(days[dayIdx]);
                final key = '${employee.id}_$dateKey';
                final keyAlt = '${_effectiveUserId(employee)}_$dateKey';
                final reg = regLookup[key] ?? regLookup[keyAlt];
                return _buildDesktopGridCell(reg);
              }),
              // Employee total column
              TableCell(
                verticalAlignment: TableCellVerticalAlignment.middle,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (approvedCount > 0)
                      Text(tr('$approvedCount✓'),
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: SboxColors.success)),
                    if (pendingCount > 0)
                      Text(tr('$pendingCount⏳'),
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: HrmPageChrome.chipLight)),
                    if (approvedCount == 0 && pendingCount == 0)
                      Text(tr('-'),
                          style: TextStyle(
                              fontSize: 11, color: SboxColors.slate400)),
                  ]),
                ),
              ),
            ]);
          }),
        ],
      ),
    );
  }

  Widget _buildTableHeaderCell(String text) {
    return TableCell(
        child: Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      child: Text(tr(text),
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: SboxColors.slate500)),
    ));
  }

  Widget _buildEmployeeNameCell(Employee employee) {
    return TableCell(
      verticalAlignment: TableCellVerticalAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(children: [
          CircleAvatar(
              radius: 14,
              backgroundColor: HrmPageChrome.primaryNavy,
              child: Text(
                  tr(employee.firstName.isNotEmpty
                      ? employee.firstName[0].toUpperCase()
                      : '?'),
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 11))),
          const SizedBox(width: 8),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(trName(employee.fullName),
                    style: const TextStyle(
                        color: SboxColors.slate900,
                        fontWeight: FontWeight.w600,
                        fontSize: 12),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                if (MediaQuery.sizeOf(context).width >= 768) Text(tr(employee.employeeCode),
                    style: const TextStyle(
                        color: SboxColors.slate400, fontSize: 10)),
              ])),
        ]),
      ),
    );
  }

  Widget _buildDesktopGridCell(ScheduleRegistration? reg) {
    if (reg == null) {
      return const TableCell(
          verticalAlignment: TableCellVerticalAlignment.middle,
          child: SizedBox(height: 52));
    }

    Color bgColor, statusColor;
    IconData statusIcon;
    String tooltip;
    switch (reg.status) {
      case ScheduleRegistrationStatus.approved:
        bgColor = SboxColors.success.withValues(alpha: 0.08);
        statusColor = SboxColors.success;
        statusIcon = Icons.check_circle;
        tooltip = 'Đã duyệt';
        break;
      case ScheduleRegistrationStatus.rejected:
        bgColor = SboxColors.danger.withValues(alpha: 0.08);
        statusColor = SboxColors.danger;
        statusIcon = Icons.cancel;
        tooltip = 'Từ chối';
        break;
      default:
        bgColor = HrmPageChrome.chipLight.withValues(alpha: 0.08);
        statusColor = HrmPageChrome.chipLight;
        statusIcon = Icons.hourglass_empty;
        tooltip = 'Chờ duyệt';
    }

    return TableCell(
      verticalAlignment: TableCellVerticalAlignment.middle,
      child: Container(
        decoration: BoxDecoration(color: bgColor),
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: reg.status == ScheduleRegistrationStatus.pending
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                    if (_canApprove) ...[
                      Tooltip(
                          message: tr('Duyệt'),
                          child: InkWell(
                              onTap: () => _approveRegistration(reg.id),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                      color: SboxColors.success,
                                      borderRadius: BorderRadius.circular(4)),
                                  child: const Icon(Icons.check,
                                      color: Colors.white, size: 14)))),
                      const SizedBox(width: 4),
                      Tooltip(
                          message: tr('Từ chối'),
                          child: InkWell(
                              onTap: () => _rejectRegistration(reg.id),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                      color: SboxColors.danger,
                                      borderRadius: BorderRadius.circular(4)),
                                  child: const Icon(Icons.close,
                                      color: Colors.white, size: 14)))),
                    ],
                    if (_canDelete) ...[
                      const SizedBox(width: 4),
                      Tooltip(
                          message: tr('Xóa'),
                          child: InkWell(
                              onTap: () => _deleteRegistration(reg.id),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                      color: SboxColors.slate500,
                                      borderRadius: BorderRadius.circular(4)),
                                  child: const Icon(Icons.delete_outline,
                                      color: Colors.white, size: 14)))),
                    ],
                  ])
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                    Tooltip(
                        message: tr(tooltip),
                        child: Icon(statusIcon, color: statusColor, size: 18)),
                    if (_canApprove) ...[
                      const SizedBox(width: 4),
                      Tooltip(
                          message: tr('Hoàn duyệt'),
                          child: InkWell(
                              onTap: () => _undoRegistrationApproval(reg.id),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                      color: HrmPageChrome.chipLight,
                                      borderRadius: BorderRadius.circular(4)),
                                  child: const Icon(Icons.undo,
                                      color: Colors.white, size: 12)))),
                    ],
                    if (_canDelete) ...[
                      const SizedBox(width: 3),
                      Tooltip(
                          message: tr('Xóa'),
                          child: InkWell(
                              onTap: () => _deleteRegistration(reg.id),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                      color: SboxColors.danger,
                                      borderRadius: BorderRadius.circular(4)),
                                  child: const Icon(Icons.delete_outline,
                                      color: Colors.white, size: 12)))),
                    ],
                  ]),
      ),
    );
  }

  // ==================== TAB 2: PHÂN BỔ NHÂN VIÊN ====================
  List<Employee> get _filteredEmployees {
    if (_selectedBranchId == null) return _employees;
    return _employees.where((e) => BranchFilterHelper.inBranch(e.branchId, _selectedBranchId)).toList();
  }

  // Compute employees who have NO registrations and NO schedules for selected week
  List<Employee> _getUnregisteredEmployees() {
    final registeredIds = <String>{};
    for (var reg in _registrations) {
      registeredIds.add(reg.employeeUserId);
    }
    for (var s in _schedules) {
      registeredIds.add(s.employeeUserId);
    }
    return _filteredEmployees
        .where((e) => !registeredIds.contains(_effectiveUserId(e)))
        .toList();
  }

  Widget _buildEmployeeDistributionTab() {
    final summaries = _computeEmployeeSummaries();
    final unregistered = _getUnregisteredEmployees();
    final isMobile = Responsive.isMobile(context);
    // Filter summaries to only include filtered employees
    final filteredEmpIds =
        _filteredEmployees.map((e) => _effectiveUserId(e)).toSet();
    final filteredSummaries = _selectedBranchId == null
        ? summaries
        : Map.fromEntries(summaries.entries
            .where((entry) => filteredEmpIds.contains(entry.key)));
    final sortedEntries = filteredSummaries.entries.toList()
      ..sort(
          (a, b) => a.value.scheduledShifts.compareTo(b.value.scheduledShifts));

    return Column(
      children: [
        _buildScheduleOverview(
          stats: filteredSummaries.isNotEmpty
              ? _buildStatsOverview(filteredSummaries)
              : null,
        ),
        if (unregistered.isNotEmpty) _buildUnregisteredSection(unregistered),
        if (filteredSummaries.isEmpty && unregistered.isEmpty)
          const Expanded(
              child: EmptyState(
                  icon: Icons.people,
                  title: 'Chưa có dữ liệu',
                  description:
                      'Không có đăng ký hoặc lịch làm việc trong tuần này'))
        else
          Expanded(
            child: isMobile
                ? _buildMobileEmployeeDistribution(sortedEntries)
                : _buildDesktopEmployeeDistribution(sortedEntries),
          ),
      ],
    );
  }

  // === UNREGISTERED EMPLOYEES SECTION ===
  Widget _buildUnregisteredSection(List<Employee> unregistered) {
    final labels = EmployeeLabels([for (final e in unregistered) (trName(e.fullName), e.employeeCode)]);
    final isMobile = Responsive.isMobile(context);
    final weekEnd = _selectedWeekStart.add(const Duration(days: 6));
    final dateFormat = DateFormat('dd/MM');

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border:
            Border.all(color: SboxColors.danger.withValues(alpha: 0.3)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 2))
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Header
        Container(
          padding: EdgeInsets.all(isMobile ? 12 : 16),
          decoration: const BoxDecoration(
            color: SboxColors.dangerSoft,
            borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
          ),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.danger : SboxColors.danger.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.warning_amber_rounded,
                  color: SboxColors.isBoss ? Colors.white : SboxColors.danger, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(tr('Chưa đăng ký lịch (${unregistered.length})'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: SboxColors.danger)),
                  Text(tr('Tuần ${dateFormat.format(_selectedWeekStart)} - ${dateFormat.format(weekEnd)}'),
                      style: const TextStyle(
                          fontSize: 11, color: SboxColors.slate500)),
                ])),
            FilledButton.icon(
              onPressed: () => _sendReminderToAll(unregistered),
              icon: const Icon(Icons.notifications_active, size: 16),
              label: Text(tr(isMobile ? 'Nhắc tất cả' : 'Gửi nhắc nhở tất cả'),
                  style: const TextStyle(fontSize: 12)),
              style: ElevatedButton.styleFrom(
                backgroundColor: SboxColors.danger,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
              ),
            ),
          ]),
        ),
        // Employee list
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children:
                unregistered.map((emp) => _buildUnregisteredChip(emp, labels)).toList(),
          ),
        ),
      ]),
    );
  }

  Widget _buildUnregisteredChip(Employee emp, EmployeeLabels labels) {
    return GestureDetector(
      onTap: () => _sendReminderToEmployee(emp),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: SboxColors.dangerSoft,
          borderRadius: BorderRadius.circular(20),
          border:
              Border.all(color: SboxColors.danger.withValues(alpha: 0.3)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: SboxColors.danger.withValues(alpha: 0.15),
            child: Text(
              tr(emp.firstName.isNotEmpty ? emp.firstName[0].toUpperCase() : '?'),
              style: const TextStyle(
                  color: SboxColors.danger,
                  fontWeight: FontWeight.bold,
                  fontSize: 10),
            ),
          ),
          const SizedBox(width: 6),
          // Người trùng tên mới kèm mã (trước 2 chip «Ngân QA Thu» giống hệt).
          Flexible(child: Text(labels.of(trName(emp.fullName), emp.employeeCode),
              maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: SboxColors.slate900))),
          const SizedBox(width: 4),
          const Icon(Icons.notifications_none,
              size: 14, color: SboxColors.danger),
        ]),
      ),
    );
  }

  // === SEND REMINDER ===
  Future<void> _sendReminderToAll(List<Employee> employees) async {
    final confirmed = await _showConfirmDialog(
      'Gửi nhắc nhở',
      'Gửi thông báo nhắc nhở đăng ký lịch đến ${employees.length} nhân viên?',
      'Gửi nhắc nhở',
      SboxColors.danger,
    );
    if (confirmed != true) return;

    setState(() => _isLoading = true);
    try {
      final fromDate = _selectedWeekStart;
      final toDate = _selectedWeekStart.add(const Duration(days: 6));
      final result = await _apiService.sendScheduleReminder({
        'fromDate': fromDate.toIso8601String(),
        'toDate': toDate.toIso8601String(),
        'employeeUserIds': employees.map((e) => _effectiveUserId(e)).toList(),
      });
      if (mounted) {
        if (result['isSuccess'] == true) {
          final count = result['data'] ?? employees.length;
          appNotification.showSuccess(
              title: 'Đã gửi nhắc nhở',
              message: tr('Đã gửi thông báo đến $count nhân viên yêu cầu đăng ký lịch'));
        } else {
          appNotification.showError(
              title: 'Không gửi được lời nhắc',
              message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không gửi được lời nhắc', message: AppErrorUtils.userMessage(e));
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _sendReminderToEmployee(Employee emp) async {
    final confirmed = await _showConfirmDialog(
      'Gửi nhắc nhở',
      'Gửi thông báo nhắc nhở đăng ký lịch đến ${emp.fullName}?',
      'Gửi',
      SboxColors.danger,
    );
    if (confirmed != true) return;

    try {
      final fromDate = _selectedWeekStart;
      final toDate = _selectedWeekStart.add(const Duration(days: 6));
      final result = await _apiService.sendScheduleReminder({
        'fromDate': fromDate.toIso8601String(),
        'toDate': toDate.toIso8601String(),
        'employeeUserIds': [_effectiveUserId(emp)],
      });
      if (mounted) {
        if (result['isSuccess'] == true) {
          appNotification.showSuccess(
              title: 'Đã gửi', message: tr('Đã gửi nhắc nhở đến ${emp.fullName}'));
        } else {
          appNotification.showError(
              title: 'Không gửi được lời nhắc',
              message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không gửi được lời nhắc', message: AppErrorUtils.userMessage(e));
    }
  }

  Widget _buildStatsOverview(Map<String, _EmployeeSummary> summaries) {
    final values = summaries.values.toList();
    final totalRegs = values.fold<int>(0, (sum, s) => sum + s.totalRegistered);
    final totalApproved = values.fold<int>(0, (sum, s) => sum + s.approved);
    final totalPending = values.fold<int>(0, (sum, s) => sum + s.pending);
    final totalRejected = values.fold<int>(0, (sum, s) => sum + s.rejected);
    final scheduledValues = values.map((s) => s.scheduledShifts).toList();
    final avgScheduled = values.isNotEmpty
        ? scheduledValues.reduce((a, b) => a + b) / values.length
        : 0.0;
    final maxScheduled =
        scheduledValues.isNotEmpty ? scheduledValues.reduce(max) : 0;
    final minScheduled =
        scheduledValues.isNotEmpty ? scheduledValues.reduce(min) : 0;

    final empMax = maxScheduled > 0
        ? values
            .where((s) => s.scheduledShifts == maxScheduled)
            .map((s) => _findEmployee(s.employeeId).fullName)
            .join(', ')
        : '-';
    final empMin = values
        .where((s) => s.scheduledShifts == minScheduled)
        .map((s) => _findEmployee(s.employeeId).fullName)
        .join(', ');

    final isMobile = Responsive.isMobile(context);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: EdgeInsets.all(isMobile ? 12 : 16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            colors: [HrmPageChrome.primaryNavy, (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF2D5986))]),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
              color: HrmPageChrome.primaryNavy.withValues(alpha: 0.2),
              blurRadius: 10,
              offset: const Offset(0, 4))
        ],
      ),
      child: Column(
        children: [
          // Top row: key metrics
          Row(children: [
            _statBox('Tổng ĐK', '$totalRegs', Colors.white),
            _statBox('Đã duyệt', '$totalApproved', SboxColors.success),
            _statBox('Chờ duyệt', '$totalPending', HrmPageChrome.chipLight),
            _statBox('Từ chối', '$totalRejected', SboxColors.danger),
          ]),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: isMobile
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                        Text(tr('📊 Trung bình: ${avgScheduled.toStringAsFixed(1).replaceAll('.', ',')} ca/nhân viên'),
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text(tr('⬆ Nhiều nhất: $empMax ($maxScheduled ca)'),
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11)),
                        Text(tr('⬇ Ít nhất: $empMin ($minScheduled ca)'),
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11)),
                        if (maxScheduled - minScheduled > 3)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                  color: SboxColors.danger
                                      .withValues(alpha: 0.3),
                                  borderRadius: BorderRadius.circular(6)),
                              child: Text(tr('⚠ Chênh lệch lớn - cần cân bằng lại phân ca'),
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600)),
                            ),
                          ),
                      ])
                : Row(children: [
                    Expanded(
                        child: Text(
                            tr('📊 TB: ${avgScheduled.toStringAsFixed(1).replaceAll('.', ',')} ca/NV'),
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600))),
                    Expanded(
                        child: Text(tr('⬆ Nhiều nhất: $empMax ($maxScheduled ca)'),
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11))),
                    Expanded(
                        child: Text(tr('⬇ Ít nhất: $empMin ($minScheduled ca)'),
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11))),
                    if (maxScheduled - minScheduled > 3)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                            color:
                                SboxColors.danger.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(6)),
                        child: Text(tr('⚠ Mất cân bằng'),
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600)),
                      ),
                  ]),
          ),
        ],
      ),
    );
  }

  Widget _statBox(String label, String value, Color valueColor) {
    return Expanded(
        child: Column(children: [
      Text(tr(value),
          style: TextStyle(
              color: valueColor, fontSize: 20, fontWeight: FontWeight.bold)),
      Text(tr(label),
          style: TextStyle(
              color: Colors.white.withValues(alpha: 0.7), fontSize: 11)),
    ]));
  }

  Widget _buildMobileEmployeeDistribution(
      List<MapEntry<String, _EmployeeSummary>> entries) {
    final values = entries.map((e) => e.value).toList();
    final avgScheduled = values.isNotEmpty
        ? values.fold<int>(0, (s, v) => s + v.scheduledShifts) / values.length
        : 0.0;
    final maxScheduled = values.isNotEmpty
        ? values.map((s) => s.scheduledShifts).reduce(max)
        : 1;

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final emp = _findEmployee(entry.key);
        final summary = entry.value;
        return _buildMobileEmployeeCard(
            emp, summary, avgScheduled, maxScheduled);
      },
    );
  }

  Widget _buildMobileEmployeeCard(Employee emp, _EmployeeSummary summary,
      double avgScheduled, int maxScheduled) {
    final isUnder =
        summary.scheduledShifts < avgScheduled - 1.5 && summary.pending > 0;
    final isOver = summary.scheduledShifts > avgScheduled + 1.5;
    final isZero = summary.scheduledShifts == 0 && summary.totalRegistered > 0;
    final barRatio =
        maxScheduled > 0 ? summary.scheduledShifts / maxScheduled : 0.0;

    Color borderColor = SboxColors.slate200;
    String? warningText;
    if (isZero) {
      borderColor = SboxColors.danger;
      warningText = '⚠ Chưa được xếp ca nào';
    } else if (isUnder) {
      borderColor = HrmPageChrome.chipLight;
      warningText = '⚠ Ít ca hơn trung bình';
    } else if (isOver) {
      borderColor = SboxColors.brand500;
      warningText = '📌 Nhiều ca hơn trung bình';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: borderColor, width: isZero || isUnder || isOver ? 1.5 : 1),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 6,
              offset: const Offset(0, 2))
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: HrmPageChrome.primaryNavy,
            child: Text(
                tr(emp.firstName.isNotEmpty ? emp.firstName[0].toUpperCase() : '?'),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14)),
          ),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(trName(emp.fullName),
                    style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: SboxColors.slate900)),
                if (MediaQuery.sizeOf(context).width >= 768) Text(tr(emp.employeeCode),
                    style: const TextStyle(
                        fontSize: 11, color: SboxColors.slate400)),
              ])),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: isZero
                  ? SboxColors.danger.withValues(alpha: 0.1)
                  : HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(tr('${summary.scheduledShifts} ca'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: isZero
                      ? SboxColors.danger
                      : HrmPageChrome.primaryNavy,
                )),
          ),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            height: 6,
            child: LinearProgressIndicator(
              value: barRatio.clamp(0.0, 1.0),
              backgroundColor: SboxColors.slate200,
              valueColor: AlwaysStoppedAnimation(isZero
                  ? SboxColors.danger
                  : isUnder
                      ? HrmPageChrome.chipLight
                      : isOver
                          ? SboxColors.brand500
                          : SboxColors.success),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          _miniCountChip(
              '${summary.totalRegistered} ĐK', SboxColors.slate500),
          const SizedBox(width: 6),
          _miniCountChip('${summary.approved} duyệt', SboxColors.success),
          const SizedBox(width: 6),
          _miniCountChip('${summary.pending} chờ', HrmPageChrome.chipLight),
          if (summary.rejected > 0) ...[
            const SizedBox(width: 6),
            _miniCountChip(trAs('${summary.rejected} TC', '${summary.rejected} từ chối'), SboxColors.danger),
          ],
        ]),
        if (warningText != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(tr(warningText),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: borderColor)),
          ),
      ]),
    );
  }

  Widget _miniCountChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(6)),
      child: Text(tr(text),
          style: TextStyle(
              fontSize: 10, fontWeight: FontWeight.w600, color: color)),
    );
  }

  Widget _buildDesktopEmployeeDistribution(
      List<MapEntry<String, _EmployeeSummary>> entries) {
    final values = entries.map((e) => e.value).toList();
    final avgScheduled = values.isNotEmpty
        ? values.fold<int>(0, (s, v) => s + v.scheduledShifts) / values.length
        : 0.0;
    final maxBar = values.isNotEmpty
        ? values.map((s) => s.scheduledShifts).reduce(max)
        : 1;

    return AppTableScroll(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 2))
          ],
        ),
        child: DataTable(
          headingRowColor: WidgetStateProperty.all(SboxColors.slate100),
          dataRowColor: WidgetStateProperty.all(Colors.white),
          border: TableBorder.all(color: SboxColors.slate100, width: 1),
          columns: [
            DataColumn(
                label: Text(tr('NHÂN VIÊN'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
            DataColumn(
                label: Text(tr('CA ĐÃ XẾP'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                numeric: true),
            DataColumn(
                label: Text(tr('PHÂN BỔ'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
            DataColumn(
                label: Text(tr('TỔNG ĐK'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                numeric: true),
            DataColumn(
                label: Text(tr('DUYỆT'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                numeric: true),
            DataColumn(
                label: Text(tr('CHỜ'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                numeric: true),
            DataColumn(
                label: Text(tr('TỪ CHỐI'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                numeric: true),
            DataColumn(
                label: Text(tr('TRẠNG THÁI'),
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
          ],
          rows: entries.map((entry) {
            final emp = _findEmployee(entry.key);
            final s = entry.value;
            final isZero = s.scheduledShifts == 0 && s.totalRegistered > 0;
            final isUnder =
                s.scheduledShifts < avgScheduled - 1.5 && s.pending > 0;
            final isOver = s.scheduledShifts > avgScheduled + 1.5;
            final barRatio = maxBar > 0 ? s.scheduledShifts / maxBar : 0.0;

            Color barColor = SboxColors.success;
            if (isZero) {
              barColor = SboxColors.danger;
            } else if (isUnder) {
              barColor = HrmPageChrome.chipLight;
            } else if (isOver) {
              barColor = SboxColors.brand500;
            }

            String statusText = '✅ Bình thường';
            Color statusColor = SboxColors.success;
            if (isZero) {
              statusText = '🔴 Chưa xếp ca';
              statusColor = SboxColors.danger;
            } else if (isUnder) {
              statusText = '🟡 Ít ca';
              statusColor = HrmPageChrome.chipLight;
            } else if (isOver) {
              statusText = '🔵 Nhiều ca';
              statusColor = SboxColors.brand500;
            }

            return DataRow(
              color: isZero
                  ? WidgetStateProperty.all(
                      SboxColors.danger.withValues(alpha: 0.04))
                  : null,
              cells: [
                DataCell(Row(mainAxisSize: MainAxisSize.min, children: [
                  CircleAvatar(
                      radius: 14,
                      backgroundColor: HrmPageChrome.primaryNavy,
                      child: Text(
                          tr(emp.firstName.isNotEmpty
                              ? emp.firstName[0].toUpperCase()
                              : '?'),
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 11))),
                  const SizedBox(width: 8),
                  Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(trName(emp.fullName),
                            style: const TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 12)),
                        if (MediaQuery.sizeOf(context).width >= 768) Text(tr(emp.employeeCode),
                            style: const TextStyle(
                                color: SboxColors.slate400, fontSize: 10)),
                      ]),
                ])),
                DataCell(Text(tr('${s.scheduledShifts}'),
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: barColor))),
                DataCell(SizedBox(
                    width: 120,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox(
                          height: 8,
                          child: LinearProgressIndicator(
                            value: barRatio.clamp(0.0, 1.0),
                            backgroundColor: SboxColors.slate200,
                            valueColor: AlwaysStoppedAnimation(barColor),
                          )),
                    ))),
                DataCell(Text(tr('${s.totalRegistered}'),
                    style: const TextStyle(fontSize: 13))),
                DataCell(Text(tr('${s.approved}'),
                    style: const TextStyle(
                        fontSize: 13,
                        color: SboxColors.success,
                        fontWeight: FontWeight.w600))),
                DataCell(Text(tr('${s.pending}'),
                    style: TextStyle(
                        fontSize: 13,
                        color: s.pending > 0
                            ? HrmPageChrome.chipLight
                            : SboxColors.slate400,
                        fontWeight: s.pending > 0
                            ? FontWeight.w600
                            : FontWeight.normal))),
                DataCell(Text(tr('${s.rejected}'),
                    style: TextStyle(
                        fontSize: 13,
                        color: s.rejected > 0
                            ? SboxColors.danger
                            : SboxColors.slate400))),
                DataCell(Text(tr(statusText),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: statusColor))),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }

  // ==================== SHARED WIDGETS ====================
  Widget _actionIcon(
      IconData icon, Color color, VoidCallback onTap, String tooltip) {
    return Tooltip(
      message: tr(tooltip),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
              color: color, borderRadius: BorderRadius.circular(6)),
          child: Icon(icon, color: Colors.white, size: 16),
        ),
      ),
    );
  }

  Widget _batchBtn(String label, IconData icon, Color color, VoidCallback onTap,
      {bool filled = false}) {
    if (filled) {
      return FilledButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 14),
        label: Text(tr(label), style: const TextStyle(fontSize: 11)),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          minimumSize: Size.zero,
        ),
      );
    }
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 14),
      label: Text(tr(label), style: const TextStyle(fontSize: 11)),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        side: BorderSide(color: color),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: Size.zero,
      ),
    );
  }

  Widget _buildCountBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(14)),
      child: Text(tr(label),
          style: TextStyle(
              color: color, fontWeight: FontWeight.bold, fontSize: 11)),
    );
  }

  // ==================== APPROVAL ACTIONS ====================
  Future<void> _approveRegistration(String regId) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận duyệt',
        'Bạn có chắc chắn muốn duyệt đăng ký này?',
        'Duyệt',
        HrmPageChrome.primaryNavy);
    if (confirmed != true) return;
    try {
      final result = await _apiService
          .approveScheduleRegistration(regId, {'isApproved': true});
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        final data = result['data'];
        if (data is Map) {
          setState(() => _mergeRegistrationUpdate(data));
        }
        final message = data is Map<String, dynamic>
            ? _registrationApprovalMessage(data, approved: true)
            : 'Đã duyệt đăng ký';
        appNotification.showSuccess(title: 'Duyệt đăng ký', message: message);
        await Future.wait([_loadSchedules(), _loadRegistrations()]);
      } else {
        appNotification.showError(
            title: 'Không duyệt được đăng ký',
            message: result['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không duyệt được đăng ký', message: AppErrorUtils.userMessage(e));
    }
  }

  Future<void> _rejectRegistration(String regId) async {
    final reasonController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Từ chối đăng ký'),
            style: TextStyle(
                color: SboxColors.slate900, fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Bạn có chắc chắn muốn từ chối đăng ký này?')),
          const SizedBox(height: 12),
          TextField(
              controller: reasonController,
              decoration: InputDecoration(
                labelText: tr('Lý do từ chối'),
                hintText: tr('Nhập lý do...'),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              maxLines: 2),
        ])),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('Hủy'),
                  style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                  backgroundColor: SboxColors.danger),
              child: Text(tr('Từ chối'))),
        ],
      ),
    );
    if (confirmed != true) {
      reasonController.dispose();
      return;
    }
    final reason = reasonController.text.trim().isNotEmpty
        ? reasonController.text.trim()
        : 'Từ chối bởi quản lý';
    reasonController.dispose();
    try {
      final result = await _apiService.approveScheduleRegistration(
          regId, {'isApproved': false, 'rejectionReason': reason});
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        final data = result['data'];
        if (data is Map) {
          setState(() => _mergeRegistrationUpdate(data));
        }
        appNotification.showWarning(
            title: 'Từ chối đăng ký', message: tr('Đã từ chối đăng ký'));
        await Future.wait([_loadSchedules(), _loadRegistrations()]);
      } else {
        appNotification.showError(
            title: 'Không từ chối được đăng ký',
            message: result['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không từ chối được đăng ký', message: AppErrorUtils.userMessage(e));
    }
  }

  Future<void> _undoRegistrationApproval(String regId) async {
    try {
      final result = await _apiService.undoScheduleRegistrationApproval(regId);
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        final data = result['data'];
        if (data is Map) {
          setState(() => _mergeRegistrationUpdate(data));
        }
        appNotification.showSuccess(
            title: 'Hoàn duyệt', message: tr('Đã hoàn duyệt đăng ký'));
        await Future.wait([_loadSchedules(), _loadRegistrations()]);
      } else {
        appNotification.showError(
            title: 'Không hoàn duyệt được đăng ký',
            message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không hoàn duyệt được đăng ký', message: AppErrorUtils.userMessage(e));
    }
  }

  Future<void> _deleteRegistration(String regId) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận xóa',
        'Bạn có chắc chắn muốn xóa đăng ký này?',
        'Xóa',
        SboxColors.danger);
    if (confirmed != true) return;
    try {
      final result = await _apiService.deleteScheduleRegistration(regId);
      if (mounted) {
        if (result['isSuccess'] == true) {
          appNotification.showSuccess(
              title: 'Xóa đăng ký', message: tr('Đã xóa đăng ký thành công'));
        } else {
          appNotification.showError(
              title: 'Không xóa được đăng ký',
              message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
      await Future.wait([_loadSchedules(), _loadRegistrations()]);
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không xóa được đăng ký', message: AppErrorUtils.userMessage(e));
    }
  }

  // ==================== BATCH ACTIONS ====================
  Future<void> _approveAllForShift(List<ScheduleRegistration> regs) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận duyệt hàng loạt',
        'Bạn có chắc chắn muốn duyệt ${regs.length} đăng ký?',
        'Duyệt tất cả',
        HrmPageChrome.primaryNavy);
    if (confirmed != true) return;
    setState(() => _isLoading = true);
    try {
      var ok = 0;
      var fail = 0;
      String? lastError;
      for (var reg in regs) {
        final result = await _apiService
            .approveScheduleRegistration(reg.id, {'isApproved': true});
        if (result['isSuccess'] == true) {
          ok++;
          if (result['data'] is Map) {
            _mergeRegistrationUpdate(result['data']);
          }
        } else {
          fail++;
          lastError = result['message']?.toString();
        }
      }
      if (!mounted) return;
      setState(() {});
      if (fail == 0) {
        appNotification.showSuccess(
            title: 'Duyệt hàng loạt', message: tr('Đã duyệt $ok đăng ký'));
      } else if (ok == 0) {
        appNotification.showError(
            title: 'Không duyệt được đăng ký nào',
            message: lastError ?? 'Kiểm tra kết nối rồi thử lại.');
      } else {
        appNotification.showWarning(
            title: 'Duyệt một phần',
            message: tr('Thành công $ok, thất bại $fail'));
      }
      await Future.wait([_loadSchedules(), _loadRegistrations()]);
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không duyệt được đăng ký', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _rejectAllForShift(List<ScheduleRegistration> regs) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận từ chối hàng loạt',
        'Bạn có chắc chắn muốn từ chối ${regs.length} đăng ký?',
        'Từ chối tất cả',
        SboxColors.danger);
    if (confirmed != true) return;
    setState(() => _isLoading = true);
    try {
      var ok = 0;
      var fail = 0;
      String? lastError;
      for (var reg in regs) {
        final result = await _apiService.approveScheduleRegistration(reg.id,
            {'isApproved': false, 'rejectionReason': 'Từ chối hàng loạt'});
        if (result['isSuccess'] == true) {
          ok++;
          if (result['data'] is Map) {
            _mergeRegistrationUpdate(result['data']);
          }
        } else {
          fail++;
          lastError = result['message']?.toString();
        }
      }
      if (!mounted) return;
      setState(() {});
      if (fail == 0) {
        appNotification.showWarning(
            title: 'Từ chối hàng loạt', message: tr('Đã từ chối $ok đăng ký'));
      } else if (ok == 0) {
        appNotification.showError(
            title: 'Không từ chối được đăng ký nào',
            message: lastError ?? 'Kiểm tra kết nối rồi thử lại.');
      } else {
        appNotification.showWarning(
            title: 'Từ chối một phần',
            message: tr('Thành công $ok, thất bại $fail'));
      }
      await Future.wait([_loadSchedules(), _loadRegistrations()]);
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không từ chối được đăng ký', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _undoAllApprovals(List<ScheduleRegistration> regs) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận hoàn duyệt',
        'Bạn có chắc chắn muốn hoàn duyệt ${regs.length} đăng ký?',
        'Hoàn duyệt',
        HrmPageChrome.chipLight);
    if (confirmed != true) return;
    setState(() => _isLoading = true);
    try {
      var ok = 0;
      String? lastError;
      for (var reg in regs) {
        final r = await _apiService.undoScheduleRegistrationApproval(reg.id);
        if (r['isSuccess'] == true) {
          ok++;
        } else {
          lastError = r['message']?.toString();
        }
      }
      if (mounted) {
        if (ok == regs.length) {
          appNotification.showSuccess(
              title: 'Hoàn duyệt hàng loạt',
              message: tr('Đã hoàn duyệt ${regs.length} đăng ký'));
        } else {
          appNotification.showWarning(
              title: 'Hoàn duyệt một phần',
              message: tr('Thành công $ok/${regs.length}${lastError == null ? '' : ' — $lastError'}'));
        }
      }
      await Future.wait([_loadSchedules(), _loadRegistrations()]);
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không hoàn duyệt được đăng ký', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _deleteAllRegistrations(List<ScheduleRegistration> regs) async {
    final confirmed = await _showConfirmDialog(
        'Xác nhận xóa',
        'Bạn có chắc chắn muốn xóa ${regs.length} đăng ký?',
        'Xóa tất cả',
        SboxColors.danger);
    if (confirmed != true) return;
    setState(() => _isLoading = true);
    try {
      var ok = 0;
      String? lastError;
      for (var reg in regs) {
        final r = await _apiService.deleteScheduleRegistration(reg.id);
        if (r['isSuccess'] == true) {
          ok++;
        } else {
          lastError = r['message']?.toString();
        }
      }
      if (mounted) {
        if (ok == regs.length) {
          appNotification.showSuccess(
              title: 'Xóa hàng loạt', message: tr('Đã xóa ${regs.length} đăng ký'));
        } else {
          appNotification.showWarning(
              title: 'Xóa một phần',
              message: tr('Thành công $ok/${regs.length}${lastError == null ? '' : ' — $lastError'}'));
        }
      }
      await Future.wait([_loadSchedules(), _loadRegistrations()]);
    } catch (e) {
      if (mounted) appNotification.showError(title: 'Không xóa được đăng ký', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ==================== DIALOGS ====================
  Future<bool?> _showConfirmDialog(
      String title, String content, String confirmText, Color confirmColor) {
    return showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr(title),
            style: const TextStyle(
                color: SboxColors.slate900, fontWeight: FontWeight.bold)),
        content: Text(tr(content)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('Hủy'),
                  style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(backgroundColor: confirmColor),
              child: Text(tr(confirmText))),
        ],
      ),
    );
  }
}
