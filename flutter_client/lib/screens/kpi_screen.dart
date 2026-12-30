import '../widgets/export_file_icon.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import '../utils/app_error_utils.dart';
import '../utils/file_saver.dart' as file_saver;
import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:file_picker/file_picker.dart';
import 'package:excel/excel.dart' as excel_lib;
import '../utils/excel_report_builder.dart';
import '../utils/report_screen_helpers.dart';
import '../services/api_service.dart';
import '../utils/number_formatter.dart';
import '../utils/responsive_helper.dart';
import '../utils/branch_filter_helper.dart';
import '../widgets/api_action.dart';
import '../widgets/hrm_responsive_list_layout.dart';
import '../widgets/notification_overlay.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/app_scroll_safe.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import 'kpi/kpi_report_view.dart';
import '../widgets/reports/report_drill_sheet.dart';
import '../utils/api_datetime.dart';
import '../utils/vietnamese_font.dart';
class KpiScreen extends StatefulWidget {
  const KpiScreen({super.key});

  @override
  State<KpiScreen> createState() => _KpiScreenState();
}

class _KpiScreenState extends State<KpiScreen> with TickerProviderStateMixin {
  static const _accent = HrmPageChrome.primaryNavy;
  static const _green = HrmPageChrome.chipMid;
  static const _blue = SboxColors.brand500;
  static const _amber = HrmPageChrome.chipLight;
  static const _red = SboxColors.danger;
  static const _purple = HrmPageChrome.chipSoft;

  final ApiService _api = ApiService();
  final _cur = NumberFormat('#,###', 'vi_VN');
  late TabController _tabCtrl;
  bool _loading = false;

  // --- Data ---
  List<Map<String, dynamic>> _periods = [];
  List<Map<String, dynamic>> _targets = [];
  List<Map<String, dynamic>> _salaries = [];
  List<Map<String, dynamic>> _employees = [];
  // ignore: unused_field
  Map<String, dynamic>? _dashboard;

  String? _selPeriodId;

  // --- GSheet Credentials ---
  bool _credentialsConfigured = false;
  // ignore: unused_field
  String? _serviceAccountEmail;
  bool _credentialsLoading = false;
  bool _creatingTemplate = false;

  // --- Filters ---
  String? _filterDepartment;
  String? _filterEmployeeId;
  String? _filterBranchId = BranchFilterHelper.viewBranchId;
  List<Map<String, dynamic>> _branches = [];

  // --- Export ---
  final GlobalKey _dashboardKey = GlobalKey();
  final GlobalKey _targetsKey = GlobalKey();
  final GlobalKey _salaryKey = GlobalKey();
  bool _isExporting = false;

