import '../../widgets/attendance/punch_cells.dart';
import '../../utils/app_error_utils.dart';
import '../../utils/vietnamese_font.dart';
import '../../utils/attendance_correction_privilege.dart';
import '../../utils/export_permission_guard.dart';
import '../../widgets/attendance/attendance_day_strip.dart';
import '../../widgets/attendance/attendance_people_sheet.dart';
import '../../widgets/attendance/attendance_employee_list.dart';
import '../../widgets/attendance/attendance_day_view.dart';
import 'dart:math' as math;
import '../../utils/file_saver.dart' as file_saver;
import '../../utils/web_canvas.dart' as web_canvas;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../utils/mobile_attendance_vertical_layout.dart';
import 'package:excel/excel.dart' as excel_lib;
import '../../models/attendance.dart';
import '../../models/device.dart';
import '../../widgets/notification_overlay.dart';
import '../../utils/attendance_load_utils.dart';
import '../../utils/attendance_date_range_presets.dart';
import '../../utils/attendance_leave_lookup.dart';
import '../../utils/attendance_day_scope.dart';
import '../../utils/absence_day_actions.dart';
import '../../utils/new_penalty.dart';
import '../../widgets/api_action.dart';
import '../../utils/attendance_record_resolver.dart';
import '../../utils/attendance_viewport_preserve.dart';
import '../../utils/leave_salary_shifts.dart';
import '../../utils/shift_records_calculator.dart';
import '../../utils/paid_leave_schedule_utils.dart';
import '../../utils/travel_hours_load_utils.dart';
import '../../utils/travel_salary_utils.dart';
import '../../services/api_service.dart';
import '../../widgets/hrm_collapsible_overview.dart';
import '../../widgets/hrm_mini_stat_chip.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/attendance_correction_reason_field.dart';
import '../../widgets/attendance_delete_confirm_dialog.dart';
import '../../widgets/synced_scroll_list_view.dart'
    show SyncedScrollListView, linkHorizontalScrollControllers;
import '../../widgets/pinned_box_header_delegate.dart';
import '../../utils/excel_report_builder.dart';
import '../../utils/branch_filter_helper.dart';
import '../../utils/punch_location_utils.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/report_column_picker.dart';
import '../../widgets/sbox/sbox_table.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/sbox_charts.dart';
import '../../widgets/sbox/sbox_report.dart';
import '../../widgets/reports/report_breakdown_sheet.dart';
import '../../utils/employee_label.dart';
/// Model cho yêu cầu chỉnh sửa chấm công
class AttendanceCorrectionRequest {
  final String id;
  final String employeeName;
  final String employeeCode;
  final String? pin; // PIN/mã chấm công gốc
  final String? attendanceId; // ID bản ghi attendance gốc
  final String? employeeUserId;
  /// Employee.Id (HR) — dùng cho chấm công thủ công trực tiếp vào DB.
  final String? employeeGuid;
  final String? deviceId;
  final DateTime requestDate;
  final DateTime correctionDate;
  final String reason;
  final String correctionType; // 'add', 'edit', 'delete'
  final String requestedTime;
  final int punchIndex; // Lần chấm công (1-10)
  final DateTime? originalTime; // Thời gian cũ (nếu sửa/xóa)
  final String? newType;
  final String? approverId;
  final String? approverName;

  AttendanceCorrectionRequest({
    required this.id,
    required this.employeeName,
    required this.employeeCode,
    this.pin,
    this.attendanceId,
    this.employeeUserId,
    this.employeeGuid,
    this.deviceId,
    required this.requestDate,
    required this.correctionDate,
    required this.reason,
    required this.correctionType,
    required this.requestedTime,
    required this.punchIndex,
    this.originalTime,
    this.newType,
    this.approverId,
    this.approverName,
  });
}

class AttendanceSummaryTab extends StatefulWidget {
  final List<Attendance> attendances;
  final List<Device> devices;
  final DateTime fromDate;
  final DateTime toDate;
  final Future<void> Function(AttendanceCorrectionRequest)?
      onCorrectionRequest;
  final int dayEndHour;
  final int dayEndMinute;
  final double minHoursForWorkDay;
  final bool decimalWorkDayEnabled;
  final double standardWorkHours;
  final List<dynamic> holidays;
  final List<dynamic> salaryProfiles;
  final Map<String, dynamic>? storeSalarySettings;
  final List<Map<String, dynamic>> shiftTemplates;
  final List<Map<String, dynamic>> shiftSalaryLevels;
  final List<dynamic> approvedLeaves;

  /// Nếu false, ẩn toàn bộ nút chỉnh công (nhân viên thường khi tắt chấm công bù).
  final bool allowCorrection;

  /// Admin/Giám đốc/ có quyền duyệt → backend tự động duyệt khi lưu.
  final bool directApplyCorrections;

  /// Danh sách chi nhánh để nhóm hiển thị theo branch (optional)
  final List<Map<String, dynamic>>? branches;

  /// Danh sách nhân viên để lookup branchName từ employeeCode (optional)
  final List<Map<String, dynamic>>? employeesList;

  /// Mobile: header/filter từ màn cha — cuộn chung với nội dung tab.
  final List<Widget>? mobileLeadingSections;

  /// Đổi preset → cha tải lại log đúng khoảng ngày (tránh chỉ có 30 ngày gần nhất).
  final void Function(String preset)? onDateRangeChanged;

  /// Chọn khoảng ngày tùy ý (preset «custom») → cha tải lại log [from]–[to].
  final void Function(DateTime from, DateTime to)? onCustomRangeChanged;

  /// Preset đang tải ở màn cha — giữ đồng bộ khi tab bị recreate sau loading.
  final String? dateRangePreset;

  /// Sau khi tạo phép / phiếu phạt từ ô Vắng → tải lại dữ liệu.
  final VoidCallback? onDataChanged;

  /// Giờ đi đường (mobile) theo nhân viên / theo ngày — từ màn cha.
  final Map<String, double> travelHoursByEmployeeKey;
  final Map<String, double> travelHoursByEmployeeDateKey;
  /// NV được bật chấm đi đường trên thiết bị mobile.
  final Set<String> travelEligibleEmployeeKeys;

  /// Lịch làm việc (WorkSchedule) — paidLeaveType=schedule.
  final List<Map<String, dynamic>> workSchedules;

  /// Bộ lọc chi nhánh / phòng ban đang chọn ở màn ngoài (ghi vào dòng «Bộ lọc» của file xuất).
  final String? orgFilterLabel;

  const AttendanceSummaryTab({
    super.key,
    required this.attendances,
    required this.devices,
    required this.fromDate,
    required this.toDate,
    this.onCorrectionRequest,
    this.dayEndHour = 0,
    this.dayEndMinute = 0,
    this.minHoursForWorkDay = 0,
    this.decimalWorkDayEnabled = false,
    this.standardWorkHours = 8,
    this.holidays = const [],
    this.salaryProfiles = const [],
    this.storeSalarySettings,
    this.shiftTemplates = const [],
    this.shiftSalaryLevels = const [],
    this.approvedLeaves = const [],
    this.allowCorrection = true,
    this.directApplyCorrections = false,
    this.branches,
    this.employeesList,
    this.mobileLeadingSections,
    this.onDateRangeChanged,
    this.onCustomRangeChanged,
    this.dateRangePreset,
    this.onDataChanged,
    this.travelHoursByEmployeeKey = const {},
    this.travelHoursByEmployeeDateKey = const {},
    this.travelEligibleEmployeeKeys = const {},
    this.workSchedules = const [],
    this.orgFilterLabel,
  });

  @override
  State<AttendanceSummaryTab> createState() => _AttendanceSummaryTabState();
}

class _AttendanceSummaryTabState extends State<AttendanceSummaryTab> {
  late String _selectedPreset;
  Set<String> _selectedEmployeeIds =
      {}; // Set of selected employee IDs for multi-select
  int _rowsPerPage = 50;
  int _currentPage = 0;
  bool _isExporting = false;
  // Mở màn: bộ lọc thu gọn thành một dòng tóm tắt (ô số liệu vẫn hiện).
  bool _showOverviewPanel = false;
  final GlobalKey _tableKey = GlobalKey();
  String _shiftFilter = 'all'; // 'all' | 'missing' | 'complete'
  AttendanceDayScope _dayScope = AttendanceDayScope.allDays;
  // Mobile: danh sách NV — tìm / sắp / lọc.
  final TextEditingController _mobileSearchCtrl = TextEditingController();
  String _mobileQuery = '';
  String _mobileSort = 'issue';
  String _mobileFilter = 'all';
  int? _empAggFp;
  List<_EmpAgg>? _empAggCache;
  // Mobile: «Theo ngày» (null = tự chọn: kỳ 1 ngày → theo ngày).
  bool? _mobileByDay;
  DateTime? _mobileDay;
  String _dayChip = 'all';
  final ScrollController _dayStripCtrl = ScrollController();
  // Mobile: biểu đồ thu gọn mặc định — danh sách lên gần đầu trang.
  bool _showMobileCharts = false;
  static const _dayScopePrefKey = 'attendance_summary_day_scope_v1';

  bool get _showTravelColumns => isTravelFeatureVisible(
        storeSalarySettings: widget.storeSalarySettings,
        salaryProfiles: widget.salaryProfiles,
      );

  bool get _showPunchBranchColumn =>
      BranchFilterHelper.hasMultipleBranches(widget.branches);

  // Sorting
  String _sortColumn = 'name';
  bool _sortAscending = true;

  /// Cột bảng trên màn hình / file Excel (ẩn hiện + thứ tự, nhớ theo máy).
  static const _colPrefKey = 'attendance_summary_cols_v1';
  static const _excelColPrefKey = 'attendance_summary_excel_cols_v1';
  static const _columnDefs = <ReportColumnDef>[
    ReportColumnDef('stt', 'STT', locked: true),
    ReportColumnDef('name', 'Tên nhân viên'),
    ReportColumnDef('code', 'Mã nhân viên'),
    ReportColumnDef('dept', 'Phòng ban', defaultVisible: false),
    ReportColumnDef('weekday', 'Thứ'),
    ReportColumnDef('date', 'Ngày', locked: true),
    ReportColumnDef('branch', 'Chi nhánh chấm', hint: '(khi có nhiều chi nhánh)'),
    ReportColumnDef('punch', 'Giờ chấm', hint: '(Lần 1, Lần 2…)'),
    ReportColumnDef('shift', 'Giờ theo ca', hint: '(Giờ ca 1, 2…)'),
    ReportColumnDef('total', 'Tổng giờ'),
    ReportColumnDef('travel', 'Đi đường', hint: '(khi bật lương đi đường)'),
    ReportColumnDef('work', 'Số công'),
    ReportColumnDef('decimal', 'Giờ thập phân'),
  ];
  ReportColumnLayout _colLayout = ReportColumnLayout.defaults(_columnDefs);
  static final _excelColumnDefs = <ReportColumnDef>[
    for (final d in _columnDefs)
      ReportColumnDef(d.key, d.label,
          locked: d.locked,
          hint: d.hint,
          defaultVisible: !const {'name', 'code', 'dept'}.contains(d.key) && d.defaultVisible),
  ];

  // Cache dòng tổng hợp thô (tính nền); sort/lọc áp dụng sync khi hiển thị.
  List<_DailySummary>? _cachedSummaryRows;
  int? _cachedSummaryRowsFp;
  bool _isSummarizing = false;
  int _summaryBuildToken = 0;
  static final DateFormat _summaryDateKeyFmt = DateFormat('yyyy-MM-dd');
  String? _openDetailLookupKey;
  void Function(void Function())? _openDetailDialogSetState;
  BuildContext? _openDetailHostContext;
  int _openDetailMaxPunches = 2;
  int _openDetailMaxShifts = 1;
  Map<String, DailyShiftRecord>? _shiftRecordByKey;
  int? _shiftRecordsFp;

  List<_DailySummary>? _cachedDisplaySummaries;
  int? _cachedDisplayFp;
  ({int maxPunches, int maxShifts})? _cachedTableCols;
  int? _cachedTableColsFp;
  ({double totalHours, int uniqueEmployees, int totalShifts})?
      _cachedOverviewStats;
  int? _cachedOverviewStatsFp;

  // Lookup maps for holiday/restday coefficients (built from salaryProfiles)
  Map<String, String> _employeeCodeToWeeklyOffDays = {};
  Map<String, String> _employeeCodeToPaidLeaveType = {};
  Map<String, double> _employeeCodeToHolidayMultiplier = {};
  Map<String, int> _employeeCodeToHolidayOvertimeType = {};
  Map<String, int> _employeeCodeToShiftsPerDay = {};
  // Map employeeCode -> employeeGuid (Employee.Id) so we can match against
  // holiday.employeeIds which stores GUIDs.
  Map<String, String> _employeeCodeToGuid = {};
  // Map employeeCode -> rateType (0=hourly,1=monthly,2=daily,3=shift)
  Map<String, int> _employeeCodeToRateType = {};
  Set<String> _scheduleDayOffKeys = {};
  Set<String> _scheduleWorkDayKeys = {};
  Set<String> _employeesWithSchedule = {};

  // Map employeeCode -> branchName (built from widget.employeesList)
  Map<String, String> _codeTobranchName = {};
  // PIN hoặc mã HR → applicationUserId / mã HR chuẩn
  Map<String, String> _codeOrPinToApplicationUserId = {};
  Map<String, String> _codeOrPinToHrEmployeeCode = {};
  // Ngày vào làm / ngày nghỉ việc theo mã NV, PIN, id hồ sơ, user id — ngày ngoài khoảng này
  // không lấp dòng «Vắng» (NV mới vào / đã nghỉ giữa kỳ).
  Map<String, ({DateTime? join, DateTime? end})> _employmentBounds = {};

  /// Ca gán trong thiết lập lương (GUID hồ sơ → các mẫu ca) — để biết ai làm ca đêm khi xếp lượt chấm về ngày công.
  Map<String, List<String>> _employeeShiftIds = {};
  Map<String, Map<String, dynamic>> _shiftTemplateMap = {};

  final ScrollController _desktopTableHScrollHeader = ScrollController();
  final ScrollController _desktopTableHScrollBody = ScrollController();
  final ScrollController _listScrollController = ScrollController();
  final AttendanceViewportPreserve _viewportPreserve =
      AttendanceViewportPreserve();
  bool _desktopScrollLinked = false;

  /// Hàng đang rê chuột trên bảng máy tính (tô nền cả hàng).
  final ValueNotifier<String?> _hoveredRow = ValueNotifier<String?>(null);

  /// Dấu «đã sửa tay» theo attendanceId (giờ gốc, lý do, người duyệt).
  Map<String, Map<String, dynamic>> _editMarks = {};

  Future<void> _loadEditMarks() async {
    try {
      final from = widget.fromDate, to = widget.toDate;
      final r = await ApiService().getAttendanceEditMarks(from, to);
      // Đổi kỳ trong lúc chờ → bỏ kết quả của kỳ cũ.
      if (!mounted || r['isSuccess'] != true) return;
      if (widget.fromDate != from || widget.toDate != to) return;
      final list = r['data'] as List? ?? const [];
      setState(() {
        _editMarks = {
          for (final x in list)
            if (x is Map && x['attendanceId'] != null)
              x['attendanceId'].toString().toLowerCase(): Map<String, dynamic>.from(x),
        };
      });
    } catch (_) {/* dấu sửa là phụ — lỗi không ảnh hưởng bảng */}
  }

  @override
  void initState() {
    super.initState();
    _selectedPreset = widget.dateRangePreset ?? 'month';
    _buildLookupMaps();
    ReportColumnPrefs.load(_colPrefKey, _columnDefs).then((l) {
      if (!mounted) return;
      setState(() {
        _colLayout = l;
        _invalidateDisplayDerivedCache();
      });
    });
    AttendanceDayScope.load(_dayScopePrefKey).then((v) {
      if (!mounted || v == _dayScope) return;
      setState(() {
        _dayScope = v;
        _invalidateDisplayDerivedCache();
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduleSummaryBuild();
      _loadEditMarks();
    });
  }

  void _scheduleSummaryBuild() {
    final fp = _summaryRowsFp;
    if (_cachedSummaryRows != null && _cachedSummaryRowsFp == fp) return;
    // Đang tính đúng bộ tham số này → chờ. Tham số đã đổi (lọc NV, tải lại log…) → tính lại
    // ngay; lượt cũ tự bỏ kết quả (mã thế hệ). Trước đây chặn mọi lượt khi đang tính → lượt cũ
    // thấy tham số lệch thì thoát mà không tắt cờ → màn kẹt «Đang xử lý tổng hợp...» mãi.
    if (_isSummarizing && _summarizingFp == fp) return;
    // Lượt tính với đúng tham số này vừa lỗi → không thử lại mỗi khung hình.
    if (_summaryFailedFp == fp) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _startSummaryBuild(fp);
    });
  }

  int? _summarizingFp;
  int? _summaryFailedFp;

  Future<void> _startSummaryBuild(int fp) async {
    if (!mounted) return;
    if (fp != _summaryRowsFp) fp = _summaryRowsFp;
    if (_cachedSummaryRows != null && _cachedSummaryRowsFp == fp) return;
    if (_isSummarizing && _summarizingFp == fp) return;

    final token = ++_summaryBuildToken;
    _summarizingFp = fp;
    setState(() => _isSummarizing = true);

    try {
      await Future<void>.delayed(Duration.zero);
      if (!mounted || token != _summaryBuildToken || fp != _summaryRowsFp) {
        return;
      }

      final data = await _computeDailySummaryDataAsync();
      if (!mounted || token != _summaryBuildToken || fp != _summaryRowsFp) {
        return;
      }

      setState(() {
        _cachedSummaryRows = data;
        _cachedSummaryRowsFp = fp;
        _isSummarizing = false;
        _summarizingFp = null;
        _invalidateDisplayDerivedCache();
      });
      _refreshOpenDetailDialog();
    } catch (e, st) {
      debugPrint('Summary compute error: $e\n$st');
      if (mounted && token == _summaryBuildToken) {
        setState(() {
          _isSummarizing = false;
          _summarizingFp = null;
          _summaryFailedFp = fp;
        });
      }
    } finally {
      // Lượt này là lượt mới nhất nhưng tham số đã đổi giữa chừng → tắt cờ và tính lại.
      if (mounted && token == _summaryBuildToken && _isSummarizing) {
        setState(() {
          _isSummarizing = false;
          _summarizingFp = null;
        });
        _scheduleSummaryBuild();
      }
    }
  }

  void _ensureDesktopTableScrollLinked() {
    if (_desktopScrollLinked) return;
    _desktopScrollLinked = true;
    linkHorizontalScrollControllers(
      _desktopTableHScrollHeader,
      _desktopTableHScrollBody,
    );
  }

  void _notifyDataChanged() {
    _viewportPreserve.capture(listScroll: _listScrollController);
    widget.onDataChanged?.call();
  }

  @override
  void dispose() {
    _hoveredRow.dispose();
    _listScrollController.dispose();
    _desktopTableHScrollHeader.dispose();
    _desktopTableHScrollBody.dispose();
    _mobileSearchCtrl.dispose();
    _dayStripCtrl.dispose();
    super.dispose();
  }

  BoxDecoration get _tableCardDecoration => BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      );

  /// Chiều cao vùng bảng có cuộn dọc riêng (desktop).
  double _tableBodyViewportHeight(BuildContext context) {
    final mq = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final reserved = pad.top + pad.bottom + 240;
    return (mq.height - reserved).clamp(260.0, 520.0);
  }

  static const int _mobileVisibleEmployeeRows = 10;

  double _mobileListViewportHeight(double rowHeight) =>
      _mobileVisibleEmployeeRows * rowHeight;

  Widget _buildBottomHorizontalScrollBar(double tableMinWidth) {
    return Container(
      height: 18,
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(top: BorderSide(color: SboxColors.slate200)),
      ),
      child: Scrollbar(
        thumbVisibility: true,
        controller: _desktopTableHScrollBody,
        child: SingleChildScrollView(
          controller: _desktopTableHScrollBody,
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: tableMinWidth, height: 1),
        ),
      ),
    );
  }

  static const _tableInnerScrollPhysics = ClampingScrollPhysics(
    parent: AlwaysScrollableScrollPhysics(),
  );

  @override
  void didUpdateWidget(covariant AttendanceSummaryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final preset = widget.dateRangePreset;
    if (preset != null &&
        preset != _selectedPreset &&
        preset != oldWidget.dateRangePreset) {
      _selectedPreset = preset;
      _cachedSummaryRows = null;
      _invalidateDisplayDerivedCache();
      _currentPage = 0;
    }
    if (oldWidget.fromDate != widget.fromDate ||
        oldWidget.toDate != widget.toDate) {
      _cachedSummaryRows = null;
      _invalidateDisplayDerivedCache();
      _shiftRecordByKey = null;
      _loadEditMarks();
    }
    if (oldWidget.salaryProfiles != widget.salaryProfiles ||
        oldWidget.shiftTemplates != widget.shiftTemplates ||
        oldWidget.shiftSalaryLevels != widget.shiftSalaryLevels ||
        oldWidget.employeesList != widget.employeesList ||
        oldWidget.workSchedules != widget.workSchedules) {
      _buildLookupMaps(); // already nulls _cachedSummaryRows
    } else if (oldWidget.attendances != widget.attendances ||
        oldWidget.holidays != widget.holidays ||
        oldWidget.branches != widget.branches ||
        oldWidget.fromDate != widget.fromDate ||
        oldWidget.toDate != widget.toDate) {
      _cachedSummaryRows = null;
      _invalidateDisplayDerivedCache();
      _shiftRecordByKey = null;
      if (oldWidget.attendances != widget.attendances) {
        _viewportPreserve.restore(listScroll: _listScrollController);
      }
    }
    if (_cachedSummaryRows == null ||
        _cachedSummaryRowsFp != _summaryRowsFp ||
        oldWidget.attendances != widget.attendances) {
      _scheduleSummaryBuild();
    }
    if (oldWidget.attendances != widget.attendances) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshOpenDetailDialog();
      });
    }
  }

  String _detailLookupKey(_DailySummary s) =>
      '${s.employeeId}|${_summaryDateKeyFmt.format(s.date)}';

  _DailySummary? _summaryForDetailKey(String key) {
    for (final s in _dailySummaryData) {
      if (_detailLookupKey(s) == key) return s;
    }
    return null;
  }

  void _clearOpenDetailDialogRefs() {
    _openDetailLookupKey = null;
    _openDetailDialogSetState = null;
    _openDetailHostContext = null;
  }

  BuildContext get _correctionDialogContext =>
      _openDetailHostContext ?? context;

  _DailySummary _liveSummaryForDetail(_DailySummary fallback) {
    final key = _openDetailLookupKey;
    if (key == null) return fallback;
    return _summaryForDetailKey(key) ?? fallback;
  }

  void _refreshOpenDetailDialog({bool force = false}) {
    final setDialog = _openDetailDialogSetState;
    final key = _openDetailLookupKey;
    if (setDialog == null || key == null) return;
    final updated = _summaryForDetailKey(key);
    if (updated == null) {
      if (_isSummarizing && !force) {
        setDialog(() {});
        return;
      }
      _clearOpenDetailDialogRefs();
      final nav = Navigator.of(_correctionDialogContext);
      if (nav.canPop()) nav.pop();
      return;
    }
    setDialog(() {});
  }

  Future<void> _applyCorrectionRequest(
      AttendanceCorrectionRequest request) async {
    final handler = widget.onCorrectionRequest;
    if (handler == null) return;
    _viewportPreserve.capture(listScroll: _listScrollController);
    await handler(request);
    if (!mounted) return;
    _loadEditMarks();
    _cachedSummaryRows = null;
    _summaryFailedFp = null;
    _invalidateDisplayDerivedCache();
    _shiftRecordByKey = null;
    if (_openDetailLookupKey != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshOpenDetailDialog(force: true);
      });
    }
  }

  int get _summaryRowsFp => Object.hash(
        _selectedPreset,
        widget.dateRangePreset,
        widget.fromDate.millisecondsSinceEpoch,
        widget.toDate.millisecondsSinceEpoch,
        Object.hashAll(_selectedEmployeeIds),
        identityHashCode(widget.attendances),
        widget.salaryProfiles.length,
        widget.shiftTemplates.length,
        widget.shiftSalaryLevels.length,
        widget.holidays.length,
        widget.branches?.length,
        widget.employeesList?.length,
        widget.approvedLeaves.length,
        widget.dayEndHour,
        widget.dayEndMinute,
        _dayScope,
      );

  // _filteredAttendances là getter tạo list mới mỗi lần → không dùng identity của nó
  // (cache sẽ không bao giờ trúng). Các đầu vào của bộ lọc đã nằm trong _summaryRowsFp.
  int get _shiftRecordsCacheFp => Object.hash(
        _summaryRowsFp,
        widget.minHoursForWorkDay,
        widget.decimalWorkDayEnabled,
        widget.standardWorkHours,
      );

  int get _displayDataFp => Object.hash(
        _summaryRowsFp,
        _cachedSummaryRowsFp,
        _sortColumn,
        _sortAscending,
        _shiftFilter,
      );

  void _invalidateDisplayDerivedCache() {
    _cachedDisplaySummaries = null;
    _cachedDisplayFp = null;
    _cachedTableCols = null;
    _cachedTableColsFp = null;
    _cachedOverviewStats = null;
    _cachedOverviewStatsFp = null;
  }

  void _rebuildDisplayDerivedCache(
      List<_DailySummary> summaries, int fp) {
    _cachedTableCols = _tableColumnLimits(summaries);
    _cachedTableColsFp = fp;
    var totalHours = 0.0;
    var totalShifts = 0;
    final uniqueEmployees = <String>{};
    for (final s in summaries) {
      totalHours += s.totalHours;
      uniqueEmployees.add(s.employeeId);
      if (s.shift1Hours > 0) totalShifts++;
      if (s.shift2Hours > 0) totalShifts++;
      if (s.shift3Hours > 0) totalShifts++;
      if (s.shift4Hours > 0) totalShifts++;
      if (s.shift5Hours > 0) totalShifts++;
    }
    _cachedOverviewStats = (
      totalHours: totalHours,
      uniqueEmployees: uniqueEmployees.length,
      totalShifts: totalShifts,
    );
    _cachedOverviewStatsFp = fp;
  }

  List<Map<String, dynamic>> _salaryProfilesForShiftCalc() {
    return widget.salaryProfiles
        .whereType<Map>()
        .map((p) => Map<String, dynamic>.from(p))
        .toList();
  }

  Map<String, DailyShiftRecord> _shiftRecordLookup() {
    final fp = _shiftRecordsCacheFp;
    if (_shiftRecordByKey != null && _shiftRecordsFp == fp) {
      return _shiftRecordByKey!;
    }
    final range = _selectedDateRange;
    final records = computeDailyShiftRecords(
      attendances: _filteredAttendances,
      fromDate: range.start,
      toDate: range.end,
      shiftTemplates: widget.shiftTemplates,
      shiftSalaryLevels: widget.shiftSalaryLevels,
      salaryProfiles: _salaryProfilesForShiftCalc(),
      employeesList: widget.employeesList
          ?.map((e) => Map<String, dynamic>.from(e))
          .toList(),
      holidays: widget.holidays,
      dayEndHour: widget.dayEndHour,
      dayEndMinute: widget.dayEndMinute,
      minHoursForWorkDay: widget.minHoursForWorkDay,
      decimalWorkDayEnabled: widget.decimalWorkDayEnabled,
      standardWorkHours: widget.standardWorkHours,
      scheduleDayOffKeys: _scheduleDayOffKeys,
    );
    _shiftRecordByKey = dailyShiftRecordByAttendanceKey(records);
    _shiftRecordsFp = fp;
    return _shiftRecordByKey!;
  }

  void _buildLookupMaps() {
    _cachedSummaryRows = null; // salary-profile/employee data changed
    _summaryFailedFp = null;
    _invalidateDisplayDerivedCache();
    _shiftRecordByKey = null;
    _employeeCodeToWeeklyOffDays = {};
    _employeeCodeToHolidayMultiplier = {};
    _employeeCodeToHolidayOvertimeType = {};
    _employeeCodeToShiftsPerDay = {};
    _employeeCodeToGuid = {};
    _employeeCodeToRateType = {};
    // Build branch lookup from employeesList
    _codeTobranchName = {};
    _codeOrPinToApplicationUserId = {};
    _codeOrPinToHrEmployeeCode = {};
    _employmentBounds = {};
    _shiftTemplateMap = {
      for (final st in widget.shiftTemplates)
        if ('${st['id'] ?? ''}'.isNotEmpty) '${st['id']}': st,
    };
    _employeeShiftIds = LeaveSalaryShifts.buildEmployeeShiftAssignmentMap(
      salaryProfiles: _salaryProfilesForShiftCalc(),
      shiftTemplates: widget.shiftTemplates,
      shiftSalaryLevels: widget.shiftSalaryLevels,
    );
    if (widget.employeesList != null) {
      for (final emp in widget.employeesList!) {
        final code = emp['employeeCode']?.toString() ?? '';
        final pin = emp['pin']?.toString() ?? '';
        final userId = emp['applicationUserId']?.toString() ?? '';
        final empId = emp['id']?.toString() ?? '';
        final join = _parseEmploymentDay(emp['joinDate'] ?? emp['JoinDate']);
        final end = _parseEmploymentDay(
            emp['resignationDate'] ?? emp['ResignationDate']);
        if (join != null || end != null) {
          for (final k in [code, pin, userId, empId]) {
            if (k.isNotEmpty) _employmentBounds[k] = (join: join, end: end);
          }
        }
        if (code.isNotEmpty) {
          _codeTobranchName[code] = emp['branchName']?.toString() ?? '';
          if (empId.isNotEmpty) _employeeCodeToGuid[code] = empId;
          if (userId.isNotEmpty) {
            _codeOrPinToApplicationUserId[code] = userId;
            _codeOrPinToHrEmployeeCode[code] = code;
          }
        }
        if (pin.isNotEmpty) {
          if (empId.isNotEmpty) _employeeCodeToGuid[pin] = empId;
          if (userId.isNotEmpty) {
            _codeOrPinToApplicationUserId[pin] = userId;
            if (code.isNotEmpty) _codeOrPinToHrEmployeeCode[pin] = code;
          }
        }
      }
    }
    _employeeCodeToPaidLeaveType = {};
    for (final profile in widget.salaryProfiles) {
      if (profile is! Map<String, dynamic>) continue;
      final shiftsPerDay = (profile['shiftsPerDay'] as num?)?.toInt() ?? 1;
      var weeklyOffDays = profile['weeklyOffDays']?.toString() ?? '';
      var paidLeaveType = profile['paidLeaveType']?.toString() ?? '';
      final nestedBenefit = profile['benefit'];
      if (paidLeaveType.isEmpty && nestedBenefit is Map) {
        paidLeaveType = nestedBenefit['paidLeaveType']?.toString() ?? '';
      }
      if (weeklyOffDays.isEmpty && nestedBenefit is Map) {
        weeklyOffDays = nestedBenefit['weeklyOffDays']?.toString() ?? '';
      }
      if (isSchedulePaidLeaveType(paidLeaveType) ||
          isFlatOffPaidLeaveType(paidLeaveType)) {
        weeklyOffDays = '';
      }
      final holidayMultiplier =
          (profile['holidayMultiplier'] as num?)?.toDouble() ?? 2.0;
      final holidayOvertimeType =
          (profile['holidayOvertimeType'] as num?)?.toInt() ?? 1;
      final rateType = _parseRateType(profile['rateType']);
      final employees = profile['employees'] as List? ?? [];
      for (final emp in employees) {
        if (emp is Map<String, dynamic>) {
          final code = emp['employeeCode']?.toString() ?? '';
          final guid = emp['id']?.toString() ?? '';
          if (code.isNotEmpty) {
            _employeeCodeToWeeklyOffDays[code] = weeklyOffDays;
            _employeeCodeToPaidLeaveType[code] = paidLeaveType;
            if (guid.isNotEmpty) {
              _employeeCodeToPaidLeaveType[guid] = paidLeaveType;
            }
            _employeeCodeToHolidayMultiplier[code] = holidayMultiplier;
            _employeeCodeToHolidayOvertimeType[code] = holidayOvertimeType;
            _employeeCodeToShiftsPerDay[code] = shiftsPerDay;
            _employeeCodeToRateType[code] = rateType;
            if (guid.isNotEmpty) _employeeCodeToGuid[code] = guid;
          }
        }
      }
    }
    _scheduleDayOffKeys = buildScheduleDayOffKeys(
      widget.workSchedules,
      employeeCodeToGuid: _employeeCodeToGuid,
    );
    _scheduleWorkDayKeys = buildScheduleWorkDayKeys(
      widget.workSchedules,
      employeeCodeToGuid: _employeeCodeToGuid,
    );
    _employeesWithSchedule = buildEmployeesWithSchedule(widget.workSchedules);
    if (widget.employeesList != null) {
      for (final emp in widget.employeesList!) {
        final code = emp['employeeCode']?.toString() ?? '';
        final pin = emp['pin']?.toString() ?? '';
        if (code.isEmpty || pin.isEmpty) continue;
        if (_employeeCodeToWeeklyOffDays.containsKey(code)) {
          _employeeCodeToWeeklyOffDays[pin] =
              _employeeCodeToWeeklyOffDays[code]!;
        }
        if (_employeeCodeToPaidLeaveType.containsKey(code)) {
          _employeeCodeToPaidLeaveType[pin] =
              _employeeCodeToPaidLeaveType[code]!;
        }
        if (_employeeCodeToHolidayMultiplier.containsKey(code)) {
          _employeeCodeToHolidayMultiplier[pin] =
              _employeeCodeToHolidayMultiplier[code]!;
        }
        if (_employeeCodeToHolidayOvertimeType.containsKey(code)) {
          _employeeCodeToHolidayOvertimeType[pin] =
              _employeeCodeToHolidayOvertimeType[code]!;
        }
        if (_employeeCodeToShiftsPerDay.containsKey(code)) {
          _employeeCodeToShiftsPerDay[pin] = _employeeCodeToShiftsPerDay[code]!;
        }
        if (_employeeCodeToRateType.containsKey(code)) {
          _employeeCodeToRateType[pin] = _employeeCodeToRateType[code]!;
        }
      }
    }
  }

  /// Check if a date is a weekly off day for a given employee
  bool _isWeeklyOffDay(DateTime date, String employeeCode) {
    final guid = _employeeCodeToGuid[employeeCode];
    final ids = <String>[
      employeeCode,
      if (guid != null && guid.isNotEmpty) guid,
    ];
    if (scheduleKeyHit(_scheduleDayOffKeys, date, ids)) return true;

    final paidLeaveType = _employeeCodeToPaidLeaveType[employeeCode] ??
        _employeeCodeToPaidLeaveType[guid ?? ''] ??
        '';
    if (isSchedulePaidLeaveType(paidLeaveType) ||
        isFlatOffPaidLeaveType(paidLeaveType)) {
      return false;
    }

    final weeklyOff =
        (_employeeCodeToWeeklyOffDays[employeeCode] ?? '').trim();
    if (weeklyOff.isEmpty) return false;
    final weekday = date.weekday;
    if (weeklyOff.contains('Sunday') && weekday == DateTime.sunday) return true;
    if (weeklyOff.contains('Saturday') && weekday == DateTime.saturday) {
      return true;
    }
    return false;
  }

  static DateTime? _parseEmploymentDay(dynamic v) {
    if (v == null) return null;
    var d = DateTime.tryParse(v.toString());
    if (d == null) return null;
    if (d.isUtc) d = d.toLocal();
    // Giá trị mặc định / rác (năm 1) → coi như không có.
    if (d.year < 1950) return null;
    return DateTime(d.year, d.month, d.day);
  }

  /// Ngày [day] nằm trước ngày vào làm hoặc sau ngày nghỉ việc của NV (tra theo [ids]).
  bool _outsideEmployment(DateTime day, Iterable<String?> ids) {
    if (_employmentBounds.isEmpty) return false;
    for (final id in ids) {
      if (id == null || id.isEmpty) continue;
      final b = _employmentBounds[id];
      if (b == null) continue;
      final d = DateTime(day.year, day.month, day.day);
      if (b.join != null && d.isBefore(b.join!)) return true;
      if (b.end != null && d.isAfter(b.end!)) return true;
      return false;
    }
    return false;
  }

  /// Khóa NV của một log — cùng quy tắc với cột «Mã NV» của dòng tổng hợp
  /// (mã HR rỗng → PIN), tránh gộp nhiều người có mã rỗng vào một dòng.
  static String _attEmpKey(Attendance att) {
    final code = att.employeeId;
    if (code != null && code.isNotEmpty) return code;
    final pin = att.enrollNumber;
    return pin != null && pin.isNotEmpty ? pin : 'unknown';
  }

  /// Get holiday salaryRate or null. Holiday scope can be by employeeCode or
  /// employeeId (GUID). API stores GUIDs in `employeeIds`.
  double? _getHolidayRate(DateTime date, String employeeCode) {
    final empGuid = _employeeCodeToGuid[employeeCode];
    for (final h in widget.holidays) {
      if (h is! Map<String, dynamic>) continue;
      final holidayDate = DateTime.tryParse(h['date']?.toString() ?? '');
      if (holidayDate == null) continue;
      final isRecurring = h['isRecurring'] == true;
      final dateMatch = isRecurring
          ? holidayDate.month == date.month && holidayDate.day == date.day
          : holidayDate.year == date.year &&
              holidayDate.month == date.month &&
              holidayDate.day == date.day;
      if (!dateMatch) continue;
      final employeeCodes = h['employeeCodes'] as List?;
      final employeeIds = h['employeeIds'] as List?;
      // Combine both lists – any match (by code or GUID) is enough.
      final scopeList = <String>[
        if (employeeCodes != null)
          ...employeeCodes.map((e) => e?.toString() ?? ''),
        if (employeeIds != null) ...employeeIds.map((e) => e?.toString() ?? ''),
      ].where((s) => s.isNotEmpty).toList();
      if (scopeList.isNotEmpty) {
        final inScope = scopeList
            .any((s) => s == employeeCode || (empGuid != null && s == empGuid));
        if (!inScope) continue;
      }
      return (h['salaryRate'] as num?)?.toDouble() ?? 3.0;
    }
    return null;
  }

  /// Ngày công của một lượt chấm theo ca của từng người (như «Tổng hợp theo ca» và bảng lương). Trước đây cắt ngày theo
  /// một giờ chung → ca 22:00–06:00: giờ ra 06:05 ghép với giờ vào 21:55 tối cùng ngày thành 15,8 giờ công, và các ngày
  /// đầu / cuối đợt bị báo «quên chấm».
  DateTime _getLogicalDate(DateTime punchTime, Iterable<String?> employeeKeys) {
    var assigned = const <String>[];
    for (final k in employeeKeys) {
      if (k == null || k.isEmpty) continue;
      final ids = _employeeShiftIds[_employeeCodeToGuid[k] ?? k] ?? _employeeShiftIds[k];
      if (ids == null) continue;
      assigned = ids;
      break;
    }
    return resolveAttendanceWorkDay(
      punchTime,
      dayEndHour: widget.dayEndHour,
      dayEndMinute: widget.dayEndMinute,
      assignedShiftIds: assigned,
      shiftTemplateMap: _shiftTemplateMap,
    );
  }

  AttendancePunchRef? _attendancePunchRef(
      _DailySummary summary, int punchIndex) {
    final time = summary.getPunch(punchIndex);
    if (time == null) return null;
    return resolveAttendancePunchRef(
      attendances: widget.attendances,
      employeeKey: summary.employeeId,
      employeeCode: summary.employeeCode,
      pin: summary.pin,
      workDate: summary.date,
      punchTime: time,
      preferredId: summary.getPunchId(punchIndex),
      logicalDayOf: (t) => _getLogicalDate(
          t, [summary.employeeId, summary.employeeCode, summary.pin]),
    );
  }

  String? _attendanceIdForPunch(_DailySummary summary, int punchIndex) =>
      _attendancePunchRef(summary, punchIndex)?.id;

  /// Unique employees: punches + HR roster (để hiện NV chưa chấm trong khoảng).
  List<_EmployeeOption> get _allEmployees {
    final Map<String, _EmployeeOption> map = {};
    for (final att in widget.attendances) {
      final id = _attEmpKey(att);
      if (!map.containsKey(id)) {
        final name = att.employeeName?.isNotEmpty == true
            ? att.employeeName!
            : (att.deviceUserName?.isNotEmpty == true
                ? att.deviceUserName!
                : '-');
        final code = att.employeeId?.isNotEmpty == true
            ? att.employeeId!
            : (att.enrollNumber ?? '-');
        map[id] = _EmployeeOption(
          id: id,
          name: name,
          code: code,
        );
      }
    }
    final roster = widget.employeesList;
    if (roster != null) {
      for (final emp in roster) {
        final code = emp['employeeCode']?.toString() ?? '';
        final pin = emp['pin']?.toString() ?? '';
        final id = code.isNotEmpty ? code : (pin.isNotEmpty ? pin : '');
        if (id.isEmpty || map.containsKey(id)) continue;
        final name = emp['fullName']?.toString() ??
            emp['name']?.toString() ??
            emp['employeeName']?.toString() ??
            '-';
        map[id] = _EmployeeOption(id: id, name: name, code: code.isNotEmpty ? code : id);
      }
    }
    final list = map.values.toList();
    list.sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  DateTimeRange get _selectedDateRange => AttendanceDateRangePresets.resolve(
        _selectedPreset,
        customFrom: widget.fromDate,
        customTo: widget.toDate,
      );

  /// Lọc attendances theo preset và search
  List<Attendance> get _filteredAttendances {
    final range = _selectedDateRange;
    var result = widget.attendances.where((att) {
      final logical = _getLogicalDate(att.punchTime, [_attEmpKey(att), att.pin]);
      return AttendanceDateRangePresets.isLogicalDayInRange(logical, range);
    }).toList();

    // Filter theo selected employees
    if (_selectedEmployeeIds.isNotEmpty) {
      result = result.where((att) {
        final id = _attEmpKey(att);
        return _selectedEmployeeIds.contains(id);
      }).toList();
    }

    return result;
  }

  /// Dữ liệu tổng hợp hiển thị (sort/lọc sync trên cache tính nền).
  List<_DailySummary> get _dailySummaryData {
    final rowsFp = _summaryRowsFp;
    if (_cachedSummaryRows == null || _cachedSummaryRowsFp != rowsFp) {
      _scheduleSummaryBuild();
      if (_openDetailLookupKey != null &&
          _cachedSummaryRows != null &&
          _cachedSummaryRows!.isNotEmpty) {
        final fp = _displayDataFp;
        if (_cachedDisplaySummaries != null && _cachedDisplayFp == fp) {
          return _cachedDisplaySummaries!;
        }
        final filtered = _applySortAndFilter(_cachedSummaryRows!);
        _cachedDisplaySummaries = filtered;
        _cachedDisplayFp = fp;
        _rebuildDisplayDerivedCache(filtered, fp);
        return filtered;
      }
      return const [];
    }
    final fp = _displayDataFp;
    if (_cachedDisplaySummaries != null && _cachedDisplayFp == fp) {
      return _cachedDisplaySummaries!;
    }
    final filtered = _applySortAndFilter(_cachedSummaryRows!);
    _cachedDisplaySummaries = filtered;
    _cachedDisplayFp = fp;
    _rebuildDisplayDerivedCache(filtered, fp);
    return filtered;
  }

  Widget _buildSummarizingPlaceholder() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(vertical: 48),
      decoration: _tableCardDecoration,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 14),
          Text(tr('Đang xử lý tổng hợp...'),
            style: TextStyle(fontSize: 13, color: SboxColors.slate600),
          ),
        ],
      ),
    );
  }

  Map<String, int> _branchOrderMap() {
    final branches = widget.branches;
    if (branches == null || branches.isEmpty) return const {};
    final map = <String, int>{};
    for (var i = 0; i < branches.length; i++) {
      final name = branches[i]['name']?.toString() ?? '';
      if (name.isNotEmpty) map[name] = i;
    }
    return map;
  }

  Future<List<_DailySummary>> _computeDailySummaryDataAsync() async {
    await Future<void>.delayed(Duration.zero);
    final shiftLookup = _shiftRecordLookup();
    final filteredData = _filteredAttendances;
    final groupedByEmployeeDate = <String, List<Attendance>>{};

    for (final att in filteredData) {
      final employeeKey = _attEmpKey(att);
      final logicalDate = _getLogicalDate(att.punchTime, [employeeKey, att.pin]);
      final dateKey = _summaryDateKeyFmt.format(logicalDate);
      final key = '$employeeKey|$dateKey';
      groupedByEmployeeDate.putIfAbsent(key, () => []).add(att);
    }

    final summaries = <_DailySummary>[];
    final keys = groupedByEmployeeDate.keys.toList();
    var processed = 0;

    for (final key in keys) {
      final attendances = groupedByEmployeeDate[key]!;
      if (attendances.isEmpty) continue;

      final first = attendances.first;
      final date = _getLogicalDate(first.punchTime, [_attEmpKey(first), first.pin]);
      // Tổng hợp thô, không theo ca: Giờ ca n = giờ ra − giờ vào (không trừ nghỉ trưa),
      // Tổng giờ = cộng các Giờ ca — luật ca (đầu/hết ca, nghỉ trưa, tăng ca) xem ở «theo ca».
      final layout = layoutSummaryDayPunches(
        attendances,
        lunchBreakMinutes: 0,
        dayEndHour: widget.dayEndHour,
        dayEndMinute: widget.dayEndMinute,
      );
      final punches = layout.punchTimes;
      final punchIds = layout.punchIds;
      final shiftHours = layout.shiftHours;

      final empCodeForLookup = first.employeeId?.isNotEmpty == true
          ? first.employeeId!
          : (first.enrollNumber ?? '-');

      final totalShiftHours = shiftHours.fold(0.0, (sum, h) => sum + h);

      final dateKey = _summaryDateKeyFmt.format(date);
      final shiftRec = shiftLookup['$empCodeForLookup|$dateKey'];
      final holidayRate = _getHolidayRate(date, empCodeForLookup);
      final isHoliday = holidayRate != null;
      final isRestDay = !isHoliday && _isWeeklyOffDay(date, empCodeForLookup);
      final holidayMultiplier =
          _employeeCodeToHolidayMultiplier[empCodeForLookup] ?? 2.0;
      final holidayOvertimeType =
          _employeeCodeToHolidayOvertimeType[empCodeForLookup] ?? 1;
      var effectiveMultiplier = 1.0;
      if (isHoliday) {
        effectiveMultiplier = holidayRate;
      } else if (isRestDay && holidayOvertimeType == 1) {
        effectiveMultiplier = holidayMultiplier;
      }
      final hourlyPay = _isHourlyPay(empCodeForLookup);
      // Lương theo giờ: không quy ra công (bảng lương tính theo giờ thực tế).
      final workCount = hourlyPay ? 0.0 : (shiftRec?.workCount ?? 0.0);

      final empName = first.employeeName?.isNotEmpty == true
          ? first.employeeName!
          : (first.deviceUserName?.isNotEmpty == true
              ? first.deviceUserName!
              : '-');
      final empCode = first.employeeId?.isNotEmpty == true
          ? first.employeeId!
          : (first.enrollNumber ?? '-');
      final hrCode = _codeOrPinToHrEmployeeCode[empCode] ?? empCode;
      final applicationUserId = _codeOrPinToApplicationUserId[empCode];
      final employeeGuid =
          _employeeCodeToGuid[empCode] ?? _employeeCodeToGuid[hrCode];

      summaries.add(_DailySummary(
        employeeId: empCode,
        employeeName: empName,
        employeeCode: hrCode,
        pin: first.enrollNumber,
        applicationUserId: applicationUserId,
        employeeGuid: employeeGuid,
        date: date,
        punch1: punches[0],
        punch2: punches[1],
        punch3: punches[2],
        punch4: punches[3],
        punch5: punches[4],
        punch6: punches[5],
        punch7: punches[6],
        punch8: punches[7],
        punch9: punches[8],
        punch10: punches[9],
        punchId1: punchIds[0],
        punchId2: punchIds[1],
        punchId3: punchIds[2],
        punchId4: punchIds[3],
        punchId5: punchIds[4],
        punchId6: punchIds[5],
        punchId7: punchIds[6],
        punchId8: punchIds[7],
        punchId9: punchIds[8],
        punchId10: punchIds[9],
        shift1Hours: shiftHours[0],
        shift2Hours: shiftHours[1],
        shift3Hours: shiftHours[2],
        shift4Hours: shiftHours[3],
        shift5Hours: shiftHours[4],
        totalHours: totalShiftHours,
        totalPunches: layout.totalPunches,
        workCount: workCount,
        hourlyPay: hourlyPay,
        effectiveMultiplier: effectiveMultiplier,
        isHoliday: isHoliday,
        isRestDay: isRestDay,
        branchName: _codeTobranchName[empCode] ?? '',
        punchLocation: punchLocationsForDay(
          punches: attendances,
          devices: widget.devices,
          branches: widget.branches,
        ),
      ));

      processed++;
      final yieldEvery = keys.length > 400
          ? 25
          : keys.length > 150
              ? 40
              : 60;
      if (processed % yieldEvery == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    return _appendDayScopeRows(summaries);
  }

  /// Đủ ngày trong kỳ: thêm dòng trống (0 chấm) cho NV × ngày không chấm — Vắng (nút + / Thêm công),
  /// Nghỉ phép, Nghỉ tuần, Ngày lễ… Chỉ ngày có chấm: không thêm gì.
  List<_DailySummary> _appendDayScopeRows(
    List<_DailySummary> summaries,
  ) {
    final roster = widget.employeesList;
    if (roster == null || roster.isEmpty) return summaries;

    final existing = <String>{};
    for (final s in summaries) {
      existing.add('${s.employeeId}|${_summaryDateKeyFmt.format(s.date)}');
      if (s.pin != null && s.pin!.isNotEmpty) {
        existing.add('${s.pin}|${_summaryDateKeyFmt.format(s.date)}');
      }
      if (s.employeeCode.isNotEmpty) {
        existing.add('${s.employeeCode}|${_summaryDateKeyFmt.format(s.date)}');
      }
    }

    final leaveCtx = _verticalSummaryLeaveContext();
    final dates = attendanceDaysInRange(_selectedDateRange);
    final out = List<_DailySummary>.from(summaries);

    for (final emp in roster) {
      final code = emp['employeeCode']?.toString() ?? '';
      final pin = emp['pin']?.toString() ?? '';
      final empId = code.isNotEmpty ? code : pin;
      if (empId.isEmpty) continue;

      if (_selectedEmployeeIds.isNotEmpty &&
          !_selectedEmployeeIds.contains(empId) &&
          !_selectedEmployeeIds.contains(code) &&
          !_selectedEmployeeIds.contains(pin)) {
        continue;
      }

      final name = emp['fullName']?.toString() ??
          emp['name']?.toString() ??
          emp['employeeName']?.toString() ??
          '-';
      final hrCode = _codeOrPinToHrEmployeeCode[empId] ??
          (code.isNotEmpty ? code : empId);
      final applicationUserId = _codeOrPinToApplicationUserId[empId] ??
          _codeOrPinToApplicationUserId[code];
      final employeeGuid =
          _employeeCodeToGuid[empId] ?? _employeeCodeToGuid[hrCode];
      final paidLeaveType = _employeeCodeToPaidLeaveType[hrCode] ??
          _employeeCodeToPaidLeaveType[empId] ??
          _employeeCodeToPaidLeaveType[employeeGuid ?? ''] ??
          '';
      final hourlyPay = _isHourlyPay(hrCode) || _isHourlyPay(empId);
      // Lương giờ: như tính phép theo lịch — chỉ ngày xếp ca mà không chấm mới là Vắng.
      final scheduleMode = isSchedulePaidLeaveType(paidLeaveType) || hourlyPay;
      final hasAnySchedule = _employeesWithSchedule.contains(hrCode) ||
          _employeesWithSchedule.contains(empId) ||
          _employeesWithSchedule.contains(pin) ||
          (employeeGuid != null &&
              employeeGuid.isNotEmpty &&
              _employeesWithSchedule.contains(employeeGuid)) ||
          (applicationUserId != null &&
              applicationUserId.isNotEmpty &&
              _employeesWithSchedule.contains(applicationUserId));

      final ids = <String>[
        hrCode,
        empId,
        if (pin.isNotEmpty) pin,
        if (employeeGuid != null && employeeGuid.isNotEmpty) employeeGuid,
        if (applicationUserId != null && applicationUserId.isNotEmpty)
          applicationUserId,
      ];
      // NV mới vào / nghỉ việc giữa kỳ: ngày trước ngày vào làm, sau ngày nghỉ việc không tính Vắng.
      final empDates = _employmentBounds.isEmpty
          ? dates
          : dates.where((d) => !_outsideEmployment(d, ids)).toList();
      final fills = attendanceFillDays(
        scope: _dayScope,
        dates: empDates,
        hasRow: (date) {
          final dateKey = _summaryDateKeyFmt.format(date);
          return existing.contains('$empId|$dateKey') ||
              (code.isNotEmpty && existing.contains('$code|$dateKey')) ||
              (pin.isNotEmpty && existing.contains('$pin|$dateKey'));
        },
        classify: (date) {
          final kind = leaveCtx.leaveLookup.classify(
            day: date,
            employeeCode: hrCode,
            employeeUserId: leaveCtx.empUserIdMap[hrCode] ??
                leaveCtx.empUserIdMap[empId] ??
                applicationUserId,
            hrEmployeeId: leaveCtx.hrEmpIdMap[hrCode] ??
                leaveCtx.hrEmpIdMap[empId] ??
                employeeGuid,
            displayEmployeeId: empId,
            isHoliday: _getHolidayRate(date, hrCode) != null ||
                _getHolidayRate(date, empId) != null,
            isWeeklyOff: _isWeeklyOffDay(date, hrCode) ||
                _isWeeklyOffDay(date, empId),
          );
          // Theo lịch: chỉ ngày xếp ca làm mới là Vắng; ngày không xếp lịch → «Không xếp lịch».
          if (scheduleMode &&
              kind == AbsenceCellKind.unpaidAbsent &&
              (!hasAnySchedule ||
                  scheduleKeyHit(_scheduleDayOffKeys, date, ids) ||
                  !scheduleKeyHit(_scheduleWorkDayKeys, date, ids))) {
            return AttendanceFillDayKind.scheduleOff;
          }
          return AttendanceFillDayKind.fromAbsence(kind);
        },
      );

      for (final f in fills) {
        out.add(_DailySummary(
          employeeId: empId,
          employeeName: name,
          employeeCode: hrCode,
          pin: pin.isNotEmpty ? pin : null,
          applicationUserId: applicationUserId,
          employeeGuid: employeeGuid,
          date: f.day,
          shift1Hours: 0,
          shift2Hours: 0,
          totalHours: 0,
          totalPunches: 0,
          workCount: 0,
          hourlyPay: hourlyPay,
          isHoliday: f.kind == AttendanceFillDayKind.holiday,
          isRestDay: f.kind == AttendanceFillDayKind.weeklyOff ||
              f.kind == AttendanceFillDayKind.scheduleOff,
          fillKind: f.kind,
          branchName: _codeTobranchName[empId] ??
              _codeTobranchName[hrCode] ??
              '',
        ));
      }
    }
    return out;
  }

  _DailySummary _placeholderSummaryForAbsent({
    required String empId,
    required String empName,
    required String empCode,
    required DateTime date,
  }) {
    final hrCode = _codeOrPinToHrEmployeeCode[empId] ?? empCode;
    return _DailySummary(
      employeeId: empId,
      employeeName: empName,
      employeeCode: hrCode,
      pin: empId != hrCode ? empId : null,
      applicationUserId: _codeOrPinToApplicationUserId[empId] ??
          _codeOrPinToApplicationUserId[hrCode],
      employeeGuid:
          _employeeCodeToGuid[empId] ?? _employeeCodeToGuid[hrCode],
      date: date,
      shift1Hours: 0,
      shift2Hours: 0,
      totalHours: 0,
      totalPunches: 0,
      workCount: 0,
      branchName: _codeTobranchName[empId] ?? _codeTobranchName[hrCode] ?? '',
    );
  }

  List<_DailySummary> _applySortAndFilter(List<_DailySummary> summaries) {
    final sorted = List<_DailySummary>.from(summaries);
    final branchOrder = _branchOrderMap();
    final branchFallback = branchOrder.length;

    int branchOrderOf(String branchName) =>
        branchOrder[branchName] ?? branchFallback;

    sorted.sort((a, b) {
      if (branchOrder.isNotEmpty) {
        final bo = branchOrderOf(a.branchName)
            .compareTo(branchOrderOf(b.branchName));
        if (bo != 0) return bo;
      }
      int cmp;
      if (_sortColumn == 'date') {
        cmp = a.date.compareTo(b.date);
        if (cmp == 0) cmp = a.employeeName.compareTo(b.employeeName);
      } else if (_sortColumn == 'name') {
        cmp = a.employeeName.compareTo(b.employeeName);
        if (cmp == 0) cmp = a.date.compareTo(b.date);
      } else if (_sortColumn == 'code') {
        cmp = a.employeeCode.compareTo(b.employeeCode);
        if (cmp == 0) cmp = a.date.compareTo(b.date);
      } else if (_sortColumn == 'totalHours') {
        cmp = a.totalHours.compareTo(b.totalHours);
        if (cmp == 0) cmp = a.date.compareTo(b.date);
      } else {
        cmp = a.employeeName.compareTo(b.employeeName);
        if (cmp == 0) cmp = a.date.compareTo(b.date);
      }
      return _sortAscending ? cmp : -cmp;
    });

    if (_shiftFilter == 'missing') {
      return sorted
          .where((s) =>
              attendanceFillMatchesMissingFilter(s.fillKind) &&
              (s.totalPunches % 2 != 0 || s.totalPunches < 2))
          .toList();
    }
    if (_shiftFilter == 'complete') {
      return sorted
          .where((s) => s.totalPunches >= 2 && s.totalPunches % 2 == 0)
          .toList();
    }
    return sorted;
  }

  /// Trong tệp Excel, luôn tiếng Việt; trên màn hình dùng [trWeekday].
  String _getDayOfWeekVN(int weekday) {
    switch (weekday) {
      case 1:
        return 'Thứ 2';
      case 2:
        return 'Thứ 3';
      case 3:
        return 'Thứ 4';
      case 4:
        return 'Thứ 5';
      case 5:
        return 'Thứ 6';
      case 6:
        return 'Thứ 7';
      case 7:
        return 'CN';
      default:
        return '-';
    }
  }

  /// Parse rateType: backend can send string ("Hourly","Monthly","Daily","Shift") or int
  static int _parseRateType(dynamic v) {
    // Mặc định lương tháng (1) như payroll_engine — trước trả 0 (giờ) khi thiếu.
    if (v == null) return 1;
    if (v is num) return v.toInt();
    final s = v.toString().toLowerCase();
    if (s == 'hourly' || s == '0') return 0;
    if (s == 'monthly' || s == '1') return 1;
    if (s == 'daily' || s == '2') return 2;
    if (s == 'shift' || s == '3') return 3;
    return 1;
  }

  /// NV hưởng lương theo giờ (hồ sơ lương RateType = Hourly): không tính «công», chỉ tính giờ.
  bool _isHourlyPay(String codeOrPin) {
    if (codeOrPin.isEmpty) return false;
    final hr = _codeOrPinToHrEmployeeCode[codeOrPin] ?? codeOrPin;
    return (_employeeCodeToRateType[hr] ?? _employeeCodeToRateType[codeOrPin]) == 0;
  }

  Color _getDayColor(int weekday) {
    if (weekday == 7) return Colors.red;
    if (weekday == 6) return Colors.orange;
    return SboxColors.slate500;
  }

  String _formatDecimalHours(double hours) {
    if (hours <= 0) return '-';
    return hours.toStringAsFixed(2);
  }

  double _travelHoursForSummary(_DailySummary s) {
    if (!_showTravelColumns) return 0;
    return lookupTravelHoursForDay(
      widget.travelHoursByEmployeeDateKey,
      date: s.date,
      employeeId: s.employeeId,
      employeeCode: s.employeeCode,
      applicationUserId: s.applicationUserId,
      employeeGuid: s.employeeGuid,
      pin: s.pin,
    );
  }

  double _travelHoursTotalForEmployee({
    String? employeeId,
    String? employeeCode,
    String? applicationUserId,
    String? employeeGuid,
    String? pin,
  }) {
    if (!_showTravelColumns) return 0;
    return lookupTravelHoursTotal(
      widget.travelHoursByEmployeeKey,
      employeeId: employeeId,
      employeeCode: employeeCode,
      applicationUserId: applicationUserId,
      employeeGuid: employeeGuid,
      pin: pin,
    );
  }

  Widget _buildTravelHoursCell(double hours, {bool bold = false}) {
    if (hours <= 0) {
      return Text(tr('—'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: SboxColors.slate400));
    }
    return Text(
      tr(_formatHours(hours)),
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 12,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
        color: HrmPageChrome.chipLight,
      ),
    );
  }

  String _formatHours(double hours) {
    if (hours <= 0) return '-';
    // Làm tròn theo tổng phút (7,995 giờ → 8h, không ra «7h60»).
    final totalMinutes = (hours * 60).round();
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (m == 0) return '${h}h';
    return '${h}h${m.toString().padLeft(2, '0')}';
  }

  /// Số cặp ca (1–5) có ít nhất một lần chấm trong [_DailySummary].
  int _summaryShiftPairCount(_DailySummary s) {
    var n = 0;
    for (var i = 1; i <= 5; i++) {
      if (s.getPunch(i * 2 - 1) != null || s.getPunch(i * 2) != null) {
        n++;
      }
    }
    return n;
  }

  /// Số cột Lần 1..N và Giờ ca 1..M theo dữ liệu thực tế (tối đa 10 lần / 5 ca).
  ({int maxPunches, int maxShifts}) _tableColumnLimits(
      List<_DailySummary> summaries) {
    var maxUsedPunchSlot = 2;
    var maxUsedShiftSlot = 1;
    for (final s in summaries) {
      for (var i = 1; i <= 10; i++) {
        if (s.getPunch(i) != null && i > maxUsedPunchSlot) {
          maxUsedPunchSlot = i;
        }
      }
      final pairSlots = _summaryShiftPairCount(s);
      if (pairSlots > maxUsedShiftSlot) maxUsedShiftSlot = pairSlots;
      for (var i = 5; i >= 1; i--) {
        if (s.getShiftHours(i) > 0) {
          if (i > maxUsedShiftSlot) maxUsedShiftSlot = i;
          break;
        }
      }
    }
    var maxPunches = maxUsedPunchSlot < 2
        ? 2
        : ((maxUsedPunchSlot + 1) ~/ 2) * 2;
    if (maxPunches > 10) maxPunches = 10;
    var maxShifts = math.max(maxUsedShiftSlot, maxPunches ~/ 2);
    if (maxShifts > 5) maxShifts = 5;
    return (maxPunches: maxPunches, maxShifts: maxShifts);
  }

  @override
  Widget build(BuildContext context) {
    final summaries = _dailySummaryData;
    final range = _selectedDateRange;

    final displayFp = _displayDataFp;
    final overview = _cachedOverviewStatsFp == displayFp
        ? _cachedOverviewStats
        : null;
    final double totalHours = overview?.totalHours ??
        summaries.fold<double>(0.0, (sum, s) => sum + s.totalHours);
    final uniqueEmployees = overview?.uniqueEmployees ??
        summaries.map((s) => s.employeeId).toSet().length;
    var totalShifts = overview?.totalShifts ?? 0;
    if (overview == null) {
      for (final s in summaries) {
        if (s.shift1Hours > 0) totalShifts++;
        if (s.shift2Hours > 0) totalShifts++;
        if (s.shift3Hours > 0) totalShifts++;
        if (s.shift4Hours > 0) totalShifts++;
        if (s.shift5Hours > 0) totalShifts++;
      }
    }

    // Pagination
    final totalRows = summaries.length;
    final totalPages = (totalRows / _rowsPerPage).ceil();
    if (_currentPage >= totalPages && totalPages > 0) {
      _currentPage = totalPages - 1;
    }
    final startIndex = _currentPage * _rowsPerPage;
    final endIndex = (startIndex + _rowsPerPage).clamp(0, totalRows);
    final pagedSummaries = totalRows > 0
        ? summaries.sublist(startIndex, endIndex)
        : <_DailySummary>[];

    final cols = _cachedTableColsFp == displayFp && _cachedTableCols != null
        ? _cachedTableCols!
        : _tableColumnLimits(summaries);
    final maxPunches = cols.maxPunches;
    final maxShifts = cols.maxShifts;

    final isMobileLayout = MediaQuery.sizeOf(context).width < 600;

    Widget buildOverviewSection() {
      // Chỉ phần bộ lọc thu gọn; ô số liệu luôn hiện.
      final overviewPanel = HrmCollapsibleOverview(
        title: 'Bộ lọc',
        subtitle: _filterSummaryText(range),
        expanded: _showOverviewPanel,
        onToggle: () =>
            setState(() => _showOverviewPanel = !_showOverviewPanel),
        child: _buildFilters(range, embedded: true),
      );
      if (isMobileLayout) {
        // Điện thoại: kỳ / bộ lọc → ô số bấm được → (biểu đồ khi cần) → danh sách ngay sau.
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          overviewPanel,
          const SizedBox(height: 10),
          if (summaries.isNotEmpty) ...[
            _buildInsight(summaries, displayFp, charts: _showMobileCharts),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _showMobileCharts = !_showMobileCharts),
                icon: Icon(_showMobileCharts ? Icons.expand_less : Icons.bar_chart_rounded, size: 18),
                label: Text(tr(_showMobileCharts ? 'Ẩn biểu đồ' : 'Xem biểu đồ')),
              ),
            ),
          ],
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (summaries.isNotEmpty) _buildInsight(summaries, displayFp),
        // Điện thoại: «Bản ghi / Số ca» vô nghĩa với chủ — số liệu đã có ở ô KPI bấm được phía trên.
        _buildStatsRow(totalRows, uniqueEmployees, totalHours, totalShifts,
            summaries: summaries, range: range),
        const SizedBox(height: 10),
        overviewPanel,
      ]);
    }

    if (isMobileLayout) {
      final useVerticalLayout = preferMobileVerticalAttendanceView(
        userRole: Provider.of<AuthProvider>(context, listen: false).userRole,
        uniqueEmployeeCount: uniqueEmployees,
      );
      final tableSlivers = _isSummarizing && summaries.isEmpty
          ? <Widget>[SliverToBoxAdapter(child: _buildSummarizingPlaceholder())]
          : summaries.isEmpty
              ? <Widget>[
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverToBoxAdapter(child: _buildEmptyTableCard()),
                  ),
                ]
              : useVerticalLayout
                  ? _buildMobileVerticalAttendanceSlivers(
                      summaries, maxPunches, maxShifts)
                  : [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        sliver: SliverToBoxAdapter(
                          child: AttendanceViewToggle(
                            byDay: _mobileByDayResolved,
                            onChanged: (v) => setState(() => _mobileByDay = v),
                          ),
                        ),
                      ),
                      ...(_mobileByDayResolved
                          ? _buildMobileDaySlivers(summaries, maxPunches, maxShifts)
                          : _buildMobileEmployeeSummarySlivers(
                              summaries, maxPunches, maxShifts)),
                    ];

      return CustomScrollView(
        controller: _listScrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.mobileLeadingSections != null) ...[
                    ...widget.mobileLeadingSections!,
                    const SizedBox(height: 12),
                  ],
                  buildOverviewSection(),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          ...tableSlivers,
        ],
      );
    }

    final tableSlivers = _isSummarizing && summaries.isEmpty
        ? <Widget>[
            SliverToBoxAdapter(child: _buildSummarizingPlaceholder()),
          ]
        : summaries.isEmpty
        ? <Widget>[
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(child: _buildEmptyTableCard()),
            ),
          ]
        : _buildDesktopTableSlivers(
            pagedSummaries: pagedSummaries,
            allSummaries: summaries,
            maxPunches: maxPunches,
            maxShifts: maxShifts,
            startIndex: startIndex,
            totalRows: totalRows,
            totalPages: totalPages,
          );

    return CustomScrollView(
      controller: _listScrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildOverviewSection(),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
        ...tableSlivers,
        const SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverToBoxAdapter(child: SizedBox(height: 8)),
        ),
      ],
    );
  }

  int? _insightFp;
  Widget? _insightCache;

  /// Biểu đồ đầu báo cáo: giờ công theo ngày + nhân viên nhiều giờ nhất.
  /// Ô số bấm được → danh sách những nhân viên đó.
  Widget _buildInsight(List<_DailySummary> summaries, int fp, {bool charts = true}) {
    fp = Object.hash(fp, charts);
    if (_insightFp == fp && _insightCache != null) return _insightCache!;
    final byDay = <DateTime, double>{};
    final byDayPeople = <DateTime, Set<String>>{};
    for (final s in summaries) {
      final d = DateTime(s.date.year, s.date.month, s.date.day);
      byDay[d] = (byDay[d] ?? 0) + s.totalHours;
      if (s.totalHours > 0) (byDayPeople[d] ??= <String>{}).add(s.employeeId);
    }
    final aggs = _employeeAggregates(summaries);
    final working = aggs.where((a) => a.presentDays > 0).toList();
    final workers = working.where((a) => !a.hourly).toList();
    final hourly = working.where((a) => a.hourly).toList();
    final absent = aggs.where((a) => a.absentDays.isNotEmpty).toList();
    final missing = aggs.where((a) => a.missingDays.isNotEmpty).toList();
    final totalHours = aggs.fold<double>(0, (s, a) => s + a.hours);
    final totalWork = aggs.fold<double>(0, (s, a) => s + a.work);
    final days = byDay.keys.toList()..sort();
    String h(num v) => '${SboxFmt.number(v)} giờ';
    List<_EmpAgg> by(List<_EmpAgg> l, int Function(_EmpAgg a, _EmpAgg b) cmp) => List<_EmpAgg>.from(l)..sort(cmp);
    final w = SboxInsightPanel(
      kpis: [
        SboxKpi(
          label: 'Tổng giờ công',
          value: h(totalHours),
          icon: Icons.schedule_outlined,
          note: '${byDayPeople.length} ngày có dữ liệu',
          onTap: () => _showAggPeople(
            title: 'Giờ công theo nhân viên',
            people: by(working, (a, b) => b.hours.compareTo(a.hours)),
            trailing: (a) => h(double.parse(a.hours.toStringAsFixed(1))),
          ),
        ),
        SboxKpi(
          label: 'Tổng số công',
          value: SboxFmt.number(totalWork),
          icon: Icons.fact_check_outlined,
          tone: SboxTone.success,
          note: hourly.isNotEmpty ? 'Không gồm ${hourly.length} NV lương giờ' : null,
          onTap: () => _showAggPeople(
            title: 'Số công theo nhân viên',
            subtitle: hourly.isNotEmpty ? 'NV lương theo giờ không tính công' : null,
            people: by(aggs.where((a) => !a.hourly).toList(), (a, b) => b.work.compareTo(a.work)),
          ),
        ),
        SboxKpi(
          label: 'Nhân viên đi làm',
          value: SboxFmt.number(working.length),
          icon: Icons.groups_2_outlined,
          tone: SboxTone.violet,
          note: hourly.isNotEmpty
              ? '${workers.length} tính công · ${hourly.length} lương giờ'
              : 'trên ${aggs.length} nhân viên',
          onTap: () => _showAggPeople(
            title: 'Nhân viên đi làm',
            subtitle: aggs.length > working.length ? '${aggs.length - working.length} người không chấm trong kỳ' : null,
            people: by(working, (a, b) => a.name.compareTo(b.name)),
          ),
        ),
        SboxKpi(
          label: 'TB giờ / nhân viên',
          value: h(working.isNotEmpty ? totalHours / working.length : 0),
          icon: Icons.person_outline,
          tone: SboxTone.neutral,
          note: workers.isNotEmpty ? 'TB ${SboxFmt.number(totalWork / workers.length)} công' : null,
          onTap: () => _showAggPeople(
            title: 'Giờ công theo nhân viên',
            people: by(working, (a, b) => b.hours.compareTo(a.hours)),
            trailing: (a) => h(double.parse(a.hours.toStringAsFixed(1))),
          ),
        ),
        SboxKpi(
          label: 'Có ngày vắng',
          value: '${absent.length} người',
          icon: Icons.event_busy_outlined,
          tone: absent.isEmpty ? SboxTone.neutral : SboxTone.danger,
          note: '${absent.fold<int>(0, (s, a) => s + a.absentDays.length)} ngày vắng',
          onTap: () => _showAggPeople(
            title: 'Nhân viên có ngày vắng',
            people: by(absent, (a, b) => b.absentDays.length.compareTo(a.absentDays.length)),
            line: (a) => 'Vắng ${_dayList(a.absentDays)}',
            trailing: (a) => '${a.absentDays.length} ngày',
            trailingColor: (_) => SboxColors.danger,
          ),
        ),
        SboxKpi(
          label: 'Thiếu chấm',
          value: '${missing.length} người',
          icon: Icons.rule_outlined,
          tone: missing.isEmpty ? SboxTone.neutral : SboxTone.warning,
          note: '${missing.fold<int>(0, (s, a) => s + a.missingDays.length)} ngày quên chấm',
          onTap: () => _showAggPeople(
            title: 'Nhân viên thiếu chấm',
            people: by(missing, (a, b) => b.missingDays.length.compareTo(a.missingDays.length)),
            line: (a) => 'Ngày ${_dayList(a.missingDays)}',
            trailing: (a) => '${a.missingDays.length} ngày',
            trailingColor: (_) => SboxColors.warningText,
          ),
        ),
      ],
      charts: !charts ? const [] : [
        SboxChartCard(
          title: 'Giờ công và số người đi làm theo ngày',
          child: SboxBarChart(
            valueFormat: (v) => SboxFmt.number(v),
            axisFormat: (v) => SboxFmt.number(v),
            // Bấm một ngày → giờ công từng nhân viên ngày đó.
            onTapIndex: (i) {
              if (i < 0 || i >= days.length) return;
              final day = days[i];
              final rows = summaries.where((s) =>
                  s.date.year == day.year && s.date.month == day.month && s.date.day == day.day);
              showReportBreakdownSheet(
                context,
                title: 'Giờ công ngày ${DateFormat('dd/MM/yyyy').format(day)}',
                subtitle: '${byDayPeople[day]?.length ?? 0} người đi làm · ${h(byDay[day] ?? 0)}',
                rows: reportGroupBreakdown<_DailySummary>(
                  rows.where((s) => s.totalHours > 0),
                  keyOf: _summaryEmpKey(summaries),
                  valueOf: (s) => s.totalHours,
                  captionOf: (n, g) => '${g.fold<int>(0, (s, x) => s + _summaryShiftCount(x))} ca',
                  valueTextOf: (v, _) => h(double.parse(v.toStringAsFixed(1))),
                ),
              );
            },
            labels: [for (final d in days) sboxDayLabel(d)],
            series: [
              SboxSeries(name: 'Giờ công', values: [for (final d in days) byDay[d]!]),
              SboxSeries(name: 'Người đi làm', values: [for (final d in days) (byDayPeople[d]?.length ?? 0).toDouble()], color: SboxColors.success),
            ],
          ),
        ),
        SboxChartCard(
          title: 'Nhiều giờ công nhất',
          // «Xem tất cả» → danh sách đủ NV theo giờ; bấm một tên → chi tiết NV đó.
          onMore: () => _showAggPeople(
            title: 'Giờ công theo nhân viên',
            people: by(working, (a, b) => b.hours.compareTo(a.hours)),
            trailing: (a) => h(double.parse(a.hours.toStringAsFixed(1))),
          ),
          child: Builder(builder: (_) {
            final bySlice = <SboxSlice, _EmpAgg>{
              for (final a in working)
                SboxSlice(a.name, a.hours, caption: a.hourly ? 'lương giờ' : '${SboxFmt.number(a.work)} công'): a,
            };
            return SboxRankList(
              valueFormat: (v) => h(v ?? 0),
              items: bySlice.keys.toList(),
              onTap: (slice) {
                final a = bySlice[slice];
                if (a == null) return;
                final cols = _tableColumnLimits(_dailySummaryData);
                _openEmployeeDetail(a, _dailySummaryData, cols.maxPunches, cols.maxShifts);
              },
            );
          }),
        ),
      ],
    );
    _insightFp = fp;
    _insightCache = w;
    return w;
  }

  Widget _buildEmptyTableCard() {
    return Container(
      height: 200,
      decoration: _tableCardDecoration,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inbox_outlined, size: 56, color: SboxColors.slate300),
            const SizedBox(height: 12),
            Text(tr('Không có dữ liệu'),
                style: TextStyle(color: SboxColors.slate400, fontSize: 14)),
          ],
        ),
      ),
    );
  }

  static const TextStyle _summaryHeaderTextStyle = TextStyle(
    fontWeight: FontWeight.w600,
    fontSize: 12,
    color: SboxColors.slate500,
  );

  static const String _punchBranchHeader = 'Chi nhánh chấm';

  int get _excelPunchStartCol => _showPunchBranchColumn ? 4 : 3;

  /// Khóa cột của từng ô theo thứ tự gốc của bảng (trước khi sắp theo [_colLayout]).
  List<String> _summaryCellKeys(int maxPunches, int maxShifts) => [
        'stt', 'name', 'code', 'dept', 'weekday', 'date',
        if (_showPunchBranchColumn) 'branch',
        for (var i = 0; i < maxPunches; i++) 'punch',
        for (var i = 0; i < maxShifts; i++) 'shift',
        'total',
        if (_showTravelColumns) 'travel',
        'work', 'decimal',
      ];

  /// Ô của một dòng (thứ tự gốc) → đúng cột đang hiện, đúng thứ tự người dùng chọn.
  List<T> _projectCells<T>(List<T> cells, int maxPunches, int maxShifts) =>
      projectReportColumns(cells, _summaryCellKeys(maxPunches, maxShifts), _colLayout.visibleOrder);

  int _summaryColumnCount(int maxPunches, int maxShifts) =>
      _projectCells(_summaryCellKeys(maxPunches, maxShifts), maxPunches, maxShifts).length;

  String _departmentOf(Map<String, Map<String, dynamic>> lookup, String employeeId, String code, String? pin) {
    final info = lookup[employeeId] ?? lookup[code] ?? (pin != null ? lookup[pin] : null);
    return info?['department']?.toString() ?? info?['departmentName']?.toString() ?? '';
  }

  /// Nút «Chọn cột» — áp cho bảng trên màn hình.
  Future<void> showColumnPicker() async {
    final r = await showReportColumnPicker(
      context,
      title: 'Chọn cột hiển thị',
      defs: _columnDefs,
      initial: _colLayout,
    );
    if (r == null || !mounted) return;
    setState(() {
      _colLayout = r.layout;
      _invalidateDisplayDerivedCache();
    });
    await ReportColumnPrefs.save(_colPrefKey, r.layout);
  }

  Widget _punchLocationCell(String location, {String assignedBranch = ''}) {
    if (location.isEmpty) {
      return Text(tr('—'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, color: SboxColors.slate400));
    }
    final mismatch =
        punchLocationDiffersFromAssigned(location, assignedBranch);
    return Text(
      tr(location),
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: mismatch ? const Color(0xFFC2410C) : SboxColors.slate700,
      ),
    );
  }

  Map<int, TableColumnWidth> _summaryDesktopColumnWidths(
      int maxPunches, int maxShifts) {
    final widths = <int, TableColumnWidth>{
      0: const FixedColumnWidth(52),
      1: const FixedColumnWidth(172),
      2: const FixedColumnWidth(104),
      3: const FixedColumnWidth(150),
      4: const FixedColumnWidth(60),
      5: const FixedColumnWidth(108),
    };
    var idx = 6;
    if (_showPunchBranchColumn) {
      widths[idx++] = const FixedColumnWidth(132);
    }
    for (var i = 0; i < maxPunches; i++) {
      widths[idx++] = const FixedColumnWidth(78);
    }
    for (var i = 0; i < maxShifts; i++) {
      widths[idx++] = const FixedColumnWidth(78);
    }
    widths[idx++] = const FixedColumnWidth(82);
    if (_showTravelColumns) {
      widths[idx++] = const FixedColumnWidth(72);
    }
    widths[idx++] = const FixedColumnWidth(96);
    widths[idx] = const FixedColumnWidth(88);
    final keys = widths.keys.toList()..sort();
    final projected = _projectCells([for (final k in keys) widths[k]!], maxPunches, maxShifts);
    return {for (var i = 0; i < projected.length; i++) i: projected[i]};
  }

  double _summaryDesktopTableMinWidth(int maxPunches, int maxShifts) {
    return _summaryDesktopColumnWidths(maxPunches, maxShifts)
        .values
        .whereType<FixedColumnWidth>()
        .fold<double>(0, (sum, w) => sum + w.value);
  }

  Map<int, TableColumnWidth> _summaryColumnWidthsForTargetWidth(
    int maxPunches,
    int maxShifts,
    double targetWidth,
  ) {
    final base = _summaryDesktopColumnWidths(maxPunches, maxShifts);
    final keys = base.keys.toList()..sort();
    final baseValues = keys
        .map((k) => (base[k]! as FixedColumnWidth).value)
        .toList();
    final baseTotal = baseValues.fold<double>(0, (s, w) => s + w);
    if (baseTotal <= 0 || targetWidth <= 0) return base;
    final scale = targetWidth / baseTotal;
    final result = <int, TableColumnWidth>{};
    for (var i = 0; i < keys.length; i++) {
      result[keys[i]] = FixedColumnWidth(baseValues[i] * scale);
    }
    return result;
  }

  Widget _summaryTableCell(
    Widget child, {
    Alignment alignment = Alignment.center,
    EdgeInsetsGeometry padding =
        const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
  }) {
    return Padding(
      padding: padding,
      child: Align(alignment: alignment, child: child),
    );
  }

  Widget _summaryHeaderText(String label) => Text(
        tr(label),
        textAlign: TextAlign.center,
        style: _summaryHeaderTextStyle,
      );

  String _dailySummaryRowKey(_DailySummary s) =>
      '${s.employeeId}|${_summaryDateKeyFmt.format(s.date)}';

  Map<String, _EmployeePeriodTotals> _employeeTotalsFrom(
      List<_DailySummary> summaries) {
    final map = <String, _EmployeePeriodTotals>{};
    for (final s in summaries) {
      map
          .putIfAbsent(
            s.employeeId,
            () => _EmployeePeriodTotals(
              employeeId: s.employeeId,
              employeeName: s.employeeName,
              employeeCode: s.employeeCode,
            ),
          )
          .add(s);
    }
    return map;
  }

  Map<String, String> _employeeLastRowKeys(List<_DailySummary> summaries) {
    final last = <String, String>{};
    for (final s in summaries) {
      last[s.employeeId] = _dailySummaryRowKey(s);
    }
    return last;
  }

  TableRow _buildEmployeeSubtotalTableRow(
    _EmployeePeriodTotals totals,
    int maxPunches,
    int maxShifts,
    List<Color> shiftColors,
  ) {
    final workStr = totals.totalWork > 0
        ? (totals.totalWork % 1 == 0
            ? totals.totalWork.toInt().toString()
            : totals.totalWork.toStringAsFixed(1))
        : '-';
    final cells = <Widget>[
      _summaryTableCell(const SizedBox.shrink()),
      _summaryTableCell(
        Text(
          tr('Σ ${totals.employeeName}'),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: HrmPageChrome.primaryNavy,
          ),
        ),
      ),
      _summaryTableCell(
        Text(
          tr(totals.employeeCode),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: SboxColors.slate500,
          ),
        ),
      ),
      _summaryTableCell(
        Text(
          tr(_departmentOf(_employeeInfoLookup(), totals.employeeId, totals.employeeCode, null)),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, color: SboxColors.slate500),
        ),
      ),
      _summaryTableCell(
        Text(tr('Tổng'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: SboxColors.brand700,
          ),
        ),
      ),
      _summaryTableCell(
        Text(tr('${totals.presentDays} ngày'),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: SboxColors.slate600,
          ),
        ),
      ),
      if (_showPunchBranchColumn)
        _summaryTableCell(
          Text(tr('—'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: SboxColors.slate400)),
        ),
    ];
    for (var i = 0; i < maxPunches; i++) {
      cells.add(_summaryTableCell(
        Text(tr('—'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: SboxColors.slate400)),
      ));
    }
    for (var i = 1; i <= maxShifts; i++) {
      final h = totals.shiftAt(i);
      cells.add(_summaryTableCell(
        h > 0
            ? _buildHoursBadge(h, shiftColors[i - 1], isBold: true)
            : Text(tr('—'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: SboxColors.slate400)),
      ));
    }
    cells.addAll([
      _summaryTableCell(
        totals.totalHours > 0
            ? _buildHoursBadge(totals.totalHours, SboxColors.okSwatch, isBold: true)
            : Text(tr('—'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: SboxColors.slate400)),
      ),
      if (_showTravelColumns)
        _summaryTableCell(_buildTravelHoursCell(
          _travelHoursTotalForEmployee(
            employeeId: totals.employeeId,
            employeeCode: totals.employeeCode,
          ),
          bold: true,
        )),
      _summaryTableCell(
        Text(
          tr(workStr),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: totals.totalWork > 0
                ? SboxColors.brand700
                : SboxColors.slate400,
          ),
        ),
      ),
      _summaryTableCell(
        Text(
          tr(totals.totalHours > 0
              ? _formatDecimalHours(totals.totalHours)
              : '—'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: totals.totalHours > 0
                ? SboxColors.brand700
                : SboxColors.slate400,
          ),
        ),
      ),
    ]);
    return TableRow(
      decoration: const BoxDecoration(
        color: SboxColors.brand50,
        border: Border(
          top: BorderSide(color: SboxColors.brand200),
          bottom: BorderSide(color: SboxColors.brand200, width: 2),
        ),
      ),
      children: _projectCells(cells, maxPunches, maxShifts),
    );
  }

  Widget _summarySortableHeader(String label, String sortKey) {
    final active = _sortColumn == sortKey;
    return InkWell(
      onTap: () {
        setState(() {
          if (_sortColumn == sortKey) {
            _sortAscending = !_sortAscending;
          } else {
            _sortColumn = sortKey;
            _sortAscending = true;
          }
          _invalidateDisplayDerivedCache();
        });
      },
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: _summaryHeaderText(label)),
          if (active) ...[
            const SizedBox(width: 2),
            Icon(
              _sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
              size: 14,
              color: SboxColors.slate500,
            ),
          ],
        ],
      ),
    );
  }

  TableRow _buildSummaryHeaderTableRow(int maxPunches, int maxShifts) {
    final cells = <Widget>[
      _summaryTableCell(_summaryHeaderText('STT')),
      _summaryTableCell(_summarySortableHeader('Tên nhân viên', 'name')),
      _summaryTableCell(_summarySortableHeader('Mã nhân viên', 'code')),
      _summaryTableCell(_summaryHeaderText('Phòng ban')),
      _summaryTableCell(_summaryHeaderText('Thứ')),
      _summaryTableCell(_summarySortableHeader('Ngày', 'date')),
      if (_showPunchBranchColumn)
        _summaryTableCell(_summaryHeaderText(_punchBranchHeader)),
    ];
    for (var i = 1; i <= maxPunches; i++) {
      cells.add(_summaryTableCell(_summaryHeaderText('Lần $i')));
    }
    for (var i = 1; i <= maxShifts; i++) {
      cells.add(_summaryTableCell(_summaryHeaderText('Giờ ca $i')));
    }
    cells.addAll([
      _summaryTableCell(_summarySortableHeader('Tổng giờ', 'totalHours')),
      if (_showTravelColumns)
        _summaryTableCell(_summaryHeaderText('Đi đường')),
      _summaryTableCell(_summaryHeaderText('Số công')),
      _summaryTableCell(_summaryHeaderText('Giờ thập phân')),
    ]);
    return TableRow(
      decoration: const BoxDecoration(color: SboxColors.slate50),
      children: _projectCells(cells, maxPunches, maxShifts),
    );
  }

  Widget _buildSummaryDesktopTable({
    required Map<int, TableColumnWidth> columnWidths,
    required List<TableRow> rows,
  }) {
    return Table(
      columnWidths: columnWidths,
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder(
        horizontalInside: BorderSide(color: SboxColors.slate200, width: 0.5),
        verticalInside: BorderSide(color: SboxColors.slate200, width: 0.5),
      ),
      children: rows,
    );
  }

  List<Widget> _buildDesktopTableSlivers({
    required List<_DailySummary> pagedSummaries,
    required List<_DailySummary> allSummaries,
    required int maxPunches,
    required int maxShifts,
    required int startIndex,
    required int totalRows,
    required int totalPages,
  }) {
    _ensureDesktopTableScrollLinked();
    const headerH = 44.0;
    final columnWidths = _summaryDesktopColumnWidths(maxPunches, maxShifts);
    final tableMinWidth = _summaryDesktopTableMinWidth(maxPunches, maxShifts);
    final headerRow = _buildSummaryHeaderTableRow(maxPunches, maxShifts);
    final daySttMap = _employeeDaySttMap(allSummaries);
    final dataRows = _buildSummaryDataTableRows(
      pagedSummaries,
      allSummaries,
      maxPunches,
      maxShifts,
      daySttMap,
    );

    Widget buildHeaderTable() {
      return _buildSummaryDesktopTable(
        columnWidths: columnWidths,
        rows: [headerRow],
      );
    }

    Widget buildBodyTable() {
      return _buildSummaryDesktopTable(
        columnWidths: columnWidths,
        rows: dataRows,
      );
    }

    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverPersistentHeader(
          pinned: true,
          delegate: PinnedBoxHeaderDelegate(
            extent: headerH,
            backgroundColor: SboxColors.slate50,
            child: LayoutBuilder(
              builder: (context, constraints) {
                return Scrollbar(
                  thumbVisibility: true,
                  controller: _desktopTableHScrollHeader,
                  child: SingleChildScrollView(
                    controller: _desktopTableHScrollHeader,
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: math.max(constraints.maxWidth, tableMinWidth),
                      ),
                      child: buildHeaderTable(),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(12),
            ),
            child: Container(
              decoration: _tableCardDecoration,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final bodyH = _tableBodyViewportHeight(context);
                      return SizedBox(
                        height: bodyH,
                        child: Scrollbar(
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            primary: false,
                            physics: _tableInnerScrollPhysics,
                            child: Scrollbar(
                              thumbVisibility: true,
                              controller: _desktopTableHScrollBody,
                              notificationPredicate: (n) =>
                                  n.depth == 1 && n is ScrollUpdateNotification,
                              child: SingleChildScrollView(
                                controller: _desktopTableHScrollBody,
                                scrollDirection: Axis.horizontal,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minWidth: math.max(
                                        constraints.maxWidth, tableMinWidth),
                                  ),
                                  child: RepaintBoundary(
                                    key: _tableKey,
                                    child: buildBodyTable(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  _buildPaginationBar(
                    totalRows,
                    totalPages,
                    onOpenFullscreen: () => _openDetailTableFullscreen(
                      allSummaries: allSummaries,
                      maxPunches: maxPunches,
                      maxShifts: maxShifts,
                    ),
                  ),
                  _buildBottomHorizontalScrollBar(tableMinWidth),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  /// Stats cards row — nền trắng, viền xanh, thấp gọn.
  /// Một dòng tóm tắt bộ lọc (hiện khi thanh «Bộ lọc» thu gọn).
  String _filterSummaryText(DateTimeRange range) {
    const presets = {
      'today': 'Hôm nay',
      'yesterday': 'Hôm qua',
      'week': 'Tuần này',
      'lastWeek': 'Tuần trước',
      'month': 'Tháng này',
      'lastMonth': 'Tháng trước',
    };
    final f = DateFormat('dd/MM/yyyy');
    final dates = '${f.format(range.start)} – ${f.format(range.end)}';
    final preset = presets[_selectedPreset];
    final extra = _excelFilterDescription();
    return [
      preset != null ? '$preset ($dates)' : dates,
      if (extra != null) extra,
    ].join(' · ');
  }

  /// Khóa gom theo người: chỉ tên cho dễ đọc, trùng tên mới kèm mã (không thì cộng nhầm hai người).
  static String Function(_DailySummary) _summaryEmpKey(Iterable<_DailySummary> rows) {
    final labels = EmployeeLabels([for (final s in rows) (s.employeeName, s.employeeCode)]);
    return (s) => labels.of(s.employeeName, s.employeeCode);
  }

  static int _summaryShiftCount(_DailySummary s) => [
        s.shift1Hours,
        s.shift2Hours,
        s.shift3Hours,
        s.shift4Hours,
        s.shift5Hours,
      ].where((h) => h > 0).length;

  /// Ô thống kê bấm → bảng chi tiết theo nhân viên (cùng tập dòng với con số).
  void _showStatsBreakdown(String kind, List<_DailySummary> summaries, DateTimeRange range) {
    final f = DateFormat('dd/MM/yyyy');
    final period = '${f.format(range.start)} – ${f.format(range.end)}';
    String h(num v) => '${_fmtHourNum(v.toDouble())} giờ';
    switch (kind) {
      case 'rows':
        showReportBreakdownSheet(
          context,
          title: 'Bản ghi theo nhân viên',
          subtitle: '$period · ${summaries.length} bản ghi',
          rows: reportGroupBreakdown<_DailySummary>(
            summaries,
            keyOf: _summaryEmpKey(summaries),
            captionOf: (n, g) => h(g.fold<double>(0, (s, x) => s + x.totalHours)),
            valueTextOf: (v, _) => '$v bản ghi',
          ),
        );
      case 'employees':
        showReportBreakdownSheet(
          context,
          title: 'Nhân viên có dữ liệu',
          subtitle: '$period · ${summaries.map((s) => s.employeeId).toSet().length} nhân viên',
          rows: reportGroupBreakdown<_DailySummary>(
            summaries,
            keyOf: _summaryEmpKey(summaries),
            valueOf: (s) => s.totalHours > 0 ? 1 : 0,
            captionOf: (n, g) => '$n ngày trong bảng · ${h(g.fold<double>(0, (s, x) => s + x.totalHours))}',
            valueTextOf: (v, _) => '$v ngày đi làm',
          ),
        );
      case 'hours':
        showReportBreakdownSheet(
          context,
          title: 'Tổng giờ theo nhân viên',
          subtitle: '$period · ${h(summaries.fold<double>(0, (s, x) => s + x.totalHours))}',
          rows: reportGroupBreakdown<_DailySummary>(
            summaries,
            keyOf: _summaryEmpKey(summaries),
            valueOf: (s) => s.totalHours,
            captionOf: (n, g) => '$n ngày · ${g.fold<int>(0, (s, x) => s + _summaryShiftCount(x))} ca',
            valueTextOf: (v, _) => h(v),
          ),
        );
      case 'shifts':
        showReportBreakdownSheet(
          context,
          title: 'Số ca theo nhân viên',
          subtitle: '$period · ${summaries.fold<int>(0, (s, x) => s + _summaryShiftCount(x))} ca',
          rows: reportGroupBreakdown<_DailySummary>(
            summaries,
            keyOf: _summaryEmpKey(summaries),
            valueOf: _summaryShiftCount,
            captionOf: (n, g) => '$n ngày · ${h(g.fold<double>(0, (s, x) => s + x.totalHours))}',
            valueTextOf: (v, _) => '$v ca',
          ),
        );
    }
  }

  Widget _buildStatsRow(
      int totalRows, int uniqueEmployees, double totalHours, int totalShifts,
      {List<_DailySummary> summaries = const [], DateTimeRange? range}) {
    VoidCallback? tap(String kind) => range == null || summaries.isEmpty
        ? null
        : () => _showStatsBreakdown(kind, summaries, range);
    return HrmStatBar(
      items: [
        HrmStatItem(
            icon: Icons.list_alt,
            label: 'Bản ghi',
            value: '$totalRows',
            onTap: tap('rows')),
        HrmStatItem(
            icon: Icons.people,
            label: 'Nhân viên',
            value: '$uniqueEmployees',
            onTap: tap('employees')),
        HrmStatItem(
          icon: Icons.schedule,
          label: 'Tổng giờ',
          value:
              '${_formatHours(totalHours)} (${totalHours.toStringAsFixed(1)}h)',
          onTap: tap('hours'),
        ),
        HrmStatItem(
            icon: Icons.work_history,
            label: 'Số ca',
            value: '$totalShifts',
            onTap: tap('shifts')),
      ],
      padding: EdgeInsets.zero,
      gap: 6,
      valueFontSize: 14,
    );
  }

  void _openDetailTableFullscreen({
    required List<_DailySummary> allSummaries,
    required int maxPunches,
    required int maxShifts,
  }) {
    if (allSummaries.isEmpty) return;

    final vBody = ScrollController();
    final hBody = ScrollController();
    final daySttMap = _employeeDaySttMap(allSummaries);
    final headerRow = _buildSummaryHeaderTableRow(maxPunches, maxShifts);
    final dataRows = _buildSummaryDataTableRows(
      allSummaries,
      allSummaries,
      maxPunches,
      maxShifts,
      daySttMap,
    );
    final columnWidths = _summaryDesktopColumnWidths(maxPunches, maxShifts);
    final tableMinWidth = _summaryDesktopTableMinWidth(maxPunches, maxShifts);

    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        return Dialog.fullscreen(
          child: Scaffold(
            backgroundColor: SboxColors.slate50,
            appBar: AppBar(
              title: Text(tr('Bảng chấm công chi tiết'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              leading: IconButton(
                tooltip: tr('Thoát chế độ toàn màn hình'),
                icon: const Icon(Icons.fullscreen_exit),
                onPressed: () => Navigator.pop(dialogCtx),
              ),
              actions: sboxBarActions([
                TextButton.icon(
                  onPressed: () => Navigator.pop(dialogCtx),
                  icon: const Icon(Icons.close, size: 18),
                  label: Text(tr('Thoát')),
                ),
              ]),
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Scrollbar(
                  thumbVisibility: true,
                  controller: hBody,
                  child: SingleChildScrollView(
                    controller: hBody,
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minWidth: tableMinWidth),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: SboxColors.slate50,
                          border: Border(
                            bottom: BorderSide(color: SboxColors.slate200),
                          ),
                        ),
                        child: _buildSummaryDesktopTable(
                          columnWidths: columnWidths,
                          rows: [headerRow],
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Scrollbar(
                    thumbVisibility: true,
                    controller: vBody,
                    child: SingleChildScrollView(
                      controller: vBody,
                      primary: false,
                      child: Scrollbar(
                        thumbVisibility: true,
                        controller: hBody,
                        child: SingleChildScrollView(
                          controller: hBody,
                          scrollDirection: Axis.horizontal,
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(minWidth: tableMinWidth),
                            child: _buildSummaryDesktopTable(
                              columnWidths: columnWidths,
                              rows: dataRows,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      top: BorderSide(color: SboxColors.slate200),
                    ),
                  ),
                  child: Text(tr('${allSummaries.length} bản ghi · ${daySttMap.length} nhân viên'),
                    style:
                        TextStyle(fontSize: 12, color: SboxColors.slate600),
                  ),
                ),
                Container(
                  height: 18,
                  decoration: const BoxDecoration(
                    color: SboxColors.slate50,
                    border: Border(top: BorderSide(color: SboxColors.slate200)),
                  ),
                  child: Scrollbar(
                    thumbVisibility: true,
                    controller: hBody,
                    child: SingleChildScrollView(
                      controller: hBody,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(width: tableMinWidth, height: 1),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() {
      vBody.dispose();
      hBody.dispose();
    });
  }

  /// Pagination bar
  Widget _buildPaginationBar(
    int totalRows,
    int totalPages, {
    VoidCallback? onOpenFullscreen,
  }) {
    // Trang nội bộ đánh số từ 0; thanh chuẩn đánh số từ 1.
    return SboxPager(
      page: _currentPage + 1,
      pageSize: _rowsPerPage,
      total: totalRows,
      onPage: (p) => setState(() => _currentPage = p - 1),
      onPageSize: (v) => setState(() {
        _rowsPerPage = v;
        _currentPage = 0;
      }),
      extra: [
        if (onOpenFullscreen != null)
          TextButton.icon(
            onPressed: onOpenFullscreen,
            icon: const Icon(Icons.fullscreen_rounded, size: 18),
            label: Text(tr('Toàn màn hình')),
          ),
      ],
    );
  }

  Map<String, Map<String, dynamic>> _employeeInfoLookup() {
    final map = <String, Map<String, dynamic>>{};
    final list = widget.employeesList;
    if (list == null) return map;
    for (final emp in list) {
      void reg(String? key) {
        if (key != null && key.isNotEmpty) map[key] = emp;
      }
      reg(emp['employeeCode']?.toString());
      reg(emp['pin']?.toString());
      reg(emp['id']?.toString());
      reg(emp['applicationUserId']?.toString());
    }
    return map;
  }

  Map<String, dynamic>? _employeeInfoFor(_DailySummary s) {
    final lookup = _employeeInfoLookup();
    return lookup[s.employeeId] ??
        lookup[s.employeeCode] ??
        (s.pin != null ? lookup[s.pin!] : null);
  }

  String _employeeDisplayName(Map<String, dynamic>? info, _DailySummary s) {
    if (info == null) return s.employeeName;
    // Họ trước tên sau (lastName = họ, firstName = tên); ưu tiên fullName trên hồ sơ.
    final fullName = info['fullName']?.toString().trim() ?? '';
    if (fullName.isNotEmpty) return fullName;
    final fn = info['firstName']?.toString() ?? '';
    final ln = info['lastName']?.toString() ?? '';
    final full = '$ln $fn'.trim();
    return full.isNotEmpty ? full : s.employeeName;
  }

  List<String> _orderedUniqueEmployeeIds(List<_DailySummary> summaries) {
    final seen = <String>{};
    final order = <String>[];
    for (final s in summaries) {
      if (seen.add(s.employeeId)) order.add(s.employeeId);
    }
    return order;
  }

  void _excelMergedText(
    excel_lib.Sheet sheet, {
    required int row,
    required int colStart,
    required int colEnd,
    required String text,
    excel_lib.CellStyle? style,
  }) {
    final cell = sheet.cell(
      excel_lib.CellIndex.indexByColumnRow(
          columnIndex: colStart, rowIndex: row),
    );
    cell.value = excel_lib.TextCellValue(text);
    if (style != null) cell.cellStyle = style;
    if (colEnd > colStart) {
      sheet.merge(
        excel_lib.CellIndex.indexByColumnRow(
            columnIndex: colStart, rowIndex: row),
        excel_lib.CellIndex.indexByColumnRow(columnIndex: colEnd, rowIndex: row),
      );
    }
  }

  void _excelSetCell(
    excel_lib.Sheet sheet,
    int row,
    int col,
    excel_lib.CellValue value, {
    excel_lib.CellStyle? style,
  }) {
    final cell = sheet.cell(
      excel_lib.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
    );
    cell.value = value;
    if (style != null) cell.cellStyle = style;
  }

  /// Cột Excel cụ thể theo lựa chọn: (khóa, chỉ số) — nhóm «punch» / «shift» trải thành Lần 1…N / Giờ ca 1…M.
  List<(String, int)> _excelColumnsFor(ReportColumnLayout layout, int maxPunches, int maxShifts) {
    final cols = <(String, int)>[];
    for (final k in layout.visibleOrder) {
      switch (k) {
        case 'punch':
          for (var i = 1; i <= maxPunches; i++) {
            cols.add(('punch', i));
          }
        case 'shift':
          for (var i = 1; i <= maxShifts; i++) {
            cols.add(('shift', i));
          }
        case 'branch':
          if (_showPunchBranchColumn) cols.add(('branch', 0));
        case 'travel':
          if (_showTravelColumns) cols.add(('travel', 0));
        default:
          cols.add((k, 0));
      }
    }
    return cols;
  }

  String _excelColumnHeader((String, int) c) => switch (c.$1) {
        'stt' => 'STT',
        'name' => 'Tên nhân viên',
        'code' => 'Mã nhân viên',
        'dept' => 'Phòng ban',
        'weekday' => 'Thứ',
        'date' => 'Ngày',
        'branch' => _punchBranchHeader,
        'punch' => 'Lần ${c.$2}',
        'shift' => 'Giờ ca ${c.$2}',
        'total' => 'Tổng giờ',
        'travel' => 'Đi đường',
        'work' => 'Số công',
        _ => 'Giờ thập phân',
      };

  double _excelColumnWidth(String key) => switch (key) {
        'stt' => 12,
        'name' => 22,
        'code' => 12,
        'dept' => 18,
        'weekday' => 10,
        'date' => 12,
        'branch' => 22,
        'punch' => 9,
        _ => 11,
      };

  List<String> _excelDetailHeaders(int maxPunches, int maxShifts) {
    final headers = <String>[
      'STT',
      'Thứ',
      'Ngày',
      if (_showPunchBranchColumn) _punchBranchHeader,
    ];
    for (var i = 1; i <= maxPunches; i++) {
      headers.add('Lần $i');
    }
    for (var i = 1; i <= maxShifts; i++) {
      headers.add('Giờ ca $i');
    }
    headers.add('Tổng giờ');
    if (_showTravelColumns) headers.add('Đi đường');
    headers.addAll(['Số công', 'Giờ thập phân']);
    return headers;
  }

  String _excelColLetter(int colIndex) {
    var col = colIndex + 1;
    final buf = StringBuffer();
    while (col > 0) {
      final rem = (col - 1) % 26;
      buf.write(String.fromCharCode(65 + rem));
      col = (col - 1) ~/ 26;
    }
    return buf.toString().split('').reversed.join();
  }

  String _excelRef(int col, int row) =>
      '${_excelColLetter(col)}${row + 1}';

  excel_lib.CellStyle _excelCenterStyle({
    bool bold = false,
    int fontSize = 11,
    String? backgroundHex,
    bool italic = false,
    excel_lib.NumFormat? numberFormat,
  }) {
    return excel_lib.CellStyle(
      bold: bold,
      italic: italic,
      fontSize: fontSize,
      horizontalAlign: excel_lib.HorizontalAlign.Center,
      verticalAlign: excel_lib.VerticalAlign.Center,
      backgroundColorHex: backgroundHex != null
          ? excel_lib.ExcelColor.fromHexString(backgroundHex)
          : excel_lib.ExcelColor.none,
      numberFormat: numberFormat ?? excel_lib.NumFormat.standard_0,
    );
  }

  excel_lib.CellStyle _excelLeftStyle({
    int fontSize = 11,
    bool italic = false,
  }) {
    return excel_lib.CellStyle(
      fontSize: fontSize,
      italic: italic,
      horizontalAlign: excel_lib.HorizontalAlign.Left,
      verticalAlign: excel_lib.VerticalAlign.Center,
    );
  }

  Map<String, Map<String, int>> _employeeDaySttMap(
      List<_DailySummary> allSummaries) {
    final map = <String, Map<String, int>>{};
    final counters = <String, int>{};
    for (final s in allSummaries) {
      final n = (counters[s.employeeId] ?? 0) + 1;
      counters[s.employeeId] = n;
      map.putIfAbsent(s.employeeId, () => {})[_dailySummaryRowKey(s)] = n;
    }
    return map;
  }

  List<String> _attendanceExportInfoLines(
    Map<String, dynamic>? empInfo,
    List<_DailySummary> empRows,
  ) {
    final displayName = _employeeDisplayName(empInfo, empRows.first);
    final empCode = empRows.first.employeeCode;
    final department = empInfo?['department']?.toString() ??
        empInfo?['departmentName']?.toString() ??
        '';
    final phone =
        empInfo?['phoneNumber']?.toString() ?? empInfo?['phone']?.toString() ?? '';
    final branch =
        empInfo?['branchName']?.toString() ?? empRows.first.branchName;
    final position = empInfo?['position']?.toString() ?? '';
    final pin = empInfo?['pin']?.toString() ?? empRows.first.pin ?? '';

    final lines = <String>[
      'Họ và tên: ${displayName.isNotEmpty ? displayName : '—'}',
      'Mã nhân viên: ${empCode.isNotEmpty ? empCode : '—'}',
    ];
    if (pin.isNotEmpty && pin != empCode) {
      lines.add('Mã chấm công (PIN): $pin');
    }
    lines.addAll([
      'Phòng ban: ${department.isNotEmpty ? department : '—'}',
      'Số điện thoại: ${phone.isNotEmpty ? phone : '—'}',
    ]);
    if (branch.isNotEmpty) lines.add('Chi nhánh: $branch');
    if (position.isNotEmpty) lines.add('Chức vụ: $position');
    return lines;
  }

  int _excelWriteEmployeeAttendanceBlock({
    required excel_lib.Sheet sheet,
    required int startRow,
    required List<_DailySummary> empRows,
    required _EmployeePeriodTotals totals,
    required Map<String, dynamic>? empInfo,
    required List<(String, int)> columns,
    required DateTimeRange range,
    required bool isLastEmployee,
  }) {
    final titleStyle = ExcelReportBuilder.titleStyle();
    final infoStyle = _excelLeftStyle();
    final headerStyle = ExcelReportBuilder.headerStyle();
    final dataStyle = _excelCenterStyle();
    final numStyle =
        _excelCenterStyle(numberFormat: excel_lib.NumFormat.standard_2);
    final totalStyle = _excelCenterStyle(
      bold: true,
      backgroundHex: '#EFF6FF',
    );
    final sigTitleStyle = _excelCenterStyle(bold: true);
    final sigHintStyle = _excelCenterStyle(fontSize: 10, italic: true);

    final colCount = columns.length;
    final lastCol = colCount - 1;
    int colOf(String key, [int idx = 0]) =>
        columns.indexWhere((c) => c.$1 == key && (idx == 0 || c.$2 == idx));
    final shiftCols = [
      for (var c = 0; c < colCount; c++)
        if (columns[c].$1 == 'shift') c
    ];
    final totalHoursCol = colOf('total');
    final firstPunchCol = colOf('punch');

    var row = startRow;

    _excelMergedText(
      sheet,
      row: row,
      colStart: 0,
      colEnd: lastCol,
      text: tr('BẢNG CHẤM CÔNG CHI TIẾT'),
      style: titleStyle,
    );
    row++;

    _excelMergedText(
      sheet,
      row: row,
      colStart: 0,
      colEnd: lastCol,
      text:
          tr('Từ ngày ${DateFormat('dd/MM/yyyy').format(range.start)} đến ngày ${DateFormat('dd/MM/yyyy').format(range.end)}'),
      style: _excelCenterStyle(fontSize: 12),
    );
    row += 2;

    for (final line in _attendanceExportInfoLines(empInfo, empRows)) {
      _excelMergedText(
        sheet,
        row: row,
        colStart: 0,
        colEnd: lastCol,
        text: tr(line),
        style: infoStyle,
      );
      row++;
    }
    row++;

    final headerRow = row;
    ExcelReportBuilder.applyHeaderRow(
        sheet, headerRow, [for (final c in columns) _excelColumnHeader(c)],
        style: headerStyle);
    row++;

    final displayName = _employeeDisplayName(empInfo, empRows.first);
    final department = empInfo?['department']?.toString() ??
        empInfo?['departmentName']?.toString() ??
        '';
    final firstDataRow = row;
    for (var i = 0; i < empRows.length; i++) {
      final s = empRows[i];
      for (var c = 0; c < colCount; c++) {
        final (key, idx) = columns[c];
        switch (key) {
          case 'stt':
            _excelSetCell(sheet, row, c, excel_lib.IntCellValue(i + 1), style: dataStyle);
          case 'name':
            _excelSetCell(sheet, row, c, excel_lib.TextCellValue(displayName), style: _excelLeftStyle());
          case 'code':
            _excelSetCell(sheet, row, c, excel_lib.TextCellValue(s.employeeCode), style: dataStyle);
          case 'dept':
            _excelSetCell(sheet, row, c, excel_lib.TextCellValue(department), style: _excelLeftStyle());
          case 'weekday':
            _excelSetCell(sheet, row, c, excel_lib.TextCellValue(_getDayOfWeekVN(s.date.weekday)), style: dataStyle);
          case 'date':
            _excelSetCell(sheet, row, c,
                excel_lib.TextCellValue(DateFormat('dd/MM/yyyy').format(s.date)), style: dataStyle);
          case 'branch':
            _excelSetCell(sheet, row, c, excel_lib.TextCellValue(s.punchLocation), style: _excelLeftStyle());
          case 'punch':
            // Không chấm → để ô trống thật (không ghi chuỗi rỗng): COUNTIF(…,"<>") ở dòng
            // TỔNG CỘNG đếm cả ô chứa "" nên trước đây số ngày có chấm = mọi dòng (kể cả Vắng).
            final punch = s.getPunch(idx);
            if (punch != null) {
              _excelSetCell(sheet, row, c,
                  excel_lib.TextCellValue(DateFormat('HH:mm').format(punch)),
                  style: dataStyle);
            }
          case 'shift':
            _excelSetCell(sheet, row, c,
                excel_lib.DoubleCellValue(double.parse(s.getShiftHours(idx).toStringAsFixed(2))),
                style: numStyle);
          case 'total':
            // Có cột giờ ca → công thức cộng các ca (sửa giờ ca trong file thì tổng tự đổi); ẩn giờ ca → ghi số.
            _excelSetCell(
              sheet,
              row,
              c,
              shiftCols.isNotEmpty
                  ? excel_lib.FormulaCellValue(
                      'SUM(${_excelRef(shiftCols.first, row)}:${_excelRef(shiftCols.last, row)})')
                  : excel_lib.DoubleCellValue(double.parse(s.totalHours.toStringAsFixed(2))),
              style: numStyle,
            );
          case 'travel':
            final travelH = _travelHoursForSummary(s);
            if (travelH > 0) {
              _excelSetCell(sheet, row, c,
                  excel_lib.DoubleCellValue(double.parse(travelH.toStringAsFixed(2))),
                  style: numStyle);
            }
          case 'work':
            // Ngày không chấm: ghi Vắng / Nghỉ phép / Nghỉ tuần… như trên màn hình (SUM bỏ qua chữ).
            _excelSetCell(
                sheet,
                row,
                c,
                s.fillLabel != null
                    ? excel_lib.TextCellValue(tr(s.fillLabel!))
                    : s.hourlyPay
                        ? excel_lib.TextCellValue(tr('Theo giờ'))
                        : excel_lib.DoubleCellValue(double.parse(s.workCount.toStringAsFixed(2))),
                style: numStyle);
          case 'decimal':
            _excelSetCell(
              sheet,
              row,
              c,
              totalHoursCol >= 0
                  ? excel_lib.FormulaCellValue(_excelRef(totalHoursCol, row))
                  : excel_lib.DoubleCellValue(double.parse(s.totalHours.toStringAsFixed(2))),
              style: numStyle,
            );
        }
      }
      row++;
    }

    final lastDataRow = row - 1;
    final totalRow = row;

    for (var c = 0; c < colCount; c++) {
      final key = columns[c].$1;
      final numeric = const {'shift', 'total', 'travel', 'work', 'decimal'}.contains(key);
      if (numeric && empRows.isNotEmpty) {
        _excelSetCell(
          sheet,
          totalRow,
          c,
          excel_lib.FormulaCellValue(
              'SUM(${_excelRef(c, firstDataRow)}:${_excelRef(c, lastDataRow)})'),
          style: totalStyle,
        );
      } else if (key == 'date') {
        // Số ngày có chấm (đếm ô «Lần 1» khác trống) — ẩn cột giờ chấm thì ghi số ngày có mặt.
        _excelSetCell(
          sheet,
          totalRow,
          c,
          firstPunchCol >= 0 && empRows.isNotEmpty
              ? excel_lib.FormulaCellValue(
                  'COUNTIF(${_excelRef(firstPunchCol, firstDataRow)}:${_excelRef(firstPunchCol, lastDataRow)},"<>")&" ngày"')
              : excel_lib.TextCellValue('${totals.presentDays} ngày'),
          style: totalStyle,
        );
      } else {
        _excelSetCell(sheet, totalRow, c,
            excel_lib.TextCellValue(key == 'stt' ? 'TỔNG CỘNG' : ''), style: totalStyle);
      }
    }

    row = totalRow + 2;

    final part = (colCount / 3).floor().clamp(1, colCount);
    final sig1End = part - 1;
    final sig2Start = part;
    final sig2End = (part * 2 - 1).clamp(sig2Start, lastCol);
    final sig3Start = part * 2;
    _excelMergedText(sheet,
        row: row,
        colStart: 0,
        colEnd: sig1End,
        text: tr('Người lập'),
        style: sigTitleStyle);
    _excelMergedText(sheet,
        row: row,
        colStart: sig2Start,
        colEnd: sig2End,
        text: tr('Nhân viên'),
        style: sigTitleStyle);
    _excelMergedText(sheet,
        row: row,
        colStart: sig3Start,
        colEnd: lastCol,
        text: tr('Giám đốc'),
        style: sigTitleStyle);
    row += 4;
    _excelMergedText(sheet,
        row: row,
        colStart: 0,
        colEnd: sig1End,
        text: tr('(Ký, ghi rõ họ tên)'),
        style: sigHintStyle);
    _excelMergedText(sheet,
        row: row,
        colStart: sig2Start,
        colEnd: sig2End,
        text: tr('(Ký, ghi rõ họ tên)'),
        style: sigHintStyle);
    _excelMergedText(sheet,
        row: row,
        colStart: sig3Start,
        colEnd: lastCol,
        text: tr('(Ký, ghi rõ họ tên)'),
        style: sigHintStyle);
    row += 2;

    if (!isLastEmployee) row += 3;

    return row;
  }

  String? _excelFilterDescription() {
    final parts = <String>[
      if ((widget.orgFilterLabel ?? '').isNotEmpty) widget.orgFilterLabel!,
    ];
    if (_selectedEmployeeIds.isNotEmpty) {
      parts.add('${_selectedEmployeeIds.length} nhân viên được chọn');
    }
    if (_shiftFilter == 'missing') {
      parts.add('Thiếu chấm công');
    } else if (_shiftFilter == 'complete') {
      parts.add('Chấm công đủ cặp');
    }
    if (_dayScope == AttendanceDayScope.punchedOnly) parts.add(_dayScope.label);
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// Export to Excel — mỗi nhân viên một khối: tiêu đề, thông tin, bảng chi tiết, ký.
  Future<void> exportToExcel() async {
    if (!ensureCanExport(context, 'AttendanceSummary')) return;
    final summaries = _dailySummaryData;
    if (_isExporting) return;
    if (summaries.isEmpty) {
      // Trước đây bấm «Xuất Excel» khi chưa có dòng (đang tổng hợp / lọc rỗng) không báo gì.
      NotificationOverlayManager().showWarning(
          title: 'Không có dữ liệu', message: tr('Không có dữ liệu để xuất'));
      return;
    }

    // Chọn cột + thứ tự trước khi xuất (nhớ theo máy nếu tích «Nhớ lựa chọn»).
    // Chặn bấm «Xuất Excel» lần 2 khi hộp chọn cột đang mở (trước đây mở 2 hộp / 2 file).
    _isExporting = true;
    ReportColumnPickResult? pick;
    try {
      final saved =
          await ReportColumnPrefs.load(_excelColPrefKey, _excelColumnDefs);
      if (!mounted) return;
      pick = await showReportColumnPicker(
        context,
        title: 'Xuất Excel — chọn cột',
        defs: _excelColumnDefs,
        initial: saved,
        confirmLabel: 'Xuất Excel',
        showRemember: true,
      );
    } finally {
      _isExporting = false;
    }
    if (pick == null || !mounted) return;
    if (pick.remember) await ReportColumnPrefs.save(_excelColPrefKey, pick.layout);
    setState(() => _isExporting = true);

    try {
      final cols = _tableColumnLimits(summaries);
      final maxPunches = cols.maxPunches;
      final maxShifts = cols.maxShifts;
      final columns = _excelColumnsFor(pick.layout, maxPunches, maxShifts);
      final colCount = columns.length;
      final range = _selectedDateRange;

      final excelFile =
          ExcelReportBuilder.createWorkbook(sheetName: 'Chấm công');
      final sheet = excelFile['Chấm công'];

      for (var c = 0; c < colCount; c++) {
        sheet.setColumnWidth(c, _excelColumnWidth(columns[c].$1));
      }

      final empTotals = _employeeTotalsFrom(summaries);
      final byEmployee = <String, List<_DailySummary>>{};
      for (final s in summaries) {
        byEmployee.putIfAbsent(s.employeeId, () => []).add(s);
      }
      // File xuất: mỗi nhân viên xếp ngày tăng dần (1 → 31), không theo chiều sắp của bảng trên màn hình.
      for (final l in byEmployee.values) {
        l.sort((a, b) => a.date.compareTo(b.date));
      }
      final orderedIds = _orderedUniqueEmployeeIds(summaries);

      var row = 0;
      final filterDesc = _excelFilterDescription();
      if (filterDesc != null) {
        _excelMergedText(
          sheet,
          row: row,
          colStart: 0,
          colEnd: colCount - 1,
          text: tr('Bộ lọc: $filterDesc'),
          style: _excelCenterStyle(fontSize: 10, italic: true),
        );
        row += 2;
      }

      for (var i = 0; i < orderedIds.length; i++) {
        final empId = orderedIds[i];
        final empRows = byEmployee[empId] ?? [];
        if (empRows.isEmpty) continue;
        final totals = empTotals[empId];
        if (totals == null) continue;
        row = _excelWriteEmployeeAttendanceBlock(
          sheet: sheet,
          startRow: row,
          empRows: empRows,
          totals: totals,
          empInfo: _employeeInfoFor(empRows.first),
          columns: columns,
          range: range,
          isLastEmployee: i == orderedIds.length - 1,
        );
      }

      final bytes = ExcelReportBuilder.encodeReport(excelFile);
      if (bytes != null) {
        final fileName =
            'Bang_cham_cong_chi_tiet_${DateFormat('ddMMyyyy').format(range.start)}_${DateFormat('ddMMyyyy').format(range.end)}.xlsx';
        await file_saver.saveAndOpenFileBytes(bytes, fileName,
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        if (mounted) {
          NotificationOverlayManager().showSuccess(
              title: 'Xuất Excel',
              message: tr('Đã lưu ${orderedIds.length} nhân viên vào Tải về/SBOX HRM: $fileName'));
        }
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

  List<String> _pngDetailRowCells(_DailySummary s, int stt, int maxPunches,
      int maxShifts) {
    final cells = <String>[
      '$stt',
      _getDayOfWeekVN(s.date.weekday),
      DateFormat('dd/MM/yyyy').format(s.date),
      if (_showPunchBranchColumn) s.punchLocation,
    ];
    for (var p = 1; p <= maxPunches; p++) {
      final punch = s.getPunch(p);
      cells.add(punch != null ? DateFormat('HH:mm').format(punch) : '');
    }
    for (var sh = 1; sh <= maxShifts; sh++) {
      final h = s.getShiftHours(sh);
      cells.add(h > 0 ? h.toStringAsFixed(2) : '');
    }
    cells.add(s.totalHours > 0 ? s.totalHours.toStringAsFixed(2) : '');
    if (_showTravelColumns) {
      cells.add(_travelHoursForSummary(s) > 0
          ? _travelHoursForSummary(s).toStringAsFixed(2)
          : '');
    }
    cells.add(s.fillLabel ??
        (s.hourlyPay ? 'Theo giờ' : (s.workCount > 0 ? s.workCount.toStringAsFixed(2) : '')));
    cells.add(
        s.totalHours > 0 ? s.totalHours.toStringAsFixed(2) : '');
    return cells;
  }

  List<String> _pngTotalRowCells(
      _EmployeePeriodTotals totals, int maxPunches, int maxShifts) {
    final cells = <String>[
      '',
      'TỔNG CỘNG',
      '${totals.presentDays} ngày',
      if (_showPunchBranchColumn) '',
    ];
    for (var p = 0; p < maxPunches; p++) {
      cells.add('');
    }
    for (var sh = 1; sh <= maxShifts; sh++) {
      final h = totals.shiftAt(sh);
      cells.add(h > 0 ? h.toStringAsFixed(2) : '');
    }
    cells.addAll([
      totals.totalHours > 0 ? totals.totalHours.toStringAsFixed(2) : '',
      if (_showTravelColumns)
        _travelHoursTotalForEmployee(
                    employeeId: totals.employeeId,
                    employeeCode: totals.employeeCode,
                  ) >
                0
            ? _travelHoursTotalForEmployee(
                    employeeId: totals.employeeId,
                    employeeCode: totals.employeeCode)
                .toStringAsFixed(2)
            : '',
      totals.totalWork > 0 ? totals.totalWork.toStringAsFixed(2) : '',
      totals.totalHours > 0 ? totals.totalHours.toStringAsFixed(2) : '',
    ]);
    return cells;
  }

  double _pngEstimateColWidths(
    List<String> headers,
    List<List<String>> allRows,
    double minW,
    double maxW,
  ) {
    final widths = <double>[];
    for (var c = 0; c < headers.length; c++) {
      var w = headers[c].length * 8.0 + 20;
      for (final row in allRows) {
        if (c < row.length) {
          final cw = row[c].length * 7.0 + 20;
          if (cw > w) w = cw;
        }
      }
      widths.add(w.clamp(minW, maxW));
    }
    return widths.fold(0.0, (sum, w) => sum + w);
  }

  double _pngEmployeeBlockHeight({
    required int infoLineCount,
    required int dataRowCount,
    required bool addSpacer,
  }) {
    const titleH = 34.0;
    const periodH = 26.0;
    const infoH = 22.0;
    const gap = 10.0;
    const headerH = 34.0;
    const rowH = 28.0;
    const totalH = 30.0;
    const sigBlockH = 88.0;
    final spacerH = addSpacer ? 24.0 : 0.0;
    return titleH +
        periodH +
        gap +
        infoLineCount * infoH +
        gap +
        headerH +
        dataRowCount * rowH +
        totalH +
        gap +
        sigBlockH +
        spacerH;
  }

  void _pngDrawCenteredText(
    dynamic ctx,
    String text,
    double cx,
    double cy, {
    required String color,
    required String font,
  }) {
    ctx.fillStyle = color;
    ctx.font = font;
    ctx.textAlign = 'center';
    ctx.fillText(text, cx, cy);
    ctx.textAlign = 'left';
  }

  void _pngDrawAttendanceExport(
    dynamic ctx, {
    required double width,
    required double height,
    required List<_DailySummary> summaries,
    required Map<String, _EmployeePeriodTotals> empTotals,
    required List<String> orderedIds,
    required Map<String, List<_DailySummary>> byEmployee,
    required int maxPunches,
    required int maxShifts,
    required DateTimeRange range,
    String? filterDesc,
  }) {
    const rowH = 28.0;
    const headerH = 34.0;
    const infoH = 22.0;
    const titleH = 34.0;
    const periodH = 26.0;
    const gap = 10.0;
    const sigBlockH = 88.0;
    const pad = 12.0;

    final headers = _excelDetailHeaders(maxPunches, maxShifts);
    final allSampleRows = <List<String>>[];
    for (final id in orderedIds) {
      final empRows = byEmployee[id] ?? [];
      for (var i = 0; i < empRows.length; i++) {
        allSampleRows
            .add(_pngDetailRowCells(empRows[i], i + 1, maxPunches, maxShifts));
      }
      final totals = empTotals[id];
      if (totals != null) {
        allSampleRows.add(_pngTotalRowCells(totals, maxPunches, maxShifts));
      }
    }
    final tableWidth =
        _pngEstimateColWidths(headers, allSampleRows, 48, 180).clamp(600, 1600);
    final colWidths = <double>[];
    for (var c = 0; c < headers.length; c++) {
      var w = headers[c].length * 8.0 + 20;
      for (final row in allSampleRows) {
        if (c < row.length) {
          final cw = row[c].length * 7.0 + 20;
          if (cw > w) w = cw;
        }
      }
      colWidths.add(w.clamp(
          48, (_showPunchBranchColumn && c == 3) ? 180.0 : 120.0));
    }
    final scale = tableWidth / colWidths.fold(0.0, (s, w) => s + w);
    for (var i = 0; i < colWidths.length; i++) {
      colWidths[i] *= scale;
    }

    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, width, height);

    var y = pad;
    if (filterDesc != null) {
      _pngDrawCenteredText(ctx, 'Bộ lọc: $filterDesc', width / 2, y + 12,
          color: '#71717A', font: 'italic 11px Arial, sans-serif');
      y += 24;
    }

    final tableLeft = (width - tableWidth) / 2;

    for (var ei = 0; ei < orderedIds.length; ei++) {
      final empId = orderedIds[ei];
      final empRows = byEmployee[empId] ?? [];
      final totals = empTotals[empId];
      if (empRows.isEmpty || totals == null) continue;
      final empInfo = _employeeInfoFor(empRows.first);
      final infoLines = _attendanceExportInfoLines(empInfo, empRows);

      _pngDrawCenteredText(
          ctx, 'BẢNG CHẤM CÔNG CHI TIẾT', width / 2, y + 20,
          color: '#0F172A', font: 'bold 16px Arial, sans-serif');
      y += titleH;

      _pngDrawCenteredText(
        ctx,
        'Từ ngày ${DateFormat('dd/MM/yyyy').format(range.start)} đến ngày ${DateFormat('dd/MM/yyyy').format(range.end)}',
        width / 2,
        y + 16,
        color: '#334155',
        font: '12px Arial, sans-serif',
      );
      y += periodH + gap;

      for (final line in infoLines) {
        ctx.fillStyle = '#334155';
        ctx.font = '11px Arial, sans-serif';
        ctx.textAlign = 'left';
        ctx.fillText(line, tableLeft + 8, y + 14);
        ctx.textAlign = 'left';
        y += infoH;
      }
      y += gap;

      final tableTop = y;
      ctx.fillStyle = '#6366F1';
      ctx.fillRect(tableLeft, tableTop, tableWidth, headerH);
      var x = tableLeft;
      for (var c = 0; c < headers.length; c++) {
        _pngDrawCenteredText(
          ctx,
          headers[c],
          x + colWidths[c] / 2,
          tableTop + headerH / 2 + 5,
          color: '#FFFFFF',
          font: 'bold 11px Arial, sans-serif',
        );
        x += colWidths[c];
      }
      y += headerH;

      for (var ri = 0; ri < empRows.length; ri++) {
        final cells =
            _pngDetailRowCells(empRows[ri], ri + 1, maxPunches, maxShifts);
        if (ri.isOdd) {
          ctx.fillStyle = '#F8FAFC';
          ctx.fillRect(tableLeft, y, tableWidth, rowH);
        }
        x = tableLeft;
        for (var c = 0; c < cells.length; c++) {
          final punchStart = _excelPunchStartCol;
          final punchCol = c >= punchStart && c < punchStart + maxPunches;
          String color = '#334155';
          if (punchCol && cells[c].isNotEmpty) {
            color = (c - (punchStart - 1)).isOdd ? '#059669' : '#DC2626';
          } else if (c >= punchStart + maxPunches &&
              c < punchStart + maxPunches + maxShifts) {
            color = cells[c].isNotEmpty ? '#0D9488' : '#334155';
          } else if (c == cells.length - 3 && cells[c].isNotEmpty) {
            color = '#16A34A';
          } else if (c >= cells.length - 2 && cells[c].isNotEmpty) {
            color = '#1D4ED8';
          }
          _pngDrawCenteredText(
            ctx,
            cells[c],
            x + colWidths[c] / 2,
            y + rowH / 2 + 5,
            color: color,
            font: '11px Arial, sans-serif',
          );
          x += colWidths[c];
        }
        ctx.strokeStyle = '#E2E8F0';
        ctx.beginPath();
        ctx.moveTo(tableLeft, y + rowH);
        ctx.lineTo(tableLeft + tableWidth, y + rowH);
        ctx.stroke();
        y += rowH;
      }

      final totalCells = _pngTotalRowCells(totals, maxPunches, maxShifts);
      ctx.fillStyle = '#EFF6FF';
      ctx.fillRect(tableLeft, y, tableWidth, rowH + 2);
      x = tableLeft;
      for (var c = 0; c < totalCells.length; c++) {
        _pngDrawCenteredText(
          ctx,
          totalCells[c],
          x + colWidths[c] / 2,
          y + rowH / 2 + 5,
          color: '#1D4ED8',
          font: 'bold 11px Arial, sans-serif',
        );
        x += colWidths[c];
      }
      ctx.strokeStyle = '#93C5FD';
      ctx.beginPath();
      ctx.moveTo(tableLeft, y + rowH);
      ctx.lineTo(tableLeft + tableWidth, y + rowH);
      ctx.stroke();
      y += rowH + gap;

      final sigW = tableWidth / 3;
      final sigLabels = ['Người lập', 'Nhân viên', 'Giám đốc'];
      for (var si = 0; si < 3; si++) {
        final cx = tableLeft + sigW * si + sigW / 2;
        _pngDrawCenteredText(ctx, sigLabels[si], cx, y + 14,
            color: '#0F172A', font: 'bold 11px Arial, sans-serif');
      }
      y += 52;
      for (var si = 0; si < 3; si++) {
        final cx = tableLeft + sigW * si + sigW / 2;
        _pngDrawCenteredText(ctx, '(Ký, ghi rõ họ tên)', cx, y + 12,
            color: '#71717A', font: 'italic 10px Arial, sans-serif');
      }
      y += sigBlockH - 52;

      ctx.strokeStyle = '#CBD5E1';
      ctx.lineWidth = 1;
      ctx.strokeRect(tableLeft, tableTop, tableWidth, y - tableTop);

      if (ei < orderedIds.length - 1) y += 24;
    }
  }

  /// Export to PNG — cùng bố cục Excel: từng nhân viên, thông tin, bảng, ký.
  Future<void> exportToPng() async {
    if (!ensureCanExport(context, 'AttendanceSummary')) return;
    final summaries = _dailySummaryData;
    if (summaries.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Không có dữ liệu', message: tr('Không có dữ liệu để xuất'));
      return;
    }

    setState(() => _isExporting = true);

    try {
      final cols = _tableColumnLimits(summaries);
      final maxPunches = cols.maxPunches;
      final maxShifts = cols.maxShifts;
      final range = _selectedDateRange;
      final empTotals = _employeeTotalsFrom(summaries);
      final byEmployee = <String, List<_DailySummary>>{};
      for (final s in summaries) {
        byEmployee.putIfAbsent(s.employeeId, () => []).add(s);
      }
      // File xuất: mỗi nhân viên xếp ngày tăng dần (1 → 31), không theo chiều sắp của bảng trên màn hình.
      for (final l in byEmployee.values) {
        l.sort((a, b) => a.date.compareTo(b.date));
      }
      final orderedIds = _orderedUniqueEmployeeIds(summaries);
      final filterDesc = _excelFilterDescription();

      var totalHeight = 24.0;
      if (filterDesc != null) totalHeight += 24;
      for (var i = 0; i < orderedIds.length; i++) {
        final empRows = byEmployee[orderedIds[i]] ?? [];
        if (empRows.isEmpty) continue;
        final infoCount = _attendanceExportInfoLines(
                _employeeInfoFor(empRows.first), empRows)
            .length;
        totalHeight += _pngEmployeeBlockHeight(
          infoLineCount: infoCount,
          dataRowCount: empRows.length,
          addSpacer: i < orderedIds.length - 1,
        );
      }
      totalHeight += 24;

      const totalWidth = 1100.0;
      void drawFn(dynamic ctx) => _pngDrawAttendanceExport(
            ctx,
            width: totalWidth,
            height: totalHeight,
            summaries: summaries,
            empTotals: empTotals,
            orderedIds: orderedIds,
            byEmployee: byEmployee,
            maxPunches: maxPunches,
            maxShifts: maxShifts,
            range: range,
            filterDesc: filterDesc,
          );

      final rangeLabel =
          '${DateFormat('ddMMyyyy').format(range.start)}_${DateFormat('ddMMyyyy').format(range.end)}';
      final fileName = 'Bang_cham_cong_chi_tiet_$rangeLabel.png';

      final dataUrl = web_canvas.renderToPngDataUrl(
        width: totalWidth.toInt(),
        height: totalHeight.toInt(),
        draw: drawFn,
      );

      if (dataUrl != null) {
        await file_saver.saveAndOpenDataUrl(dataUrl, fileName);
        if (mounted) {
          NotificationOverlayManager().showSuccess(
              title: 'Xuất PNG',
              message: tr('Đã lưu ${orderedIds.length} nhân viên vào Ảnh/SBOX HRM: $fileName'));
        }
      } else {
        final pngBytes = await web_canvas.renderToPngBytes(
          width: totalWidth.toInt(),
          height: totalHeight.toInt(),
          draw: drawFn,
        );
        if (pngBytes != null && mounted) {
          await file_saver.saveAndOpenFileBytes(
              pngBytes, fileName, 'image/png');
          NotificationOverlayManager().showSuccess(
              title: 'Xuất PNG',
              message: tr('Đã lưu ${orderedIds.length} nhân viên vào Ảnh/SBOX HRM: $fileName'));
        } else if (mounted) {
          NotificationOverlayManager()
              .showError(title: 'Không xuất được ảnh PNG', message: 'Thử lại, hoặc chọn khoảng ngày ngắn hơn.');
        }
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

  /// Employee multi-select filter button
  Widget _buildEmployeeFilter() {
    final employees = _allEmployees;
    final selectedCount = _selectedEmployeeIds.length;

    return InkWell(
      onTap: () => _showEmployeeSelectionDialog(employees),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 36,
        constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: SboxColors.slate50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selectedCount > 0
                ? Theme.of(context).primaryColor
                : SboxColors.slate200,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.people,
                size: 14,
                color: selectedCount > 0
                    ? Theme.of(context).primaryColor
                    : SboxColors.slate500),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                tr(selectedCount == 0
                    ? 'Tất cả nhân viên (${employees.length})'
                    : '$selectedCount nhân viên đã chọn'),
                style: TextStyle(
                  fontSize: 12,
                  color: selectedCount > 0
                      ? Theme.of(context).primaryColor
                      : SboxColors.slate600,
                  fontWeight:
                      selectedCount > 0 ? FontWeight.w600 : FontWeight.normal,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (selectedCount > 0) ...[
              const SizedBox(width: 4),
              InkWell(
                onTap: () => setState(() {
                  _selectedEmployeeIds = {};
                  _currentPage = 0;
                }),
                child: Icon(Icons.close, size: 14, color: SboxColors.slate500),
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, size: 16, color: SboxColors.slate500),
          ],
        ),
      ),
    );
  }

  /// Show employee multi-select dialog
  void _showEmployeeSelectionDialog(List<_EmployeeOption> employees) {
    final tempSelected = Set<String>.from(_selectedEmployeeIds);
    String searchText = '';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final filtered = searchText.isEmpty
                ? employees
                : employees
                    .where((e) =>
                        e.name
                            .toLowerCase()
                            .contains(searchText.toLowerCase()) ||
                        e.code.toLowerCase().contains(searchText.toLowerCase()))
                    .toList();

            return ScrollableAlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.people, color: SboxColors.brand500, size: 22),
                  const SizedBox(width: 8),
                  Text(tr('Chọn nhân viên'),
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      if (tempSelected.length == employees.length) {
                        setDialogState(() => tempSelected.clear());
                      } else {
                        setDialogState(() =>
                            tempSelected.addAll(employees.map((e) => e.id)));
                      }
                    },
                    child: Text(
                      tr(tempSelected.length == employees.length
                          ? 'Bỏ chọn tất cả'
                          : 'Chọn tất cả'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              content: SizedBox(
                width: math
                    .min(380, MediaQuery.of(context).size.width - 32)
                    .toDouble(),
                height: 400,
                child: Column(
                  children: [
                    // Search box
                    TextField(
                      decoration: InputDecoration(
                        hintText: tr('Tìm nhân viên...'),
                        hintStyle: const TextStyle(fontSize: 13),
                        prefixIcon: const Icon(Icons.search, size: 18),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      style: const TextStyle(fontSize: 13),
                      onChanged: (v) => setDialogState(() => searchText = v),
                    ),
                    const SizedBox(height: 8),
                    // Info bar
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: SboxColors.brand50,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        children: [
                          Text(tr('Đã chọn: ${tempSelected.length}/${employees.length}'),
                              style: TextStyle(
                                  fontSize: 12,
                                  color: SboxColors.brand700,
                                  fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    // Employee list
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (ctx, index) {
                          final emp = filtered[index];
                          final isSelected = tempSelected.contains(emp.id);
                          return InkWell(
                            onTap: () {
                              setDialogState(() {
                                if (isSelected) {
                                  tempSelected.remove(emp.id);
                                } else {
                                  tempSelected.add(emp.id);
                                }
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? Theme.of(context)
                                        .primaryColor
                                        .withValues(alpha: 0.08)
                                    : null,
                                border: Border(
                                    bottom: BorderSide(
                                        color: SboxColors.slate200)),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSelected
                                        ? Icons.check_box
                                        : Icons.check_box_outline_blank,
                                    size: 20,
                                    color: isSelected
                                        ? Theme.of(context).primaryColor
                                        : SboxColors.slate500,
                                  ),
                                  const SizedBox(width: 10),
                                  CircleAvatar(
                                    radius: 14,
                                    backgroundColor: SboxColors.brand100,
                                    child: Text(
                                        tr(emp.name.isNotEmpty
                                            ? emp.name[0].toUpperCase()
                                            : '?'),
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: SboxColors.brand700)),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(trName(emp.name),
                                            style: const TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w500)),
                                        Text(tr(emp.code),
                                            style: TextStyle(
                                                fontSize: 11,
                                                color: SboxColors.slate600)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy')),
                ),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _selectedEmployeeIds = tempSelected;
                      _invalidateDisplayDerivedCache();
                      _currentPage = 0;
                    });
                    Navigator.pop(ctx);
                  },
                  child: Text(tr('Áp dụng')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ─── Bảng dọc (mobile — nhân viên / chạm tên NV) ─────────────────────────

  ({
    AttendanceLeaveLookup leaveLookup,
    Map<String, String> empUserIdMap,
    Map<String, String> hrEmpIdMap,
  }) _verticalSummaryLeaveContext() {
    final leaveLookup = AttendanceLeaveLookup.fromLeaves(
      widget.approvedLeaves,
      employeesList: widget.employeesList,
      includePending: true,
    );
    final empUserIdMap = <String, String>{};
    final hrEmpIdMap = <String, String>{};
    if (widget.employeesList != null) {
      for (final e in widget.employeesList!) {
        final code = e['employeeCode']?.toString() ?? '';
        final appId = e['applicationUserId']?.toString() ?? '';
        final hrId = e['id']?.toString() ?? '';
        if (code.isNotEmpty) {
          if (appId.isNotEmpty) empUserIdMap[code] = appId;
          if (hrId.isNotEmpty) hrEmpIdMap[code] = hrId;
        }
      }
    }
    return (
      leaveLookup: leaveLookup,
      empUserIdMap: empUserIdMap,
      hrEmpIdMap: hrEmpIdMap,
    );
  }

  String _verticalSummaryPunchText(_DailySummary s, int maxShifts) {
    final parts = <String>[];
    for (var si = 0; si < maxShifts; si++) {
      final pin = s.getPunch(si * 2 + 1);
      final pout = s.getPunch(si * 2 + 2);
      if (pin == null && pout == null) continue;
      final inStr = pin != null ? DateFormat('HH:mm').format(pin) : '—';
      final outStr = pout != null ? DateFormat('HH:mm').format(pout) : '—';
      parts.add(maxShifts > 1 ? 'C${si + 1} $inStr·$outStr' : '$inStr·$outStr');
    }
    if (_showPunchBranchColumn && s.punchLocation.isNotEmpty) {
      parts.add(s.punchLocation);
    }
    return parts.isEmpty ? '—' : parts.join('\n');
  }

  String _verticalWorkCountLabel(double workCount) {
    if (workCount <= 0) return '—';
    return workCount % 1 == 0
        ? workCount.toInt().toString()
        : workCount.toStringAsFixed(1);
  }

  Widget _verticalSummaryAbsenceCell({
    required DateTime date,
    required String empId,
    required String empName,
    required String empCode,
    AttendanceFillDayKind? fillKind,
    required AttendanceLeaveLookup leaveLookup,
    required Map<String, String> empUserIdMap,
    required Map<String, String> hrEmpIdMap,
  }) {
    // Lương giờ / tính theo lịch: ngày không xếp ca — không phải Vắng.
    if (fillKind == AttendanceFillDayKind.scheduleOff) {
      return mobileAttendanceAbsenceLabel('Không lịch', color: SboxColors.slate500);
    }
    final kind = leaveLookup.classify(
      day: date,
      employeeCode: empCode,
      employeeUserId: empUserIdMap[empCode] ?? empUserIdMap[empId],
      hrEmployeeId: hrEmpIdMap[empCode] ?? hrEmpIdMap[empId],
      displayEmployeeId: empId,
      isHoliday: _getHolidayRate(date, empCode) != null,
      isWeeklyOff: _isWeeklyOffDay(date, empCode),
    );
    final label = switch (kind) {
      AbsenceCellKind.holiday => ('Lễ', HrmPageChrome.chipMid),
      AbsenceCellKind.weeklyOff => ('Nghỉ', HrmPageChrome.chipSoft),
      AbsenceCellKind.approvedLeave => ('Phép', HrmPageChrome.chipLight),
      AbsenceCellKind.pendingLeave => ('Chờ phép', HrmPageChrome.chipDark),
      AbsenceCellKind.unpaidAbsent => attendanceAbsentCellLabel(date),
    };
    return mobileAttendanceAbsenceLabel(
      label.$1,
      color: label.$2,
      onTap: kind == AbsenceCellKind.unpaidAbsent
          ? () {
              AbsenceDayActions.showForAbsentDay(
                context: context,
                api: ApiService(),
                employeeName: empName,
                employeeCode: empCode,
                displayEmployeeId: empId,
                applicationUserId:
                    empUserIdMap[empCode] ?? empUserIdMap[empId],
                hrEmployeeId: hrEmpIdMap[empCode] ?? hrEmpIdMap[empId],
                date: date,
                employees: widget.employeesList,
                onCompleted: _notifyDataChanged,
                onAddWork: widget.allowCorrection
                    ? () {
                        final summary = _placeholderSummaryForAbsent(
                          empId: empId,
                          empName: empName,
                          empCode: empCode,
                          date: date,
                        );
                        _showAddPunchDialog(summary, 1, true, context);
                      }
                    : null,
              );
            }
          : null,
    );
  }

  MobileAttendanceVerticalTable _buildVerticalSummaryTable({
    required String empId,
    required String empName,
    required String empCode,
    required List<_DailySummary> summaries,
    required int maxPunches,
    required int maxShifts,
    String? title,
  }) {
    final lookup = <String, _DailySummary>{};
    for (final s in summaries) {
      if (s.employeeId == empId) {
        lookup[DateFormat('yyyy-MM-dd').format(s.date)] = s;
      }
    }
    // Chỉ ngày có chấm: bỏ ngày không có dòng (bảng dọc mặc định hiện đủ ngày trong kỳ).
    final dates = attendanceDaysInRange(_selectedDateRange)
        .where((d) =>
            lookup.containsKey(DateFormat('yyyy-MM-dd').format(d)) ||
            (_dayScope == AttendanceDayScope.allDays &&
                // Trước ngày vào làm / sau ngày nghỉ việc: không hiện ô «Vắng».
                !_outsideEmployment(d, [empId, empCode])))
        .toList();
    final leaveCtx = _verticalSummaryLeaveContext();
    final today = DateTime.now();

    final rows = dates.map((date) {
      final summary = lookup[DateFormat('yyyy-MM-dd').format(date)];
      final isToday = date.year == today.year &&
          date.month == today.month &&
          date.day == today.day;
      return MobileAttendanceVerticalRow(
        day: attendanceVerticalDateShort(date),
        weekday: trWeekday(date.weekday),
        attendance: summary == null || summary.totalPunches == 0
            ? _verticalSummaryAbsenceCell(
                date: date,
                empId: empId,
                empName: empName,
                empCode: empCode,
                fillKind: summary?.fillKind,
                leaveLookup: leaveCtx.leaveLookup,
                empUserIdMap: leaveCtx.empUserIdMap,
                hrEmpIdMap: leaveCtx.hrEmpIdMap,
              )
            : mobileAttendancePunchText(
                _verticalSummaryPunchText(summary, maxShifts),
              ),
        shiftHours: [
          for (var i = 1; i <= maxShifts; i++)
            summary != null && summary.getShiftHours(i) > 0
                ? _formatHours(summary.getShiftHours(i))
                : '—',
        ],
        totalHours: summary != null && summary.totalHours > 0
            ? _formatHours(summary.totalHours)
            : '—',
        travelHours: summary != null
            ? (_travelHoursForSummary(summary) > 0
                ? _formatHours(_travelHoursForSummary(summary))
                : '—')
            : '—',
        totalWork: summary != null
            ? _verticalWorkCountLabel(summary.workCount)
            : '—',
        isToday: isToday,
        onTap: summary != null
            ? () => _showRowDetailDialog(summary, maxPunches, maxShifts)
            : null,
      );
    }).toList();

    var totalHours = 0.0;
    var totalTravel = 0.0;
    var totalWork = 0.0;
    var presentDays = 0;
    final shiftTotals = List<double>.filled(maxShifts, 0);
    for (final s in summaries) {
      if (s.employeeId != empId) continue;
      totalHours += s.totalHours;
      totalTravel += _travelHoursForSummary(s);
      totalWork += s.workCount;
      if (s.totalPunches > 0) presentDays++;
      for (var i = 1; i <= maxShifts; i++) {
        shiftTotals[i - 1] += s.getShiftHours(i);
      }
    }

    final totalRow = rows.isEmpty
        ? null
        : MobileAttendanceVerticalRow(
            day: 'TỔNG',
            weekday: 'CỘNG',
            attendance: Center(
              child: Text(
                tr(presentDays > 0 ? '$presentDays ngày' : '—'),
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: SboxColors.brand800,
                ),
              ),
            ),
            shiftHours: [
              for (var i = 0; i < maxShifts; i++)
                shiftTotals[i] > 0 ? _formatHours(shiftTotals[i]) : '—',
            ],
            totalHours:
                totalHours > 0 ? _formatHours(totalHours) : '—',
            travelHours:
                totalTravel > 0 ? _formatHours(totalTravel) : '—',
            totalWork:
                totalWork > 0 ? _verticalWorkCountLabel(totalWork) : '—',
          );

    return MobileAttendanceVerticalTable(
      title: title ?? 'Bảng dọc · $empName',
      rows: rows,
      totalRow: totalRow,
      maxShifts: maxShifts,
      showTravel: _showTravelColumns,
    );
  }

  void _showEmployeeVerticalAttendanceSheet({
    required String empId,
    required String empName,
    required String empCode,
    required List<_DailySummary> summaries,
    required int maxPunches,
    required int maxShifts,
    _EmpAgg? agg,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: HrmPageChrome.background,
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(trName(empName), maxLines: 1)),
                Text(tr('Mã $empCode'),
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w400),
                ),
              ],
            ),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (agg != null) _employeeDetailHeader(agg),
                _buildVerticalSummaryTable(
                  empId: empId,
                  empName: empName,
                  empCode: empCode,
                  summaries: summaries,
                  maxPunches: maxPunches,
                  maxShifts: maxShifts,
                  title: empName,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildMobileVerticalAttendanceSlivers(
    List<_DailySummary> summaries,
    int maxPunches,
    int maxShifts,
  ) {
    if (summaries.isEmpty) return const [];
    final empId = summaries.first.employeeId;
    final empName = summaries.first.employeeName;
    final empCode = summaries.first.employeeCode;

    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        sliver: SliverToBoxAdapter(
          child: _buildVerticalSummaryTable(
            empId: empId,
            empName: empName,
            empCode: empCode,
            summaries: summaries,
            maxPunches: maxPunches,
            maxShifts: maxShifts,
          ),
        ),
      ),
    ];
  }

  // ─── Mobile: danh sách NV (tap xem chi tiết) ─────────────────────────────

  Widget _mobileEmployeeMetricChip({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Column(
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(height: 4),
            Text(
              tr(value),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            Text(
              tr(label),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 9,
                color: color.withValues(alpha: 0.85),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── Mobile: tổng hợp theo nhân viên (dòng gọn, tìm / sắp / lọc) ─────────

  /// Gom dòng ngày → mỗi NV một bản tổng (dùng cho danh sách mobile và ô KPI bấm được).
  List<_EmpAgg> _employeeAggregates(List<_DailySummary> summaries) {
    final fp = Object.hash(_displayDataFp, summaries.length, identityHashCode(summaries));
    if (_empAggFp == fp && _empAggCache != null) return _empAggCache!;

    final names = <String, String>{};
    final codes = <String, String>{};
    final branches = <String, String>{};
    for (final s in summaries) {
      names[s.employeeId] = s.employeeName;
      codes[s.employeeId] = s.employeeCode;
      if (s.branchName.isNotEmpty) branches[s.employeeId] = s.branchName;
    }
    final roster = widget.employeesList;
    if (roster != null) {
      for (final emp in roster) {
        final code = emp['employeeCode']?.toString() ?? '';
        final pin = emp['pin']?.toString() ?? '';
        final id = code.isNotEmpty ? code : pin;
        if (id.isEmpty || names.containsKey(id)) continue;
        if (_selectedEmployeeIds.isNotEmpty &&
            !_selectedEmployeeIds.contains(id) &&
            !_selectedEmployeeIds.contains(code) &&
            !_selectedEmployeeIds.contains(pin)) {
          continue;
        }
        names[id] = emp['fullName']?.toString() ??
            emp['name']?.toString() ??
            emp['employeeName']?.toString() ??
            '-';
        codes[id] = code.isNotEmpty ? code : id;
        final b = _codeTobranchName[id] ?? '';
        if (b.isNotEmpty) branches[id] = b;
      }
    }

    final byEmpDay = <String, _DailySummary>{};
    for (final s in summaries) {
      final k = '${s.employeeId}|${_summaryDateKeyFmt.format(s.date)}';
      final prev = byEmpDay[k];
      // Dòng có chấm thắng dòng lấp (Vắng / Nghỉ…).
      if (prev == null || (prev.totalPunches == 0 && s.totalPunches > 0)) byEmpDay[k] = s;
    }

    final dates = attendanceDaysInRange(_selectedDateRange);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final out = <_EmpAgg>[];
    for (final e in names.entries) {
      final id = e.key;
      final code = codes[id] ?? id;
      final hourly = _isHourlyPay(code) || _isHourlyPay(id);
      final agg = _EmpAgg(
        id: id,
        name: e.value,
        code: code,
        branch: branches[id] ?? '',
        hourly: hourly,
      );
      final empIds = <String>[id, code];
      bool outside(DateTime d) => _outsideEmployment(d, empIds);
      for (final d in dates) {
        final day = DateTime(d.year, d.month, d.day);
        final s = byEmpDay['$id|${_summaryDateKeyFmt.format(d)}'];
        final isPast = day.isBefore(today);
        AttendanceDayState state;
        if ((s == null || s.totalPunches == 0) && outside(day)) {
          // Chưa vào làm / đã nghỉ việc: không tính vắng, không tính công chuẩn.
          state = AttendanceDayState.none;
        } else if (s != null && s.totalPunches > 0) {
          agg.hours += s.totalHours;
          agg.work += s.workCount;
          agg.travel += _travelHoursForSummary(s);
          agg.presentDays++;
          final missing = isPast && s.totalPunches.isOdd;
          if (missing) agg.missingDays.add(day);
          state = missing
              ? AttendanceDayState.partial
              : (hourly || s.workCount >= 1)
                  ? AttendanceDayState.full
                  : AttendanceDayState.partial;
        } else if (day.isAfter(today)) {
          state = AttendanceDayState.future;
        } else if (s?.fillKind != null) {
          switch (s!.fillKind!) {
            case AttendanceFillDayKind.absent:
              if (isPast) {
                agg.absentDays.add(day);
                state = AttendanceDayState.absent;
              } else {
                state = AttendanceDayState.future;
              }
            case AttendanceFillDayKind.notYet:
              state = AttendanceDayState.future;
            case AttendanceFillDayKind.approvedLeave:
            case AttendanceFillDayKind.pendingLeave:
              agg.leaveDays++;
              state = AttendanceDayState.off;
            default:
              state = AttendanceDayState.off;
          }
        } else if (hourly || _isWeeklyOffDay(day, code)) {
          // Lương giờ không xếp lịch / ngày nghỉ tuần: không tính vắng.
          state = AttendanceDayState.off;
        } else if (!isPast) {
          state = AttendanceDayState.future;
        } else if (_dayScope == AttendanceDayScope.punchedOnly) {
          // «Chỉ ngày có chấm»: không có dòng lấp nên tự kết luận vắng (như thẻ cũ).
          agg.absentDays.add(day);
          state = AttendanceDayState.absent;
        } else {
          // Đủ ngày nhưng không có dòng lấp → ngày không tính (nghỉ / không lịch).
          state = AttendanceDayState.off;
        }
        if (s != null) agg.byDay[day] = s;
        agg.dayStates.add((day, state));
      }
      if (!hourly) {
        agg.expected = expectedWorkDaysSoFar(
            dates, (d) => _isWeeklyOffDay(d, code) || outside(d));
      }
      out.add(agg);
    }
    _empAggFp = fp;
    _empAggCache = out;
    return out;
  }

  String _fmtWork(double w) => w <= 0
      ? '0'
      : (w % 1 == 0 ? w.toInt().toString() : w.toStringAsFixed(1));

  String _fmtHourNum(double h) => SboxFmt.number(double.parse(h.toStringAsFixed(1)));

  /// Chuỗi tóm tắt 1 dòng cho NV (danh sách mobile + sheet người).
  String _empAggLine(_EmpAgg a) {
    final parts = <String>[
      if (a.hourly) '${a.presentDays} buổi' else '${_fmtHourNum(a.hours)} giờ · ${a.presentDays} ngày',
      if (a.absentDays.isNotEmpty) '${a.absentDays.length} vắng',
      if (a.missingDays.isNotEmpty) '${a.missingDays.length} thiếu chấm',
      if (a.leaveDays > 0) '${a.leaveDays} phép',
    ];
    return parts.join(' · ');
  }

  String _empAggPrimary(_EmpAgg a) => a.hourly
      ? '${_fmtHourNum(a.hours)} giờ'
      : (a.expected > 0 ? '${_fmtWork(a.work)}/${a.expected} công' : '${_fmtWork(a.work)} công');

  void _openEmployeeDetail(_EmpAgg a, List<_DailySummary> summaries, int maxPunches, int maxShifts) {
    _showEmployeeVerticalAttendanceSheet(
      empId: a.id,
      empName: a.name,
      empCode: a.code,
      summaries: summaries.where((s) => s.employeeId == a.id).toList(),
      maxPunches: maxPunches,
      maxShifts: maxShifts,
      agg: a,
    );
  }

  /// Ô KPI / chip bấm → danh sách người.
  void _showAggPeople({
    required String title,
    String? subtitle,
    required List<_EmpAgg> people,
    String Function(_EmpAgg a)? trailing,
    Color Function(_EmpAgg a)? trailingColor,
    String Function(_EmpAgg a)? line,
  }) {
    final summaries = _dailySummaryData;
    final cols = _tableColumnLimits(summaries);
    showAttendancePeopleSheet(
      context,
      title: title,
      subtitle: subtitle,
      rows: [
        for (final a in people)
          AttendancePersonRow(
            name: a.name,
            subtitle: [
              if (a.branch.isNotEmpty && _showPunchBranchColumn) a.branch,
              (line ?? _empAggLine)(a),
              if (a.hourly) 'Lương theo giờ',
            ].join(' · '),
            trailing: (trailing ?? _empAggPrimary)(a),
            trailingColor: trailingColor?.call(a),
            onTap: () => _openEmployeeDetail(a, summaries, cols.maxPunches, cols.maxShifts),
          ),
      ],
    );
  }

  static String _dayList(List<DateTime> days) {
    final shown = days.take(6).map((d) => '${d.day}/${d.month}').join(', ');
    return days.length > 6 ? '$shown…' : shown;
  }

  List<_EmpAgg> _sortedAggs(List<_EmpAgg> list) {
    int issueScore(_EmpAgg a) => a.absentDays.length * 2 + a.missingDays.length;
    final out = List<_EmpAgg>.from(list);
    out.sort((a, b) {
      int c;
      switch (_mobileSort) {
        case 'issue':
          c = issueScore(b).compareTo(issueScore(a));
        case 'absent':
          c = b.absentDays.length.compareTo(a.absentDays.length);
        case 'lowWork':
          final ra = a.hourly ? double.infinity : (a.expected > 0 ? a.work / a.expected : a.work);
          final rb = b.hourly ? double.infinity : (b.expected > 0 ? b.work / b.expected : b.work);
          c = ra.compareTo(rb);
        case 'hours':
          c = b.hours.compareTo(a.hours);
        default:
          c = 0;
      }
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return out;
  }

  static const _mobileSortLabels = {
    'issue': 'Nhiều vấn đề trước',
    'absent': 'Vắng nhiều',
    'lowWork': 'Ít công',
    'hours': 'Nhiều giờ',
    'name': 'Tên A→Z',
  };


  /// Kỳ chỉ 1 ngày (Hôm nay / Hôm qua) → mặc định xem theo ngày.
  bool get _mobileByDayResolved {
    if (_mobileByDay != null) return _mobileByDay!;
    final r = _selectedDateRange;
    return DateTime(r.start.year, r.start.month, r.start.day) ==
        DateTime(r.end.year, r.end.month, r.end.day);
  }

  /// Một ngày của một NV → dòng «Theo ngày».
  AttendanceDayEntry _dayEntryFor(_EmpAgg a, DateTime d, List<_DailySummary> summaries, int maxPunches, int maxShifts) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final s = a.byDay[d];
    final state = a.dayStates
        .firstWhere((x) => x.$1 == d, orElse: () => (d, AttendanceDayState.none))
        .$2;
    if (s != null && s.totalPunches > 0) {
      final rec = _shiftRecordLookup()['${s.employeeId}|${_summaryDateKeyFmt.format(d)}'];
      return AttendanceDayEntry(
        name: a.name,
        hourly: a.hourly,
        punchText: [
          for (var i = 1; i <= 10; i++)
            if (s.getPunch(i) != null) DateFormat('HH:mm').format(s.getPunch(i)!),
        ].join(' – '),
        hours: s.totalHours,
        lateMinutes: rec?.lateMinutes ?? 0,
        earlyMinutes: s.totalPunches.isOdd ? 0 : (rec?.earlyMinutes ?? 0),
        present: true,
        working: d == today && s.totalPunches.isOdd,
        missing: d.isBefore(today) && s.totalPunches.isOdd,
        onTap: () => _showRowDetailDialog(s, maxPunches, maxShifts),
      );
    }
    final fill = s?.fillKind;
    final leave = fill == AttendanceFillDayKind.approvedLeave || fill == AttendanceFillDayKind.pendingLeave;
    final absent = state == AttendanceDayState.absent;
    final offish = a.hourly ||
        _isWeeklyOffDay(d, a.code) ||
        fill == AttendanceFillDayKind.weeklyOff ||
        fill == AttendanceFillDayKind.scheduleOff ||
        fill == AttendanceFillDayKind.holiday;
    final notYet = !absent && !leave && !offish && !d.isBefore(today);
    return AttendanceDayEntry(
      name: a.name,
      hourly: a.hourly,
      absent: absent,
      leave: leave,
      notYet: notYet,
      off: !absent && !leave && !notYet,
      offLabel: fill != null ? fill.label : (a.hourly ? 'Không lịch' : 'Nghỉ'),
      onTap: () => _openEmployeeDetail(a, summaries, maxPunches, maxShifts),
    );
  }

  List<Widget> _buildMobileDaySlivers(List<_DailySummary> summaries, int maxPunches, int maxShifts) {
    final aggs = _employeeAggregates(summaries);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dates = attendanceDaysInRange(_selectedDateRange).where((d) => !d.isAfter(today)).toList();
    if (dates.isEmpty) return const [];
    var day = _mobileDay;
    if (day == null || !dates.contains(day)) day = dates.last;

    // Chấm đỏ trên dải ngày: số người vắng / thiếu chấm / đi trễ trong ngày.
    final lookup = _shiftRecordLookup();
    final issues = <DateTime, Set<String>>{};
    for (final a in aggs) {
      for (final d in a.absentDays) {
        (issues[d] ??= {}).add(a.id);
      }
      for (final d in a.missingDays) {
        (issues[d] ??= {}).add(a.id);
      }
      a.byDay.forEach((d, s) {
        if (s.totalPunches == 0) return;
        final rec = lookup['${s.employeeId}|${_summaryDateKeyFmt.format(d)}'];
        if ((rec?.lateMinutes ?? 0) > 0) (issues[d] ??= {}).add(a.id);
      });
    }
    final entries = [for (final a in aggs) _dayEntryFor(a, day, summaries, maxPunches, maxShifts)];
    // Lần đầu: cuộn dải ngày tới ngày đang chọn (cuối kỳ).
    if (_mobileDay == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_dayStripCtrl.hasClients) _dayStripCtrl.jumpTo(_dayStripCtrl.position.maxScrollExtent);
      });
    }
    return attendanceDayViewSlivers(
      context: context,
      dates: dates,
      selectedDay: day,
      onDay: (d) => setState(() {
        _mobileDay = d;
      }),
      issuesByDay: {for (final e in issues.entries) e.key: e.value.length},
      entries: entries,
      chipKey: _dayChip,
      onChip: (k) => setState(() => _dayChip = _dayChip == k ? 'all' : k),
      dayStripController: _dayStripCtrl,
    );
  }

  List<Widget> _buildMobileEmployeeSummarySlivers(
    List<_DailySummary> summaries,
    int maxPunches,
    int maxShifts,
  ) {
    final all = _employeeAggregates(summaries);
    bool hasIssue(_EmpAgg a) => a.absentDays.isNotEmpty || a.missingDays.isNotEmpty;
    final filters = [
      AttendanceListFilter('all', 'Tất cả', all.length),
      AttendanceListFilter('issue', 'Có vấn đề', all.where(hasIssue).length, danger: true),
      AttendanceListFilter('absent', 'Có vắng', all.where((a) => a.absentDays.isNotEmpty).length, danger: true),
      AttendanceListFilter('missing', 'Thiếu chấm', all.where((a) => a.missingDays.isNotEmpty).length),
      AttendanceListFilter('hourly', 'Lương giờ', all.where((a) => a.hourly).length),
    ];
    if (filters.any((f) => f.key == _mobileFilter && f.key != 'all' && f.count == 0)) _mobileFilter = 'all';

    final q = attendanceFoldVi(_mobileQuery.trim());
    var list = all.where((a) {
      switch (_mobileFilter) {
        case 'issue':
          if (!hasIssue(a)) return false;
        case 'absent':
          if (a.absentDays.isEmpty) return false;
        case 'missing':
          if (a.missingDays.isEmpty) return false;
        case 'hourly':
          if (!a.hourly) return false;
      }
      return q.isEmpty || attendanceFoldVi('${a.name} ${a.code} ${a.branch}').contains(q);
    }).toList();
    list = _sortedAggs(list);

    final workGroup = list.where((a) => !a.hourly).toList();
    final hourGroup = list.where((a) => a.hourly).toList();
    final grouped = workGroup.isNotEmpty && hourGroup.isNotEmpty;

    Widget row(_EmpAgg a) => AttendanceEmployeeRow(
          name: a.name,
          hourly: a.hourly,
          parts: [
            if (a.hourly)
              AttendanceMetricPart('${a.presentDays} buổi')
            else ...[
              AttendanceMetricPart('${_fmtHourNum(a.hours)} giờ'),
              AttendanceMetricPart('${a.presentDays} ngày'),
            ],
            if (a.absentDays.isNotEmpty) AttendanceMetricPart('${a.absentDays.length} vắng', color: SboxColors.danger),
            if (a.missingDays.isNotEmpty)
              AttendanceMetricPart('${a.missingDays.length} thiếu chấm', color: SboxColors.warningText),
            if (a.leaveDays > 0) AttendanceMetricPart('${a.leaveDays} phép'),
          ],
          primary: _empAggPrimary(a),
          primaryColor: a.hourly
              ? HrmPageChrome.chipMid
              : (a.expected > 0 && a.work >= a.expected ? SboxColors.successText : null),
          onTap: () => _openEmployeeDetail(a, summaries, maxPunches, maxShifts),
        );

    final builders = <Widget Function()>[
      if (grouped) () => AttendanceGroupHeader('Tính theo công (${workGroup.length})'),
      for (final a in workGroup) () => row(a),
      if (grouped) () => AttendanceGroupHeader('Lương theo giờ (${hourGroup.length}) — chỉ tính giờ'),
      for (final a in hourGroup) () => row(a),
    ];

    final grandHours = all.fold<double>(0, (s, a) => s + a.hours);
    final grandWork = all.fold<double>(0, (s, a) => s + a.work);
    final hourlyCount = all.where((a) => a.hourly).length;
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        sliver: SliverToBoxAdapter(
          child: AttendanceEmployeeListToolbar(
            total: all.length,
            sortKey: _mobileSort,
            sortLabels: _mobileSortLabels,
            onSort: (v) => setState(() => _mobileSort = v),
            searchController: _mobileSearchCtrl,
            onQuery: (v) => setState(() => _mobileQuery = v),
            filters: filters,
            filterKey: _mobileFilter,
            onFilter: (v) => setState(() => _mobileFilter = v),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: attendanceEmployeeListSliver(builders),
      ),
      SliverPadding(
        // Đáy chừa chỗ cho nút nổi (BOSS «Thao tác») — không che thẻ tổng.
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 96),
        sliver: SliverToBoxAdapter(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: SboxColors.brand50,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: SboxColors.brand200),
            ),
            child: Row(children: [
              Expanded(
                child: Text(tr('Tổng cộng · ${all.length} nhân viên'),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: HrmPageChrome.primaryNavy)),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(tr('${_fmtHourNum(grandHours)} giờ'),
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: HrmPageChrome.chipMid)),
                Text(tr(hourlyCount > 0 ? '${_fmtWork(grandWork)} công (không gồm lương giờ)' : '${_fmtWork(grandWork)} công'),
                    style: const TextStyle(fontSize: 11, color: SboxColors.slate600)),
              ]),
            ]),
          ),
        ),
      ),
    ];
  }

  /// Đầu trang chi tiết NV: số tổng + lịch tháng màu.
  Widget _employeeDetailHeader(_EmpAgg a) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (a.hourly)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(tr('Lương theo giờ — tính theo số giờ làm, không quy ra công.'),
                style: const TextStyle(fontSize: 12, color: HrmPageChrome.chipMid, fontWeight: FontWeight.w600)),
          ),
        Row(children: [
          _mobileEmployeeMetricChip(
            icon: Icons.schedule_rounded,
            label: 'Giờ làm',
            value: a.hours > 0 ? _formatHours(a.hours) : '—',
            color: HrmPageChrome.chipMid,
          ),
          const SizedBox(width: 8),
          if (a.hourly)
            _mobileEmployeeMetricChip(
              icon: Icons.fingerprint_rounded,
              label: 'Buổi làm',
              value: '${a.presentDays}',
              color: SboxColors.success,
            )
          else
            _mobileEmployeeMetricChip(
              icon: Icons.calendar_today_rounded,
              label: 'Ngày công',
              value: a.expected > 0 ? '${_fmtWork(a.work)}/${a.expected}' : _fmtWork(a.work),
              color: SboxColors.success,
            ),
          const SizedBox(width: 8),
          _mobileEmployeeMetricChip(
            icon: Icons.event_busy_rounded,
            label: 'Vắng',
            value: a.absentDays.isEmpty ? '—' : '${a.absentDays.length} ngày',
            color: a.absentDays.isEmpty ? SboxColors.slate400 : SboxColors.danger,
          ),
          const SizedBox(width: 8),
          _mobileEmployeeMetricChip(
            icon: Icons.rule_rounded,
            label: 'Thiếu chấm',
            value: a.missingDays.isEmpty ? '—' : '${a.missingDays.length} ngày',
            color: a.missingDays.isEmpty ? SboxColors.slate400 : SboxColors.warningText,
          ),
        ]),
        if (a.absentDays.isNotEmpty || a.missingDays.isNotEmpty) ...[
          const SizedBox(height: 8),
          if (a.absentDays.isNotEmpty)
            Text(tr('Vắng: ${_dayList(a.absentDays)}'),
                style: const TextStyle(fontSize: 12, color: SboxColors.dangerText)),
          if (a.missingDays.isNotEmpty)
            Text(tr('Thiếu chấm: ${_dayList(a.missingDays)}'),
                style: const TextStyle(fontSize: 12, color: SboxColors.warningText)),
        ],
        if (a.dayStates.length <= 42) ...[
          const SizedBox(height: 10),
          AttendanceDayStrip(days: a.dayStates, showLegend: true),
        ],
      ]),
    );
  }

  void _showRowDetailDialog(
      _DailySummary summary, int maxPunches, int maxShifts) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    _openDetailLookupKey = _detailLookupKey(summary);
    _openDetailMaxPunches = maxPunches;
    _openDetailMaxShifts = maxShifts;

    _DailySummary liveSummary() =>
        _summaryForDetailKey(_openDetailLookupKey!) ?? summary;

    bool hasLaterPunch(_DailySummary s, int afterIndex) {
      for (var j = afterIndex + 1; j <= 10; j++) {
        if (s.getPunch(j) != null) return true;
      }
      return false;
    }

    // Build punch section with interactive add/edit buttons
    Widget buildPunchSection(_DailySummary s, BuildContext hostContext) {
      final rows = <Widget>[];
      for (int i = 1; i <= maxPunches; i++) {
        final time = s.getPunch(i);
        final isIn = i % 2 == 1;
        final shouldShow = time != null ||
            i == 1 ||
            hasLaterPunch(s, i - 1) ||
            (i > 1 && s.getPunch(i - 1) != null);
        if (!shouldShow) continue;
        rows.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: (isIn ? SboxColors.okSwatch : Colors.orange)
                      .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(isIn ? Icons.login : Icons.logout,
                    size: 15, color: isIn ? SboxColors.okSwatch : Colors.orange),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(tr('Lần $i (${isIn ? "Vào" : "Ra"})'),
                  style: TextStyle(fontSize: 13, color: SboxColors.slate700),
                ),
              ),
              _buildPunchTime(
                time,
                isIn: isIn,
                summary: s,
                punchIndex: i,
                hostContext: hostContext,
              ),
            ],
          ),
        ));
      }
      if (rows.isEmpty) {
        rows.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: SboxColors.okSwatch.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.login, size: 15, color: SboxColors.okSwatch),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Text(tr('Lần 1 (Vào)'),
                    style: TextStyle(fontSize: 13, color: SboxColors.slate500))),
            _buildPunchTime(null,
                isIn: true, summary: s, punchIndex: 1, hostContext: hostContext),
          ]),
        ));
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(tr('Chấm công'),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: SboxColors.slate500,
                    letterSpacing: 0.5)),
          ),
          ...rows,
        ],
      );
    }

    Widget buildDetailContent(_DailySummary s, BuildContext hostContext) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          buildPunchSection(s, hostContext),
          const Divider(height: 24),
          for (int i = 1; i <= maxShifts; i++)
            if (s.getShiftHours(i) > 0)
              _buildDetailRow(
                'Giờ ca $i',
                _formatHours(s.getShiftHours(i)),
                icon: Icons.schedule,
                iconColor: [
                  SboxColors.okSwatch,
                  (SboxColors.isBoss ? SboxColors.brandSwatch : Colors.indigo),
                  Colors.purple,
                  Colors.orange,
                  Colors.brown
                ][i - 1],
              ),
          const Divider(height: 24),
          _buildDetailRow(
            'Tổng giờ',
            _formatHours(s.totalHours),
            icon: Icons.timer,
            iconColor: SboxColors.okSwatch,
            isBold: true,
          ),
          if (_showTravelColumns && _travelHoursForSummary(s) > 0)
            _buildDetailRow(
              'Giờ đi đường',
              _formatHours(_travelHoursForSummary(s)),
              icon: Icons.directions_car,
              iconColor: Colors.orange.shade700,
              isBold: true,
            ),
          _buildDetailRow(
            'Giờ thập phân',
            _formatDecimalHours(s.totalHours),
            icon: Icons.onetwothree,
            iconColor: SboxColors.brand700,
            isBold: true,
          ),
          _buildDetailRow(
            'Tổng lần chấm',
            '${s.totalPunches}',
            icon: Icons.fingerprint,
            iconColor: Colors.purple,
          ),
          if (_showPunchBranchColumn && s.punchLocation.isNotEmpty)
            _buildDetailRow(
              _punchBranchHeader,
              s.punchLocation,
              icon: Icons.location_on_outlined,
              iconColor: punchLocationDiffersFromAssigned(
                      s.punchLocation, s.branchName)
                  ? Colors.orange.shade800
                  : SboxColors.okSwatch,
            ),
        ],
      );
    }

    if (isMobile) {
      showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            _openDetailDialogSetState = setDialogState;
            _openDetailHostContext = ctx;
            final live = liveSummary();
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    leading: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx)),
                    title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(trName(live.employeeName), maxLines: 1)),
                  ),
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor: SboxColors.brand100,
                              child: Text(
                                tr(live.employeeName.isNotEmpty
                                    ? live.employeeName[0].toUpperCase()
                                    : '?'),
                                style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: SboxColors.brand700),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(trName(live.employeeName),
                                      style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold)),
                                  Text(tr('Mã: ${live.employeeCode}'),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: SboxColors.slate600)),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                          decoration: BoxDecoration(
                            color: SboxColors.slate50,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.calendar_today,
                                  size: 16, color: SboxColors.slate600),
                              const SizedBox(width: 8),
                              Text(
                                tr('${trWeekday(live.date.weekday, long: true)}, ${DateFormat('dd/MM/yyyy').format(live.date)}'),
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w500),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        buildDetailContent(live, ctx),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ).whenComplete(_clearOpenDetailDialogRefs);
    } else {
      showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            _openDetailDialogSetState = setDialogState;
            _openDetailHostContext = ctx;
            final live = liveSummary();
            return Dialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 420, maxHeight: 600),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .primaryColor
                            .withValues(alpha: 0.08),
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(12)),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: SboxColors.brand100,
                            child: Text(
                              tr(live.employeeName.isNotEmpty
                                  ? live.employeeName[0].toUpperCase()
                                  : '?'),
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: SboxColors.brand700),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(trName(live.employeeName),
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold)),
                                Text(tr('Mã: ${live.employeeCode}'),
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: SboxColors.slate600)),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: () => Navigator.pop(ctx),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 32, minHeight: 32),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        border: Border(
                            bottom: BorderSide(color: SboxColors.slate200)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.calendar_today,
                              size: 16, color: SboxColors.slate600),
                          const SizedBox(width: 8),
                          Text(
                            tr('${trWeekday(live.date.weekday, long: true)}, ${DateFormat('dd/MM/yyyy').format(live.date)}'),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        child: buildDetailContent(live, ctx),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(tr('Đóng')),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ).whenComplete(_clearOpenDetailDialogRefs);
    }
  }

  Widget _buildDetailRow(String label, String value,
      {IconData? icon, Color? iconColor, bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: SboxColors.isBoss ? SboxColors.iconBox : (iconColor ?? SboxColors.slate500).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(icon, size: 15, color: SboxColors.isBoss ? SboxColors.iconOnBox : iconColor),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(tr(label),
                style: TextStyle(fontSize: 13, color: SboxColors.slate700)),
          ),
          Text(
            tr(value),
            style: TextStyle(
              fontSize: 13,
              fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
              color: isBold ? Colors.black : SboxColors.slate800,
            ),
          ),
        ],
      ),
    );
  }

  /// Build TableRows with optional branch-group headers (desktop).
  List<TableRow> _buildSummaryDataTableRows(
    List<_DailySummary> pagedSummaries,
    List<_DailySummary> allSummaries,
    int maxPunches,
    int maxShifts,
    Map<String, Map<String, int>> daySttMap,
  ) {
    final shiftColors = [
      SboxColors.okSwatch,
      (SboxColors.isBoss ? SboxColors.brandSwatch : Colors.indigo),
      Colors.purple,
      Colors.orange,
      Colors.brown
    ];
    final bool groupByBranch = widget.branches != null &&
        widget.branches!.isNotEmpty &&
        _codeTobranchName.isNotEmpty;
    final primaryColor = Theme.of(context).primaryColor;
    final colCount = _summaryColumnCount(maxPunches, maxShifts);
    final infoLookup = _employeeInfoLookup();
    final List<TableRow> rows = [];
    String? currentBranch;
    int dataRowIndex = 0;
    final empTotals = _employeeTotalsFrom(allSummaries);
    final empLastRowKeys = _employeeLastRowKeys(allSummaries);
    String? zebraEmp;
    var zebraOdd = false;

    // Pre-compute branch employee counts
    final Map<String, int> branchEmpCounts = {};
    if (groupByBranch) {
      for (final s in allSummaries) {
        final lbl = s.branchName.isEmpty ? 'Chưa có chi nhánh' : s.branchName;
        branchEmpCounts.putIfAbsent(lbl, () => 0);
      }
      for (final s in allSummaries) {
        final lbl = s.branchName.isEmpty ? 'Chưa có chi nhánh' : s.branchName;
        branchEmpCounts[lbl] = (branchEmpCounts[lbl] ?? 0);
      }
      // Count unique employees per branch
      final Map<String, Set<String>> branchEmps = {};
      for (final s in allSummaries) {
        final lbl = s.branchName.isEmpty ? 'Chưa có chi nhánh' : s.branchName;
        branchEmps.putIfAbsent(lbl, () => {}).add(s.employeeCode);
      }
      for (final e in branchEmps.entries) {
        branchEmpCounts[e.key] = e.value.length;
      }
    }

    for (final summary in pagedSummaries) {
      // Branch header row (insert when branch changes)
      if (groupByBranch) {
        final branchLabel = summary.branchName.isEmpty
            ? 'Chưa có chi nhánh'
            : summary.branchName;
        if (branchLabel != currentBranch) {
          currentBranch = branchLabel;
          final empCount = branchEmpCounts[branchLabel] ?? 0;
          rows.add(TableRow(
            decoration: BoxDecoration(
              color: primaryColor.withValues(alpha: 0.06),
            ),
            children: [
              _summaryTableCell(
                Row(
                  children: [
                    Icon(Icons.account_tree_outlined,
                        size: 14, color: primaryColor),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        tr(branchLabel),
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: primaryColor),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: primaryColor,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        tr('$empCount NV'),
                        style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white),
                      ),
                    ),
                  ],
                ),
                alignment: Alignment.centerLeft,
              ),
              for (int i = 1; i < colCount; i++)
                _summaryTableCell(const SizedBox.shrink()),
            ],
          ));
        }
      }

      // Regular data row
      final dayOfWeek = trWeekday(summary.date.weekday, long: true);
      final stt = daySttMap[summary.employeeId]?[_dailySummaryRowKey(summary)] ??
          1;
      final cells = <Widget>[
        _summaryTableCell(Text(
          tr('$stt'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
        )),
        _summaryTableCell(
          InkWell(
            onTap: () =>
                _showRowDetailDialog(summary, maxPunches, maxShifts),
            child: Text(
              trName(summary.employeeName),
              textAlign: TextAlign.center,
              style:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
          ),
        ),
        _summaryTableCell(
          Text(
            tr(summary.employeeCode),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        ),
        _summaryTableCell(
          Text(
            tr(_departmentOf(infoLookup, summary.employeeId, summary.employeeCode, summary.pin)),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
        ),
        _summaryTableCell(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: _getDayColor(summary.date.weekday).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              dayOfWeek,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _getDayColor(summary.date.weekday),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        _summaryTableCell(
          Text(
            tr(DateFormat('dd/MM/yyyy').format(summary.date)),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        ),
        if (_showPunchBranchColumn)
          _summaryTableCell(
            _punchLocationCell(summary.punchLocation,
                assignedBranch: summary.branchName),
          ),
      ];

      for (int i = 1; i <= maxPunches; i++) {
        final isIn = i % 2 == 1;
        cells.add(_summaryTableCell(
          _buildPunchTime(
            summary.getPunch(i),
            isIn: isIn,
            summary: summary,
            punchIndex: i,
            hostContext: context,
            inTable: true,
          ),
        ));
      }

      for (int i = 1; i <= maxShifts; i++) {
        cells.add(_summaryTableCell(
          _buildHoursBadge(summary.getShiftHours(i), shiftColors[i - 1]),
        ));
      }

      cells.add(_summaryTableCell(
        _buildHoursBadge(summary.totalHours, SboxColors.okSwatch, isBold: true),
      ));

      if (_showTravelColumns) {
        cells.add(_summaryTableCell(
          _buildTravelHoursCell(_travelHoursForSummary(summary)),
        ));
      }

      final fillLabel = summary.fillLabel;
      cells.add(_summaryTableCell(
        fillLabel != null
            ? Text(
                tr(fillLabel),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: summary.fillKind!.color,
                ),
              )
            : Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: summary.isHoliday
                ? Colors.deepOrange.withValues(alpha: 0.12)
                : (summary.isRestDay && summary.effectiveMultiplier > 1
                    ? Colors.purple.withValues(alpha: 0.12)
                    : (summary.workCount > 0
                        ? SboxColors.brand500.withValues(alpha: 0.10)
                        : Colors.transparent)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            tr(summary.hourlyPay
                ? 'Theo giờ'
                : summary.workCount > 0
                ? (summary.effectiveMultiplier != 1.0
                    ? '${summary.workCount.toStringAsFixed(2)} (x${summary.effectiveMultiplier.toStringAsFixed(summary.effectiveMultiplier % 1 == 0 ? 0 : 1)})'
                    : summary.workCount.toStringAsFixed(2))
                : '-'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: summary.isHoliday
                  ? Colors.deepOrange
                  : (summary.isRestDay && summary.effectiveMultiplier > 1
                      ? Colors.purple
                      : (summary.workCount > 0
                          ? SboxColors.brand700
                          : SboxColors.slate500)),
            ),
          ),
        ),
      ));

      cells.add(_summaryTableCell(
        Text(
          tr(_formatDecimalHours(summary.totalHours)),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color:
                summary.totalHours > 0 ? SboxColors.brand700 : SboxColors.slate500,
          ),
        ),
      ));

      final rowKey = _dailySummaryRowKey(summary);
      if (zebraEmp != summary.employeeId) {
        zebraEmp = summary.employeeId;
        zebraOdd = !zebraOdd;
      }
      rows.add(TableRow(
        decoration: BoxDecoration(
          color: (summary.totalPunches == 0 ? summary.fillKind?.rowTint : null) ??
              (zebraOdd ? Colors.white : const Color(0xFFF7FAFC)),
          border: const Border(bottom: BorderSide(color: Color(0xFFEFF3F7))),
        ),
        children: [
          for (final c in _projectCells(cells, maxPunches, maxShifts))
            HoverRowCell(rowKey: rowKey, hovered: _hoveredRow, child: c),
        ],
      ));

      if (empLastRowKeys[summary.employeeId] == rowKey) {
        final totals = empTotals[summary.employeeId];
        if (totals != null) {
          rows.add(_buildEmployeeSubtotalTableRow(
            totals,
            maxPunches,
            maxShifts,
            shiftColors,
          ));
        }
      }
    }

    return rows;
  }

  // Filter bar
  Widget _buildFilters(DateTimeRange range, {bool embedded = false}) {
    final isMobile = MediaQuery.of(context).size.width < 768;

    final datePreset = _buildDropdown<String>(
      value: _selectedPreset,
      width: isMobile ? 120 : null,
      icon: Icons.calendar_today,
      items: [
        DropdownMenuItem(value: 'today', child: Text(tr('Hôm nay'))),
        DropdownMenuItem(value: 'yesterday', child: Text(tr('Hôm qua'))),
        DropdownMenuItem(value: 'week', child: Text(tr('Tuần này'))),
        DropdownMenuItem(value: 'lastWeek', child: Text(tr('Tuần trước'))),
        DropdownMenuItem(value: 'month', child: Text(tr('Tháng này'))),
        DropdownMenuItem(value: 'lastMonth', child: Text(tr('Tháng trước'))),
        if (widget.onCustomRangeChanged != null || _selectedPreset == 'custom')
          DropdownMenuItem(value: 'custom', child: Text(tr('Tùy chọn…'))),
      ],
      onChanged: (v) {
        if (v == 'custom') {
          _pickCustomRange();
          return;
        }
        if (v != null) {
          setState(() {
            _selectedPreset = v;
            _currentPage = 0;
          });
          widget.onDateRangeChanged?.call(v);
        }
      },
    );

    final dateRange = _tappableRange(_buildDateRangeDisplay(range, compact: isMobile));

    final employeeFilter = _buildEmployeeFilter();

    final shiftFilter = _buildDropdown<String>(
      value: _shiftFilter,
      width: isMobile ? 150 : null,
      icon: Icons.warning_amber_rounded,
      items: [
        DropdownMenuItem(value: 'all', child: Text(tr('Tất cả ca'))),
        DropdownMenuItem(value: 'missing', child: Text(tr('Thiếu chấm công'))),
        DropdownMenuItem(value: 'complete', child: Text(tr('Đủ chấm công'))),
      ],
      onChanged: (v) {
        if (v != null) {
          setState(() {
            _shiftFilter = v;
            _invalidateDisplayDerivedCache();
            _currentPage = 0;
          });
        }
      },
    );

    final dayScopeFilter = _buildDropdown<AttendanceDayScope>(
      value: _dayScope,
      icon: Icons.event_note_outlined,
      items: [
        for (final v in AttendanceDayScope.values)
          DropdownMenuItem(value: v, child: Text(tr(v.label))),
      ],
      onChanged: (v) {
        if (v == null || v == _dayScope) return;
        setState(() {
          _dayScope = v;
          _invalidateDisplayDerivedCache();
          _currentPage = 0;
        });
        AttendanceDayScope.save(_dayScopePrefKey, v);
      },
    );

    final recordCount = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.table_chart,
              color: Theme.of(context).primaryColor, size: 14),
          const SizedBox(width: 5),
          Text(tr('${_dailySummaryData.length} bản ghi'),
            style: TextStyle(
              color: Theme.of(context).primaryColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );

    final filterBody = isMobile
        ? Column(
            children: [
              Row(
                children: [
                  datePreset,
                  const SizedBox(width: 8),
                  Expanded(child: dateRange),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: employeeFilter),
                  const SizedBox(width: 8),
                  Expanded(child: shiftFilter),
                ],
              ),
              const SizedBox(height: 8),
              Row(children: [Expanded(child: dayScopeFilter)]),
            ],
          )
        : Row(
            children: [
              Expanded(child: datePreset),
              const SizedBox(width: 12),
              Expanded(child: dateRange),
              const SizedBox(width: 12),
              Expanded(child: employeeFilter),
              const SizedBox(width: 12),
              Expanded(child: shiftFilter),
              const SizedBox(width: 12),
              Expanded(child: dayScopeFilter),
              const SizedBox(width: 12),
              recordCount,
            ],
          );

    if (embedded) return filterBody;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: filterBody,
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    double? width,
    required IconData icon,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Container(
      width: width,
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          icon: const Icon(Icons.keyboard_arrow_down, size: 16),
          style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).textTheme.bodyMedium?.color),
          dropdownColor: Theme.of(context).cardColor,
          items: items
              .map((item) => DropdownMenuItem<T>(
                    value: item.value,
                    child: Row(
                      children: [
                        Icon(icon, size: 14, color: SboxColors.slate500),
                        const SizedBox(width: 6),
                        Expanded(
                            child: DefaultTextStyle(
                          style: TextStyle(
                              fontFamily: kVietnameseFontFamily,
                              fontFamilyFallback: kVietnameseFontFallback,
                              fontSize: 12,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color),
                          overflow: TextOverflow.ellipsis,
                          child: item.child,
                        )),
                      ],
                    ),
                  ))
              .toList(),
          selectedItemBuilder: (context) => items
              .map((item) => Row(
                    children: [
                      Icon(icon,
                          size: 14, color: Theme.of(context).primaryColor),
                      const SizedBox(width: 6),
                      Expanded(
                          child: DefaultTextStyle(
                        style: TextStyle(
                            fontFamily: kVietnameseFontFamily,
                            fontFamilyFallback: kVietnameseFontFallback,
                            fontSize: 12,
                            color:
                                Theme.of(context).textTheme.bodyMedium?.color),
                        overflow: TextOverflow.ellipsis,
                        child: item.child,
                      )),
                    ],
                  ))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }


  /// Chọn khoảng ngày tùy ý (kỳ lương 26→25, một ngày cụ thể…) — màn cha tải lại log đúng khoảng.
  Future<void> _pickCustomRange() async {
    final cb = widget.onCustomRangeChanged;
    if (cb == null) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final cur = _selectedDateRange;
    final start = DateTime(cur.start.year, cur.start.month, cur.start.day);
    var end = DateTime(cur.end.year, cur.end.month, cur.end.day);
    if (end.isAfter(today)) end = today;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 2, 1, 1),
      lastDate: today,
      initialDateRange: DateTimeRange(start: start.isAfter(end) ? end : start, end: end),
      helpText: tr('Chọn khoảng ngày'),
      saveText: tr('Xem'),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedPreset = 'custom';
      _currentPage = 0;
    });
    cb(picked.start, AttendanceDateRangePresets.endOfDay(picked.end));
  }

  /// Ô khoảng ngày bấm được → chọn ngày tùy ý.
  Widget _tappableRange(Widget display) => widget.onCustomRangeChanged == null
      ? display
      : Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _pickCustomRange,
            child: display,
          ),
        );

  Widget _buildDateRangeDisplay(DateTimeRange range, {bool compact = false}) {
    final fmt = compact ? DateFormat('dd/MM/yy') : DateFormat('dd/MM/yyyy');
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.date_range,
              size: 14, color: Theme.of(context).primaryColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              tr('${fmt.format(range.start)} \u2013 ${fmt.format(range.end)}'),
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// Widget hiển thị thời gian chấm công - có thể click để sửa/xóa
  /// Muộn (giờ vào đầu) / về sớm (giờ ra cuối) theo ca để tô cam.
  (PunchTone, String?) _punchTone(_DailySummary summary, int punchIndex, bool isIn) {
    final rec = _shiftRecordLookup()['${summary.employeeId}|${DateFormat('yyyy-MM-dd').format(summary.date)}'];
    if (rec == null) return (PunchTone.normal, null);
    if (isIn && punchIndex == 1 && rec.lateMinutes > 0) {
      return (PunchTone.warn, 'Đi muộn ${rec.lateMinutes} phút');
    }
    if (!isIn && rec.earlyMinutes > 0) {
      var last = 0;
      for (var i = 1; i <= 10; i++) {
        if (summary.getPunch(i) != null) last = i;
      }
      if (punchIndex == last) return (PunchTone.warn, 'Về sớm ${rec.earlyMinutes} phút');
    }
    return (PunchTone.normal, null);
  }

  /// Giờ gợi ý theo ca mẫu — ca của NV hôm đó lên trước.
  List<TimeSuggestion> _suggestionsFor(_DailySummary summary, bool isIn) {
    final rec = _shiftRecordLookup()['${summary.employeeId}|${DateFormat('yyyy-MM-dd').format(summary.date)}'];
    return shiftTimeSuggestions(widget.shiftTemplates, isIn: isIn, preferredNames: rec?.shiftNames ?? const []);
  }

  /// Thêm nhanh giờ từ gợi ý (bấm «+» / «Thiếu giờ ra» → chọn giờ ca).
  Future<bool> _quickAddPunch(_DailySummary summary, int punchIndex, bool isIn, TimeSuggestion sg) async {
    final live = _liveSummaryForDetail(summary);
    if (live.employeeGuid == null || live.employeeGuid!.isEmpty) {
      appNotification.showError(
          title: 'Không thêm được giờ chấm công',
          message: 'Chưa thấy hồ sơ của nhân viên này. Chọn lại chi nhánh để tải danh sách, hoặc liên kết mã PIN trên máy chấm công với hồ sơ nhân viên.');
      return false;
    }
    final day = sg.nextDay ? live.date.add(const Duration(days: 1)) : live.date;
    final requested = DateTime(day.year, day.month, day.day, sg.time.hour, sg.time.minute);
    final request = AttendanceCorrectionRequest(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      employeeName: live.employeeName,
      employeeCode: live.employeeCode,
      pin: live.pin,
      employeeUserId: live.applicationUserId,
      employeeGuid: live.employeeGuid,
      deviceId: _deviceIdForEmployee(live),
      attendanceId: null,
      requestDate: DateTime.now(),
      correctionDate: day,
      reason: 'Thêm nhanh trên bảng tổng hợp: ${sg.hm} (${sg.label})',
      correctionType: 'add',
      requestedTime: DateFormat('HH:mm').format(requested),
      punchIndex: punchIndex,
      newType: isIn ? 'CheckIn' : 'CheckOut',
    );
    await _applyCorrectionRequest(request);
    return true;
  }

  /// Sửa nhanh ngay trong ô (bấm đúp → gõ giờ → Enter). Chỉ khi quyền được áp dụng trực tiếp.
  Future<bool> _quickEditPunch(
      _DailySummary summary, int punchIndex, DateTime currentTime, bool isIn, TimeOfDay t) async {
    final live = _liveSummaryForDetail(summary);
    final punchRef = _attendancePunchRef(live, punchIndex);
    if (punchRef == null) {
      appNotification.showError(
          title: 'Không sửa được giờ chấm công', message: 'Không tìm thấy giờ chấm này. Tải lại dữ liệu rồi thử lại.');
      return false;
    }
    final requested = DateTime(live.date.year, live.date.month, live.date.day, t.hour, t.minute);
    final request = AttendanceCorrectionRequest(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      employeeName: live.employeeName,
      employeeCode: live.employeeCode,
      pin: punchRef.pin ?? live.pin,
      employeeUserId: live.applicationUserId,
      attendanceId: punchRef.id,
      requestDate: DateTime.now(),
      correctionDate: live.date,
      reason: 'Sửa nhanh trên bảng tổng hợp: ${DateFormat('HH:mm').format(currentTime)} → ${DateFormat('HH:mm').format(requested)}',
      correctionType: 'edit',
      requestedTime: DateFormat('HH:mm').format(requested),
      punchIndex: punchIndex,
      originalTime: currentTime,
      newType: isIn ? 'CheckIn' : 'CheckOut',
    );
    await _applyCorrectionRequest(request);
    return true;
  }

  Widget _buildPunchTime(
    DateTime? time, {
    required bool isIn,
    required _DailySummary summary,
    required int punchIndex,
    required BuildContext hostContext,
    bool inTable = false,
  }) {
    if (time == null) {
      final dayOnly = DateTime(summary.date.year, summary.date.month, summary.date.day);
      final now = DateTime.now();
      final past = dayOnly.isBefore(DateTime(now.year, now.month, now.day));
      // Thiếu giờ thật: ô «Ra» ngay sau một giờ «Vào», ngày đã qua.
      final missing = past && !isIn && punchIndex > 1 && summary.getPunch(punchIndex - 1) != null;
      final onTap = widget.allowCorrection
          ? () => _showAddPunchDialog(summary, punchIndex, isIn, hostContext)
          : null;
      final canQuickAdd = widget.allowCorrection && widget.directApplyCorrections;
      final sugg = canQuickAdd ? _suggestionsFor(summary, isIn) : const <TimeSuggestion>[];
      Future<bool> Function(TimeSuggestion)? quickAdd =
          canQuickAdd ? (sg) => _quickAddPunch(summary, punchIndex, isIn, sg) : null;
      if (!inTable) {
        return Center(
            child: EmptyPunchCell(
                isIn: isIn, missing: missing, onTap: onTap, suggestions: sugg, onQuickAdd: quickAdd));
      }
      final rowKey = _dailySummaryRowKey(summary);
      return Center(
        child: ValueListenableBuilder<String?>(
          valueListenable: _hoveredRow,
          builder: (_, hovered, __) => EmptyPunchCell(
            isIn: isIn,
            missing: missing,
            hoverOnly: true,
            rowHovered: hovered == rowKey,
            onTap: onTap,
            suggestions: sugg,
            onQuickAdd: quickAdd,
          ),
        ),
      );
    }

    final (tone, hint) = _punchTone(summary, punchIndex, isIn);
    final punchId = summary.getPunchId(punchIndex)?.toLowerCase();
    final mark = punchId == null ? null : editMarkTooltip(_editMarks[punchId]);
    final canQuick = widget.allowCorrection && widget.directApplyCorrections;
    return Center(
      child: PunchTimeChip(
        time: time,
        isIn: isIn,
        tone: tone,
        toneHint: hint,
        editMarkTooltip: mark,
        readOnly: !widget.allowCorrection,
        onTap: widget.allowCorrection
            ? () => _showEditPunchDialog(summary, punchIndex, time, isIn, hostContext)
            : null,
        onQuickSave: canQuick ? (t) => _quickEditPunch(summary, punchIndex, time, isIn, t) : null,
        suggestions: canQuick ? _suggestionsFor(summary, isIn) : const [],
      ),
    );
  }

  String? _deviceIdForEmployee(_DailySummary summary) {
    for (final att in widget.attendances) {
      final key = att.employeeId ?? att.enrollNumber;
      if (key != null &&
          (key == summary.employeeCode ||
              key == summary.pin ||
              key == summary.employeeId) &&
          att.deviceId != null &&
          att.deviceId!.isNotEmpty) {
        return att.deviceId;
      }
    }
    return widget.devices.isNotEmpty ? widget.devices.first.id : null;
  }

  /// Hiển thị dialog thêm chấm công mới
  void _showAddPunchDialog(
      _DailySummary summary, int punchIndex, bool isIn, BuildContext hostContext) {
    final live = _liveSummaryForDetail(summary);
    if (!widget.allowCorrection) return;
    TimeOfDay selectedTime = TimeOfDay.now();
    DateTime selectedDate = live.date;
    final reasonController = TextEditingController();
    final canFine = Provider.of<PermissionProvider>(context, listen: false)
        .canCreate('PenaltyTickets');

    showDialog(
      context: hostContext,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => ScrollableAlertDialog(
          title: Row(
            children: [
              Icon(Icons.add_circle, color: SboxColors.brand500),
              SizedBox(width: 8),
              Text(tr('Thêm chấm công')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Thông tin nhân viên
                Card(
                  color: SboxColors.slate500.withValues(alpha: 0.1),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr('Nhân viên: ${live.employeeName}'),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        Text(tr('Mã NV: ${live.employeeCode}')),
                        Text(tr('Ngày: ${DateFormat('dd/MM/yyyy').format(selectedDate)}')),
                        Text(tr('Lần chấm: $punchIndex (${isIn ? "Vào" : "Ra"})')),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Chọn ngày (cho ca qua đêm)
                Text(tr('Ngày chấm công:'),
                    style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: dialogCtx,
                      initialDate: selectedDate,
                      firstDate: widget.fromDate,
                      lastDate: widget.toDate,
                    );
                    if (picked != null) {
                      setDialogState(() => selectedDate = picked);
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border.all(color: SboxColors.slate500),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.calendar_today, color: SboxColors.brand500),
                        const SizedBox(width: 8),
                        Text(
                          tr(DateFormat('dd/MM/yyyy').format(selectedDate)),
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        if (selectedDate != live.date) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.shade100,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(tr('Ngày hôm sau'),
                                style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.orange.shade800)),
                          ),
                        ],
                        const Spacer(),
                        const Icon(Icons.arrow_drop_down),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Chọn giờ
                Text(tr('Chọn giờ chấm công:'),
                    style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: dialogCtx,
                      initialTime: selectedTime,
                    );
                    if (picked != null) {
                      setDialogState(() => selectedTime = picked);
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border.all(color: SboxColors.slate500),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(isIn ? Icons.login : Icons.logout,
                            color: isIn ? SboxColors.okSwatch : Colors.red),
                        const SizedBox(width: 8),
                        Text(
                          tr('${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}'),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        const Icon(Icons.access_time),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                ShiftTimeSuggestionChips(
                  suggestions: _suggestionsFor(live, isIn),
                  selected: selectedTime,
                  onPick: (sg) => setDialogState(() {
                    selectedTime = sg.time;
                    selectedDate = sg.nextDay ? live.date.add(const Duration(days: 1)) : live.date;
                  }),
                ),
                const SizedBox(height: 16),
                AttendanceCorrectionReasonField(
                  controller: reasonController,
                  kind: AttendanceCorrectionReasonKind.add,
                  employeeName: live.employeeName,
                  employeeCode: live.employeeCode,
                  date: selectedDate,
                  timeText:
                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}',
                  punchLabel: isIn ? 'Vào' : 'Ra',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(tr('Hủy')),
            ),
            if (canFine)
              OutlinedButton.icon(
                onPressed: () async {
                  if (reasonController.text.trim().isEmpty) {
                    appNotification.showWarning(
                        title: 'Chưa nhập lý do', message: 'Nhập lý do bổ sung chấm công.');
                    return;
                  }
                  if (live.employeeGuid == null ||
                      live.employeeGuid!.isEmpty) {
                    appNotification.showError(
                        title: 'Không bổ sung được chấm công',
                        message: 'Chưa thấy hồ sơ của nhân viên này. Chọn lại chi nhánh để tải danh sách, hoặc liên kết mã PIN trên máy chấm công với hồ sơ nhân viên.');
                    return;
                  }

                  final timeStr =
                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}';
                  final api = ApiService();
                  final result = await api.createAttendanceCorrection(
                    action: 0,
                    pin: live.pin,
                    employeeName: live.employeeName,
                    employeeCode: live.employeeCode,
                    newDate: DateTime(
                        selectedDate.year, selectedDate.month, selectedDate.day),
                    newTime: '$timeStr:00',
                    newType: isIn ? 'CheckIn' : 'CheckOut',
                    reason: reasonController.text.trim(),
                  );
                  Navigator.pop(dialogCtx);
                  if (result['isSuccess'] != true) {
                    appNotification.showError(
                        title: 'Không bổ sung được chấm công',
                        message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                    return;
                  }
                  _notifyDataChanged();
                  if (!isAttendanceCorrectionAutoApplied(result)) {
                    // Chờ duyệt: người duyệt quyết định phạt («Duyệt và phạt»).
                    appNotification.showSuccess(
                        title: 'Đã gửi yêu cầu', message: attendanceCorrectionSuccessMessage(result, expectedDirect: true));
                    return;
                  }
                  final fined = await _createForgotCheckPenaltyTicket(
                    employeeId: live.employeeGuid!,
                    employeeName: live.employeeName,
                    violationDate: selectedDate,
                  );
                  appNotification.showSuccess(
                      title: 'Thành công',
                      message: fined
                          ? 'Đã bổ sung chấm công và tạo phiếu phạt quên chấm công'
                          : 'Đã bổ sung chấm công (chưa tạo được phiếu phạt)');
                },
                icon: const Icon(Icons.gavel, size: 16, color: Colors.orange),
                label: Text(tr('Thêm công và phạt'),
                    style: TextStyle(color: Colors.orange)),
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.orange)),
              ),
            FilledButton.icon(
              onPressed: () async {
                if (reasonController.text.trim().isEmpty) {
                  appNotification.showWarning(
                      title: 'Chưa nhập lý do', message: 'Nhập lý do bổ sung chấm công.');
                  return;
                }
                if (live.employeeGuid == null ||
                    live.employeeGuid!.isEmpty) {
                  appNotification.showError(
                      title: 'Không bổ sung được chấm công',
                      message: 'Chưa thấy hồ sơ của nhân viên này. Chọn lại chi nhánh để tải danh sách, hoặc liên kết mã PIN trên máy chấm công với hồ sơ nhân viên.');
                  return;
                }

                final requestedTime = DateTime(
                  selectedDate.year,
                  selectedDate.month,
                  selectedDate.day,
                  selectedTime.hour,
                  selectedTime.minute,
                );

                final request = AttendanceCorrectionRequest(
                  id: DateTime.now().millisecondsSinceEpoch.toString(),
                  employeeName: live.employeeName,
                  employeeCode: live.employeeCode,
                  pin: live.pin,
                  employeeUserId: live.applicationUserId,
                  employeeGuid: live.employeeGuid,
                  deviceId: _deviceIdForEmployee(live),
                  attendanceId: null, // Thêm mới nên không có ID cũ
                  requestDate: DateTime.now(),
                  correctionDate: selectedDate,
                  reason: reasonController.text.trim(),
                  correctionType: 'add',
                  requestedTime: DateFormat('HH:mm').format(requestedTime),
                  punchIndex: punchIndex,
                  newType: isIn ? 'CheckIn' : 'CheckOut',
                );

                Navigator.pop(dialogCtx);
                await _applyCorrectionRequest(request);
              },
              icon: Icon(widget.directApplyCorrections
                  ? Icons.check_circle
                  : Icons.send),
              label: Text(tr(widget.directApplyCorrections
                  ? 'Áp dụng ngay'
                  : 'Gửi yêu cầu')),
            ),
          ],
        ),
      ),
    );
  }

  /// Tạo phiếu phạt "Quên chấm công" theo mức phạt trong Thiết lập phạt.
  /// Dùng cho nút "Thêm công và phạt" khi bổ sung chấm công thủ công.
  Future<bool> _createForgotCheckPenaltyTicket({
    required String employeeId,
    required String employeeName,
    required DateTime violationDate,
  }) async {
    try {
      final api = ApiService();
      final settingsResult = await api.getPenaltySettings();
      // Chưa đọc được mức phạt thì nói vậy, đừng báo «chưa được cấu hình».
      if (!apiDone(settingsResult, failed: 'Không tạo được phiếu phạt')) return false;
      final amount = double.tryParse(
              (settingsResult['data']?['forgotCheckPenalty'] ?? 0)
                  .toString()) ??
          0;
      if (amount <= 0) {
        appNotification.showWarning(
            title: 'Không tạo được phiếu phạt',
            message: tr('Mức phạt "Quên chấm công" chưa được cấu hình (0đ). Vào Thiết lập SBOX › Mức phạt để đặt.'));
        return false;
      }

      final createResult = await api.createPenaltyTicket({
        'employeeId': employeeId,
        'type': 'ForgotCheck',
        'amount': amount,
        'violationDate': violationDate.toIso8601String(),
        'description':
            'Quên chấm công - bổ sung chấm công thủ công ($employeeName)',
      });
      if (createResult['isSuccess'] != true) {
        appNotification.showWarning(
            title: 'Không tạo được phiếu phạt',
            message: createResult['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        return false;
      }

      final ticketId = createResult['data']?['id']?.toString();
      final canApprovePenalty = mounted &&
          Provider.of<PermissionProvider>(context, listen: false)
              .canApprove('PenaltyTickets');
      if (ticketId != null && canApprovePenalty) {
        await approveNewPenalty(api, ticketId);
      }
      return true;
    } catch (e) {
      appNotification.showWarning(
          title: 'Không tạo được phiếu phạt', message: AppErrorUtils.userMessage(e));
      return false;
    }
  }

  /// Hiển thị dialog sửa/xóa chấm công
  void _showEditPunchDialog(_DailySummary summary, int punchIndex,
      DateTime currentTime, bool isIn, BuildContext hostContext) {
    final live = _liveSummaryForDetail(summary);
    if (!widget.allowCorrection) return;
    TimeOfDay selectedTime =
        TimeOfDay(hour: currentTime.hour, minute: currentTime.minute);
    final reasonController = TextEditingController();

    showDialog(
      context: hostContext,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => ScrollableAlertDialog(
          title: Row(
            children: [
              Icon(Icons.edit, color: Colors.orange),
              SizedBox(width: 8),
              Text(tr('Sửa/Xóa chấm công')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Thông tin nhân viên
                Card(
                  color: SboxColors.slate500.withValues(alpha: 0.1),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr('Nhân viên: ${live.employeeName}'),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        Text(tr('Mã NV: ${live.employeeCode}')),
                        Text(tr('Ngày: ${DateFormat('dd/MM/yyyy').format(live.date)}')),
                        Text(tr('Lần chấm: $punchIndex (${isIn ? "Vào" : "Ra"})')),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(tr('Giờ hiện tại: ')),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: (isIn ? SboxColors.okSwatch : Colors.red)
                                    .withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                tr(DateFormat('HH:mm').format(currentTime)),
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: isIn ? SboxColors.okSwatch : Colors.red,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Chọn giờ mới
                Text(tr('Sửa thành giờ mới:'),
                    style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: dialogCtx,
                      initialTime: selectedTime,
                    );
                    if (picked != null) {
                      setDialogState(() => selectedTime = picked);
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.orange),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(isIn ? Icons.login : Icons.logout,
                            color: isIn ? SboxColors.okSwatch : Colors.red),
                        const SizedBox(width: 8),
                        Text(
                          tr('${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}'),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        const Icon(Icons.access_time),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                ShiftTimeSuggestionChips(
                  suggestions: _suggestionsFor(live, isIn),
                  selected: selectedTime,
                  onPick: (sg) => setDialogState(() => selectedTime = sg.time),
                ),
                const SizedBox(height: 16),
                AttendanceCorrectionReasonField(
                  controller: reasonController,
                  kind: AttendanceCorrectionReasonKind.edit,
                  employeeName: live.employeeName,
                  employeeCode: live.employeeCode,
                  date: live.date,
                  originalTimeText: DateFormat('HH:mm').format(currentTime),
                  timeText:
                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}',
                  punchLabel: isIn ? 'Vào' : 'Ra',
                ),
              ],
            ),
          ),
          actions: [
            // Nút xóa
            TextButton.icon(
              onPressed: () {
                Navigator.pop(dialogCtx);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    _confirmDeletePunch(
                        live, punchIndex, currentTime, isIn, hostContext);
                  }
                });
              },
              icon: const Icon(Icons.delete, color: Colors.red),
              label: Text(tr('Xóa'), style: TextStyle(color: Colors.red)),
            ),
            // Dùng SizedBox thay cho Spacer trong AlertDialog actions
            const SizedBox(width: 16),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(tr('Hủy')),
            ),
            FilledButton.icon(
              onPressed: () async {
                if (reasonController.text.trim().isEmpty) {
                  appNotification.showWarning(
                      title: 'Chưa nhập lý do', message: 'Nhập lý do sửa giờ chấm công.');
                  return;
                }

                final requestedTime = DateTime(
                  live.date.year,
                  live.date.month,
                  live.date.day,
                  selectedTime.hour,
                  selectedTime.minute,
                );

                final punchRef = _attendancePunchRef(live, punchIndex);
                if (punchRef == null) {
                  appNotification.showError(
                    title: 'Không sửa được giờ chấm công',
                    message: 'Không tìm thấy giờ chấm này. Tải lại dữ liệu rồi thử lại.',
                  );
                  return;
                }

                final request = AttendanceCorrectionRequest(
                  id: DateTime.now().millisecondsSinceEpoch.toString(),
                  employeeName: live.employeeName,
                  employeeCode: live.employeeCode,
                  pin: punchRef.pin ?? live.pin,
                  employeeUserId: live.applicationUserId,
                  attendanceId: punchRef.id,
                  requestDate: DateTime.now(),
                  correctionDate: live.date,
                  reason: reasonController.text.trim(),
                  correctionType: 'edit',
                  requestedTime: DateFormat('HH:mm').format(requestedTime),
                  punchIndex: punchIndex,
                  originalTime: currentTime,
                  newType: isIn ? 'CheckIn' : 'CheckOut',
                );

                Navigator.pop(dialogCtx);
                await _applyCorrectionRequest(request);
              },
              icon: Icon(widget.directApplyCorrections
                  ? Icons.check_circle
                  : Icons.send),
              label: Text(tr(widget.directApplyCorrections
                  ? 'Áp dụng sửa'
                  : 'Gửi yêu cầu sửa')),
              style: FilledButton.styleFrom(backgroundColor: Colors.orange),
            ),
          ],
        ),
      ),
    );
  }

  /// Dialog xác nhận xóa chấm công
  Future<void> _confirmDeletePunch(
      _DailySummary summary,
      int punchIndex,
      DateTime currentTime,
      bool isIn,
      BuildContext hostContext) async {
    final live = _liveSummaryForDetail(summary);
    final reason = await showAttendanceDeleteConfirmDialog(
      context: hostContext,
      employeeName: live.employeeName,
      employeeCode: live.employeeCode,
      date: live.date,
      punchIndex: punchIndex,
      punchTime: currentTime,
      isIn: isIn,
      directApply: widget.directApplyCorrections,
    );
    if (reason == null || !mounted) return;

    final punchRef = _attendancePunchRef(live, punchIndex);
    if (punchRef == null) {
      appNotification.showError(
        title: 'Không xóa được giờ chấm công',
        message: 'Không tìm thấy giờ chấm này. Tải lại dữ liệu rồi thử lại.',
      );
      return;
    }

    final request = AttendanceCorrectionRequest(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      employeeName: live.employeeName,
      employeeCode: live.employeeCode,
      pin: punchRef.pin ?? live.pin,
      employeeUserId: live.applicationUserId,
      attendanceId: punchRef.id,
      requestDate: DateTime.now(),
      correctionDate: live.date,
      reason: reason,
      correctionType: 'delete',
      requestedTime: DateFormat('HH:mm').format(currentTime),
      punchIndex: punchIndex,
      originalTime: currentTime,
    );

    await _applyCorrectionRequest(request);
  }

  Widget _buildHoursBadge(double hours, Color color, {bool isBold = false}) {
    if (hours <= 0) {
      return Text(
        tr('-'),
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 12, color: SboxColors.slate500),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(_formatHours(hours)),
        textAlign: TextAlign.center,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _buildStatCard(
      String label, String value, Color color, IconData icon) {
    return Expanded(
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: SboxColors.isBoss ? SboxColors.iconOnBox : color, size: 18),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(tr(label),
                      style: TextStyle(color: SboxColors.slate600, fontSize: 10)),
                  const SizedBox(height: 2),
                  Text(tr(value),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: color)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DailySummary {
  final String employeeId;
  final String employeeName;
  final String employeeCode;
  final String? pin; // PIN/mã chấm công
  final String? applicationUserId;
  final String? employeeGuid;
  final DateTime date;
  final DateTime? punch1;
  final DateTime? punch2;
  final DateTime? punch3;
  final DateTime? punch4;
  final DateTime? punch5;
  final DateTime? punch6;
  final DateTime? punch7;
  final DateTime? punch8;
  final DateTime? punch9;
  final DateTime? punch10;
  // Lưu attendance IDs tương ứng với mỗi punch (để có thể xác định chính xác bản ghi)
  final String? punchId1;
  final String? punchId2;
  final String? punchId3;
  final String? punchId4;
  final String? punchId5;
  final String? punchId6;
  final String? punchId7;
  final String? punchId8;
  final String? punchId9;
  final String? punchId10;
  final double shift1Hours;
  final double shift2Hours;
  final double shift3Hours;
  final double shift4Hours;
  final double shift5Hours;
  final double totalHours;
  final int totalPunches; // Tổng số lần chấm công
  final double workCount; // Số công (đã nhân hệ số ngày lễ/ngày nghỉ nếu có)
  final double effectiveMultiplier; // 1.0 = bình thường, >1 = ngày lễ/nghỉ
  /// NV lương theo giờ — [workCount] luôn 0, hiển thị giờ thay cho công.
  final bool hourlyPay;
  final bool isHoliday;
  final bool isRestDay;
  final String branchName; // Tên chi nhánh (lookup từ employeesList)
  /// Chi nhánh / địa điểm thực tế chấm trong ngày (máy hoặc GPS).
  final String punchLocation;
  /// Dòng lấp thêm cho ngày không chấm (Vắng / Nghỉ phép / Nghỉ tuần…); null = ngày có giờ chấm.
  final AttendanceFillDayKind? fillKind;

  _DailySummary({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
    this.pin,
    this.applicationUserId,
    this.employeeGuid,
    required this.date,
    this.punch1,
    this.punch2,
    this.punch3,
    this.punch4,
    this.punch5,
    this.punch6,
    this.punch7,
    this.punch8,
    this.punch9,
    this.punch10,
    this.punchId1,
    this.punchId2,
    this.punchId3,
    this.punchId4,
    this.punchId5,
    this.punchId6,
    this.punchId7,
    this.punchId8,
    this.punchId9,
    this.punchId10,
    required this.shift1Hours,
    required this.shift2Hours,
    this.shift3Hours = 0,
    this.shift4Hours = 0,
    this.shift5Hours = 0,
    required this.totalHours,
    this.totalPunches = 0,
    this.workCount = 0,
    this.effectiveMultiplier = 1.0,
    this.hourlyPay = false,
    this.isHoliday = false,
    this.isRestDay = false,
    this.branchName = '',
    this.punchLocation = '',
    this.fillKind,
  });

  /// Nhãn ngày không chấm cho ô «Số công» (bảng, Excel, PNG); null = dòng có giờ chấm.
  String? get fillLabel => totalPunches == 0 ? fillKind?.label : null;

  // Lấy punch time theo index (1-10)
  DateTime? getPunch(int index) {
    switch (index) {
      case 1:
        return punch1;
      case 2:
        return punch2;
      case 3:
        return punch3;
      case 4:
        return punch4;
      case 5:
        return punch5;
      case 6:
        return punch6;
      case 7:
        return punch7;
      case 8:
        return punch8;
      case 9:
        return punch9;
      case 10:
        return punch10;
      default:
        return null;
    }
  }

  // Lấy attendance ID theo punch index (1-10)
  String? getPunchId(int index) {
    switch (index) {
      case 1:
        return punchId1;
      case 2:
        return punchId2;
      case 3:
        return punchId3;
      case 4:
        return punchId4;
      case 5:
        return punchId5;
      case 6:
        return punchId6;
      case 7:
        return punchId7;
      case 8:
        return punchId8;
      case 9:
        return punchId9;
      case 10:
        return punchId10;
      default:
        return null;
    }
  }

  // Lấy shift hours theo index (1-5)
  double getShiftHours(int index) {
    switch (index) {
      case 1:
        return shift1Hours;
      case 2:
        return shift2Hours;
      case 3:
        return shift3Hours;
      case 4:
        return shift4Hours;
      case 5:
        return shift5Hours;
      default:
        return 0;
    }
  }
}

class _EmployeePeriodTotals {
  final String employeeId;
  final String employeeName;
  final String employeeCode;
  double totalHours = 0;
  double totalWork = 0;
  int presentDays = 0;
  final List<double> _shiftHours = [0, 0, 0, 0, 0];

  _EmployeePeriodTotals({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
  });

  void add(_DailySummary s) {
    totalHours += s.totalHours;
    totalWork += s.workCount;
    if (s.totalPunches > 0) presentDays++;
    _shiftHours[0] += s.shift1Hours;
    _shiftHours[1] += s.shift2Hours;
    _shiftHours[2] += s.shift3Hours;
    _shiftHours[3] += s.shift4Hours;
    _shiftHours[4] += s.shift5Hours;
  }

  double shiftAt(int index) {
    if (index < 1 || index > 5) return 0;
    return _shiftHours[index - 1];
  }
}

/// Tổng một NV trong kỳ (danh sách mobile, ô KPI bấm được).
class _EmpAgg {
  _EmpAgg({
    required this.id,
    required this.name,
    required this.code,
    required this.branch,
    required this.hourly,
  });

  final String id;
  final String name;
  final String code;
  final String branch;
  final bool hourly;
  double hours = 0;
  double work = 0;
  double travel = 0;
  int presentDays = 0;
  int leaveDays = 0;
  int expected = 0;
  final List<DateTime> absentDays = [];
  final List<DateTime> missingDays = [];
  final List<(DateTime, AttendanceDayState)> dayStates = [];
  final Map<DateTime, _DailySummary> byDay = {};
}

class _EmployeeOption {
  final String id;
  final String name;
  final String code;
  _EmployeeOption({required this.id, required this.name, required this.code});
}