  // Pagination
  int _salaryPage = 1;
  int _salaryPageSize = 50;
  final List<int> _pageSizeOptions = [20, 50, 100, 200];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 5, vsync: this);
    _tabCtrl.addListener(() {
      if (!_tabCtrl.indexIsChanging) {
        final i = _tabCtrl.index;
        if (i >= 1 && _selPeriodId != null) _loadPeriodData();
        if (mounted) setState(() {});
      }
    });
    _loadData();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData({bool showLoading = true}) async {
    if (showLoading) setState(() => _loading = true);
    try {
      final r = await Future.wait<dynamic>([
        _api.getKpiPeriods(),
        _api.getKpiDashboard(),
        _api.getEmployeesForSelect(),
      ]);
      setState(() {
        if (r[0]['isSuccess'] == true) {
          _periods = List<Map<String, dynamic>>.from(r[0]['data'] ?? []);
        }
        if (r[1]['isSuccess'] == true) _dashboard = r[1]['data'];
        _employees =
            (r[2] is List) ? List<Map<String, dynamic>>.from(r[2]) : [];
        if (_periods.isNotEmpty && _selPeriodId == null) {
          _selPeriodId = _periods.first['id']?.toString();
        }
      });
      if (_selPeriodId != null) await _loadPeriodData();
      _loadCredentialsStatus();
      try {
        final br = await _api.getBranchesForSelect();
        final bd = br['data'];
        if (bd is List && mounted) {
          setState(() => _branches =
              bd.map((b) => Map<String, dynamic>.from(b as Map)).toList());
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('Error loading KPI: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadPeriodData() async {
    if (_selPeriodId == null) return;
    try {
      final r = await Future.wait([
        _api.getKpiEmployeeTargets(periodId: _selPeriodId),
        _api.getKpiSalaries(_selPeriodId!),
      ]);
      if (mounted) {
        setState(() {
          if (r[0]['isSuccess'] == true) {
            _targets = List<Map<String, dynamic>>.from(r[0]['data'] ?? []);
          }
          if (r[1]['isSuccess'] == true) {
            _salaries = List<Map<String, dynamic>>.from(r[1]['data'] ?? []);
          }
        });
      }
    } catch (e) {
      debugPrint('Load KPI data error: $e');
    }
  }

  Map<String, dynamic>? get _currentPeriod {
    if (_selPeriodId == null || _periods.isEmpty) return null;
    for (final p in _periods) {
      if (p['id']?.toString() == _selPeriodId) return p;
    }
    return _periods.first;
  }

  int get _currentPeriodStatus =>
      _currentPeriod != null ? _periodStatusInt(_currentPeriod!['status']) : -1;

  bool get _isPeriodOpen => _currentPeriodStatus == 0;

  bool get _isPeriodLocked => _currentPeriodStatus == 1;

  bool get _isPeriodCalculated => _currentPeriodStatus == 2;

  bool get _hasPersistedSalaries => _filteredSalaries.isNotEmpty;

  bool _requireOpenPeriod({String? message}) {
    if (_isPeriodOpen) return true;
    NotificationOverlayManager().showWarning(
      title: 'Chu kỳ đã khóa',
      message: message ??
          'Chỉ được chỉnh sửa chỉ tiêu/doanh số khi chu kỳ đang ở trạng thái Mở.',
    );
    return false;
  }

  bool _requireLockedPeriod({String? message}) {
    if (_isPeriodLocked) return true;
    NotificationOverlayManager().showWarning(
      title: 'Chưa thể tính lương',
      message: message ??
          'Vui lòng khóa chu kỳ trước khi tính lương KPI.',
    );
    return false;
  }

  double _previewSalaryTotal(Map<String, dynamic> t) {
    final pct = ((t['completionRate'] ?? 0) as num).toDouble();
    final cs = ((t['completionSalary'] ?? 0) as num).toDouble();
    final salaryHT = pct >= 100 ? cs : cs * pct / 100;
    final tierBonus = _calcTierBonuses(t).fold<double>(
        0, (s, b) => s + ((b['bonus'] as num?)?.toDouble() ?? 0));
    final penBonus = _calcPenaltyBonus(t);
    return math.max(0.0, salaryHT + penBonus + tierBonus);
  }

  Widget _salaryModeBadge(bool isPreview) {
    if (!isPreview) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: HrmPageChrome.chip.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: HrmPageChrome.chip.withValues(alpha: 0.25)),
        ),
        child: Text(tr('Đã tính'),
            style: TextStyle(
                color: HrmPageChrome.chip,
                fontSize: 10,
                fontWeight: FontWeight.w600)),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: HrmPageChrome.textMuted.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Text(tr('Dự kiến'),
          style: TextStyle(
              color: HrmPageChrome.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w600)),
    );
  }

  // ------------------------------------------------
  //  BUILD
  // ------------------------------------------------

  List<Widget> _buildKpiTopActions() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final tab = _tabCtrl.index;
    return [
      HrmTopBarAction(
        icon: _hasActiveFilters
            ? Icons.filter_alt
            : Icons.filter_list_outlined,
        label: 'Bộ lọc',
        onPressed: _showFilterSheet,
      ),
      if (_kpiCycleAction() case final cycle?)
        HrmTopBarAction(
          icon: cycle.icon,
          label: cycle.label,
          onPressed: cycle.onPressed,
        ),
      if (tab == 1) ...[
        if (perm.canCreate('KPI'))
          HrmTopBarAction(
            icon: Icons.person_add_rounded,
            label: 'Giao chỉ tiêu',
            primary: true,
            onPressed: _isPeriodOpen
                ? _showAddTargetDialog
                : () => _requireOpenPeriod(),
          ),
        HrmTopBarAction(
          icon: Icons.edit_note_outlined,
          label: 'Cập nhật doanh số',
          onPressed: _isPeriodOpen
              ? _showBatchUpdateDialog
              : () => _requireOpenPeriod(),
        ),
        HrmTopBarAction(
          icon: Icons.upload_file_outlined,
          label: 'Nhập Excel',
          onPressed: _isPeriodOpen
              ? _importExcelActuals
              : () => _requireOpenPeriod(),
        ),
      ],
      if (perm.canExport('KPI')) ...[
        if (tab == 0)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: _isExporting
                ? null
                : () => _exportPng(_dashboardKey, 'TongQuan_KPI'),
          ),
        if (tab == 1) ...[
          HrmTopBarAction(
            icon: Icons.table_chart_outlined,
            label: 'Xuất Excel',
            onPressed: _isExporting ? null : _exportTargetsExcel,
          ),
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: _isExporting
                ? null
                : _exportTargetsPng,
          ),
        ],
        if (tab == 2) ...[
          HrmTopBarAction(
            icon: Icons.table_chart_outlined,
            label: 'Xuất Excel',
            onPressed: _isExporting ? null : _exportSalaryExcel,
          ),
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: _isExporting
                ? null
                : _exportSalaryPng,
          ),
        ],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMobile = Responsive.isMobile(context);
    return RegisterPageTopActions(
      actions: _buildKpiTopActions(),
      child: Scaffold(
      backgroundColor: HrmPageChrome.background,
      body: Column(
        children: [
          _buildKpiChrome(isMobile),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _selPeriodId == null && _periods.isEmpty
                    // Chưa có chu kỳ: màn trống thay cả TabBarView (kể cả tab Thiết lập — nơi có nút tạo),
                    // nên store mới không tạo được chu kỳ đầu tiên. Đặt nút tạo ngay tại đây.
                    ? _emptyState(
                        'Chưa có chu kỳ KPI',
                        Icons.calendar_today,
                        action: FilledButton.icon(
                          onPressed: _showPeriodDialog,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(tr('Tạo chu kỳ')),
                          style: FilledButton.styleFrom(
                            backgroundColor: _accent,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                        ),
                      )
                    : TabBarView(
                        controller: _tabCtrl,
                        children: [
                          _buildDashboardTab(theme),
                          _buildTargetsTab(theme),
                          _buildSalaryTab(theme),
                          KpiReportView(periodId: _selPeriodId),
                          _buildSettingsTab(theme),
                        ],
                      ),
          ),
        ],
      ),
    ),
    );
  }

  ({String label, IconData icon, VoidCallback onPressed})? _kpiCycleAction() {
    if (_selPeriodId == null || _currentPeriodStatus < 0) return null;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    switch (_currentPeriodStatus) {
      case 0:
        if (!perm.canApprove('KPI') || _currentPeriod == null) return null;
        return (
          label: 'Khóa chu kỳ',
          icon: Icons.lock_outline,
          onPressed: () => _updatePeriodStatus(_currentPeriod!['id'], 1),
        );
      case 1:
        return (
          label: 'Tính lương KPI',
          icon: Icons.calculate_outlined,
          onPressed: () {
            _tabCtrl.animateTo(2);
            _calculateSalary(_selPeriodId);
          },
        );
      case 2:
        if (!perm.canApprove('KPI')) return null;
        return (
          label: 'Duyệt lương',
          icon: Icons.verified_outlined,
          onPressed: () async {
            _tabCtrl.animateTo(2);
            final ok = await _approveAllSalaries();
            if (ok && mounted) {
              await _updatePeriodStatus(_currentPeriod!['id'], 3);
              await _loadData(showLoading: false);
            }
          },
        );
      default:
        return null;
    }
  }

  Widget _buildKpiChrome(bool isMobile) {
    final periodStatus = _currentPeriodStatus;
    final statusLabel =
        periodStatus >= 0 ? _periodStatusLabel(periodStatus) : '';
    final tabBar = TabBar(
      controller: _tabCtrl,
      // Điện thoại: 5 tab chia đều 1 hàng (không cuộn, không cắt chữ); máy tính: theo độ dài chữ.
      isScrollable: !isMobile,
      tabAlignment: isMobile ? TabAlignment.fill : TabAlignment.start,
      labelColor: _accent,
      unselectedLabelColor: HrmPageChrome.textMuted,
      indicatorColor: _accent,
      indicatorWeight: 2,
      indicatorSize: TabBarIndicatorSize.label,
      padding: EdgeInsets.zero,
      labelPadding: EdgeInsets.symmetric(horizontal: isMobile ? 2 : 12),
      labelStyle: TextStyle(
          fontWeight: FontWeight.w600, fontSize: isMobile ? 12 : 13),
      unselectedLabelStyle: TextStyle(
          fontWeight: FontWeight.w500, fontSize: isMobile ? 12 : 13),
      tabs: [
        Tab(height: isMobile ? 36 : 42, text: tr('Tổng quan')),
        Tab(height: isMobile ? 36 : 42, text: tr('Chỉ tiêu')),
        Tab(height: isMobile ? 36 : 42, text: tr(isMobile ? 'Lương' : 'Lương KPI')),
        Tab(height: isMobile ? 36 : 42, text: tr('Báo cáo')),
        Tab(height: isMobile ? 36 : 42, text: tr('Thiết lập')),
      ],
    );

    return Material(
      color: Colors.white,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: SboxColors.slate200)),
        ),
        padding: EdgeInsets.only(left: isMobile ? 8 : 12, right: 4),
        child: isMobile
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                // Điện thoại: chu kỳ 1 hàng riêng, tab bên dưới.
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
                  child: Row(children: [
                    Expanded(child: _buildPeriodSelector(isMobile)),
                    if (statusLabel.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      _buildStatusBadge(statusLabel, periodStatus, compact: true),
                    ],
                  ]),
                ),
                SizedBox(height: 36, child: tabBar),
              ])
            : Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: isMobile ? 128 : 220,
                minWidth: isMobile ? 104 : 160,
              ),
              child: _buildPeriodSelector(isMobile),
            ),
            if (statusLabel.isNotEmpty) ...[
              const SizedBox(width: 4),
              _buildStatusBadge(statusLabel, periodStatus, compact: true),
            ],
            Expanded(
              child: SizedBox(
                height: isMobile ? 36 : 42,
                child: tabBar,
              ),
            ),
          ],
        ),
      ),
    );
  }


  Widget _buildPeriodSelector(bool isMobile) {
    if (_periods.isEmpty) {
      return Text(tr('Chưa có chu kỳ'),
        style: TextStyle(fontSize: isMobile ? 12 : 13, color: HrmPageChrome.textMuted),
        overflow: TextOverflow.ellipsis,
      );
    }
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: _selPeriodId,
        isDense: true,
        isExpanded: true,
        // Ô chọn không kế thừa font theme → ghi rõ, thiếu là web vẽ ô vuông.
        style: TextStyle(
          fontFamily: kVietnameseFontFamily,
          fontFamilyFallback: kVietnameseFontFallback,
          fontSize: isMobile ? 12 : 13,
          fontWeight: FontWeight.w600,
          color: HrmPageChrome.textDark,
        ),
        icon: const Icon(Icons.expand_more_rounded,
            size: 18, color: HrmPageChrome.textMuted),
        items: _periods
            .map((p) => DropdownMenuItem(
                  value: p['id']?.toString(),
                  child: Text(
                    trLabel(p['name'] ?? ''),
                    overflow: TextOverflow.ellipsis,
                  ),
                ))
            .toList(),
        onChanged: (v) {
          setState(() => _selPeriodId = v);
          _loadPeriodData();
        },
      ),
    );
  }

  Widget _buildStatusBadge(String label, int status, {bool compact = false}) {
    final color = _periodStatusColor(status);
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: compact ? 7 : 10, vertical: compact ? 2 : 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Text(
        tr(label),
        style: TextStyle(
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  // ------------------------------------------------
  //  FILTERS & EXPORT HELPERS
  // ------------------------------------------------

  List<String> get _departments {
    final depts = <String>{};
    for (final t in _targets) {
      final d = t['department']?.toString();
      if (d != null && d.isNotEmpty) depts.add(d);
    }
    return depts.toList()..sort();
  }

  Set<String> get _branchEmpIds {
    if (_filterBranchId == null) return {};
    return _employees
        .where((e) => BranchFilterHelper.inBranch(e['branchId']?.toString(), _filterBranchId))
        .map((e) => e['id']?.toString() ?? '')
        .toSet();
  }

  List<Map<String, dynamic>> get _filteredTargets {
    var list = _targets;
    if (_filterBranchId != null) {
      final ids = _branchEmpIds;
      list =
          list.where((t) => ids.contains(t['employeeId']?.toString())).toList();
    }
    if (_filterDepartment != null) {
      list = list
          .where((t) => t['department']?.toString() == _filterDepartment)
          .toList();
    }
    if (_filterEmployeeId != null) {
      list = list
          .where((t) => t['employeeId']?.toString() == _filterEmployeeId)
          .toList();
    }
    return list;
  }

  List<Map<String, dynamic>> get _filteredSalaries {
    if (!_hasActiveFilters) return _salaries;
    final filteredEmpIds =
        _filteredTargets.map((t) => t['employeeId']?.toString()).toSet();
    return _salaries
        .where((s) => filteredEmpIds.contains(s['employeeId']?.toString()))
        .toList();
  }

  bool get _hasActiveFilters =>
      _filterBranchId != BranchFilterHelper.viewBranchId ||
      _filterDepartment != null ||
      _filterEmployeeId != null;

  String _filterSubtitle() {
    final parts = <String>[];
    if (_filterBranchId != null) {
      final b = _branches.where((x) => x['id']?.toString() == _filterBranchId);
      if (b.isNotEmpty) parts.add(b.first['name']?.toString() ?? '');
    }
    if (_filterDepartment != null) parts.add(_filterDepartment!);
    if (_filterEmployeeId != null) {
      final t = _targets
          .where((x) => x['employeeId']?.toString() == _filterEmployeeId);
      if (t.isNotEmpty) {
        parts.add(t.first['employeeName']?.toString() ?? '');
      }
    }
    if (parts.isEmpty) return 'Chi nhánh, phòng ban, nhân viên';
    return parts.join(' · ');
  }

  void _clearKpiFilters() {
    setState(() {
      _filterBranchId = BranchFilterHelper.viewBranchId;
      _filterDepartment = null;
      _filterEmployeeId = null;
    });
  }

  Widget _buildActiveFilterBanner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Material(
        color: _accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: _showFilterSheet,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Icon(Icons.filter_alt, size: 16, color: _accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr(_filterSubtitle()),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: SboxColors.slate700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _clearKpiFilters,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(tr('Xóa'), style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _kpiFilterDecoration(String label) {
    return InputDecoration(
      labelText: tr(label),
      labelStyle: TextStyle(fontSize: 12, color: SboxColors.slate500),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: SboxColors.slate300)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: SboxColors.slate200)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _accent)),
      filled: true,
      fillColor: Colors.white,
      isDense: true,
    );
  }

  List<Map<String, dynamic>> get _employeeFilterSource {
    var list = List<Map<String, dynamic>>.from(_targets);
    if (_filterBranchId != null) {
      final ids = _branchEmpIds;
      list = list
          .where((t) => ids.contains(t['employeeId']?.toString()))
          .toList();
    }
    if (_filterDepartment != null) {
      list = list
          .where((t) => t['department']?.toString() == _filterDepartment)
          .toList();
    }
    return list;
  }

  Widget _buildFilterFields({VoidCallback? onTick}) {
    void apply(VoidCallback fn) {
      setState(fn);
      onTick?.call();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (BranchFilterHelper.showBranchFilter(_branches)) ...[
          DropdownButtonFormField<String?>(
            key: ValueKey('kpi-branch-$_filterBranchId'),
            initialValue: _filterBranchId,
            isExpanded: true,
            decoration: _kpiFilterDecoration('Chi nhánh'),
            items: [
              DropdownMenuItem(
                  value: null,
                  child: Text(tr('Tất cả'), style: TextStyle(fontSize: 13))),
              ..._branches.map((b) => DropdownMenuItem(
                  value: b['id']?.toString(),
                  child: Text(trLabel(b['name']?.toString() ?? ''),
                      style: const TextStyle(fontSize: 13),
                      overflow: TextOverflow.ellipsis))),
            ],
            onChanged: (v) => apply(() {
              _filterBranchId = v;
              _filterDepartment = null;
              _filterEmployeeId = null;
            }),
          ),
          const SizedBox(height: 10),
        ],
        DropdownButtonFormField<String?>(
          key: ValueKey('kpi-dept-$_filterDepartment'),
          initialValue: _filterDepartment,
          isExpanded: true,
          decoration: _kpiFilterDecoration('Phòng ban'),
          items: [
            DropdownMenuItem(
                value: null,
                child: Text(tr('Tất cả'), style: TextStyle(fontSize: 13))),
            ..._departments.map((d) => DropdownMenuItem(
                value: d,
                child: Text(tr(d), style: const TextStyle(fontSize: 13)))),
          ],
          onChanged: (v) => apply(() {
            _filterDepartment = v;
            _filterEmployeeId = null;
          }),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String?>(
          key: ValueKey('kpi-emp-$_filterEmployeeId'),
          initialValue: _filterEmployeeId,
          isExpanded: true,
          decoration: _kpiFilterDecoration('Nhân viên'),
          items: [
            DropdownMenuItem(
                value: null,
                child: Text(tr('Tất cả'), style: TextStyle(fontSize: 13))),
            ..._employeeFilterSource.map((t) => DropdownMenuItem(
                  value: t['employeeId']?.toString(),
                  child: Text(trName(t['employeeName']?.toString() ?? ''),
                      style: const TextStyle(fontSize: 13),
                      overflow: TextOverflow.ellipsis),
                )),
          ],
          onChanged: (v) => apply(() => _filterEmployeeId = v),
        ),
      ],
    );
  }

  void _showFilterSheet() {
    showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final inset = MediaQuery.viewInsetsOf(ctx).bottom;
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(8, 8, 8, 12 + inset),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: SboxColors.slate300,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 0, 8),
                        child: Row(
                          children: [
                            Icon(Icons.filter_list, size: 20, color: _accent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                tr('Bộ lọc KPI'),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (_hasActiveFilters)
                              TextButton(
                                onPressed: () {
                                  _clearKpiFilters();
                                  setSheet(() {});
                                },
                                child: Text(tr('Xóa lọc')),
                              ),
                            IconButton(
                              tooltip: tr('Đóng'),
                              onPressed: () => Navigator.pop(ctx),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        child: _buildFilterFields(
                            onTick: () => setSheet(() {})),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildExportButtons({
    VoidCallback? onExcel,
    VoidCallback? onPng,
    String excelLabel = 'Xuất Excel',
  }) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canExport = perm.canExport('KPI');
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (onExcel != null)
          OutlinedButton.icon(
            onPressed: _isExporting ? null : onExcel,
            icon: const Icon(Icons.table_chart_outlined, size: 18),
            label: Text(tr(excelLabel)),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: _accent,
            ),
          ),
        if (canExport && onPng != null)
          OutlinedButton.icon(
            onPressed: _isExporting ? null : onPng,
            icon: const ExportFileIcon(ExportFileKind.png, size: 20),
            label: Text(tr(_isExporting ? 'Đang xuất...' : 'Xuất PNG')),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: _accent,
            ),
          ),
      ],
    );
  }

  Widget _sectionLabel(String title, {String? subtitle}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr(title),
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: HrmPageChrome.textDark)),
          if (subtitle != null)
            Text(tr(subtitle),
                style: const TextStyle(
                    fontSize: 11, color: HrmPageChrome.textMuted)),
        ],
      ),
    );
  }

  Future<void> _exportPng(GlobalKey key, String filePrefix) async {
    setState(() => _isExporting = true);
    try {
      final boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        NotificationOverlayManager().showWarning(
            title: 'Không xuất được ảnh PNG', message: 'Mở lại bảng cần xuất rồi thử lại.');
        return;
      }
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final pngBytes = byteData.buffer.asUint8List();
      final fileName =
          '${filePrefix}_${DateFormat('ddMMyyyy_HHmm').format(DateTime.now())}.png';
      await file_saver.saveAndOpenFileBytes(pngBytes, fileName, 'image/png');
      if (mounted) {
        NotificationOverlayManager()
            .showSuccess(title: 'Xuất PNG', message: tr('Đã xuất ảnh: $fileName'));
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không xuất được ảnh PNG', message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportTargetsPng() async {
    final data = _filteredTargets;
    await ClientPngExport.table(
      context: context,
      title: 'Chỉ tiêu KPI',
      filePrefix: 'ChiTieu_KPI',
      headers: const ['Mã NV', 'Tên NV', 'Tổng KPI', 'Chỉ tiêu'],
      rows: [
        for (final t in data)
          [
            t['employeeCode']?.toString() ?? '',
            t['employeeName']?.toString() ?? '',
            ((t['actualValue'] ?? 0) as num).toDouble(),
            ((t['targetValue'] ?? 0) as num).toDouble(),
          ],
      ],
    );
  }

  Future<void> _exportSalaryPng() async {
    final targets = _filteredTargets;
    await ClientPngExport.table(
      context: context,
      title: 'Lương KPI',
      filePrefix: 'Luong_KPI',
      headers: const [
        'Mã NV',
        'Tên NV',
        'Tổng KPI',
        'Chỉ tiêu',
        'Tỷ lệ (%)',
        'Thưởng/Phạt',
        'Lương HT',
        'Tổng thưởng',
      ],
      rows: [
        for (final t in targets)
          () {
            final tgt = ((t['targetValue'] ?? 0) as num).toDouble();
            final act = ((t['actualValue'] ?? 0) as num).toDouble();
            final pct = ((t['completionRate'] ?? 0) as num).toDouble();
            final completionSalary =
                ((t['completionSalary'] ?? 0) as num).toDouble();
            final tierBonuses = _calcTierBonuses(t);
            final penaltyBonus = _calcPenaltyBonus(t);
            final salaryHT =
                pct >= 100 ? completionSalary : (completionSalary * pct / 100);
            final totalTierBonus = tierBonuses.fold<double>(
                0, (s, b) => s + ((b['bonus'] as num?)?.toDouble() ?? 0));
            final totalSalary =
                math.max(0.0, salaryHT + penaltyBonus + totalTierBonus);
            return [
              t['employeeCode']?.toString() ?? '',
              t['employeeName']?.toString() ?? '',
              act,
              tgt,
              pct,
              penaltyBonus,
              salaryHT,
              totalSalary,
            ];
          }(),
      ],
    );
  }

  Future<void> _exportTargetsExcel() async {
    final data = _filteredTargets;
    if (data.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Chưa có dữ liệu để xuất', message: 'Chọn chu kỳ khác hoặc bỏ bớt bộ lọc.');
      return;
    }
    setState(() => _isExporting = true);
    try {
      final workbook = excel_lib.Excel.createExcel();
      final sheet = workbook['Nhân viên'];
      if (workbook.sheets.containsKey('Sheet1')) workbook.delete('Sheet1');

      final headerStyle = excel_lib.CellStyle(
        bold: true,
        backgroundColorHex: excel_lib.ExcelColor.fromHexString('#6366F1'),
        fontColorHex: excel_lib.ExcelColor.white,
        horizontalAlign: excel_lib.HorizontalAlign.Center,
        fontSize: 11,
      );

      // Headers giờng Google Sheet: Mã NV, Tên NV, Tổng KPI, Chỉ tiêu
      final headers = ['Mã NV', 'Tên NV', 'Tổng KPI', 'Chỉ tiêu'];
      for (int i = 0; i < headers.length; i++) {
        final cell = sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0));
        cell.value = excel_lib.TextCellValue(headers[i]);
        cell.cellStyle = headerStyle;
      }
      sheet.setColumnWidth(0, 18);
      sheet.setColumnWidth(1, 25);
      sheet.setColumnWidth(2, 18);
      sheet.setColumnWidth(3, 18);

      for (int i = 0; i < data.length; i++) {
        final t = data[i];
        final row = i + 1;
        final empCode = t['employeeCode']?.toString() ?? '';
        final empName = t['employeeName']?.toString() ?? '';
        final actual = ((t['actualValue'] ?? 0) as num).toDouble();
        final target = ((t['targetValue'] ?? 0) as num).toDouble();

        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 0, rowIndex: row))
            .value = excel_lib.TextCellValue(empCode);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 1, rowIndex: row))
            .value = excel_lib.TextCellValue(empName);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 2, rowIndex: row))
            .value = excel_lib.DoubleCellValue(actual);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 3, rowIndex: row))
            .value = excel_lib.DoubleCellValue(target);
      }

      final bytes = ExcelReportBuilder.encodeReport(workbook);
      if (bytes == null) throw Exception('Không thể tạo file');
      final fileName =
          'KPI_${DateFormat('ddMMyyyy_HHmm').format(DateTime.now())}.xlsx';
      await file_saver.saveFileBytes(bytes, fileName,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      if (mounted) {
        NotificationOverlayManager().showSuccess(
            title: 'Xuất Excel', message: tr('Đã xuất Excel: $fileName'));
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không xuất được Excel', message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportSalaryExcel() async {
    final targets = _filteredTargets;
    if (targets.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Chưa có dữ liệu để xuất', message: 'Chọn chu kỳ khác hoặc bỏ bớt bộ lọc.');
      return;
    }
    setState(() => _isExporting = true);
    try {
      final workbook = excel_lib.Excel.createExcel();
      final sheet = workbook['Lương KPI'];
      if (workbook.sheets.containsKey('Sheet1')) workbook.delete('Sheet1');

      final headerStyle = excel_lib.CellStyle(
        bold: true,
        backgroundColorHex: excel_lib.ExcelColor.fromHexString('#6366F1'),
        fontColorHex: excel_lib.ExcelColor.white,
        horizontalAlign: excel_lib.HorizontalAlign.Center,
        fontSize: 11,
      );

      final headers = [
        'Mã NV',
        'Tên NV',
        'Tổng KPI',
        'Chỉ tiêu',
        'Tỷ lệ (%)',
        'Thưởng/Phạt',
        'Lương HT',
        'Tổng thưởng'
      ];
      for (int i = 0; i < headers.length; i++) {
        final cell = sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0));
        cell.value = excel_lib.TextCellValue(headers[i]);
        cell.cellStyle = headerStyle;
      }
      sheet.setColumnWidth(0, 18);
      sheet.setColumnWidth(1, 25);
      for (int c = 2; c < headers.length; c++) {
        sheet.setColumnWidth(c, 18);
      }

      for (int i = 0; i < targets.length; i++) {
        final t = targets[i];
        final tgt = ((t['targetValue'] ?? 0) as num).toDouble();
        final act = ((t['actualValue'] ?? 0) as num).toDouble();
        final pct = ((t['completionRate'] ?? 0) as num).toDouble();
        final completionSalary =
            ((t['completionSalary'] ?? 0) as num).toDouble();
        final tierBonuses = _calcTierBonuses(t);
        final penaltyBonus = _calcPenaltyBonus(t);
        final salaryHT =
            pct >= 100 ? completionSalary : (completionSalary * pct / 100);
        final totalTierBonus = tierBonuses.fold<double>(
            0, (s, b) => s + ((b['bonus'] as num?)?.toDouble() ?? 0));
        final totalSalary =
            math.max(0.0, salaryHT + penaltyBonus + totalTierBonus);

        final row = i + 1;
        sheet
                .cell(excel_lib.CellIndex.indexByColumnRow(
                    columnIndex: 0, rowIndex: row))
                .value =
            excel_lib.TextCellValue(t['employeeCode']?.toString() ?? '');
        sheet
                .cell(excel_lib.CellIndex.indexByColumnRow(
                    columnIndex: 1, rowIndex: row))
                .value =
            excel_lib.TextCellValue(t['employeeName']?.toString() ?? '');
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 2, rowIndex: row))
            .value = excel_lib.DoubleCellValue(act);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 3, rowIndex: row))
            .value = excel_lib.DoubleCellValue(tgt);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 4, rowIndex: row))
            .value = excel_lib.DoubleCellValue(pct);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 5, rowIndex: row))
            .value = excel_lib.DoubleCellValue(penaltyBonus);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 6, rowIndex: row))
            .value = excel_lib.DoubleCellValue(salaryHT);
        sheet
            .cell(excel_lib.CellIndex.indexByColumnRow(
                columnIndex: 7, rowIndex: row))
            .value = excel_lib.DoubleCellValue(totalSalary);
      }

      final bytes = ExcelReportBuilder.encodeReport(workbook);
      if (bytes == null) throw Exception('Không thể tạo file');
      final fileName =
          'Lương_KPI_${DateFormat('ddMMyyyy_HHmm').format(DateTime.now())}.xlsx';
      await file_saver.saveFileBytes(bytes, fileName,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      if (mounted) {
        NotificationOverlayManager().showSuccess(
            title: 'Xuất Excel', message: tr('Đã xuất Excel: $fileName'));
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không xuất được Excel', message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  // ------------------------------------------------
  //  TAB 1: TỔNG QUAN
  // ------------------------------------------------

  Widget _buildDashboardTab(ThemeData theme) {
    final filteredTargets = _filteredTargets;
    final canExport =
        Provider.of<PermissionProvider>(context, listen: false).canExport('KPI');
    final isMobile = Responsive.isMobile(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 8 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_hasActiveFilters) _buildActiveFilterBanner(),
          if (canExport && !isMobile) ...[
            const SizedBox(height: 8),
            _buildExportButtons(
              onPng: () => _exportPng(_dashboardKey, 'TongQuan_KPI'),
            ),
          ],
          SizedBox(height: isMobile ? 8 : 12),
          if (!isMobile)
            _sectionLabel('Tóm tắt', subtitle: 'Số liệu chu kỳ đang chọn'),
          RepaintBoundary(
            key: _dashboardKey,
            child: Container(
              color: theme.scaffoldBackgroundColor,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(builder: (context, constraints) {
                    final avgPct = filteredTargets.isNotEmpty
                        ? filteredTargets
                                .map((t) => ((t['completionRate'] ?? 0) as num)
                                    .toDouble())
                                .reduce((a, b) => a + b) /
                            filteredTargets.length
                        : 0.0;
                    final totalBonus = _hasPersistedSalaries
                        ? _filteredSalaries.fold<double>(
                            0,
                            (sum, s) =>
                                sum +
                                ((s['grossIncome'] ?? 0) as num).toDouble())
                        : filteredTargets.fold<double>(
                            0, (sum, t) => sum + _previewSalaryTotal(t));
                    final isNarrow = constraints.maxWidth < 600;
                    final mini = [
                      ('NV', '${filteredTargets.length}'),
                      (
                        'Đạt',
                        '${filteredTargets.where((t) => (t['completionRate'] ?? 0) >= 100).length}'
                      ),
                      (
                        'Chưa đạt',
                        '${filteredTargets.where((t) => (t['completionRate'] ?? 0) < 100 && t['actualValue'] != null).length}'
                      ),
                      ('TB', '${avgPct.toStringAsFixed(0)}%'),
                      ('Lương', _cur.format(totalBonus)),
                    ];
                    final reached = filteredTargets
                        .where((t) => (t['completionRate'] ?? 0) >= 100)
                        .toList();
                    final notReached = filteredTargets
                        .where((t) =>
                            (t['completionRate'] ?? 0) < 100 &&
                            t['actualValue'] != null)
                        .toList();
                    final taps = <VoidCallback>[
                      () => _drillTargets(
                          'Nhân viên có chỉ tiêu', filteredTargets),
                      () => _drillTargets('Đạt mục tiêu', reached),
                      () => _drillTargets('Chưa đạt mục tiêu', notReached,
                          worstFirst: true,
                          note: 'Đã có doanh số nhưng hoàn thành dưới 100%.'),
                      () => _drillTargets(
                          'Tiến độ theo nhân viên', filteredTargets,
                          worstFirst: true,
                          note:
                              'Tiến độ TB = tổng % hoàn thành ÷ ${filteredTargets.length} chỉ tiêu (chưa có doanh số tính 0%). Thấp nhất lên đầu.'),
                      () => _hasPersistedSalaries
                          ? _drillSalaries(
                              'Tổng lương (gross)', _filteredSalaries)
                          : _drillPreviewSalary(filteredTargets),
                    ];
                    final cards = [
                      _statCard('Nhân viên', '${filteredTargets.length}',
                          Icons.people_outline, null, taps[0]),
                      _statCard('Đạt mục tiêu', '${reached.length}',
                          Icons.check_circle_outline, null, taps[1]),
                      _statCard('Chưa đạt', '${notReached.length}',
                          Icons.warning_amber_outlined, null, taps[2]),
                      _statCard('Tiến độ TB', '${avgPct.toStringAsFixed(1)}%',
                          Icons.analytics_outlined, null, taps[3]),
                      _statCard('Tổng lương', _cur.format(totalBonus),
                          Icons.payments_outlined, null, taps[4]),
                    ];
                    if (isNarrow) {
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (int i = 0; i < mini.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              SizedBox(
                                width: i == mini.length - 1 ? 160 : 92,
                                child: _miniStat(mini[i].$1, mini[i].$2,
                                    onTap: taps[i]),
                              ),
                            ],
                          ],
                        ),
                      );
                    }
                    return Row(children: [
                      for (int i = 0; i < cards.length; i++) ...[
                        if (i > 0) const SizedBox(width: 12),
                        Expanded(child: cards[i]),
                      ],
                    ]);
                  }),
                  SizedBox(height: Responsive.isMobile(context) ? 8 : 16),
                  LayoutBuilder(builder: (context, constraints) {
                    if (constraints.maxWidth >= 900) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              flex: 3, child: _buildProgressOverview(theme)),
                          const SizedBox(width: 16),
                          Expanded(flex: 2, child: _buildTopPerformers(theme)),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        _buildProgressOverview(theme),
                        SizedBox(height: Responsive.isMobile(context) ? 8 : 16),
                        _buildTopPerformers(theme),
                      ],
                    );
                  }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Tính % tiến độ theo ngày trong chu k? (tính chính xác theo giờ)
  double _dayProgressPct() {
    final period = _periods.firstWhere(
        (p) => p['id']?.toString() == _selPeriodId,
        orElse: () => {});
    if (period.isEmpty) return 0;
    try {
      final start = DateTime.parse(period['periodStart'].toString());
      final end = DateTime.parse(period['periodEnd'].toString());
      final now = DateTime.now();
      final totalHours = end.difference(start).inHours;
      if (totalHours <= 0) return 0;
      final elapsedHours = now.difference(start).inHours.clamp(0, totalHours);
      return (elapsedHours / totalHours * 100).clamp(0, 100);
    } catch (_) {
      return 0;
    }
  }

  Widget _buildProgressOverview(ThemeData theme) {
    final dayPct = _dayProgressPct();

    return _card(
      'Tiến độ chỉ tiêu',
      Icons.trending_up,
      _accent,
      child: _filteredTargets.isEmpty
          ? Padding(
              padding: EdgeInsets.all(Responsive.isMobile(context) ? 12 : 30),
              child: Center(child: Text(tr('Chưa có chỉ tiêu nào'))))
          : LayoutBuilder(builder: (context, progConstraints) {
              final isNarrow = progConstraints.maxWidth < 500;
              return Column(children: [
                // Day progress legend
                Padding(
                  padding: EdgeInsets.fromLTRB(
                      Responsive.isMobile(context) ? 8 : 16,
                      Responsive.isMobile(context) ? 6 : 10,
                      Responsive.isMobile(context) ? 8 : 16,
                      4),
                  child: Wrap(spacing: 12, runSpacing: 4, children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 12,
                          height: 4,
                          decoration: BoxDecoration(
                              color: _amber,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(width: 4),
                      Text(tr('Tiến độ ngày: ${dayPct.toStringAsFixed(0)}%'),
                          style: const TextStyle(
                              fontSize: 11,
                              color: HrmPageChrome.chipDark,
                              fontWeight: FontWeight.w600)),
                    ]),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 12,
                          height: 4,
                          decoration: BoxDecoration(
                              color: _red,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(width: 4),
                      Text(tr('Dưới tiến độ'),
                          style:
                              TextStyle(fontSize: 11, color: SboxColors.slate500)),
                    ]),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 12,
                          height: 4,
                          decoration: BoxDecoration(
                              color: _blue,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(width: 4),
                      Text(tr('Trên tiến độ'),
                          style:
                              TextStyle(fontSize: 11, color: SboxColors.slate500)),
                    ]),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 12,
                          height: 4,
                          decoration: BoxDecoration(
                              color: _green,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(width: 4),
                      Text(tr('Vượt chỉ tiêu'),
                          style:
                              TextStyle(fontSize: 11, color: SboxColors.slate500)),
                    ]),
                  ]),
                ),
                ..._filteredTargets.take(8).map((t) {
                  final pct = ((t['completionRate'] ?? 0) as num).toDouble();
                  final name = t['employeeName'] ?? '';
                  final target = (t['targetValue'] as num?)?.toDouble() ?? 0;
                  final actual = (t['actualValue'] as num?)?.toDouble() ?? 0;
                  final expectedValue = target * dayPct / 100;
                  final Color color;
                  if (pct >= 100) {
                    color = _green;
                  } else if (actual >= expectedValue) {
                    color = _blue;
                  } else {
                    color = _red;
                  }
                  final behindSchedule = actual < expectedValue && pct < 100;
                  if (isNarrow) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(
                                  child: Text(trName(name),
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500))),
                              Text(tr('${pct.toStringAsFixed(0)}%'),
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: color,
                                      fontSize: 13)),
                            ]),
                            const SizedBox(height: 4),
                            Stack(children: [
                              Container(
                                  height: 16,
                                  decoration: BoxDecoration(
                                      color: SboxColors.slate100,
                                      borderRadius: BorderRadius.circular(10))),
                              FractionallySizedBox(
                                widthFactor: (dayPct / 100).clamp(0, 1),
                                child: Container(
                                    height: 16,
                                    decoration: BoxDecoration(
                                        color: _amber.withValues(alpha: 0.1),
                                        borderRadius:
                                            BorderRadius.circular(10))),
                              ),
                              FractionallySizedBox(
                                widthFactor: (pct / 100).clamp(0, 1),
                                child: Container(
                                  height: 16,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(colors: [
                                      color.withValues(alpha: 0.7),
                                      color
                                    ]),
                                    borderRadius: BorderRadius.circular(10),
                                    boxShadow: [
                                      BoxShadow(
                                          color: color.withValues(alpha: 0.3),
                                          blurRadius: 4,
                                          offset: const Offset(0, 2))
                                    ],
                                  ),
                                ),
                              ),
                            ]),
                            const SizedBox(height: 2),
                            Text(
                                tr('${_cur.format(actual)} / ${_cur.format(target)}'),
                                style: TextStyle(
                                    color: SboxColors.slate600, fontSize: 11)),
                            if (behindSchedule)
                              Text(tr('Kỳ vọng: ${_cur.format(expectedValue)}'),
                                  style: const TextStyle(
                                      color: HrmPageChrome.chipDark, fontSize: 10)),
                          ]),
                    );
                  }
                  return Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Row(children: [
                      SizedBox(
                          width: 140,
                          child: Text(trName(name),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w500))),
                      Expanded(
                          child: Stack(children: [
                        // Background
                        Container(
                            height: 16,
                            decoration: BoxDecoration(
                                color: SboxColors.slate100,
                                borderRadius: BorderRadius.circular(10))),
                        // Day progress marker (background fill)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          bottom: 0,
                          child: FractionallySizedBox(
                            widthFactor: (dayPct / 100).clamp(0, 1),
                            alignment: Alignment.centerLeft,
                            child: Container(
                              decoration: BoxDecoration(
                                color: _amber.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        // Actual progress bar with gradient
                        FractionallySizedBox(
                          widthFactor: (pct / 100).clamp(0, 1),
                          child: Container(
                            height: 16,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(colors: [
                                color.withValues(alpha: 0.7),
                                color
                              ]),
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: [
                                BoxShadow(
                                    color: color.withValues(alpha: 0.3),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2))
                              ],
                            ),
                            child: pct > 15
                                ? Center(
                                    child: Text(tr('${pct.toStringAsFixed(0)}%'),
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 9,
                                            fontWeight: FontWeight.w700)))
                                : null,
                          ),
                        ),
                        // Day progress line marker
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          bottom: 0,
                          child: FractionallySizedBox(
                            widthFactor: (dayPct / 100).clamp(0, 1),
                            alignment: Alignment.centerLeft,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Container(
                                width: 2,
                                decoration: BoxDecoration(
                                    color: HrmPageChrome.chipDark,
                                    borderRadius: BorderRadius.circular(1)),
                              ),
                            ),
                          ),
                        ),
                      ])),
                      const SizedBox(width: 8),
                      SizedBox(
                          width: 55,
                          child: Text(tr('${pct.toStringAsFixed(0)}%'),
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: color,
                                  fontSize: 13))),
                      const SizedBox(width: 8),
                      SizedBox(
                          width: 120,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                  tr('${_cur.format(actual)} / ${_cur.format(target)}'),
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                      color: SboxColors.slate600, fontSize: 11)),
                              if (behindSchedule)
                                Text(tr('Kỳ vọng: ${_cur.format(expectedValue)}'),
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                        color: HrmPageChrome.chipDark,
                                        fontSize: 10)),
                            ],
                          )),
                    ]),
                  );
                }),
              ]);
            }),
    );
  }

  Widget _buildTopPerformers(ThemeData theme) {
    final sorted = List<Map<String, dynamic>>.from(
        _filteredTargets.where((t) => t['actualValue'] != null));
    sorted.sort((a, b) => ((b['completionRate'] ?? 0) as num)
        .compareTo((a['completionRate'] ?? 0) as num));
    final top = sorted.take(5).toList();
    return _card(
      'Top hiệu suất',
      Icons.emoji_events,
      _amber,
      child: top.isEmpty
          ? Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text(tr('Chưa có dữ liệu'))))
          : LayoutBuilder(builder: (context, constraints) {
              final isMobile = constraints.maxWidth < 500;
              return Column(
                  children: top.asMap().entries.map((e) {
                final i = e.key;
                final t = e.value;
                final pct = ((t['completionRate'] ?? 0) as num).toDouble();
                final medals = ['🥇', '🥈', '🥉'];
                final rankColors = [
                  const Color(0xFFFFD700),
                  const Color(0xFFC0C0C0),
                  const Color(0xFFCD7F32),
                  SboxColors.slate300,
                  SboxColors.slate200
                ];
                return Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    gradient: i < 3
                        ? LinearGradient(colors: [
                            rankColors[i].withValues(alpha: 0.08),
                            Colors.white
                          ])
                        : null,
                    color: i >= 3 ? Colors.white : null,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: i < 3
                            ? rankColors[i].withValues(alpha: 0.2)
                            : SboxColors.slate100),
                  ),
                  child: Column(children: [
                    Row(children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          gradient: i < 3
                              ? LinearGradient(colors: [
                                  rankColors[i].withValues(alpha: 0.3),
                                  rankColors[i].withValues(alpha: 0.1)
                                ])
                              : null,
                          color: i >= 3 ? SboxColors.slate100 : null,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                            child: Text(tr(i < 3 ? medals[i] : '${i + 1}'),
                                style: TextStyle(
                                    fontSize: i < 3 ? 20 : 14,
                                    fontWeight: FontWeight.w700))),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(trName(t['employeeName'] ?? ''),
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 14)),
                          Text(trLabel(t['department'] ?? ''),
                              style: TextStyle(
                                  fontSize: 12, color: SboxColors.slate500)),
                        ],
                      )),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(tr('${pct.toStringAsFixed(1)}%'),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: pct >= 100
                                  ? _green
                                  : pct >= 70
                                      ? _amber
                                      : _red,
                            )),
                      ),
                      if (!isMobile) ...[
                        _actionIconBtn(Icons.phone, 'Gọi điện', _green,
                            () => _showActionConfirm(t, 'call')),
                        _actionIconBtn(Icons.description, 'Yêu cầu giải trình',
                            _amber, () => _showActionConfirm(t, 'explain')),
                        _actionIconBtn(Icons.event, 'Lên lịch họp', _blue,
                            () => _showActionConfirm(t, 'meeting')),
                        _actionIconBtn(Icons.assignment, 'Báo cáo', _accent,
                            () => _showDailyReportDialog(t)),
                      ],
                    ]),
                    if (isMobile)
                      Padding(
                        padding: const EdgeInsets.only(left: 52, top: 4),
                        child: Row(children: [
                          _actionIconBtn(Icons.phone, 'Gọi điện', _green,
                              () => _showActionConfirm(t, 'call')),
                          _actionIconBtn(
                              Icons.description,
                              'Yêu cầu giải trình',
                              _amber,
                              () => _showActionConfirm(t, 'explain')),
                          _actionIconBtn(Icons.event, 'Lên lịch họp', _blue,
                              () => _showActionConfirm(t, 'meeting')),
                          _actionIconBtn(Icons.assignment, 'Báo cáo', _accent,
                              () => _showDailyReportDialog(t)),
                        ]),
                      ),
                  ]),
                );
              }).toList());
            }),
    );
  }

  Widget _actionIconBtn(
      IconData icon, String tooltip, Color color, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Tooltip(
        message: tr(tooltip),
        child: Material(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.all(7),
              child: Icon(icon, size: 16, color: color),
            ),
          ),
        ),
      ),
    );
  }

  void _showActionConfirm(Map<String, dynamic> target, String actionType) {
    final name = target['employeeName'] ?? '';
    String title, content;
    IconData icon;
    Color color;

    switch (actionType) {
      case 'call':
        title = 'Gọi điện cho $name';
        content =
            'Bạn muốn gọi điện cho nhân viên $name để trao đổi về tiến độ KPI?';
        icon = Icons.phone;
        color = _green;
        break;
      case 'explain':
        title = 'Yêu cầu giải trình';
        content =
            'Gửi yêu cầu giải trình cho $name về tiến độ chỉ tiêu hiện tại?';
        icon = Icons.description;
        color = _amber;
        break;
      case 'meeting':
        title = 'Lên lịch họp với $name';
        content = 'Tạo lịch họp để đánh giá tiến độ KPI với $name?';
        icon = Icons.event;
        color = _blue;
        break;
      default:
        return;
    }

    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 8),
          Expanded(child: Text(tr(title), style: const TextStyle(fontSize: 16))),
        ]),
        content: SizedBox(
          width:
              math.min(400, MediaQuery.of(context).size.width - 32).toDouble(),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr(content), style: const TextStyle(fontSize: 14)),
            const SizedBox(height: 16),
            if (actionType == 'explain') ...[
              TextField(
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: tr('Nội dung yêu cầu (tùy chọn)'),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
            ],
            if (actionType == 'meeting') ...[
              ListTile(
                dense: true,
                leading: const Icon(Icons.calendar_today, size: 18),
                title: Text(tr('Ngày: ${DateFormat('dd/MM/yyyy').format(DateTime.now())}')),
                subtitle: Text(tr('Giờ: ${DateFormat('HH:mm').format(DateTime.now().add(const Duration(hours: 1)))}')),
              ),
            ],
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              NotificationOverlayManager().showWarning(
                  title: 'App chưa gửi được cho nhân viên',
                  message: 'Màn KPI chưa nối với phần thông báo. Gọi hoặc nhắn trực tiếp cho $name.');
            },
            icon: Icon(icon, size: 16),
            label: Text(tr('Xác nhận')),
            style: FilledButton.styleFrom(backgroundColor: color),
          ),
        ],
      ),
    );
  }

  void _showDailyReportDialog(Map<String, dynamic> target) {
    final name = target['employeeName'] ?? '';
    final isMobile = Responsive.isMobile(context);
    final dialogTitle = 'Báo cáo công việc - $name';

    showDialog(
      context: context,
      builder: (ctx) {
        final content = Column(children: [
          Row(children: [
            Text(tr('Tuần này'),
                style: TextStyle(
                    fontWeight: FontWeight.bold, fontSize: 13, color: _accent)),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showSubmitReportDialog(target);
              },
              icon: const Icon(Icons.add, size: 16),
              label:
                  Text(tr('Yêu cầu báo cáo'), style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(foregroundColor: _accent),
            ),
          ]),
          const SizedBox(height: 12),
          const Divider(height: 24),
          Expanded(
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.assignment_outlined,
                    size: 48, color: SboxColors.slate300),
                const SizedBox(height: 12),
                Text(tr('Chưa có báo cáo nào'),
                    style: TextStyle(color: SboxColors.slate500, fontSize: 14)),
                const SizedBox(height: 8),
                Text(tr('Nhấn "Yêu cầu báo cáo" để gửi yêu cầu cho nhân viên.'),
                    style: TextStyle(color: SboxColors.slate400, fontSize: 12)),
              ]),
            ),
          ),
        ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr(dialogTitle), style: const TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
              ),
              body: Padding(padding: const EdgeInsets.all(16), child: content),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Row(children: [
            const Icon(Icons.assignment, color: _accent, size: 22),
            const SizedBox(width: 8),
            Expanded(
                child: Text(tr(dialogTitle), style: const TextStyle(fontSize: 16))),
          ]),
          content: SizedBox(
            width: math
                .min(600, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            height: 450,
            child: content,
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          ],
        );
      },
    );
  }

  void _showSubmitReportDialog(Map<String, dynamic> target) {
    final name = target['employeeName'] ?? '';
    final contentCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final isMobile = Responsive.isMobile(context);
    final dialogTitle = 'Yêu cầu báo cáo - $name';

    void onSubmit(BuildContext ctx) {
      Navigator.pop(ctx);
      NotificationOverlayManager().showWarning(
          title: 'App chưa gửi được cho nhân viên', message: 'Màn KPI chưa nối với phần thông báo. Gọi hoặc nhắn trực tiếp cho $name.');
    }

    showDialog(
      context: context,
      builder: (ctx) {
        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: SboxColors.brand50,
                    borderRadius: BorderRadius.circular(10)),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline,
                          color: SboxColors.brand700, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(
                        tr('Gửi yêu cầu báo cáo công việc hàng ngày cho nhân viên $name. '
                        'Nhân viên sẽ nhận thông báo và cần nộp báo cáo.'),
                        style: TextStyle(
                            color: SboxColors.brand700, fontSize: 11),
                      )),
                    ]),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: contentCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: tr('Nội dung yêu cầu *'),
                  hintText: tr('VD: Báo cáo tiến độ doanh số, khách hàng mới...'),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                decoration: InputDecoration(
                  labelText: tr('Ghi chú (tùy chọn)'),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr(dialogTitle), style: const TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton(
                      onPressed: () => onSubmit(ctx),
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Gửi yêu cầu')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr(dialogTitle), style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: math
                .min(500, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: formBody,
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: () => onSubmit(ctx),
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Gửi yêu cầu')),
            ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------
  //  TAB: CÀI ĐẶT (Chu kỳ + Google Sheet)
  // ------------------------------------------------

  Widget _buildSettingsTab(ThemeData theme) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: true,
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(top: 8, bottom: 16),
              leading: const Icon(Icons.calendar_month_rounded, color: _accent),
              title: Text(tr('Chu kỳ đánh giá'),
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              subtitle: Text(tr('${_periods.length} chu kỳ'),
                  style: const TextStyle(
                      fontSize: 12, color: HrmPageChrome.textMuted)),
              children: [_buildPeriodsSection(theme)],
            ),
          ),
          const SizedBox(height: 8),
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(top: 8, bottom: 8),
              leading: const Icon(Icons.cloud_sync_rounded, color: _accent),
              title: Text(tr('Google Sheet'),
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              subtitle: Text(
                  tr(_selPeriodId == null
                      ? 'Chọn chu kỳ ở header'
                      : 'Đồng bộ doanh số tự động'),
                  style: const TextStyle(
                      fontSize: 12, color: HrmPageChrome.textMuted)),
              children: [
                if (_selPeriodId == null)
                  _emptyState('Chọn chu kỳ ở header', Icons.calendar_today)
                else
                  _buildGSheetConfigBody(theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodsSection(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: _showPeriodDialog,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(tr('Tạo chu kỳ')),
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_periods.isEmpty)
          _emptyState('Chưa có chu kỳ đánh giá', Icons.calendar_today)
        else
          ..._periods.map((p) => Responsive.isMobile(context)
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: SboxColors.slate200),
                    ),
                    child: _buildPeriodDeckItem(p),
                  ),
                )
              : _buildPeriodCard(p)),
      ],
    );
  }

  Widget _buildGSheetConfigBody(ThemeData theme) {
    final period = _currentPeriod ?? {};
    final lastSynced = period['lastSyncedAt'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(
              child: Text(tr('Thiết lập kết nối Google Sheet cho chu kỳ đang chọn.'),
                  style: TextStyle(
                      color: HrmPageChrome.textMuted, fontSize: 13))),
          OutlinedButton.icon(
            onPressed: _showCopyGSheetConfigDialog,
            icon: const Icon(Icons.copy, size: 16),
            label: Text(tr('Copy từ chu kỳ khác'),
                style: TextStyle(fontSize: 12)),
          ),
        ]),
        if (lastSynced != null) ...[
          const SizedBox(height: 4),
          Text(tr('Lần đồng bộ cuối: ${_fmtDateTime(lastSynced)}'),
              style: const TextStyle(color: _green, fontSize: 12)),
        ],
        const SizedBox(height: 16),
        if (!_credentialsConfigured) _buildCredentialsWarning(theme),
        if (!_credentialsConfigured) const SizedBox(height: 16),
        _buildGSheetConnectionSection(theme, period),
        const SizedBox(height: 16),
        _buildEmployeeMappingSection(theme),
        const SizedBox(height: 16),
        _buildAutoSyncSection(theme, period),
      ],
    );
  }

  // ------------------------------------------------
  //  TAB 2: CHU KỲ (legacy section helpers)
  // ------------------------------------------------

  Widget _buildPeriodsTab(ThemeData theme) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: SboxColors.isBoss ? SboxColors.iconBox : _accent.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.calendar_month_rounded,
                color: SboxColors.isBoss ? SboxColors.iconOnBox : _accent, size: 20),
          ),
          const SizedBox(width: 12),
          Text(tr('Chu kỳ đánh giá'),
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
                color: _accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(20)),
            child: Text(tr('${_periods.length}'),
                style: const TextStyle(
                    color: _accent, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: _showPeriodDialog,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(tr('Tạo chu kỳ')),
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
          ),
        ]),
      ),
      Expanded(
        child: _periods.isEmpty
            ? _emptyState('Chưa có chu kỳ đánh giá', Icons.calendar_today)
            : Responsive.isMobile(context)
                ? ListView.builder(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    itemCount: _periods.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: SboxColors.slate200),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: _buildPeriodDeckItem(_periods[i]),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _periods.length,
                    itemBuilder: (_, i) => _buildPeriodCard(_periods[i]),
                  ),
      ),
    ]);
  }

  Widget _buildPeriodDeckItem(Map<String, dynamic> p) {
    final status = _periodStatusInt(p['status']);
    final statusLabel = _periodStatusLabel(status);
    final statusColor = _periodStatusColor(status);
    final isCurrent = p['id']?.toString() == _selPeriodId;
    final name = p['name']?.toString() ?? '';
    final start = DateTime.tryParse((p['periodStart'] ?? '').toString());
    final end = DateTime.tryParse((p['periodEnd'] ?? '').toString());

    return InkWell(
      onTap: () {
        setState(() => _selPeriodId = p['id']?.toString());
        _loadPeriodData();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: SboxColors.isBoss ? SboxColors.iconBox : statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              status == 3
                  ? Icons.verified
                  : status == 2
                      ? Icons.calculate
                      : status == 1
                          ? Icons.lock
                          : Icons.lock_open,
              color: SboxColors.isBoss ? SboxColors.iconOnBox : statusColor,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                    child: Text(trLabel(name),
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis)),
                if (isCurrent)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                        color: HrmPageChrome.primaryNavy,
                        borderRadius: BorderRadius.circular(6)),
                    child: Text(tr('ĐANG CHỌN'),
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w600)),
                  ),
              ]),
              const SizedBox(height: 2),
              Text(
                tr([
                  if (start != null)
                    '${start.day}/${start.month}/${start.year}',
                  if (end != null) '→ ${end.day}/${end.month}/${end.year}',
                ].join(' ')),
                style: const TextStyle(color: SboxColors.slate500, fontSize: 12),
              ),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10)),
            child: Text(tr(statusLabel),
                style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, size: 18, color: SboxColors.slate400),
        ]),
      ),
    );
  }

  Widget _buildPeriodCard(Map<String, dynamic> p) {
    final status = _periodStatusInt(p['status']);
    final statusLabel = _periodStatusLabel(status);
    final statusColor = _periodStatusColor(status);
    final isCurrent = p['id']?.toString() == _selPeriodId;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      elevation: 0,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: isCurrent ? _accent : SboxColors.slate100,
              width: isCurrent ? 2 : 1),
          boxShadow: [
            if (isCurrent)
              BoxShadow(
                  color: _accent.withValues(alpha: 0.1),
                  blurRadius: 16,
                  offset: const Offset(0, 4))
            else
              BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 8,
                  offset: const Offset(0, 2)),
          ],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: SboxColors.isBoss ? SboxColors.iconBox : statusColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                status == 0
                    ? Icons.lock_open_rounded
                    : status == 1
                        ? Icons.lock_rounded
                        : status == 2
                            ? Icons.calculate_rounded
                            : Icons.verified_rounded,
                color: SboxColors.isBoss ? SboxColors.iconOnBox : statusColor,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Row(children: [
                    if (isCurrent)
                      Container(
                        margin: const EdgeInsets.only(right: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                            color: _accent.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6)),
                        child: Text(tr('ĐANG CHỌN'),
                            style: TextStyle(
                                color: _accent,
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5)),
                      ),
                    Expanded(
                        child: Text(trLabel(p['name'] ?? ''),
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 16))),
                  ]),
                  const SizedBox(height: 4),
                  Row(children: [
                    Icon(Icons.date_range_rounded,
                        size: 13, color: SboxColors.slate400),
                    const SizedBox(width: 4),
                    Text(
                        tr('${_fmtDate(p['periodStart'])} → ${_fmtDate(p['periodEnd'])}'),
                        style:
                            TextStyle(color: SboxColors.slate500, fontSize: 13)),
                  ]),
                ])),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [
                  statusColor.withValues(alpha: 0.15),
                  statusColor.withValues(alpha: 0.05)
                ]),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(tr(statusLabel),
                  style: TextStyle(
                      color: statusColor,
                      fontWeight: FontWeight.w700,
                      fontSize: 12)),
            ),
          ]),
          const SizedBox(height: 14),
          // Status workflow steps
          Row(children: [
            _stepDot(0, status, 'Mở'),
            _stepLine(status >= 1),
            _stepDot(1, status, 'Khóa'),
            _stepLine(status >= 2),
            _stepDot(2, status, 'Tính lương'),
            _stepLine(status >= 3),
            _stepDot(3, status, 'Duyệt'),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            if (status == 0 &&
                Provider.of<PermissionProvider>(context, listen: false)
                    .canApprove('KPI'))
              _chip('Khóa', Icons.lock_rounded, _amber,
                  () => _updatePeriodStatus(p['id'], 1)),
            if (status == 1 &&
                Provider.of<PermissionProvider>(context, listen: false)
                    .canApprove('KPI'))
              _chip('Mở lại', Icons.lock_open_rounded, SboxColors.slate500,
                  () => _updatePeriodStatus(p['id'], 0)),
            if (status == 1)
              _chip('Tính lương', Icons.calculate_rounded, _blue,
                  () => _calculateSalary(p['id']?.toString())),
            if (status == 2 &&
                Provider.of<PermissionProvider>(context, listen: false)
                    .canApprove('KPI'))
              _chip('Duyệt', Icons.verified_rounded, _green,
                  () => _updatePeriodStatus(p['id'], 3)),
            const Spacer(),
            if (!isCurrent)
              TextButton.icon(
                onPressed: () {
                  setState(() => _selPeriodId = p['id']?.toString());
                  _loadPeriodData();
                },
                icon: const Icon(Icons.visibility_rounded, size: 16),
                label: Text(tr('Chọn'), style: TextStyle(fontSize: 12)),
              ),
            if (Provider.of<PermissionProvider>(context, listen: false)
                .canDelete('KPI'))
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                color: Colors.red.shade300,
                onPressed: () =>
                    _deleteItem(() => _api.deleteKpiPeriod(p['id'].toString()), failed: 'Không xóa được chu kỳ KPI'),
              ),
          ]),
        ]),
      ),
    );
  }

  Widget _stepDot(int step, int currentStatus, String label) {
    final isActive = currentStatus >= step;
    final isCurrent = currentStatus == step;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: isCurrent ? 22 : 16,
        height: isCurrent ? 22 : 16,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: isActive ? _periodStatusColor(step) : SboxColors.slate200,
          border: isCurrent
              ? Border.all(
                  color: _periodStatusColor(step).withValues(alpha: 0.3),
                  width: 3)
              : null,
        ),
        child: isActive
            ? const Icon(Icons.check, size: 10, color: Colors.white)
            : null,
      ),
      const SizedBox(height: 4),
      Text(tr(label),
          style: TextStyle(
              fontSize: 9,
              color: isActive ? _periodStatusColor(step) : SboxColors.slate400,
              fontWeight: isActive ? FontWeight.w600 : FontWeight.normal)),
    ]);
  }

  Widget _stepLine(bool isActive) {
    return Expanded(
        child: Container(
      height: 2,
      margin: const EdgeInsets.only(bottom: 16, left: 4, right: 4),
      decoration: BoxDecoration(
        color: isActive ? _green.withValues(alpha: 0.4) : SboxColors.slate200,
        borderRadius: BorderRadius.circular(1),
      ),
    ));
  }

  int _periodStatusInt(dynamic s) {
    if (s is int) return s;
    final str = s?.toString() ?? '';
    if (str == 'Open' || str == '0') return 0;
    if (str == 'Locked' || str == '1') return 1;
    if (str == 'Calculated' || str == '2') return 2;
    if (str == 'Approved' || str == '3') return 3;
    return 0;
  }

  String _periodStatusLabel(int s) {
    switch (s) {
      case 0:
        return 'Mở';
      case 1:
        return 'Đã khóa';
      case 2:
        return 'Đã tính lương';
      case 3:
        return 'Đã duyệt';
      default:
        return 'Mở';
    }
  }

  Color _periodStatusColor(int s) {
    switch (s) {
      case 0:
        return HrmPageChrome.chip;
      case 1:
        return SboxColors.warningText;
      case 2:
        return _accent;
      case 3:
        return HrmPageChrome.chip;
      default:
        return HrmPageChrome.textMuted;
    }
  }

  void _showPeriodDialog() {
    final nameCtrl = TextEditingController();
    final yearCtrl =
        TextEditingController(text: DateTime.now().year.toString());
    final monthCtrl =
        TextEditingController(text: DateTime.now().month.toString());
    DateTime startDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
    DateTime endDate =
        DateTime(DateTime.now().year, DateTime.now().month + 1, 0);
    final isMobile = Responsive.isMobile(context);
    // Đổi năm/tháng → tự đặt Từ/Đến về đầu–cuối tháng đó.
    StateSetter? setDialog;
    void syncDates() {
      final y = int.tryParse(yearCtrl.text.trim());
      final m = int.tryParse(monthCtrl.text.trim());
      if (y == null || m == null || m < 1 || m > 12 || y < 2000 || y > 2100) return;
      setDialog?.call(() {
        startDate = DateTime(y, m, 1);
        endDate = DateTime(y, m + 1, 0);
      });
    }
    yearCtrl.addListener(syncDates);
    monthCtrl.addListener(syncDates);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, ss) {
        setDialog = ss;
        Future<void> onSave() async {
          final y = int.tryParse(yearCtrl.text.trim());
          final m = int.tryParse(monthCtrl.text.trim());
          (String, String)? err;
          if (y == null || y < 2000 || y > 2100) {
            err = ('Năm chưa đúng', 'Nhập năm từ 2000 đến 2100.');
          } else if (m == null || m < 1 || m > 12) {
            err = ('Tháng chưa đúng', 'Nhập tháng từ 1 đến 12.');
          } else if (endDate.isBefore(startDate)) {
            err = ('Khoảng ngày chưa đúng', 'Đến ngày phải sau hoặc bằng Từ ngày');
          }
          if (err != null) {
            NotificationOverlayManager().showWarning(title: err.$1, message: err.$2);
            return;
          }
          final data = {
            'name': nameCtrl.text.isNotEmpty
                ? nameCtrl.text
                : 'Tháng ${monthCtrl.text}/${yearCtrl.text}',
            'year': y,
            'month': m,
            'periodStart': startDate.toIso8601String(),
            'periodEnd': endDate.toIso8601String(),
            'frequency': 0,
          };
          if (!await closeWhenDone(ctx, _api.createKpiPeriod(data), failed: 'Không tạo được chu kỳ KPI')) return;
          await _loadData(showLoading: false);
        }

        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _field(nameCtrl, 'Tên chu kỳ (VD: Tháng 03/2026)'),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _field(yearCtrl, 'Năm', digits: 4)),
                const SizedBox(width: 12),
                Expanded(child: _field(monthCtrl, 'Tháng', digits: 2)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: ListTile(
                  dense: true,
                  title:
                      Text(tr('Từ: ${DateFormat('dd/MM/yyyy').format(startDate)}')),
                  trailing: const Icon(Icons.calendar_today, size: 18),
                  onTap: () async {
                    final d = await showDatePicker(
                        context: ctx,
                        firstDate: DateTime(2000),
                        lastDate: DateTime(2100, 12, 31),
                        initialDate: startDate);
                    if (d != null) ss(() => startDate = d);
                  },
                )),
                Expanded(
                    child: ListTile(
                  dense: true,
                  title:
                      Text(tr('Đến: ${DateFormat('dd/MM/yyyy').format(endDate)}')),
                  trailing: const Icon(Icons.calendar_today, size: 18),
                  onTap: () async {
                    final d = await showDatePicker(
                        context: ctx,
                        firstDate: DateTime(2000),
                        lastDate: DateTime(2100, 12, 31),
                        initialDate: endDate);
                    if (d != null) ss(() => endDate = d);
                  },
                )),
              ]),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Tạo chu kỳ đánh giá')),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: onSave,
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Tạo')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Tạo chu kỳ đánh giá')),
          content: SizedBox(
            width: math
                .min(450, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: formBody,
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: onSave,
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Tạo')),
            ),
          ],
        );
      }),
    );
  }

  Future<void> _updatePeriodStatus(dynamic id, int status) async {
    final res = await _api.updateKpiPeriodStatus(id.toString(), status.toString());
    apiDone(res,
        failed: switch (status) {
          0 => 'Không mở lại được chu kỳ KPI',
          1 => 'Không khóa được chu kỳ KPI',
          _ => 'Không duyệt được chu kỳ KPI',
        });
    await _loadData(showLoading: false);
  }

  Future<void> _calculateSalary(String? periodId) async {
    if (periodId == null) return;
    if (!_requireLockedPeriod()) return;
    setState(() => _loading = true);
    final res = await _api.calculateKpiSalary(periodId);
    if (mounted) {
      setState(() => _loading = false);
      if (res['isSuccess'] == true) {
        NotificationOverlayManager()
            .showSuccess(title: 'Thành công', message: tr('Đã tính lương KPI'));
        await _loadData(showLoading: false);
      } else {
        NotificationOverlayManager().showError(
            title: 'Không tính được lương KPI', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    }
  }

  // ------------------------------------------------
  //  TAB 3: CHỈ TIÊU & TIẾN ĐỘ
  // ------------------------------------------------

  Widget _buildTargetsTab(ThemeData theme) {
    if (_selPeriodId == null) {
      return _emptyState('Chọn chu kỳ ở header', Icons.calendar_today);
    }
    final filtered = _filteredTargets;
    final isMobile = Responsive.isMobile(context);
    final btnStyle = OutlinedButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      padding: EdgeInsets.symmetric(
          horizontal: isMobile ? 10 : 16, vertical: isMobile ? 6 : 10),
      textStyle: TextStyle(
        fontFamily: kVietnameseFontFamily,
        fontFamilyFallback: kVietnameseFontFallback,
        fontSize: isMobile ? 11 : 13,
      ),
    );
    final headerSections = _buildTargetsTabHeaders(theme, filtered, isMobile, btnStyle);
    if (isMobile) {
      return HrmResponsiveListLayout(
        fabAware: true,
        headerSections: headerSections,
        desktopBody: const SizedBox.shrink(),
        mobileSlivers: (_) => _targetsTabMobileSlivers(filtered),
      );
    }
    return Column(children: [
      ...headerSections,
      Expanded(child: _buildTargetsListBody(filtered)),
    ]);
  }

  List<Widget> _buildTargetsTabHeaders(ThemeData theme,
      List<Map<String, dynamic>> filtered, bool isMobile, ButtonStyle btnStyle) {
    final hPad = isMobile ? 12.0 : 16.0;
    return [
      // Thao tác (giao chỉ tiêu, cập nhật doanh số, nhập Excel, xuất) ở thanh chức năng — không lặp lại ở đây.
      if (!_isPeriodOpen)
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 0),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: SboxColors.warningSoft, borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              const Icon(Icons.lock_outline_rounded, size: 16, color: SboxColors.warningText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(tr('Chu kỳ đã khóa — chỉ xem, không sửa'),
                    style: const TextStyle(fontSize: 12.5, color: SboxColors.warningText)),
              ),
            ]),
          ),
        ),
      if (_hasActiveFilters) _buildActiveFilterBanner(),
      Padding(
        padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 0),
        child: _buildTargetMiniStats(filtered, compact: isMobile),
      ),
      const SizedBox(height: 8),
    ];
  }

  Widget _buildTargetMiniStats(List<Map<String, dynamic>> filtered,
      {bool compact = false}) {
    return LayoutBuilder(builder: (context, constraints) {
      final mobileLayout = compact || constraints.maxWidth < 600;
      final reached =
          filtered.where((t) => (t['completionRate'] ?? 0) >= 100).toList();
      final mid = filtered.where((t) {
        final p = (t['completionRate'] ?? 0) as num;
        return p >= 70 && p < 100;
      }).toList();
      final low = filtered.where((t) {
        final p = (t['completionRate'] ?? 0) as num;
        return t['actualValue'] != null && p < 70;
      }).toList();
      final noSales = filtered.where((t) => t['actualValue'] == null).toList();
      final items = [
        _miniStat('Tổng NV', '${filtered.length}',
            onTap: () => _drillTargets('Nhân viên có chỉ tiêu', filtered)),
        _miniStat('Đạt ≥100%', '${reached.length}',
            onTap: () => _drillTargets('Đạt ≥100%', reached)),
        _miniStat('70-99%', '${mid.length}',
            onTap: () => _drillTargets('Đạt 70-99%', mid, worstFirst: true)),
        _miniStat('<70%', '${low.length}',
            onTap: () => _drillTargets('Đạt dưới 70%', low,
                worstFirst: true,
                note: 'Đã có doanh số, hoàn thành dưới 70%.')),
        _miniStat('Chưa có DS', '${noSales.length}',
            onTap: () => _drillTargets('Chưa có doanh số', noSales)),
      ];
      if (mobileLayout) {
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          children: items
              .map((c) => SizedBox(
                  width: (constraints.maxWidth - 6) / 2, child: c))
              .toList(),
        );
      }
      return Row(children: [
        for (int i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: items[i]),
        ],
      ]);
    });
  }

  List<Widget> _targetsTabMobileSlivers(List<Map<String, dynamic>> filtered) {
    if (filtered.isEmpty) {
      return [
        HrmScrollSlivers.fillRemaining(
          child: _emptyState('Chưa giao chỉ tiêu cho nhân viên nào',
              Icons.assignment_outlined),
        ),
      ];
    }
    return [
      SliverToBoxAdapter(
        child: _buildTargetsListBody(filtered, shrinkWrap: true),
      ),
    ];
  }

  Widget _buildTargetsListBody(List<Map<String, dynamic>> filtered,
      {bool shrinkWrap = false}) {
    if (filtered.isEmpty) {
      return _emptyState('Chưa giao chỉ tiêu cho nhân viên nào',
          Icons.assignment_outlined);
    }
    return RepaintBoundary(
      key: _targetsKey,
      child: ListView.builder(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: filtered.length,
        itemBuilder: (_, i) => _buildTargetCard(filtered[i]),
      ),
    );
  }

  Widget _buildTargetCard(Map<String, dynamic> t) {
    final pct = ((t['completionRate'] ?? 0) as num).toDouble();
    final color = pct >= 100 ? _green : pct >= 70 ? _amber : _red;
    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      elevation: 0,
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: SboxColors.slate100),
                          boxShadow: [
                            BoxShadow(
                                color: Colors.black.withValues(alpha: 0.02),
                                blurRadius: 8,
                                offset: const Offset(0, 2))
                          ],
                        ),
                        child: Row(children: [
                          SizedBox(
                            width: 50,
                            height: 50,
                            child:
                                Stack(alignment: Alignment.center, children: [
                              CircularProgressIndicator(
                                value: (pct / 100).clamp(0, 1),
                                strokeWidth: 5,
                                backgroundColor: SboxColors.slate100,
                                valueColor: AlwaysStoppedAnimation(color),
                                strokeCap: StrokeCap.round,
                              ),
                              Text(tr(pct.toStringAsFixed(0)),
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: color)),
                            ]),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                              child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(trName(t['employeeName'] ?? ''),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14)),
                              const SizedBox(height: 3),
                              // Wrap: điện thoại hẹp — phòng ban + «Lương HT» xuống dòng thay vì tràn 160px.
                              Wrap(
                                  spacing: 6,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(
                                      color: ((t['criteriaType'] ?? 0) == 0
                                              ? _blue
                                              : _purple)
                                          .withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(4)),
                                  child: Text(
                                      tr(t['criteriaType'] == 0
                                          ? 'Doanh thu'
                                          : 'Point'),
                                      style: TextStyle(
                                          color: (t['criteriaType'] ?? 0) == 0
                                              ? _blue
                                              : _purple,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600)),
                                ),
                                Text(trLabel(t['department'] ?? ''),
                                    style: TextStyle(
                                        color: SboxColors.slate500, fontSize: 12)),
                                Text(tr('Lương HT: ${_cur.format(t['completionSalary'] ?? 0)}'),
                                    style: TextStyle(
                                        color: SboxColors.slate400, fontSize: 11)),
                              ]),
                            ],
                          )),
                          const SizedBox(width: 8),
                          Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(Icons.flag_rounded,
                                      size: 12, color: SboxColors.slate400),
                                  const SizedBox(width: 3),
                                  Text(tr(_cur.format(t['targetValue'] ?? 0)),
                                      style: TextStyle(
                                          color: SboxColors.slate600,
                                          fontSize: 12)),
                                ]),
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(colors: [
                                      color.withValues(alpha: 0.12),
                                      color.withValues(alpha: 0.04)
                                    ]),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                      tr(t['actualValue'] != null
                                          ? _cur.format(t['actualValue'])
                                          : 'chưa có'),
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                          color: t['actualValue'] != null
                                              ? color
                                              : SboxColors.slate500)),
                                ),
                              ]),
                          const SizedBox(width: 8),
                          Column(mainAxisSize: MainAxisSize.min, children: [
                            if (Provider.of<PermissionProvider>(context,
                                    listen: false)
                                .canEdit('KPI'))
                              IconButton(
                                icon: const Icon(Icons.edit_rounded,
                                    size: 18, color: _accent),
                                onPressed: () => _showEditTargetDialog(t),
                                tooltip: tr('Sửa chỉ tiêu'),
                                constraints: const BoxConstraints(
                                    minWidth: 34, minHeight: 34),
                                padding: EdgeInsets.zero,
                              ),
                            if (Provider.of<PermissionProvider>(context,
                                    listen: false)
                                .canDelete('KPI'))
                              IconButton(
                                icon: Icon(Icons.delete_outline_rounded,
                                    size: 18, color: Colors.red.shade300),
                                onPressed: () => _deleteItem(
                                    () => _api.deleteKpiEmployeeTarget(t['id'].toString()),
                                    failed: 'Không xóa được chỉ tiêu KPI'),
                                tooltip: tr('Xóa'),
                                constraints: const BoxConstraints(
                                    minWidth: 34, minHeight: 34),
                                padding: EdgeInsets.zero,
                              ),
                          ]),
                        ]),
                      ),
                    );
  }

  // Parse bonusTiersJson to list of tier maps
  List<Map<String, dynamic>> _parseTiers(String? json) {
    if (json == null || json.isEmpty) {
      return [
        {'fromPct': 100, 'toPct': 120, 'rate': 0, 'rateType': 0},
        {'fromPct': 120, 'toPct': -1, 'rate': 0, 'rateType': 0},
      ];
    }
    try {
      final list = (jsonDecode(json) as List).cast<Map<String, dynamic>>();
      if (list.isNotEmpty && list.first.containsKey('milestonePercent')) {
        final sorted = list
          ..sort((a, b) => ((a['milestonePercent'] ?? 0) as num)
              .compareTo((b['milestonePercent'] ?? 0) as num));
        final migrated = <Map<String, dynamic>>[];
        for (int i = 0; i < sorted.length; i++) {
          final from = (sorted[i]['milestonePercent'] as num?)?.toDouble() ?? 0;
          final to = i + 1 < sorted.length
              ? (sorted[i + 1]['milestonePercent'] as num?)?.toDouble() ?? -1
              : -1.0;
          migrated.add({
            'fromPct': from,
            'toPct': to,
            'rate': sorted[i]['bonusAmount'] ?? 0,
            'rateType': 0
          });
        }
        return migrated;
      }
      return list;
    } catch (_) {
      return [
        {'fromPct': 100, 'toPct': 120, 'rate': 0, 'rateType': 0}
      ];
    }
  }

  /// Parse penalty tiers JSON
  List<Map<String, dynamic>> _parsePenaltyTiers(String? json) {
    if (json == null || json.isEmpty || json == 'null') return [];
    try {
      return (jsonDecode(json) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  /// Tính thưởng/phạt khi chưa đạt 100%
  double _calcPenaltyBonus(Map<String, dynamic> target) {
    final pTiers = _parsePenaltyTiers(target['penaltyTiersJson']?.toString());
    if (pTiers.isEmpty) return 0;
    final tgt = ((target['targetValue'] ?? 0) as num).toDouble();
    final act = ((target['actualValue'] ?? 0) as num).toDouble();
    final pct = tgt > 0 ? act / tgt * 100 : 0.0;
    if (pct >= 100) return 0;

    final cs = ((target['completionSalary'] ?? 0) as num).toDouble();
    for (final tier in pTiers) {
      final fromPct = ((tier['fromPct'] ?? 0) as num).toDouble();
      final toPct = ((tier['toPct'] ?? 100) as num).toDouble();
      final rate = ((tier['rate'] ?? 0) as num).toDouble();
      final rateType = ((tier['rateType'] ?? 0) as num).toInt();
      if (pct >= fromPct && pct < toPct) {
        // rateType 1 = % của CompletionSalary, rateType 0 = số tiền cố định
        return rateType == 1 ? (cs * rate / 100).roundToDouble() : rate;
      }
    }
    return 0;
  }

  String _tiersToJson(List<Map<String, dynamic>> tiers) {
    return jsonEncode(tiers
        .map((t) => {
              'fromPct': t['fromPct'] ?? 100,
              'toPct': t['toPct'] ?? -1,
              'rate': t['rate'] ?? 0,
              'rateType': t['rateType'] ?? 0,
            })
        .toList());
  }

  Widget _buildTiersEditor(
      List<Map<String, dynamic>> tiers,
      int rateType,
      int criteriaType,
      void Function(int) onRateTypeChanged,
      void Function(void Function()) ss) {
    String valueHeader;
    String hintText;
    String example;
    switch (rateType) {
      case 0:
        valueHeader = 'VNĐ/1 point vượt';
        hintText = 'VNĐ/point';
        example =
            'Ví dụ: Từ 100% → 120%, thưởng 50.000d cho mởi point vượt. Đến % nhập -1 hoặc 8 = không giới hạn.';
        break;
      case 1:
        valueHeader = '% trên doanh thu vượt';
        hintText = '% doanh thu';
        example =
            'Ví dụ: Từ 100% → 120%, thưởng 5% trên phần doanh thu vượt chỉ tiêu.';
        break;
      case 2:
        valueHeader = 'Giá trị VNĐ';
        hintText = 'Số tiền VNĐ';
        example = 'Ví dụ: Đạt ≥100%, thưởng cố định 2.000.000d.';
        break;
      case 3:
        valueHeader = '% lương hoàn thành';
        hintText = '%';
        example = 'Ví dụ: Đạt ≥120%, thưởng 10% lương hoàn thành.';
        break;
      default:
        valueHeader = 'Giá trị';
        hintText = 'Nhập giá trị';
        example = '';
        break;
    }
    final dropdownItems = criteriaType == 1
        ? [
            DropdownMenuItem(value: 0, child: Text(tr('VNĐ/1 point vượt'))),
            DropdownMenuItem(value: 3, child: Text(tr('% lương hoàn thành'))),
            DropdownMenuItem(value: 2, child: Text(tr('Giá trị VNĐ'))),
          ]
        : [
            DropdownMenuItem(value: 1, child: Text(tr('% doanh thu'))),
            DropdownMenuItem(value: 3, child: Text(tr('% lương hoàn thành'))),
            DropdownMenuItem(value: 2, child: Text(tr('Giá trị VNĐ'))),
          ];
    // Ensure rateType is valid for current criteriaType
    final validValues = dropdownItems.map((e) => e.value).toSet();
    if (!validValues.contains(rateType)) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => onRateTypeChanged(dropdownItems.first.value!));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(tr('Bậc thưởng vượt chỉ tiêu (=100%)'),
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const Spacer(),
        SizedBox(
          width: 200,
          child: DropdownButtonFormField<int>(
            initialValue: validValues.contains(rateType)
                ? rateType
                : dropdownItems.first.value,
            decoration: InputDecoration(
                labelText: tr('Kiểu thưởng'),
                border: OutlineInputBorder(),
                isDense: true,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
            style: const TextStyle(fontSize: 11, color: SboxColors.text),
            items: dropdownItems,
            onChanged: (v) => onRateTypeChanged(v ?? 0),
          ),
        ),
        const SizedBox(width: 8),
        TextButton.icon(
          onPressed: () => ss(() => tiers.add({
                'fromPct': tiers.isEmpty
                    ? 100
                    : (tiers.last['toPct'] == -1 ? 120 : tiers.last['toPct']),
                'toPct': -1,
                'rate': 0,
                'rateType': rateType
              })),
          icon: const Icon(Icons.add, size: 16),
          label: Text(tr('Thêm bậc'), style: TextStyle(fontSize: 12)),
        ),
      ]),
      const SizedBox(height: 8),
      Container(
        decoration: BoxDecoration(
            border: Border.all(color: SboxColors.slate300),
            borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: SboxColors.slate50,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(10))),
            child: Row(children: [
              Expanded(
                  child: Text(tr('Từ %'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              Expanded(
                  child: Text(tr('Đến %'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              Expanded(
                  flex: 2,
                  child: Text(tr(valueHeader),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              const SizedBox(width: 32),
            ]),
          ),
          if (tiers.isEmpty)
            Padding(
                padding: EdgeInsets.all(12),
                child: Text(tr('Chưa có bậc thưởng'),
                    style: TextStyle(color: SboxColors.slate500, fontSize: 12)))
          else
            ...tiers.asMap().entries.map((e) {
              final i = e.key;
              final t = e.value;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                    border:
                        Border(top: BorderSide(color: SboxColors.slate200))),
                child: Row(children: [
                  Expanded(
                      child: TextFormField(
                    initialValue: '${t['fromPct'] ?? 100}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 6)),
                    keyboardType: TextInputType.number,
                    onChanged: (v) =>
                        tiers[i]['fromPct'] = num.tryParse(v) ?? 0,
                  )),
                  Expanded(
                      child: TextFormField(
                    initialValue:
                        '${t['toPct'] == -1 ? '8' : t['toPct'] ?? 120}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 6),
                        hintText: tr('8 = -1')),
                    onChanged: (v) => tiers[i]['toPct'] =
                        v == '8' ? -1 : (num.tryParse(v) ?? -1),
                  )),
                  Expanded(
                      flex: 2,
                      child: TextFormField(
                        initialValue: formatNumber(t['rate']),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12),
                        decoration: InputDecoration(
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 6),
                            hintText: tr(hintText)),
                        keyboardType: TextInputType.number,
                        inputFormatters: [ThousandSeparatorFormatter()],
                        onChanged: (v) =>
                            tiers[i]['rate'] = parseFormattedNumber(v) ?? 0,
                      )),
                  SizedBox(
                      width: 32,
                      child: IconButton(
                        icon: const Icon(Icons.close,
                            size: 16, color: Colors.red),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => ss(() => tiers.removeAt(i)),
                      )),
                ]),
              );
            }),
        ]),
      ),
      const SizedBox(height: 4),
      Text(tr(example),
          style: TextStyle(
              color: SboxColors.slate500,
              fontSize: 11,
              fontStyle: FontStyle.italic)),
    ]);
  }

  /// Editor cho các mởc thưởng/phạt khi chưa đạt 100%
  Widget _buildPenaltyTiersEditor(
      List<Map<String, dynamic>> tiers,
      int rateType,
      void Function(int) onRateTypeChanged,
      void Function(void Function()) ss) {
    const valueHeader = 'Số tiền VNĐ';
    const hintText = 'VNĐ (Âm=phạt)';
    const example =
        'Số âm = phạt, số dương = thưởng. VD: Đạt 50-79% → phạt -500.000d.';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(tr('Thưởng/Phạt dưới 100%'),
            style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: SboxColors.danger)),
        const Spacer(),
        TextButton.icon(
          onPressed: () => ss(() => tiers.add({
                'fromPct': tiers.isEmpty ? 0 : (tiers.last['toPct'] ?? 50),
                'toPct': tiers.isEmpty ? 50 : 100,
                'rate': 0,
                'rateType': 0,
              })),
          icon: const Icon(Icons.add, size: 16),
          label: Text(tr('Thêm mốc'), style: TextStyle(fontSize: 12)),
        ),
      ]),
      const SizedBox(height: 8),
      Container(
        decoration: BoxDecoration(
            border: Border.all(color: Colors.red.shade200),
            borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(10))),
            child: Row(children: [
              Expanded(
                  child: Text(tr('Từ %'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              Expanded(
                  child: Text(tr('Đến %'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              Expanded(
                  flex: 2,
                  child: Text(tr(valueHeader),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 11))),
              SizedBox(width: 32),
            ]),
          ),
          if (tiers.isEmpty)
            Padding(
                padding: const EdgeInsets.all(12),
                child: Text(tr('Chưa có mốc nào (lương tỷ lệ theo % đạt)'),
                    style: TextStyle(color: SboxColors.slate500, fontSize: 12)))
          else
            ...tiers.asMap().entries.map((e) {
              final i = e.key;
              final t = e.value;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                    border:
                        Border(top: BorderSide(color: Colors.red.shade100))),
                child: Row(children: [
                  Expanded(
                      child: TextFormField(
                    initialValue: '${t['fromPct'] ?? 0}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 6)),
                    keyboardType: TextInputType.number,
                    onChanged: (v) =>
                        tiers[i]['fromPct'] = num.tryParse(v) ?? 0,
                  )),
                  Expanded(
                      child: TextFormField(
                    initialValue: '${t['toPct'] ?? 100}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 6)),
                    keyboardType: TextInputType.number,
                    onChanged: (v) =>
                        tiers[i]['toPct'] = num.tryParse(v) ?? 100,
                  )),
                  Expanded(
                      flex: 2,
                      child: TextFormField(
                        initialValue: formatNumber(t['rate']),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 12,
                            color: (t['rate'] ?? 0) < 0
                                ? Colors.red
                                : SboxColors.okSwatch),
                        decoration: InputDecoration(
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(vertical: 6),
                            hintText: tr(hintText)),
                        keyboardType:
                            const TextInputType.numberWithOptions(signed: true),
                        inputFormatters: [ThousandSeparatorFormatter()],
                        onChanged: (v) =>
                            tiers[i]['rate'] = parseFormattedNumber(v) ?? 0,
                      )),
                  SizedBox(
                      width: 32,
                      child: IconButton(
                        icon: const Icon(Icons.close,
                            size: 16, color: Colors.red),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => ss(() => tiers.removeAt(i)),
                      )),
                ]),
              );
            }),
        ]),
      ),
      const SizedBox(height: 4),
      Text(tr(example),
          style: TextStyle(
              color: SboxColors.slate500,
              fontSize: 11,
              fontStyle: FontStyle.italic)),
    ]);
  }

  void _showAddTargetDialog() {
    final selectedEmpIds = <String>{};
    final targetCtrl = TextEditingController();
    final salaryCtrl = TextEditingController();
    int criteriaType = 0;
    final tiers = <Map<String, dynamic>>[
      {'fromPct': 100, 'toPct': 120, 'rate': 0, 'rateType': 1},
      {'fromPct': 120, 'toPct': -1, 'rate': 0, 'rateType': 1},
    ];
    final penaltyTiers = <Map<String, dynamic>>[
      {'fromPct': 0, 'toPct': 50, 'rate': -1000000, 'rateType': 0},
      {'fromPct': 50, 'toPct': 80, 'rate': -500000, 'rateType': 0},
      {'fromPct': 80, 'toPct': 100, 'rate': 0, 'rateType': 0},
    ];
    int penaltyRateType = 0;
    int bonusRateType = 1;

    final assignedIds =
        _targets.map((t) => t['employeeId']?.toString()).toSet();
    final available = _employees
        .where((e) => !assignedIds.contains(e['id']?.toString()))
        .toList();
    String searchText = '';
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, ss) {
        final filtered = available.where((e) {
          if (searchText.isEmpty) return true;
          final name =
              '${e['lastName'] ?? ''} ${e['firstName'] ?? ''} ${e['employeeCode'] ?? ''}'
                  .toLowerCase();
          return name.contains(searchText.toLowerCase());
        }).toList();

        Future<void> onSave() async {
          final batch = selectedEmpIds
              .map((empId) => {
                    'employeeId': empId,
                    'criteriaType': criteriaType,
                    'targetValue': parseFormattedNumber(targetCtrl.text) ?? 0,
                    'completionSalary':
                        parseFormattedNumber(salaryCtrl.text) ?? 0,
                    'bonusTiersJson': _tiersToJson(tiers),
                    'penaltyTiersJson': _tiersToJson(penaltyTiers),
                  })
              .toList();
          final saved = await closeWhenDone(ctx, _api.saveKpiEmployeeTargets(_selPeriodId!, batch),
              failed: 'Không giao được chỉ tiêu KPI');
          if (!saved) return;
          NotificationOverlayManager().showSuccess(
              title: 'Thành công',
              message: tr('Đã giao chỉ tiêu cho ${batch.length} nhân viên'));
          _loadPeriodData();
        }

        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                decoration: BoxDecoration(
                    border: Border.all(color: SboxColors.slate300),
                    borderRadius: BorderRadius.circular(10)),
                child: Column(children: [
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: tr('Tìm nhân viên...'),
                        prefixIcon: const Icon(Icons.search, size: 18),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                        suffixIcon:
                            Row(mainAxisSize: MainAxisSize.min, children: [
                          TextButton(
                              onPressed: () => ss(() => selectedEmpIds.addAll(
                                  filtered.map((e) => e['id'].toString()))),
                              child: Text(tr('Tất cả'),
                                  style: TextStyle(fontSize: 11))),
                          TextButton(
                              onPressed: () => ss(() => selectedEmpIds.clear()),
                              child: Text(tr('Bỏ chọn'),
                                  style: TextStyle(fontSize: 11))),
                        ]),
                      ),
                      onChanged: (v) => ss(() => searchText = v),
                    ),
                  ),
                  SizedBox(
                    height: 180,
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final e = filtered[i];
                        final id = e['id'].toString();
                        return CheckboxListTile(
                          value: selectedEmpIds.contains(id),
                          onChanged: (v) => ss(() => v == true
                              ? selectedEmpIds.add(id)
                              : selectedEmpIds.remove(id)),
                          title: Text(
                              '${e['lastName'] ?? ''} ${e['firstName'] ?? ''} (${e['employeeCode'] ?? ''})',
                              style: const TextStyle(fontSize: 13)),
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                        );
                      },
                    ),
                  ),
                  if (selectedEmpIds.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(tr('Đã chọn ${selectedEmpIds.length} nhân viên'),
                          style: const TextStyle(
                              color: _accent,
                              fontWeight: FontWeight.w600,
                              fontSize: 12)),
                    ),
                ]),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: criteriaType,
                decoration: InputDecoration(
                    labelText: tr('Loại chỉ tiêu'),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10))),
                items: [
                  DropdownMenuItem(value: 0, child: Text(tr('Doanh thu'))),
                  DropdownMenuItem(value: 1, child: Text(tr('Điểm số'))),
                ],
                onChanged: (v) => ss(() {
                  criteriaType = v ?? 0;
                  final defaultBonusType = criteriaType == 1 ? 0 : 1;
                  bonusRateType = defaultBonusType;
                  for (final t in tiers) {
                    t['rateType'] = defaultBonusType;
                  }
                }),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: _field(targetCtrl, 'Chỉ tiêu', number: true)),
                const SizedBox(width: 12),
                Expanded(
                    child:
                        _field(salaryCtrl, 'Lương khi đạt 100%', number: true)),
              ]),
              const SizedBox(height: 16),
              _buildPenaltyTiersEditor(
                  penaltyTiers,
                  penaltyRateType,
                  (v) => ss(() {
                        penaltyRateType = v;
                        for (final t in penaltyTiers) {
                          t['rateType'] = v;
                        }
                      }),
                  ss),
              const SizedBox(height: 16),
              _buildTiersEditor(
                  tiers,
                  bonusRateType,
                  criteriaType,
                  (v) => ss(() {
                        bonusRateType = v;
                        for (final t in tiers) {
                          t['rateType'] = v;
                        }
                      }),
                  ss),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Giao chỉ tiêu cho nhân viên')),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: selectedEmpIds.isEmpty ? null : onSave,
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Giao (${selectedEmpIds.length})')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Giao chỉ tiêu cho nhân viên')),
          content: SizedBox(
            width: math
                .min(620, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: SingleChildScrollView(child: formBody),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: selectedEmpIds.isEmpty ? null : onSave,
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Giao (${selectedEmpIds.length})')),
            ),
          ],
        );
      }),
    );
  }

  void _showEditTargetDialog(Map<String, dynamic> t) {
    final targetCtrl =
        TextEditingController(text: formatNumber(t['targetValue']));
    final actualCtrl =
        TextEditingController(text: formatNumber(t['actualValue']));
    final salaryCtrl =
        TextEditingController(text: formatNumber(t['completionSalary']));
    final notesCtrl = TextEditingController(text: t['notes'] ?? '');
    final tiers = _parseTiers(t['bonusTiersJson']?.toString());
    final penaltyTiers = _parsePenaltyTiers(t['penaltyTiersJson']?.toString());
    int penaltyRateType = penaltyTiers.isNotEmpty
        ? ((penaltyTiers.first['rateType'] ?? 1) as num).toInt()
        : 1;
    int bonusRateType =
        tiers.isNotEmpty ? ((tiers.first['rateType'] ?? 0) as num).toInt() : 0;
    final isMobile = Responsive.isMobile(context);
    final dialogTitle = 'Sửa chỉ tiêu: ${t['employeeName'] ?? ''}';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, ss) {
        Future<void> onSave() async {
          final data = {
            'id': t['id'],
            'employeeId': t['employeeId'],
            'criteriaType': t['criteriaType'],
            'targetValue': parseFormattedNumber(targetCtrl.text) ?? 0,
            'actualValue': actualCtrl.text.isNotEmpty
                ? parseFormattedNumber(actualCtrl.text)
                : null,
            'completionSalary': parseFormattedNumber(salaryCtrl.text) ?? 0,
            'bonusTiersJson': _tiersToJson(tiers),
            'penaltyTiersJson': _tiersToJson(penaltyTiers),
            'notes': notesCtrl.text,
          };
          final saved = await closeWhenDone(ctx, _api.saveKpiEmployeeTargets(_selPeriodId!, [data]),
              failed: 'Không lưu được chỉ tiêu KPI');
          if (saved) await _loadPeriodData();
        }

        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(child: _field(targetCtrl, 'Chỉ tiêu', number: true)),
                const SizedBox(width: 12),
                Expanded(child: _field(actualCtrl, 'Thực tế', number: true)),
              ]),
              const SizedBox(height: 12),
              _field(salaryCtrl, 'Lương khi đạt 100%', number: true),
              const SizedBox(height: 16),
              _buildPenaltyTiersEditor(
                  penaltyTiers,
                  penaltyRateType,
                  (v) => ss(() {
                        penaltyRateType = v;
                        for (final pt in penaltyTiers) {
                          pt['rateType'] = v;
                        }
                      }),
                  ss),
              const SizedBox(height: 16),
              _buildTiersEditor(
                  tiers,
                  bonusRateType,
                  ((t['criteriaType'] ?? 0) as num).toInt(),
                  (v) => ss(() {
                        bonusRateType = v;
                        for (final bt in tiers) {
                          bt['rateType'] = v;
                        }
                      }),
                  ss),
              const SizedBox(height: 12),
              _field(notesCtrl, 'Ghi chú'),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr(dialogTitle), style: const TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: onSave,
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Cập nhật')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr(dialogTitle)),
          content: SizedBox(
            width: math
                .min(560, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: SingleChildScrollView(child: formBody),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: onSave,
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Cập nhật')),
            ),
          ],
        );
      }),
    );
  }

  void _showBatchUpdateDialog() {
    final controllers = <String, TextEditingController>{};
    for (final t in _targets) {
      controllers[t['id'].toString()] =
          TextEditingController(text: formatNumber(t['actualValue']));
    }
    final isMobile = Responsive.isMobile(context);

    Future<void> onSave(BuildContext ctx) async {
      final updates = <Map<String, dynamic>>[];
      for (final t in _targets) {
        final id = t['id'].toString();
        final val = parseFormattedNumber(controllers[id]?.text ?? '');
        updates.add({
          'id': t['id'],
          'employeeId': t['employeeId'],
          'criteriaType': t['criteriaType'],
          'targetValue': t['targetValue'],
          'actualValue': val,
          'completionSalary': t['completionSalary'],
          'bonusTiersJson': t['bonusTiersJson'],
          'penaltyTiersJson': t['penaltyTiersJson'],
          'notes': t['notes'],
        });
      }
      final saved = await closeWhenDone(ctx, _api.saveKpiEmployeeTargets(_selPeriodId!, updates),
          failed: 'Không cập nhật được doanh số');
      if (saved) await _loadPeriodData();
    }

    Widget buildList() {
      return ListView.builder(
        shrinkWrap: !isMobile,
        physics: isMobile ? null : const NeverScrollableScrollPhysics(),
        padding: isMobile ? const EdgeInsets.all(16) : null,
        itemCount: _targets.length,
        itemBuilder: (_, i) {
          final t = _targets[i];
          final id = t['id'].toString();
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: isMobile
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                        Text(trName(t['employeeName'] ?? ''),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text(tr('Mục tiêu: ${_cur.format(t['targetValue'] ?? 0)}'),
                            style: TextStyle(
                                fontSize: 11, color: SboxColors.slate600)),
                        const SizedBox(height: 4),
                        TextField(
                          controller: controllers[id],
                          decoration: InputDecoration(
                              labelText: tr('Thực tế'),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10)),
                              isDense: true),
                          keyboardType: TextInputType.number,
                          inputFormatters: [ThousandSeparatorFormatter()],
                        ),
                        const Divider(height: 16),
                      ])
                : Row(children: [
                    Expanded(
                        flex: 2,
                        child: Text(trName(t['employeeName'] ?? ''),
                            style: const TextStyle(fontSize: 13))),
                    Expanded(
                        child: Text(tr('Mục tiêu: ${_cur.format(t['targetValue'] ?? 0)}'),
                            style: TextStyle(
                                fontSize: 11, color: SboxColors.slate600))),
                    Expanded(
                        child: TextField(
                      controller: controllers[id],
                      decoration: InputDecoration(
                          labelText: tr('Thực tế'),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10)),
                          isDense: true),
                      keyboardType: TextInputType.number,
                      inputFormatters: [ThousandSeparatorFormatter()],
                    )),
                  ]),
          );
        },
      );
    }

    showDialog(
      context: context,
      builder: (ctx) {
        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Cập nhật doanh số hàng loạt')),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: () => onSave(ctx),
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Lưu tất cả')),
                    ),
                  ),
                ]),
              ),
              // Danh sách tự cuộn — trước bọc thêm SingleChildScrollView: ListView không
              // shrinkWrap trong vùng cuộn → cao vô hạn, hộp thoại trống trên điện thoại.
              body: buildList(),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Cập nhật doanh số hàng loạt')),
          content: SizedBox(
            width: math
                .min(600, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            height: 500,
            child: buildList(),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: () => onSave(ctx),
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Lưu tất cả')),
            ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------
  //  TAB 4: LƯƠNG KPI
  // ------------------------------------------------

  /// Tính thưởng từng bậc cho 1 target
  List<Map<String, dynamic>> _calcTierBonuses(Map<String, dynamic> target) {
    final tiers = _parseTiers(target['bonusTiersJson']?.toString());
    final tgt = ((target['targetValue'] ?? 0) as num).toDouble();
    final act = ((target['actualValue'] ?? 0) as num).toDouble();
    final pct = tgt > 0 ? act / tgt * 100 : 0.0;
    final cs = ((target['completionSalary'] ?? 0) as num).toDouble();

    return tiers.map((tier) {
      final fromPct = ((tier['fromPct'] ?? 0) as num).toDouble();
      final toPct = ((tier['toPct'] ?? -1) as num).toDouble();
      final rate = ((tier['rate'] ?? 0) as num).toDouble();
      final rateType = ((tier['rateType'] ?? 0) as num).toInt();

      double bonus = 0;
      if (pct >= 100 && pct > fromPct) {
        if (rateType == 2) {
          // Giá trị VNĐ: fixed VND amount
          bonus = rate;
        } else if (rateType == 3) {
          // % lương HT
          bonus = cs * rate / 100;
        } else {
          final fromVal = tgt * fromPct / 100;
          final toVal = toPct < 0 ? act : tgt * toPct / 100;
          final inBand = (act < toVal ? act : toVal) - fromVal;
          if (inBand > 0) {
            bonus = rateType == 1 ? inBand * rate / 100 : inBand * rate;
          }
        }
      }
      return {
        'fromPct': fromPct,
        'toPct': toPct,
        'rate': rate,
        'rateType': rateType,
        'bonus': bonus,
      };
    }).toList();
  }

  /// Tìm sẽ bậc thưởng tối đa trong tất cả targets
  int get _maxTierCount {
    int mx = 0;
    for (final t in _targets) {
      final tiers = _parseTiers(t['bonusTiersJson']?.toString());
      if (tiers.length > mx) mx = tiers.length;
    }
    return mx;
  }

  Widget _buildPersistedSalaryTab(ThemeData theme) {
    final rows = _filteredSalaries;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final pendingCount =
        rows.where((s) => s['isApproved'] != true).length;
    final totalGross = rows.fold<double>(
        0, (s, r) => s + ((r['grossIncome'] ?? 0) as num).toDouble());
    final totalNet = rows.fold<double>(
        0, (s, r) => s + ((r['netIncome'] ?? 0) as num).toDouble());

    return SingleChildScrollView(
      padding: EdgeInsets.all(Responsive.isMobile(context) ? 12 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel('Bảng lương đã tính',
              subtitle: 'Số liệu chính thức từ hệ thống'),
          Row(
            children: [
              _salaryModeBadge(false),
              const Spacer(),
              if (_isPeriodLocked)
                OutlinedButton.icon(
                  onPressed: () => _calculateSalary(_selPeriodId),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(tr('Tính lại')),
                ),
              if (_isPeriodCalculated &&
                  pendingCount > 0 &&
                  perm.canApprove('KPI')) ...[
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: () async {
                    final ok = await _approveAllSalaries();
                    if (ok && mounted) {
                      await _updatePeriodStatus(_currentPeriod!['id'], 3);
                      await _loadData(showLoading: false);
                    }
                  },
                  icon: const Icon(Icons.verified_outlined, size: 18),
                  label: Text(tr('Duyệt ($pendingCount)')),
                  style: FilledButton.styleFrom(backgroundColor: _accent),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          if (_hasActiveFilters) _buildActiveFilterBanner(),
          if (!Responsive.isMobile(context)) ...[
            const SizedBox(height: 8),
            _buildExportButtons(
              onExcel: _isExporting ? null : _exportSalaryExcel,
              onPng: _isExporting
                  ? null
                  : _exportSalaryPng,
            ),
          ],
          const SizedBox(height: 12),
          HrmPageChrome.horizontalStatCards(
            cards: [
              _statCard(
                  'Nhân viên',
                  '${rows.length}',
                  Icons.people_outline,
                  null,
                  () => _drillSalaries('Nhân viên có bảng lương', rows,
                      showTotal: false)),
              _statCard('Tổng gross', _cur.format(totalGross),
                  Icons.payments_outlined, null,
                  () => _drillSalaries('Tổng gross', rows)),
              _statCard('Thực nhận', _cur.format(totalNet),
                  Icons.account_balance_wallet_outlined, null,
                  () => _drillSalaries('Thực nhận', rows, field: 'netIncome')),
              _statCard(
                  'Chờ duyệt',
                  '$pendingCount',
                  Icons.pending_actions_outlined,
                  null,
                  () => _drillSalaries('Bảng lương chờ duyệt',
                      rows.where((s) => s['isApproved'] != true).toList())),
            ],
          ),
          const SizedBox(height: 16),
          if (rows.isEmpty)
            _emptyState('Chưa có bảng lương cho bộ lọc hiện tại',
                Icons.receipt_long)
          else if (Responsive.isMobile(context))
            ...rows.map((s) => _buildPersistedSalaryCard(s))
          else
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: SboxColors.slate200),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowColor:
                        WidgetStateProperty.all(SboxColors.slate50),
                    columns: [
                      DataColumn(label: Text(tr('Mã NV'))),
                      DataColumn(label: Text(tr('Họ tên'))),
                      DataColumn(label: Text(tr('% KPI'))),
                      DataColumn(label: Text(tr('Lương CB'))),
                      DataColumn(label: Text(tr('Thưởng KPI'))),
                      DataColumn(label: Text(tr('Phụ cấp'))),
                      DataColumn(label: Text(tr('Khấu trừ'))),
                      DataColumn(label: Text(tr('Gross'))),
                      DataColumn(label: Text(tr('Thực nhận'))),
                      DataColumn(label: Text(tr('Trạng thái'))),
                    ],
                    rows: rows.map((s) {
                      final approved = s['isApproved'] == true;
                      final score =
                          ((s['totalKpiScore'] ?? 0) as num).toDouble();
                      return DataRow(cells: [
                        DataCell(Text(tr(s['employeeCode']?.toString() ?? ''))),
                        DataCell(Text(trName(s['employeeName']?.toString() ?? ''))),
                        DataCell(Text(tr('${score.toStringAsFixed(1)}%'))),
                        DataCell(Text(tr(_cur.format(s['baseSalary'] ?? 0)))),
                        DataCell(Text(tr(_cur.format(s['kpiBonusAmount'] ?? 0)))),
                        DataCell(Text(tr(_cur.format(s['allowances'] ?? 0)))),
                        DataCell(Text(tr(_cur.format(s['deductions'] ?? 0)))),
                        DataCell(Text(tr(_cur.format(s['grossIncome'] ?? 0)),
                            style: const TextStyle(fontWeight: FontWeight.w600))),
                        DataCell(Text(tr(_cur.format(s['netIncome'] ?? 0)),
                            style: const TextStyle(fontWeight: FontWeight.bold))),
                        DataCell(Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (approved ? _green : _amber)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                              tr(approved ? 'Đã duyệt' : 'Chờ duyệt'),
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: approved ? _green : _amber)),
                        )),
                      ]);
                    }).toList(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPersistedSalaryCard(Map<String, dynamic> s) {
    final approved = s['isApproved'] == true;
    final score = ((s['totalKpiScore'] ?? 0) as num).toDouble();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                  child: Text(trName(s['employeeName']?.toString() ?? ''),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 14))),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (approved ? _green : _amber).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(tr(approved ? 'Đã duyệt' : 'Chờ duyệt'),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: approved ? _green : _amber)),
              ),
            ]),
            Text(tr(s['employeeCode']?.toString() ?? ''),
                style: const TextStyle(
                    color: HrmPageChrome.textMuted, fontSize: 12)),
            const Divider(height: 20),
            _mobileInfoRow('% KPI', '${score.toStringAsFixed(1)}%', _accent),
            _mobileInfoRow(
                'Lương CB', _cur.format(s['baseSalary'] ?? 0), SboxColors.text),
            _mobileInfoRow('Thưởng KPI',
                _cur.format(s['kpiBonusAmount'] ?? 0), _green),
            _mobileInfoRow('Thực nhận', _cur.format(s['netIncome'] ?? 0), _accent),
          ],
        ),
      ),
    );
  }

  Widget _buildSalaryTab(ThemeData theme) {
    if (_selPeriodId == null) {
      return _emptyState('Chọn chu kỳ ở header', Icons.calendar_today);
    }
    if (_hasPersistedSalaries) {
      return _buildPersistedSalaryTab(theme);
    }

    final maxTiers = _maxTierCount;

    return LayoutBuilder(builder: (context, constraints) {
      final tableMinWidth = constraints.maxWidth > 0
          ? constraints.maxWidth
          : MediaQuery.of(context).size.width - 40;
      final filteredTgts = _filteredTargets;
      return SingleChildScrollView(
        padding: EdgeInsets.all(Responsive.isMobile(context) ? 12 : 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _sectionLabel(
            'Dự kiến lương',
            subtitle: _isPeriodLocked
                ? 'Nhấn "Tính lương KPI" để chốt số chính thức'
                : 'Khóa chu kỳ trước khi tính lương',
          ),
          Row(
            children: [
              _salaryModeBadge(true),
              const Spacer(),
              if (!Responsive.isMobile(context))
                FilledButton.icon(
                  onPressed: _isPeriodLocked
                      ? () => _calculateSalary(_selPeriodId)
                      : () => _requireLockedPeriod(),
                  icon: const Icon(Icons.calculate_outlined, size: 18),
                  label: Text(tr('Tính lương KPI')),
                  style: FilledButton.styleFrom(
                    backgroundColor: _accent,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_hasActiveFilters) _buildActiveFilterBanner(),
          if (!Responsive.isMobile(context)) ...[
            const SizedBox(height: 8),
            _buildExportButtons(
              onExcel: _isExporting ? null : _exportSalaryExcel,
              onPng: _isExporting
                  ? null
                  : _exportSalaryPng,
            ),
          ],
          const SizedBox(height: 12),
          RepaintBoundary(
            key: _salaryKey,
            child: Builder(builder: (_) {
              final totalPages = (filteredTgts.length / _salaryPageSize).ceil();
              final safePage =
                  _salaryPage.clamp(1, totalPages == 0 ? 1 : totalPages);
              final startIdx = (safePage - 1) * _salaryPageSize;
              final endIdx =
                  (startIdx + _salaryPageSize).clamp(0, filteredTgts.length);
              final pageItems = filteredTgts.sublist(startIdx, endIdx);
              final isMobileSalary = constraints.maxWidth < 600;
              return Column(children: [
                isMobileSalary
                    ? _buildSalaryMobileCards(pageItems, startIdx, filteredTgts)
                    : Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: SboxColors.slate100),
                          boxShadow: [
                            BoxShadow(
                                color: Colors.black.withValues(alpha: 0.03),
                                blurRadius: 12,
                                offset: const Offset(0, 2))
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: ConstrainedBox(
                              constraints:
                                  BoxConstraints(minWidth: tableMinWidth - 40),
                              child: DataTable(
                                columnSpacing: 18,
                                horizontalMargin: 16,
                                headingRowHeight: 52,
                                dataRowMinHeight: 44,
                                dataRowMaxHeight: 58,
                                headingRowColor: WidgetStateProperty.all(
                                    SboxColors.slate50),
                                headingTextStyle: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    color: SboxColors.slate700),
                                dataTextStyle: const TextStyle(fontSize: 12),
                                columns: [
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('STT'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Tên nhân viên'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Mã nhân viên'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Chỉ tiêu KPI'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('KPI đạt được'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Tỷ lệ hoàn thành'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Thưởng/Phạt'),
                                              textAlign: TextAlign.center))),
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Lương hoàn thành'),
                                              textAlign: TextAlign.center))),
                                  // Dynamic tier columns
                                  for (int i = 0; i < maxTiers; i++) ...[
                                    DataColumn(
                                        label: Expanded(
                                            child: Text(tr('Bậc ${i + 1}'),
                                                textAlign: TextAlign.center))),
                                    DataColumn(
                                        label: Expanded(
                                            child: Text(tr('Thưởng bậc ${i + 1}'),
                                                textAlign: TextAlign.center))),
                                  ],
                                  DataColumn(
                                      label: Expanded(
                                          child: Text(tr('Tổng thưởng'),
                                              textAlign: TextAlign.center))),
                                ],
                                rows: [
                                  // Data rows - paginated
                                  ...pageItems.asMap().entries.map((entry) {
                                    final idx = startIdx + entry.key;
                                    final t = entry.value;
                                    final tgt = ((t['targetValue'] ?? 0) as num)
                                        .toDouble();
                                    final act = ((t['actualValue'] ?? 0) as num)
                                        .toDouble();
                                    final pct =
                                        ((t['completionRate'] ?? 0) as num)
                                            .toDouble();
                                    final completionSalary =
                                        ((t['completionSalary'] ?? 0) as num)
                                            .toDouble();
                                    final tierBonuses = _calcTierBonuses(t);
                                    final penaltyBonus = _calcPenaltyBonus(t);

                                    final salaryHT = pct >= 100
                                        ? completionSalary
                                        : (completionSalary * pct / 100);
                                    final totalTierBonus = tierBonuses.fold<
                                            double>(
                                        0,
                                        (s, b) =>
                                            s +
                                            ((b['bonus'] as num?)?.toDouble() ??
                                                0));
                                    final totalSalary = math.max(
                                        0.0,
                                        salaryHT +
                                            penaltyBonus +
                                            totalTierBonus);

                                    final pctColor = pct >= 100
                                        ? _green
                                        : pct >= 70
                                            ? _amber
                                            : _red;

                                    return DataRow(cells: [
                                      DataCell(Center(
                                          child: Text(tr('${idx + 1}'),
                                              style: TextStyle(
                                                  color: SboxColors.slate500)))),
                                      DataCell(Center(
                                          child: SizedBox(
                                        width: 130,
                                        child: Text(trName(t['employeeName'] ?? ''),
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600),
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center),
                                      ))),
                                      DataCell(Center(
                                          child: Text(tr(t['employeeCode'] ?? ''),
                                              style: TextStyle(
                                                  color: SboxColors.slate600)))),
                                      DataCell(Center(
                                          child: Text(tr(_cur.format(tgt))))),
                                      DataCell(Center(
                                          child: Text(
                                              tr(act > 0 ? _cur.format(act) : '-'),
                                              style: TextStyle(
                                                  color: act > 0
                                                      ? SboxColors.text
                                                      : SboxColors.slate500)))),
                                      DataCell(Center(
                                          child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                            color:
                                                pctColor.withValues(alpha: 0.1),
                                            borderRadius:
                                                BorderRadius.circular(6)),
                                        child: Text(
                                            tr('${pct.toStringAsFixed(1)}%'),
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                color: pctColor,
                                                fontSize: 11)),
                                      ))),
                                      DataCell(Center(
                                          child: Text(tr(_cur.format(penaltyBonus)),
                                              style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  color: penaltyBonus < 0
                                                      ? Colors.red
                                                      : penaltyBonus > 0
                                                          ? _green
                                                          : SboxColors.slate500)))),
                                      DataCell(Center(
                                          child: Text(tr(_cur.format(salaryHT)),
                                              style: TextStyle(
                                                  fontWeight: FontWeight.w500,
                                                  color: salaryHT > 0
                                                      ? SboxColors.text
                                                      : SboxColors.slate500)))),
                                      // Dynamic tier cells
                                      for (int i = 0; i < maxTiers; i++) ...[
                                        DataCell(Center(
                                            child: i < tierBonuses.length
                                                ? Text(
                                                    tr('${(tierBonuses[i]['fromPct'] as num).toInt()}%-${tierBonuses[i]['toPct'] == -1 ? '8' : '${(tierBonuses[i]['toPct'] as num).toInt()}%'}'),
                                                    style: TextStyle(
                                                        fontSize: 11,
                                                        color:
                                                            SboxColors.slate600))
                                                : Text(tr('-')))),
                                        DataCell(Center(
                                            child: i < tierBonuses.length
                                                ? Text(
                                                    tr(_cur.format(tierBonuses[i]
                                                        ['bonus'])),
                                                    style: TextStyle(
                                                        color: (tierBonuses[i]
                                                                        ['bonus']
                                                                    as num) >
                                                                0
                                                            ? _green
                                                            : SboxColors.slate400,
                                                        fontWeight: (tierBonuses[i]
                                                                        ['bonus']
                                                                    as num) >
                                                                0
                                                            ? FontWeight.w600
                                                            : FontWeight
                                                                .normal))
                                                : Text(tr('-')))),
                                      ],
                                      DataCell(Center(
                                          child: Text(tr(_cur.format(totalSalary)),
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13)))),
                                    ]);
                                  }),
                                  // Total row
                                  if (filteredTgts.isNotEmpty)
                                    DataRow(
                                      color: WidgetStateProperty.all(
                                          SboxColors.slate50),
                                      cells: [
                                        const DataCell(Center(child: Text(''))),
                                        DataCell(Center(
                                            child: Text(tr('TỔNG CỘNG'),
                                                style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13)))),
                                        const DataCell(Center(child: Text(''))),
                                        const DataCell(Center(child: Text(''))),
                                        const DataCell(Center(child: Text(''))),
                                        const DataCell(Center(child: Text(''))),
                                        DataCell(Center(
                                            child: Text(
                                                tr(_cur.format(filteredTgts.fold<
                                                        double>(
                                                    0,
                                                    (s, t) =>
                                                        s +
                                                        _calcPenaltyBonus(t)))),
                                                style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    color: filteredTgts.fold<double>(
                                                                0,
                                                                (s, t) =>
                                                                    s +
                                                                    _calcPenaltyBonus(
                                                                        t)) <
                                                            0
                                                        ? Colors.red
                                                        : _green)))),
                                        DataCell(Center(
                                            child: Text(
                                                tr(_cur.format(filteredTgts
                                                    .fold<double>(0, (s, t) {
                                                  final pct =
                                                      ((t['completionRate'] ??
                                                              0) as num)
                                                          .toDouble();
                                                  final cs =
                                                      ((t['completionSalary'] ??
                                                              0) as num)
                                                          .toDouble();
                                                  return s +
                                                      (pct >= 100
                                                          ? cs
                                                          : cs * pct / 100);
                                                }))),
                                                style: const TextStyle(
                                                    fontWeight:
                                                        FontWeight.bold)))),
                                        for (int i = 0; i < maxTiers; i++) ...[
                                          const DataCell(
                                              Center(child: Text(''))),
                                          DataCell(Center(
                                              child: Text(
                                                  tr(_cur.format(filteredTgts
                                                      .fold<double>(0, (s, t) {
                                                    final bonuses =
                                                        _calcTierBonuses(t);
                                                    return s +
                                                        (i < bonuses.length
                                                            ? ((bonuses[i]['bonus']
                                                                        as num?)
                                                                    ?.toDouble() ??
                                                                0)
                                                            : 0);
                                                  }))),
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      color: _green)))),
                                        ],
                                        DataCell(Center(
                                            child: Text(
                                                tr(_cur.format(filteredTgts
                                                    .fold<double>(0, (s, t) {
                                                  final pct =
                                                      ((t['completionRate'] ??
                                                              0) as num)
                                                          .toDouble();
                                                  final cs =
                                                      ((t['completionSalary'] ??
                                                              0) as num)
                                                          .toDouble();
                                                  final salaryHT = pct >= 100
                                                      ? cs
                                                      : cs * pct / 100;
                                                  final tierBonus =
                                                      _calcTierBonuses(t).fold<
                                                              double>(
                                                          0,
                                                          (s2, b) =>
                                                              s2 +
                                                              ((b['bonus']
                                                                          as num?)
                                                                      ?.toDouble() ??
                                                                  0));
                                                  final penBonus =
                                                      _calcPenaltyBonus(t);
                                                  return s +
                                                      math.max(
                                                          0,
                                                          salaryHT +
                                                              penBonus +
                                                              tierBonus);
                                                }))),
                                                style: const TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13)))),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      Text(tr('${filteredTgts.length} dòng'),
                          style:
                              TextStyle(fontSize: 12, color: SboxColors.slate600)),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(tr('Hiển thị:'),
                              style: TextStyle(
                                  fontSize: 12, color: SboxColors.slate500)),
                          const SizedBox(width: 8),
                          Container(
                            height: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: SboxColors.slate50,
                              border:
                                  Border.all(color: SboxColors.slate200),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<int>(
                                value: _salaryPageSize,
                                isDense: true,
                                style: TextStyle(
                                    fontSize: 13, color: SboxColors.slate800),
                                items: _pageSizeOptions
                                    .map((s) => DropdownMenuItem(
                                        value: s, child: Text(tr('$s'))))
                                    .toList(),
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(() {
                                      _salaryPageSize = v;
                                      _salaryPage = 1;
                                    });
                                  }
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (totalPages > 1)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                                icon: const Icon(Icons.first_page, size: 20),
                                onPressed: safePage > 1
                                    ? () => setState(() => _salaryPage = 1)
                                    : null,
                                visualDensity: VisualDensity.compact),
                            IconButton(
                                icon: const Icon(Icons.chevron_left, size: 20),
                                onPressed: safePage > 1
                                    ? () => setState(() => _salaryPage--)
                                    : null,
                                visualDensity: VisualDensity.compact),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 4),
                              decoration: BoxDecoration(
                                color: Theme.of(context).primaryColor,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(tr('$safePage / $totalPages'),
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white)),
                            ),
                            IconButton(
                                icon: const Icon(Icons.chevron_right, size: 20),
                                onPressed: safePage < totalPages
                                    ? () => setState(() => _salaryPage++)
                                    : null,
                                visualDensity: VisualDensity.compact),
                            IconButton(
                                icon: const Icon(Icons.last_page, size: 20),
                                onPressed: safePage < totalPages
                                    ? () =>
                                        setState(() => _salaryPage = totalPages)
                                    : null,
                                visualDensity: VisualDensity.compact),
                          ],
                        ),
                    ],
                  ),
                ),
              ]);
            }),
          ),
        ]),
      );
    });
  }

  Widget _buildSalaryMobileCards(List<Map<String, dynamic>> pageItems,
      int startIdx, List<Map<String, dynamic>> allItems) {
    final totalSalaryAll = allItems.fold<double>(0, (s, t) {
      final pct = ((t['completionRate'] ?? 0) as num).toDouble();
      final cs = ((t['completionSalary'] ?? 0) as num).toDouble();
      final salaryHT = pct >= 100 ? cs : cs * pct / 100;
      final tierBonus = _calcTierBonuses(t).fold<double>(
          0, (s2, b) => s2 + ((b['bonus'] as num?)?.toDouble() ?? 0));
      final penBonus = _calcPenaltyBonus(t);
      return s + math.max(0, salaryHT + penBonus + tierBonus);
    });
    return Column(children: [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: _accent.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Text(tr('Tổng lương: '),
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          Text(tr(_cur.format(totalSalaryAll)),
              style: const TextStyle(
                  fontWeight: FontWeight.bold, fontSize: 16, color: _accent)),
        ]),
      ),
      const SizedBox(height: 8),
      ...pageItems.asMap().entries.map((entry) {
        final t = entry.value;
        final pct = ((t['completionRate'] ?? 0) as num).toDouble();
        final completionSalary =
            ((t['completionSalary'] ?? 0) as num).toDouble();
        final tierBonuses = _calcTierBonuses(t);
        final penaltyBonus = _calcPenaltyBonus(t);
        final salaryHT =
            pct >= 100 ? completionSalary : (completionSalary * pct / 100);
        final totalTierBonus = tierBonuses.fold<double>(
            0, (s, b) => s + ((b['bonus'] as num?)?.toDouble() ?? 0));
        final totalSalary =
            math.max(0.0, salaryHT + penaltyBonus + totalTierBonus);
        final pctColor = pct >= 100
            ? _green
            : pct >= 70
                ? _amber
                : _red;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 0,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SboxColors.slate100),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.02),
                    blurRadius: 8,
                    offset: const Offset(0, 2))
              ],
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                    child: Text(trName(t['employeeName'] ?? ''),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 14))),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [
                      pctColor.withValues(alpha: 0.15),
                      pctColor.withValues(alpha: 0.05)
                    ]),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(tr('${pct.toStringAsFixed(1)}%'),
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: pctColor,
                          fontSize: 12)),
                ),
              ]),
              Text(tr(t['employeeCode'] ?? ''),
                  style: TextStyle(color: SboxColors.slate400, fontSize: 12)),
              const Divider(height: 24),
              _mobileInfoRow('Lương cơ bản', _cur.format(salaryHT),
                  salaryHT > 0 ? SboxColors.text : SboxColors.slate500),
              _mobileInfoRow(
                  'Thưởng/Phạt',
                  _cur.format(penaltyBonus),
                  penaltyBonus < 0
                      ? Colors.red
                      : penaltyBonus > 0
                          ? _green
                          : SboxColors.slate500),
              _mobileInfoRow('Thưởng KPI', _cur.format(totalTierBonus),
                  totalTierBonus > 0 ? _green : SboxColors.slate500),
              const Divider(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                      colors: [_accent.withValues(alpha: 0.06), Colors.white]),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(tr('Tổng lương'),
                          style: TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 13)),
                      Text(tr(_cur.format(totalSalary)),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: _accent)),
                    ]),
              ),
            ]),
          ),
        );
      }),
    ]);
  }

  Widget _mobileInfoRow(String label, String value, Color valueColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(tr(label), style: TextStyle(color: SboxColors.slate600, fontSize: 12)),
        Text(tr(value),
            style: TextStyle(
                fontWeight: FontWeight.w600, fontSize: 12, color: valueColor)),
      ]),
    );
  }

  Future<bool> _approveAllSalaries() async {
    final ids = _filteredSalaries
        .where((s) => s['isApproved'] != true)
        .map((s) => s['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();
    if (ids.isEmpty) {
      NotificationOverlayManager().showInfo(
          title: 'Không có bảng lương cần duyệt', message: 'Các bảng lương đang xem đều đã duyệt.');
      return false;
    }
    final res = await _api.approveKpiSalaries(ids);
    if (mounted && res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
          title: 'Thành công',
          message: tr('Đã duyệt ${ids.length} bảng lương'));
      await _loadPeriodData();
      return true;
    }
    if (mounted) {
      NotificationOverlayManager().showError(
          title: 'Không duyệt được bảng lương KPI', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
    return false;
  }

  // ------------------------------------------------
  //  SHARED HELPERS
  // ------------------------------------------------

  Future<void> _deleteItem(Future<Map<String, dynamic>> Function() apiCall, {required String failed}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Bạn có chắc muốn xóa?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              child: Text(tr('Xóa'))),
        ],
      ),
    );
    if (ok == true) {
      apiDone(await apiCall(), failed: failed);
      if (mounted) _loadData();
    }
  }

  // ── Bấm chip số liệu → danh sách dòng đã dùng để tính ──
  double _pctOf(Map<String, dynamic> t) =>
      ((t['completionRate'] ?? 0) as num).toDouble();

  Color _pctColor(double p) => p >= 100
      ? _green
      : p >= 70
          ? _blue
          : _red;

  String? get _periodLabel => _currentPeriod?['name']?.toString();

  void _drillTargets(String title, List<Map<String, dynamic>> list,
      {String? note, bool worstFirst = false}) {
    final sorted = List<Map<String, dynamic>>.from(list);
    if (worstFirst) {
      sorted.sort((a, b) => _pctOf(a).compareTo(_pctOf(b)));
    } else {
      sorted.sort((a, b) => (a['employeeName'] ?? '')
          .toString()
          .compareTo((b['employeeName'] ?? '').toString()));
    }
    String n(dynamic v) => _cur.format(((v ?? 0) as num));
    showReportDrillSheet(
      context,
      title: title,
      subtitle: _periodLabel,
      note: note,
      rows: [
        for (final t in sorted)
          ReportDrillRow(
            title: t['employeeName']?.toString() ?? '',
            subtitle: [
              if ((t['department'] ?? '').toString().isNotEmpty)
                t['department'].toString(),
              t['actualValue'] == null
                  ? 'Chưa có doanh số · chỉ tiêu ${n(t['targetValue'])}'
                  : '${n(t['actualValue'])} / ${n(t['targetValue'])}',
            ].join(' · '),
            trailing: t['actualValue'] == null
                ? '—'
                : '${_pctOf(t).toStringAsFixed(1)}%',
            trailingColor:
                t['actualValue'] == null ? null : _pctColor(_pctOf(t)),
          ),
      ],
    );
  }

  void _drillSalaries(String title, List<Map<String, dynamic>> list,
      {String field = 'grossIncome', bool showTotal = true}) {
    double v(Map<String, dynamic> r) => ((r[field] ?? 0) as num).toDouble();
    final sorted = List<Map<String, dynamic>>.from(list)
      ..sort((a, b) => v(b).compareTo(v(a)));
    final total = sorted.fold<double>(0, (s, r) => s + v(r));
    showReportDrillSheet(
      context,
      title: title,
      subtitle: _periodLabel,
      total: showTotal ? 'Tổng ${_cur.format(total)}' : null,
      rows: [
        for (final r in sorted)
          ReportDrillRow(
            title: r['employeeName']?.toString() ?? '',
            subtitle: [
              if ((r['employeeCode'] ?? '').toString().isNotEmpty)
                r['employeeCode'].toString(),
              r['isApproved'] == true ? 'Đã duyệt' : 'Chờ duyệt',
            ].join(' · '),
            trailing: _cur.format(v(r)),
          ),
      ],
    );
  }

  void _drillPreviewSalary(List<Map<String, dynamic>> list) {
    final sorted = List<Map<String, dynamic>>.from(list)
      ..sort((a, b) =>
          _previewSalaryTotal(b).compareTo(_previewSalaryTotal(a)));
    final total =
        sorted.fold<double>(0, (s, t) => s + _previewSalaryTotal(t));
    showReportDrillSheet(
      context,
      title: 'Lương KPI tạm tính',
      subtitle: _periodLabel,
      note: 'Chưa có bảng lương đã tính: mỗi dòng = lương hoàn thành theo % đạt + thưởng bậc + thưởng / phạt, không âm.',
      total: 'Tổng ${_cur.format(total)}',
      rows: [
        for (final t in sorted)
          ReportDrillRow(
            title: t['employeeName']?.toString() ?? '',
            subtitle: 'Đạt ${_pctOf(t).toStringAsFixed(1)}%',
            trailing: _cur.format(_previewSalaryTotal(t)),
          ),
      ],
    );
  }

  Widget _statCard(String label, String value, IconData icon,
      [Color? accent, VoidCallback? onTap]) {
    final c = accent ?? _accent;
    final card = _statCardBody(label, value, icon, c);
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: card,
      ),
    );
  }

  Widget _statCardBody(String label, String value, IconData icon, Color c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: c.withValues(alpha: 0.85)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    tr(value),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: HrmPageChrome.textDark,
                    ),
                  ),
                ),
                Text(
                  tr(label),
                  style: const TextStyle(
                    fontSize: 11,
                    color: HrmPageChrome.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String label, String value, {VoidCallback? onTap}) {
    final box = _miniStatBody(label, value);
    if (onTap == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: box,
      ),
    );
  }

  Widget _miniStatBody(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Row(
        children: [
          Text(
            tr(value),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: HrmPageChrome.textDark,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              tr(label),
              style: const TextStyle(
                color: HrmPageChrome.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(String title, IconData icon, Color color,
      {required Widget child}) {
    final isMobile = Responsive.isMobile(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(isMobile ? 10 : 16),
        border: Border.all(color: SboxColors.slate100),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: isMobile ? 4 : 12,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: EdgeInsets.symmetric(
              horizontal: isMobile ? 10 : 16, vertical: isMobile ? 8 : 16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
                colors: [color.withValues(alpha: 0.06), Colors.white]),
            borderRadius: BorderRadius.vertical(
                top: Radius.circular(isMobile ? 10 : 16)),
          ),
          child: Row(children: [
            Container(
              padding: EdgeInsets.all(isMobile ? 4 : 6),
              decoration: BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: SboxColors.isBoss ? SboxColors.iconOnBox : color, size: isMobile ? 14 : 18),
            ),
            const SizedBox(width: 8),
            Text(tr(title),
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: color,
                    fontSize: isMobile ? 13 : 15)),
          ]),
        ),
        if (!isMobile) Divider(height: 24, color: SboxColors.slate100),
        child,
      ]),
    );
  }

  Widget _chip(String label, IconData icon, Color color, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ActionChip(
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(tr(label))
        ]),
        onPressed: onTap,
        backgroundColor: color.withValues(alpha: 0.08),
        side: BorderSide(color: color.withValues(alpha: 0.2)),
        labelStyle:
            TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Widget _emptyState(String text, IconData icon, {Widget? action}) {
    return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.slate50,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 48, color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.slate300),
      ),
      const SizedBox(height: 16),
      Text(tr(text),
          style: TextStyle(
              color: SboxColors.slate500,
              fontSize: 16,
              fontWeight: FontWeight.w500)),
      const SizedBox(height: 8),
      Text(tr('Bắt đầu bằng cách tạo dữ liệu mới'),
          style: TextStyle(color: SboxColors.slate400, fontSize: 12)),
      if (action != null) ...[
        const SizedBox(height: 16),
        action,
      ],
    ]));
  }

  /// [number]: số tiền, số lượng, tự chấm hàng nghìn. [digits]: năm, tháng… chỉ nhận chừng ấy chữ số, viết liền
  /// (chấm hàng nghìn thì năm thành «2.027», không đọc ra năm nào).
  Widget _field(TextEditingController ctrl, String label,
      {bool number = false, int? digits, int maxLines = 1}) {
    return TextField(
      controller: ctrl,
      decoration: InputDecoration(
          labelText: tr(label),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          isDense: true),
      keyboardType: number || digits != null ? TextInputType.number : TextInputType.text,
      maxLines: maxLines,
      inputFormatters: digits != null
          ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(digits)]
          : number
              ? [ThousandSeparatorFormatter()]
              : null,
    );
  }

  String _fmtDate(dynamic d) {
    if (d == null) return '';
    try {
      return DateFormat('dd/MM/yyyy').format(DateTime.parse(d.toString()));
    } catch (_) {
      return d.toString();
    }
  }

  // ------------------------------------------------
  //  TAB 5: CẤU HÌNH GOOGLE SHEET
  // ------------------------------------------------

  Widget _buildGSheetConfigTab(ThemeData theme) {
    if (_selPeriodId == null) {
      return _emptyState('Chọn chu kỳ ở header', Icons.calendar_today);
    }

    // Get current period data
    final period = _periods.firstWhere(
        (p) => p['id']?.toString() == _selPeriodId,
        orElse: () => {});
    final lastSynced = period['lastSyncedAt'];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // -- Header row with copy button --
        Row(children: [
          const Icon(Icons.table_chart, color: _accent, size: 22),
          const SizedBox(width: 8),
          Expanded(
              child: Text(tr('Cấu hình Google Sheet'),
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold))),
          OutlinedButton.icon(
            onPressed: () => _showCopyGSheetConfigDialog(),
            icon: const Icon(Icons.copy, size: 16),
            label: Text(tr('Copy từ chu kỳ khác'),
                style: TextStyle(fontSize: 12)),
            style: OutlinedButton.styleFrom(foregroundColor: _accent),
          ),
        ]),
        const SizedBox(height: 6),
        Text(tr('Thiết lập kết nối Google Sheet. Bấm "Tạo sheet mẫu" để tạo bảng theo mã NV, sau đó đồng bộ tự động.'),
            style: TextStyle(color: SboxColors.slate500, fontSize: 13)),
        if (lastSynced != null) ...[
          const SizedBox(height: 4),
          Text(tr('Lần đồng bộ cuối: ${_fmtDateTime(lastSynced)}'),
              style: const TextStyle(color: _green, fontSize: 12)),
        ],
        const SizedBox(height: 20),

        // -- Section 0: Credentials status --
        if (!_credentialsConfigured) _buildCredentialsWarning(theme),
        if (!_credentialsConfigured) const SizedBox(height: 20),

        // -- Section 1: Google Sheet URL + Sheet Name --
        _buildGSheetConnectionSection(theme, period),
        const SizedBox(height: 20),

        // -- Section 2: Employee cell mappings --
        _buildEmployeeMappingSection(theme),
        const SizedBox(height: 20),

        // -- Section 3: Auto-sync schedule --
        _buildAutoSyncSection(theme, period),
      ]),
    );
  }

  String _buildGSheetUrl(String? spreadsheetId) {
    if (spreadsheetId == null || spreadsheetId.isEmpty) return '';
    return 'https://docs.google.com/spreadsheets/d/$spreadsheetId';
  }

  String _fmtDateTime(dynamic d) {
    if (d == null) return '';
    try {
      return DateFormat('dd/MM/yyyy HH:mm').format(parseApiUtcDateTime(d)!);
    } catch (_) {
      return d.toString();
    }
  }

  Widget _buildCredentialsWarning(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _red.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _red.withValues(alpha: 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.warning_amber_rounded, color: _red, size: 20),
          SizedBox(width: 8),
          Expanded(
              child: Text(tr('Chưa cấu hình Google Service Account'),
            style: TextStyle(
                fontWeight: FontWeight.bold, fontSize: 14, color: _red),
          )),
        ]),
        const SizedBox(height: 8),
        Text(
          tr('Cần tải lên file credentials.json (khóa Google Service Account) để kết nối Google Sheet. '
          'Tải file khóa JSON từ Google Cloud Console → IAM → Service Accounts → Keys.'),
          style: TextStyle(color: SboxColors.slate700, fontSize: 13),
        ),
        const SizedBox(height: 12),
        _credentialsLoading
            ? const SizedBox(
                height: 36,
                width: 36,
                child: CircularProgressIndicator(strokeWidth: 2))
            : FilledButton.icon(
                onPressed: _uploadCredentials,
                icon: const Icon(Icons.upload_file, size: 16),
                label: Text(tr('Upload credentials.json'),
                    style: TextStyle(fontSize: 12)),
                style: FilledButton.styleFrom(backgroundColor: _accent),
              ),
      ]),
    );
  }

  Widget _buildGSheetConnectionSection(
      ThemeData theme, Map<String, dynamic> period) {
    final sheetId = period['googleSpreadsheetId'] as String?;
    final sheetName = period['googleSheetName'] as String?;
    final hasConfig = sheetId != null && sheetId.isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: hasConfig
                ? _green.withValues(alpha: 0.3)
                : SboxColors.slate200),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.link, color: hasConfig ? _green : SboxColors.slate500, size: 18),
          const SizedBox(width: 8),
          Text(tr('Kết nối Google Sheet'),
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: hasConfig ? _green : SboxColors.slate700)),
          const Spacer(),
          if (hasConfig)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: _green.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(14)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle, color: _green, size: 14),
                SizedBox(width: 4),
                Text(tr('Đã kết nối'),
                    style: TextStyle(
                        color: _green,
                        fontSize: 11,
                        fontWeight: FontWeight.w600)),
              ]),
            ),
        ]),
        const SizedBox(height: 12),
        if (hasConfig) ...[
          _infoRow('Link', _buildGSheetUrl(sheetId)),
          const SizedBox(height: 6),
          _infoRow('Sheet', sheetName ?? 'Sheet1'),
          const SizedBox(height: 12),
        ],
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: () => _showEditGSheetConnectionDialog(period),
            icon: Icon(hasConfig ? Icons.edit : Icons.add, size: 16),
            label: Text(tr(hasConfig ? 'Sửa kết nối' : 'Thiết lập kết nối'),
                style: const TextStyle(fontSize: 12)),
            style: FilledButton.styleFrom(backgroundColor: _accent),
          ),
          if (hasConfig) ...[
            OutlinedButton.icon(
              onPressed: () => _testGSheetConnection(_buildGSheetUrl(sheetId)),
              icon: const Icon(Icons.wifi_tethering, size: 16),
              label: Text(tr('Test kết nối'), style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(foregroundColor: _blue),
            ),
            OutlinedButton.icon(
              onPressed:
                  _creatingTemplate ? null : () => _createGSheetTemplate(),
              icon: _creatingTemplate
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.table_chart_outlined, size: 16),
              label: Text(tr(_creatingTemplate ? 'Đang tạo...' : 'Tạo sheet mẫu'),
                  style: const TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(foregroundColor: _green),
            ),
          ],
        ]),
      ]),
    );
  }

  Widget _infoRow(String label, String value) {
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
          width: 50,
          child: Text(tr('$label:'),
              style: TextStyle(color: SboxColors.slate500, fontSize: 12))),
      Expanded(
          child: Text(tr(value),
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis)),
    ]);
  }

  Widget _buildEmployeeMappingSection(ThemeData theme) {
    if (_targets.isEmpty) {
      return _emptyState(
          'Chưa có nhân viên nào được giao chỉ tiêu', Icons.person_outlined);
    }

    final configured = _targets
        .where((t) =>
            t['googleCellPosition'] != null &&
            t['googleCellPosition'].toString().isNotEmpty)
        .toList();
    final unconfigured = _targets
        .where((t) =>
            t['googleCellPosition'] == null ||
            t['googleCellPosition'].toString().isEmpty)
        .toList();

    return Container(
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200)),
      child: Column(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
              color: SboxColors.slate50,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(14))),
          child: Row(children: [
            Expanded(
                child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.people, size: 18, color: HrmPageChrome.primaryNavy),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(tr('Ánh xạ vị trí ô (${configured.length}/${_targets.length})'),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 13),
                      overflow: TextOverflow.ellipsis)),
            ])),
            Wrap(spacing: 8, children: [
              FilledButton.icon(
                onPressed: _syncFromGoogleSheet,
                icon: const Icon(Icons.cloud_download_outlined, size: 16),
                label: Text(tr('Lấy từ Sheet'), style: const TextStyle(fontSize: 12)),
                style: FilledButton.styleFrom(backgroundColor: _green),
              ),
              TextButton.icon(
                onPressed: _isPeriodOpen ? _writeTargetsToGSheet : () => _requireOpenPeriod(),
                icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                label: Text(tr('Ghi chỉ tiêu lên Sheet'), style: const TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(foregroundColor: _accent),
              ),
              TextButton.icon(
                onPressed: () => _showBatchEditCellDialog(),
                icon: const Icon(Icons.edit_note, size: 16),
                label: Text(tr('Sửa tất cả'), style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(foregroundColor: _accent),
              ),
            ]),
          ]),
        ),
        const Divider(height: 24),
        // Table header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: SboxColors.slate50,
          child: Row(children: [
            Expanded(
                flex: 3,
                child: Text(tr('Nhân viên'),
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        color: SboxColors.slate500))),
            Expanded(
                flex: 1,
                child: Text(tr('Vị trí ô'),
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        color: SboxColors.slate500))),
            SizedBox(width: 40),
          ]),
        ),
        const Divider(height: 24),
        // Configured employees
        ...configured.map((t) => _employeeCellRow(t, configured: true)),
        if (configured.isNotEmpty && unconfigured.isNotEmpty)
          Divider(height: 24, color: Colors.orange.shade100),
        // Unconfigured employees
        ...unconfigured.map((t) => _employeeCellRow(t, configured: false)),
      ]),
    );
  }

  Widget _employeeCellRow(Map<String, dynamic> t, {required bool configured}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: SboxColors.slate100))),
      child: Row(children: [
        Expanded(
            flex: 3,
            child: Row(children: [
              Icon(
                  configured
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  size: 16,
                  color: configured ? _green : SboxColors.slate300),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(trName(t['employeeName'] ?? ''),
                      style: const TextStyle(fontSize: 13))),
            ])),
        Expanded(
            flex: 1,
            child: Text(
              tr(configured ? (t['googleCellPosition'] ?? '') : '-'),
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: configured ? SboxColors.text : SboxColors.slate400,
                  fontFamily: 'monospace'),
            )),
        SizedBox(
            width: 40,
            child: IconButton(
              icon: const Icon(Icons.edit, size: 16, color: _accent),
              onPressed: () => _showEditSingleCellDialog(t),
              tooltip: tr('Sửa vị trí ô'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
            )),
      ]),
    );
  }

  Widget _buildAutoSyncSection(ThemeData theme, Map<String, dynamic> period) {
    final autoSync = period['autoSyncEnabled'] == true;
    final timeSlotsJson = period['autoSyncTimeSlots'] as String?;
    List<String> timeSlots = [];
    if (timeSlotsJson != null && timeSlotsJson.isNotEmpty) {
      try {
        timeSlots = List<String>.from(json.decode(timeSlotsJson));
      } catch (_) {}
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color:
                autoSync ? _blue.withValues(alpha: 0.3) : SboxColors.slate200),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.schedule, color: autoSync ? _blue : SboxColors.slate500, size: 18),
          const SizedBox(width: 8),
          Text(tr('Tự động đồng bộ'),
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: autoSync ? _blue : SboxColors.slate700)),
          const Spacer(),
          Switch(
            value: autoSync,
            onChanged: (v) => _toggleAutoSync(v, timeSlots),
            activeThumbColor: _blue,
          ),
        ]),
        if (autoSync) ...[
          const SizedBox(height: 8),
          Text(tr('Các mốc giờ đồng bộ tự động:'),
              style: TextStyle(color: SboxColors.slate600, fontSize: 12)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ...timeSlots.map((slot) => Chip(
                  label: Text(tr(slot), style: const TextStyle(fontSize: 12)),
                  deleteIcon: const Icon(Icons.close, size: 14),
                  onDeleted: () => _removeTimeSlot(slot, timeSlots),
                  backgroundColor: _blue.withValues(alpha: 0.1),
                  side: BorderSide.none,
                )),
            ActionChip(
              label: Text(tr('+ Thêm giờ'), style: TextStyle(fontSize: 12)),
              onPressed: () => _showAddTimeSlotDialog(timeSlots),
              avatar: const Icon(Icons.add, size: 14),
              backgroundColor: SboxColors.slate100,
              side: BorderSide.none,
            ),
          ]),
          if (timeSlots.isEmpty) ...[
            const SizedBox(height: 4),
            Text(tr('Chưa có mốc giờ nào. Nhấn "+ Thêm giờ" để thiết lập.'),
                style: TextStyle(color: Colors.orange[700], fontSize: 11)),
          ],
        ] else ...[
          const SizedBox(height: 4),
          Text(tr('Bật để tự động đọc dữ liệu từ Google Sheet theo lịch.'),
              style: TextStyle(color: SboxColors.slate500, fontSize: 12)),
        ],
      ]),
    );
  }

  // -- GSheet Dialog: Edit connection --

  void _showEditGSheetConnectionDialog(Map<String, dynamic> period) {
    final urlCtrl = TextEditingController(
        text: _buildGSheetUrl(period['googleSpreadsheetId']));
    final sheetNameCtrl =
        TextEditingController(text: period['googleSheetName'] ?? '');
    bool testing = false;
    Map<String, dynamic>? testResult;
    List<String> availableSheets = [];
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, ss) {
        Future<void> onSave() async {
          final data = {
            'googleSheetUrl': urlCtrl.text.trim(),
            'googleSheetName': sheetNameCtrl.text.trim(),
            'autoSyncEnabled': period['autoSyncEnabled'] == true,
            'autoSyncTimeSlots': period['autoSyncTimeSlots'],
          };
          final saved = await closeWhenDone(ctx, _api.saveKpiGSheetConfig(_selPeriodId!, data),
              failed: 'Không lưu được kết nối Google Sheet');
          if (!saved) return;
          NotificationOverlayManager().showSuccess(
              title: 'Thành công', message: tr('Đã lưu kết nối Google Sheet'));
          if (mounted) _loadData();
        }

        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _field(urlCtrl, 'Link Google Sheet (URL đầy đủ)'),
              const SizedBox(height: 12),
              isMobile
                  ? Column(children: [
                      availableSheets.isNotEmpty
                          ? DropdownButtonFormField<String>(
                              initialValue:
                                  availableSheets.contains(sheetNameCtrl.text)
                                      ? sheetNameCtrl.text
                                      : null,
                              decoration: InputDecoration(
                                  labelText: tr('Chọn Sheet'),
                                  border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10))),
                              items: availableSheets
                                  .map((s) => DropdownMenuItem(
                                      value: s, child: Text(tr(s))))
                                  .toList(),
                              onChanged: (v) {
                                if (v != null) sheetNameCtrl.text = v;
                              },
                            )
                          : _field(sheetNameCtrl, 'Tên Sheet (tab)'),
                      const SizedBox(height: 8),
                      SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: testing
                                ? null
                                : () async {
                                    final url = urlCtrl.text.trim();
                                    if (url.isEmpty) return;
                                    ss(() {
                                      testing = true;
                                      testResult = null;
                                    });
                                    final res =
                                        await _api.testKpiGSheetConnection(url);
                                    if (ctx.mounted) {
                                      ss(() {
                                        testing = false;
                                        if (res['isSuccess'] == true) {
                                          testResult = res['data']
                                              as Map<String, dynamic>?;
                                          final sheets =
                                              testResult?['sheetNames'];
                                          if (sheets is List) {
                                            availableSheets = sheets
                                                .map((e) => e.toString())
                                                .toList();
                                            if (availableSheets.isNotEmpty &&
                                                sheetNameCtrl.text.isEmpty) {
                                              sheetNameCtrl.text =
                                                  availableSheets.first;
                                            }
                                          }
                                        } else {
                                          testResult = {
                                            'connected': false,
                                            'error':
                                                res['message'] ?? 'Kiểm tra kết nối rồi thử lại.'
                                          };
                                        }
                                      });
                                    }
                                  },
                            icon: testing
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : const Icon(Icons.wifi_tethering, size: 16),
                            label: Text(
                                tr(testing ? 'Đang test...' : 'Test kết nối'),
                                style: const TextStyle(fontSize: 12)),
                          )),
                    ])
                  : Row(children: [
                      Expanded(
                        child: availableSheets.isNotEmpty
                            ? DropdownButtonFormField<String>(
                                initialValue:
                                    availableSheets.contains(sheetNameCtrl.text)
                                        ? sheetNameCtrl.text
                                        : null,
                                decoration: InputDecoration(
                                    labelText: tr('Chọn Sheet'),
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(10))),
                                items: availableSheets
                                    .map((s) => DropdownMenuItem(
                                        value: s, child: Text(tr(s))))
                                    .toList(),
                                onChanged: (v) {
                                  if (v != null) sheetNameCtrl.text = v;
                                },
                              )
                            : _field(sheetNameCtrl, 'Tên Sheet (tab)'),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: testing
                            ? null
                            : () async {
                                final url = urlCtrl.text.trim();
                                if (url.isEmpty) return;
                                ss(() {
                                  testing = true;
                                  testResult = null;
                                });
                                final res =
                                    await _api.testKpiGSheetConnection(url);
                                if (ctx.mounted) {
                                  ss(() {
                                    testing = false;
                                    if (res['isSuccess'] == true) {
                                      testResult =
                                          res['data'] as Map<String, dynamic>?;
                                      final sheets = testResult?['sheetNames'];
                                      if (sheets is List) {
                                        availableSheets = sheets
                                            .map((e) => e.toString())
                                            .toList();
                                        if (availableSheets.isNotEmpty &&
                                            sheetNameCtrl.text.isEmpty) {
                                          sheetNameCtrl.text =
                                              availableSheets.first;
                                        }
                                      }
                                    } else {
                                      testResult = {
                                        'connected': false,
                                        'error': res['message'] ?? 'Kiểm tra kết nối rồi thử lại.'
                                      };
                                    }
                                  });
                                }
                              },
                        icon: testing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.wifi_tethering, size: 16),
                        label: Text(tr(testing ? 'Đang test...' : 'Test'),
                            style: const TextStyle(fontSize: 12)),
                      ),
                    ]),
              if (testResult != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: testResult!['connected'] == true
                        ? _green.withValues(alpha: 0.05)
                        : _red.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: testResult!['connected'] == true
                            ? _green.withValues(alpha: 0.3)
                            : _red.withValues(alpha: 0.3)),
                  ),
                  child: Row(children: [
                    Icon(
                      testResult!['connected'] == true
                          ? Icons.check_circle
                          : Icons.error,
                      color: testResult!['connected'] == true ? _green : _red,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(testResult!['connected'] == true
                              ? 'Kết nối thành công! Tìm thấy ${availableSheets.length} sheet.'
                              : (testResult!['notShared'] == true
                                  ? 'Google Sheet chưa được chia sẻ cho service account.\nVui lòng chia sẻ quyền Viewer cho: ${testResult!['serviceAccountEmail'] ?? 'email service account'}'
                                  : (testResult!['error'] ??
                                      'Kiểm tra kết nối rồi thử lại.'))),
                          style: TextStyle(
                            color: testResult!['connected'] == true
                                ? _green
                                : _red,
                            fontSize: 12,
                          ),
                        ),
                        if (testResult!['connected'] != true &&
                            testResult!['rawError'] != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(tr('Chi tiết: ${testResult!['rawError']}'),
                              style: TextStyle(
                                  color: SboxColors.slate600, fontSize: 10),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    )),
                  ]),
                ),
              ],
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: SboxColors.brand50,
                    borderRadius: BorderRadius.circular(10)),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline,
                          color: SboxColors.brand700, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(
                        tr('Nhập URL Google Sheet và nhấn "Test" để kiểm tra kết nối. '
                        'Nếu chưa chia sẻ, hãy share cho service account email quyền Viewer.'),
                        style: TextStyle(
                            color: SboxColors.brand700, fontSize: 11),
                      )),
                    ]),
              ),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Thiết lập kết nối Google Sheet'),
                    style: TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton(
                      onPressed: onSave,
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Lưu')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Thiết lập kết nối Google Sheet')),
          content: SizedBox(
            width: math
                .min(520, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: SingleChildScrollView(child: formBody),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: onSave,
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Lưu')),
            ),
          ],
        );
      }),
    );
  }

  // -- Test connection --

  Future<void> _testGSheetConnection(String url) async {
    if (url.isEmpty) return;
    NotificationOverlayManager()
        .showInfo(title: 'Đang thử kết nối', message: 'App đang mở Google Sheet, chờ vài giây.');
    final res = await _api.testKpiGSheetConnection(url);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'] as Map<String, dynamic>?;
      if (data?['connected'] == true) {
        final sheets = data?['sheetNames'] as List? ?? [];
        NotificationOverlayManager().showSuccess(
            title: 'Kết nối thành công',
            message: tr('Tìm thấy ${sheets.length} sheet.'));
      } else if (data?['notShared'] == true) {
        final saEmail = data?['serviceAccountEmail'] ?? '';
        NotificationOverlayManager().showWarning(
            title: 'Chưa chia sẻ Google Sheet',
            message: 'Mở Google Sheet, bấm Chia sẻ và cho phép xem với địa chỉ: $saEmail');
      } else if (data?['credentialsMissing'] == true) {
        NotificationOverlayManager().showWarning(
            title: 'Chưa có khóa Google',
            message: 'Tải tệp khóa credentials.json lên ở phần cài đặt Google Sheet rồi thử lại.');
      } else {
        NotificationOverlayManager().showError(
            title: 'Không kết nối được Google Sheet', message: data?['error'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không kết nối được Google Sheet', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  // -- Create GSheet template --

  Future<void> _createGSheetTemplate() async {
    if (_selPeriodId == null) return;
    setState(() => _creatingTemplate = true);
    try {
      final res = await _api.createKpiGSheetTemplate(_selPeriodId!);
      if (!mounted) return;
      if (res['isSuccess'] == true) {
        final data = res['data'] as Map<String, dynamic>?;
        final empCount = data?['employeeCount'] ?? 0;
        NotificationOverlayManager().showSuccess(
            title: 'Thành công',
            message: tr('Tạo sheet mẫu thành công! $empCount nhân viên. Sheet đã được lưu vào cấu hình.'));
        await _loadPeriodData();
        await _loadData(showLoading: false);
      } else {
        NotificationOverlayManager().showError(
            title: 'Không tạo được Google Sheet mẫu', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (!mounted) return;
      NotificationOverlayManager().showError(title: 'Không tạo được Google Sheet mẫu', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _creatingTemplate = false);
    }
  }

  // -- Credentials status & upload --

  Future<void> _loadCredentialsStatus() async {
    final res = await _api.getGSheetCredentialsStatus();
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'] as Map<String, dynamic>?;
      setState(() {
        _credentialsConfigured = data?['configured'] == true;
        _serviceAccountEmail = data?['serviceAccountEmail'] as String?;
      });
    }
  }

  Future<void> _uploadCredentials() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.bytes == null) return;

    setState(() => _credentialsLoading = true);
    final res =
        await _api.uploadGSheetCredentials(file.bytes!.toList(), file.name);
    if (!mounted) return;
    setState(() => _credentialsLoading = false);

    if (res['isSuccess'] == true) {
      final data = res['data'] as Map<String, dynamic>?;
      if (data?['configured'] == true) {
        setState(() {
          _credentialsConfigured = true;
          _serviceAccountEmail = data?['serviceAccountEmail'] as String?;
        });
        NotificationOverlayManager().showSuccess(
            title: 'Thành công',
            message: data?['message'] ?? 'Upload thành công!');
      } else {
        NotificationOverlayManager().showError(
            title: 'Không tải được khóa Google lên',
            message: data?['message'] ?? res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không tải được khóa Google lên', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  // -- Copy config dialog --

  void _showCopyGSheetConfigDialog() {
    final otherPeriods =
        _periods.where((p) => p['id']?.toString() != _selPeriodId).toList();
    if (otherPeriods.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Chưa có chu kỳ khác để chép', message: 'Tạo thêm chu kỳ KPI rồi chép cấu hình sang.');
      return;
    }
    String? selectedSourceId;
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, ss) {
        Future<void> onSave() async {
          if (selectedSourceId == null) return;
          final sending = _api.copyKpiGSheetConfig(_selPeriodId!, selectedSourceId!);
          if (!await closeWhenDone(ctx, sending, failed: 'Không chép được cấu hình Google Sheet')) return;
          final count = (await sending)['data']?['copiedCount'] ?? 0;
          NotificationOverlayManager().showSuccess(
              title: 'Thành công',
              message: tr('Đã copy cấu hình ($count nhân viên)'));
          if (mounted) _loadData();
        }

        final formBody = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                decoration: InputDecoration(
                    labelText: tr('Chọn chu kỳ nguồn'),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10))),
                items: otherPeriods
                    .map((p) => DropdownMenuItem(
                          value: p['id']?.toString(),
                          child: Text(trLabel(p['name'] ?? ''),
                              style: const TextStyle(fontSize: 13)),
                        ))
                    .toList(),
                onChanged: (v) => ss(() => selectedSourceId = v),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(10)),
                child: Row(children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Colors.orange.shade700, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(tr('Thao tác này sẽ ghi đè cấu hình hiện tại (link Sheet, tên sheet, vị trí ô nhân viên, lịch đồng bộ).'),
                    style:
                        TextStyle(color: Colors.orange.shade700, fontSize: 11),
                  )),
                ]),
              ),
            ]);

        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Copy cấu hình từ chu kỳ khác'),
                    style: TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: selectedSourceId == null ? null : onSave,
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Sao chép')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: formBody),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Copy cấu hình từ chu kỳ khác')),
          content: SizedBox(
            width: math
                .min(420, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            child: formBody,
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: selectedSourceId == null ? null : onSave,
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Sao chép')),
            ),
          ],
        );
      }),
    );
  }

  // -- Batch edit cell positions --

  void _showBatchEditCellDialog() {
    final controllers = <String, TextEditingController>{};
    for (final t in _targets) {
      final empId = t['employeeId']?.toString() ?? '';
      controllers[empId] =
          TextEditingController(text: t['googleCellPosition'] ?? '');
    }
    final isMobile = Responsive.isMobile(context);

    Future<void> onSave(BuildContext ctx) async {
      final mappings = controllers.entries
          .map((e) => {
                'employeeId': e.key,
                'cellPosition': e.value.text.trim(),
              })
          .toList();

      final period = _periods.firstWhere(
          (p) => p['id']?.toString() == _selPeriodId,
          orElse: () => {});
      final data = {
        'googleSheetUrl': _buildGSheetUrl(period['googleSpreadsheetId']),
        'googleSheetName': period['googleSheetName'] ?? '',
        'autoSyncEnabled': period['autoSyncEnabled'] == true,
        'autoSyncTimeSlots': period['autoSyncTimeSlots'],
        'employeeMappings': mappings,
      };

      final saved = await closeWhenDone(ctx, _api.saveKpiGSheetConfig(_selPeriodId!, data),
          failed: 'Không lưu được vị trí ô');
      if (!saved) return;
      NotificationOverlayManager()
          .showSuccess(title: 'Thành công', message: tr('Đã lưu vị trí ô'));
      _loadPeriodData();
    }

    Widget buildContent() {
      return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: SboxColors.brand50,
                  borderRadius: BorderRadius.circular(10)),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.info_outline, color: SboxColors.brand700, size: 16),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(tr('Nhập vị trí ô chứa doanh số/point của nhân viên trên Google Sheet (VD: B5, C10, D3).'),
                  style: TextStyle(color: SboxColors.brand700, fontSize: 11),
                )),
              ]),
            ),
            const SizedBox(height: 12),
            ..._targets.map((t) {
              final empId = t['employeeId']?.toString() ?? '';
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: isMobile
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                            Text(trName(t['employeeName'] ?? ''),
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w500)),
                            const SizedBox(height: 4),
                            SizedBox(
                              height: 36,
                              child: TextField(
                                controller: controllers[empId],
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 13, fontFamily: 'monospace'),
                                decoration: InputDecoration(
                                  hintText: tr('VD: B5'),
                                  hintStyle: TextStyle(
                                      color: SboxColors.slate400, fontSize: 12),
                                  contentPadding:
                                      const EdgeInsets.symmetric(horizontal: 8),
                                  border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                ),
                              ),
                            ),
                          ])
                    : Row(children: [
                        Expanded(
                            flex: 3,
                            child: Text(trName(t['employeeName'] ?? ''),
                                style: const TextStyle(fontSize: 13))),
                        Expanded(
                            flex: 1,
                            child: SizedBox(
                              height: 36,
                              child: TextField(
                                controller: controllers[empId],
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 13, fontFamily: 'monospace'),
                                decoration: InputDecoration(
                                  hintText: tr('VD: B5'),
                                  hintStyle: TextStyle(
                                      color: SboxColors.slate400, fontSize: 12),
                                  contentPadding:
                                      const EdgeInsets.symmetric(horizontal: 8),
                                  border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                ),
                              ),
                            )),
                      ]),
              );
            }),
          ]);
    }

    showDialog(
      context: context,
      builder: (ctx) {
        if (isMobile) {
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text(tr('Thiết lập vị trí ô'),
                    style: TextStyle(fontSize: 16)),
                leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx)),
                actions: sboxBarActions([
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: BusyButton(
                      onPressed: () => onSave(ctx),
                      style: FilledButton.styleFrom(backgroundColor: _accent),
                      child: Text(tr('Lưu tất cả')),
                    ),
                  ),
                ]),
              ),
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16), child: buildContent()),
            ),
          );
        }

        return ScrollableAlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Thiết lập vị trí ô cho tất cả nhân viên')),
          content: SizedBox(
            width: math
                .min(500, MediaQuery.of(context).size.width - 32)
                .toDouble(),
            height: 400,
            child: SingleChildScrollView(child: buildContent()),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            BusyButton(
              onPressed: () => onSave(ctx),
              style: FilledButton.styleFrom(backgroundColor: _accent),
              child: Text(tr('Lưu tất cả')),
            ),
          ],
        );
      },
    );
  }

  // -- Edit single cell position --

  void _showEditSingleCellDialog(Map<String, dynamic> target) {
    final cellCtrl =
        TextEditingController(text: target['googleCellPosition'] ?? '');

    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Vị trí ô: ${target['employeeName'] ?? ''}'),
            style: const TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 300,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _field(cellCtrl, 'Vị trí ô (VD: B5, C10)'),
            const SizedBox(height: 8),
            Text(tr('Nhập vị trí ô trên Google Sheet chứa giá trị doanh số / point.'),
                style: TextStyle(color: SboxColors.slate500, fontSize: 11)),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          BusyButton(
            onPressed: () async {
              final empId = target['employeeId']?.toString() ?? '';
              final period = _periods.firstWhere(
                  (p) => p['id']?.toString() == _selPeriodId,
                  orElse: () => {});
              final data = {
                'googleSheetUrl':
                    _buildGSheetUrl(period['googleSpreadsheetId']),
                'googleSheetName': period['googleSheetName'] ?? '',
                'autoSyncEnabled': period['autoSyncEnabled'] == true,
                'autoSyncTimeSlots': period['autoSyncTimeSlots'],
                'employeeMappings': [
                  {'employeeId': empId, 'cellPosition': cellCtrl.text.trim()}
                ],
              };

              final saved = await closeWhenDone(ctx, _api.saveKpiGSheetConfig(_selPeriodId!, data),
                  failed: 'Không lưu được vị trí ô');
              if (!saved) return;
              NotificationOverlayManager().showSuccess(
                  title: 'Thành công', message: tr('Đã lưu vị trí ô'));
              _loadPeriodData();
            },
            style: FilledButton.styleFrom(backgroundColor: _accent),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
  }

  // -- Auto-sync helpers --

  void _toggleAutoSync(bool enabled, List<String> currentSlots) async {
    final period = _periods.firstWhere(
        (p) => p['id']?.toString() == _selPeriodId,
        orElse: () => {});
    final data = {
      'googleSheetUrl': _buildGSheetUrl(period['googleSpreadsheetId']),
      'googleSheetName': period['googleSheetName'] ?? '',
      'autoSyncEnabled': enabled,
      'autoSyncTimeSlots': json.encode(currentSlots),
    };
    final res = await _api.saveKpiGSheetConfig(_selPeriodId!, data);
    final done = apiDone(res,
        failed: enabled ? 'Không bật được tự động đồng bộ' : 'Không tắt được tự động đồng bộ');
    if (done && mounted) _loadData();
  }

  void _removeTimeSlot(String slot, List<String> currentSlots) async {
    final updated = currentSlots.where((s) => s != slot).toList();
    final period = _periods.firstWhere(
        (p) => p['id']?.toString() == _selPeriodId,
        orElse: () => {});
    final data = {
      'googleSheetUrl': _buildGSheetUrl(period['googleSpreadsheetId']),
      'googleSheetName': period['googleSheetName'] ?? '',
      'autoSyncEnabled': period['autoSyncEnabled'] == true,
      'autoSyncTimeSlots': json.encode(updated),
    };
    final res = await _api.saveKpiGSheetConfig(_selPeriodId!, data);
    if (apiDone(res, failed: 'Không xóa được mốc giờ đồng bộ') && mounted) _loadData();
  }

  void _showAddTimeSlotDialog(List<String> currentSlots) {
    int selectedHour = 8;
    int selectedMinute = 0;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
          builder: (ctx, ss) => ScrollableAlertDialog(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                title: Text(tr('Thêm mốc giờ đồng bộ'),
                    style: TextStyle(fontSize: 16)),
                content: SizedBox(
                  width: 300,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      // Hour picker
                      SizedBox(
                          width: 80,
                          child: DropdownButtonFormField<int>(
                            initialValue: selectedHour,
                            decoration: InputDecoration(
                                labelText: tr('Giờ'),
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10))),
                            items: List.generate(
                                24,
                                (i) => DropdownMenuItem(
                                    value: i,
                                    child: Text(tr(i.toString().padLeft(2, '0'))))),
                            onChanged: (v) => ss(() => selectedHour = v ?? 8),
                          )),
                      Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: Text(tr(':'),
                              style: TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.bold))),
                      SizedBox(
                          width: 80,
                          child: DropdownButtonFormField<int>(
                            initialValue: selectedMinute,
                            decoration: InputDecoration(
                                labelText: tr('Phút'),
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10))),
                            items: [0, 15, 30, 45]
                                .map((m) => DropdownMenuItem(
                                    value: m,
                                    child: Text(tr(m.toString().padLeft(2, '0')))))
                                .toList(),
                            onChanged: (v) => ss(() => selectedMinute = v ?? 0),
                          )),
                    ]),
                    const SizedBox(height: 12),
                    if (currentSlots.isNotEmpty) ...[
                      Text(tr('Đã thiết lập: ${currentSlots.join(", ")}'),
                          style:
                              TextStyle(color: SboxColors.slate500, fontSize: 11)),
                    ],
                  ]),
                ),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(tr('Hủy'))),
                  BusyButton(
                    onPressed: () async {
                      final slot =
                          '${selectedHour.toString().padLeft(2, '0')}:${selectedMinute.toString().padLeft(2, '0')}';
                      if (currentSlots.contains(slot)) {
                        NotificationOverlayManager().showWarning(
                            title: 'Trùng lặp',
                            message: tr('Mốc $slot đã tồn tại'));
                        return;
                      }
                      final updated = [...currentSlots, slot]..sort();
                      final period = _periods.firstWhere(
                          (p) => p['id']?.toString() == _selPeriodId,
                          orElse: () => {});
                      final data = {
                        'googleSheetUrl':
                            _buildGSheetUrl(period['googleSpreadsheetId']),
                        'googleSheetName': period['googleSheetName'] ?? '',
                        'autoSyncEnabled': period['autoSyncEnabled'] == true,
                        'autoSyncTimeSlots': json.encode(updated),
                      };
                      final saved = await closeWhenDone(ctx, _api.saveKpiGSheetConfig(_selPeriodId!, data),
                          failed: 'Không thêm được mốc giờ đồng bộ');
                      if (saved && mounted) _loadData();
                    },
                    style: FilledButton.styleFrom(backgroundColor: _accent),
                    child: Text(tr('Thêm')),
                  ),
                ],
              )),
    );
  }

  // ------------------------------------------------
  //  IMPORT EXCEL / SYNC GSHEET
  // ------------------------------------------------

  /// Nhập Excel, ghi hay đồng bộ Google Sheet xong cho [count] người. Có dòng không khớp ([errors]) hay không ghi được ai
  /// thì liệt kê đủ từng dòng và việc cần làm ([next]), không báo «Thành công».
  void _reportRows(num count, String said, List<Object?> errors,
      {required String done, required String partial, required String next}) {
    if (count > 0 && errors.isEmpty) {
      NotificationOverlayManager().showSuccess(title: done, message: said);
    } else {
      unawaited(showNotAllDone(context, title: partial, done: said, reasons: errors.map((e) => '$e'), next: next));
    }
  }

  Future<void> _importExcelActuals() async {
    if (_selPeriodId == null) return;

    // Chọn file Excel
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls'],
      withData: true,
    );
    if (result == null ||
        result.files.isEmpty ||
        result.files.first.bytes == null) {
      return;
    }

    try {
      final bytes = result.files.first.bytes!;
      final excel = excel_lib.Excel.decodeBytes(bytes);

      // Đọc sheet đầu tiên
      final sheetName = excel.tables.keys.first;
      final table = excel.tables[sheetName];
      if (table == null || table.rows.length < 2) {
        if (mounted) {
          NotificationOverlayManager().showWarning(
              title: 'Thiếu dữ liệu',
              message: tr('File không có dữ liệu (cần ít nhất 2 dòng)'));
        }
        return;
      }

      // Parse rows: Col A = Mã NV, Col C = Tổng KPI (doanh sẽ thực tế)
      final List<Map<String, dynamic>> importData = [];
      for (int i = 1; i < table.rows.length; i++) {
        final row = table.rows[i];
        if (row.isEmpty) continue;
        final empCode =
            row.isNotEmpty ? (row[0]?.value?.toString() ?? '').trim() : '';
        if (empCode.isEmpty) continue;
        // Cột C = Tổng KPI (actual value)
        final actualStr =
            row.length > 2 ? (row[2]?.value?.toString() ?? '0') : '0';
        final actual =
            double.tryParse(actualStr.replaceAll(RegExp(r'[^0-9.-]'), '')) ?? 0;
        importData.add({'employeeCode': empCode, 'actualValue': actual});
      }

      if (importData.isEmpty) {
        if (mounted) {
          NotificationOverlayManager().showWarning(
              title: 'Tệp Excel chưa có dữ liệu',
              message: 'Điền mã nhân viên và số thực đạt vào tệp mẫu rồi chọn lại.');
        }
        return;
      }

      // Gửi dữ liệu lên API
      final res =
          await _api.importKpiExcelActuals(_selPeriodId!, data: importData);
      if (mounted) {
        if (res['isSuccess'] == true) {
          final count = res['data']?['updatedCount'] ?? 0;
          _reportRows(count, 'Đã cập nhật doanh số cho $count/${importData.length} nhân viên',
              res['data']?['errors'] as List? ?? const [],
              done: 'Import thành công',
              partial: 'Chưa nhập đủ doanh số',
              next: 'Kiểm tra mã trong tệp và chỉ tiêu đã giao cho các nhân viên này, rồi nhập lại.');
          _loadPeriodData();
        } else {
          NotificationOverlayManager().showError(
              title: 'Không nhập được từ Excel',
              message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không đọc được tệp Excel', message: 'Tệp có thể không đúng mẫu. Tải tệp mẫu về, điền lại rồi chọn.');
      }
    }
  }

  // ignore: unused_element
  Widget _excelFormatRow(String col, String desc) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(4)),
          child: Text(tr(col),
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  color: SboxColors.brand800)),
        ),
        const SizedBox(width: 8),
        Text(tr(desc), style: TextStyle(fontSize: 12, color: SboxColors.brand700)),
      ]),
    );
  }

  // ignore: unused_element
  Future<void> _downloadExcelTemplate() async {
    try {
      final bytes =
          await _api.downloadKpiExcelTemplate(_selPeriodId!, _targets);
      if (bytes != null) {
        await file_saver.saveFileBytes(
          bytes,
          'kpi_template_$_selPeriodId.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        if (mounted) {
          NotificationOverlayManager()
              .showSuccess(title: 'Thành công', message: tr('Đã tải file mẫu'));
        }
      } else if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không tải được tệp mẫu', message: 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không tải được tệp mẫu', message: AppErrorUtils.userMessage(e));
      }
    }
  }

  Future<void> _writeTargetsToGSheet() async {
    if (_selPeriodId == null) return;
    try {
      setState(() => _loading = true);
      final res = await _api.writeKpiTargetsToGSheet(_selPeriodId!);
      if (mounted) {
        if (res['isSuccess'] == true) {
          final count = res['data']?['writtenCount'] ?? 0;
          final total = res['data']?['totalRows'] ?? 0;
          _reportRows(count, 'Đã ghi chỉ tiêu cho $count/$total nhân viên vào cột D Google Sheet',
              res['data']?['errors'] as List? ?? const [],
              done: 'Ghi chỉ tiêu',
              partial: 'Chưa ghi đủ chỉ tiêu ra Google Sheet',
              next: 'Giao chỉ tiêu cho các nhân viên này hoặc sửa mã trên Google Sheet, rồi ghi lại.');
        } else {
          NotificationOverlayManager()
              .showError(title: 'Không ghi được chỉ tiêu ra Google Sheet', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không ghi được chỉ tiêu ra Google Sheet', message: AppErrorUtils.userMessage(e));
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _syncFromGoogleSheet() async {
    if (_selPeriodId == null) return;
    try {
      setState(() => _loading = true);
      final res = await _api.syncKpiActualsFromGSheet(_selPeriodId!);
      if (mounted) {
        if (res['isSuccess'] == true) {
          final count = res['data']?['updatedCount'] ?? 0;
          final total = res['data']?['totalTargets'] ?? _targets.length;
          final errors = [
            // «Sheet codes: […]», «DB codes: […]» là dòng dò lỗi của máy chủ.
            for (final e in res['data']?['errors'] as List? ?? const [])
              if (!'$e'.contains(' codes: [')) e,
          ];
          _reportRows(count, 'Đã đồng bộ doanh số cho $count/$total nhân viên từ Google Sheet', errors,
              done: 'Đồng bộ',
              partial: 'Chưa đồng bộ đủ doanh số',
              next: 'Kiểm tra mã nhân viên và số trong Google Sheet rồi đồng bộ lại.');
          _loadPeriodData();
        } else {
          NotificationOverlayManager()
              .showError(title: 'Không đồng bộ được từ Google Sheet', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không đồng bộ được từ Google Sheet', message: AppErrorUtils.userMessage(e));
      }
    }
    if (mounted) setState(() => _loading = false);
  }
}
