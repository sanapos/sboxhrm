import '../../widgets/attendance/punch_cells.dart';
import '../../utils/app_error_utils.dart';
import '../../utils/vietnamese_font.dart';
import '../../widgets/attendance/shift_punch_slots_dialog.dart';
import '../../utils/export_permission_guard.dart';
import '../../widgets/attendance/attendance_day_strip.dart';
import '../../widgets/attendance/attendance_people_sheet.dart';
import '../../widgets/attendance/attendance_employee_list.dart';
import '../../widgets/attendance/attendance_day_view.dart';
import 'dart:convert';
import 'dart:math' as math;
// ignore_for_file: unused_element
import '../../utils/file_saver.dart' as file_saver;
import '../../utils/web_canvas.dart' as web_canvas;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import '../../widgets/app_scroll_safe.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import 'package:excel/excel.dart' as excel_lib;
import 'package:provider/provider.dart';
import '../../utils/excel_report_builder.dart';
import '../../widgets/pinned_box_header_delegate.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../utils/attendance_correction_privilege.dart';
import '../../models/attendance.dart';
import '../../models/device.dart';
import '../../services/api_service.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/hrm_collapsible_overview.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/attendance_correction_reason_field.dart';
import '../../widgets/attendance_delete_confirm_dialog.dart';
import '../../utils/attendance_date_range_presets.dart';
import '../../utils/attendance_leave_lookup.dart';
import '../../utils/attendance_day_scope.dart';
import '../../utils/attendance_punch_slots.dart';
import '../../utils/absence_day_actions.dart';
import '../../utils/new_penalty.dart';
import '../../widgets/api_action.dart';
import '../../utils/attendance_correction_submit.dart';
import '../../utils/attendance_record_resolver.dart';
import '../../utils/attendance_correction_dates.dart';
import '../../utils/attendance_viewport_preserve.dart';
import '../../utils/shift_records_calculator.dart';
import '../../utils/paid_leave_schedule_utils.dart';
import '../../utils/travel_hours_load_utils.dart';
import '../../utils/travel_salary_utils.dart';
import '../../utils/punch_location_utils.dart';
import '../../utils/branch_filter_helper.dart';
import '../../widgets/travel_day_slips_sheet.dart';
import '../../utils/mobile_attendance_vertical_layout.dart';
import '../../widgets/synced_scroll_list_view.dart'
    show SyncedScrollListView, linkHorizontalScrollControllers;
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/report_column_picker.dart';
import '../../widgets/sbox/sbox_table.dart';
import '../../widgets/sbox/sbox_report.dart';
import '../../widgets/sbox/sbox_charts.dart';
import '../../widgets/reports/report_breakdown_sheet.dart';
import '../../utils/employee_label.dart';
class AttendanceByShiftTab extends StatefulWidget {
  final List<Attendance> attendances;
  final List<Device> devices;
  final DateTime fromDate;
  final DateTime toDate;
  final List<Map<String, dynamic>> shiftTemplates;
  final List<Map<String, dynamic>> shiftSalaryLevels;
  final List<Map<String, dynamic>> salaryProfiles;
  final Map<String, dynamic>? storeSalarySettings;
  final List<dynamic> holidays;
  final int dayEndHour;
  final int dayEndMinute;
  final double minHoursForWorkDay;
  final bool decimalWorkDayEnabled;
  final double standardWorkHours;
  final List<dynamic> approvedLeaves;
  final List<Map<String, dynamic>>? employeesList;
  /// Danh sách chi nhánh — dùng để gán GPS / vị trí máy vào tên chi nhánh.
  final List<Map<String, dynamic>>? branches;
  final VoidCallback? onDataChanged;
  final List<Widget>? mobileLeadingSections;
  final void Function(String preset)? onDateRangeChanged;

  /// Chọn khoảng ngày tùy ý (preset «custom») → cha tải lại log [from]–[to].
  final void Function(DateTime from, DateTime to)? onCustomRangeChanged;

  /// Preset đang tải ở màn cha — giữ đồng bộ khi tab bị recreate sau loading.
  final String? dateRangePreset;

  /// Nếu false, ẩn nút thêm/sửa giờ chấm công.
  final bool allowCorrection;

  /// Admin / có quyền duyệt → backend tự động duyệt khi lưu.
  final bool directApplyCorrections;

  final Map<String, double> travelHoursByEmployeeKey;
  final Map<String, double> travelHoursByEmployeeDateKey;
  final Set<String> travelEligibleEmployeeKeys;

  /// Lịch làm việc (WorkSchedule) trong kỳ — dùng khi paidLeaveType=schedule.
  final List<Map<String, dynamic>> workSchedules;

  /// Bộ lọc chi nhánh / phòng ban đang chọn ở màn ngoài (ghi vào dòng «Bộ lọc» của file xuất).
  final String? orgFilterLabel;

  /// Thiết lập lần chấm theo ca đã có sẵn; null = tab tự tải từ máy chủ.
  final Map<String, List<int>>? initialPunchSlots;

  const AttendanceByShiftTab({
    super.key,
    required this.attendances,
    required this.devices,
    required this.fromDate,
    required this.toDate,
    this.shiftTemplates = const [],
    this.shiftSalaryLevels = const [],
    this.salaryProfiles = const [],
    this.storeSalarySettings,
    this.holidays = const [],
    this.dayEndHour = 0,
    this.dayEndMinute = 0,
    this.minHoursForWorkDay = 0,
    this.decimalWorkDayEnabled = false,
    this.standardWorkHours = 8,
    this.approvedLeaves = const [],
    this.employeesList,
    this.branches,
    this.onDataChanged,
    this.mobileLeadingSections,
    this.onDateRangeChanged,
    this.onCustomRangeChanged,
    this.dateRangePreset,
    this.allowCorrection = true,
    this.directApplyCorrections = false,
    this.travelHoursByEmployeeKey = const {},
    this.travelHoursByEmployeeDateKey = const {},
    this.travelEligibleEmployeeKeys = const {},
    this.workSchedules = const [],
    this.orgFilterLabel,
    this.initialPunchSlots,
  });

  @override
  State<AttendanceByShiftTab> createState() => _AttendanceByShiftTabState();
}

class _AttendanceByShiftTabState extends State<AttendanceByShiftTab> {
  late String _selectedPreset;
  Set<String> _selectedEmployeeIds = {};
  // 'all' | 'valid' | 'late' | 'early' | 'late_early' | 'missing' | 'complete' | 'ot'
  String _shiftFilter = 'all';
  AttendanceDayScope _dayScope = AttendanceDayScope.allDays;
  static const _dayScopePrefKey = 'attendance_by_shift_day_scope_v1';
  AttendancePunchLayout _punchLayout = AttendancePunchLayout.ordered;
  static const _punchLayoutPrefKey = 'attendance_by_shift_punch_layout_v1';
  /// Cách xếp giờ chấm từng dòng (theo đối tượng dòng — dữ liệu tải lại là dòng mới); làm mới khi đổi cách xếp.
  Expando<(ShiftPunchColumns?,)> _slotLayoutCache = Expando();
  /// Thiết lập của cửa hàng: ca nào nằm ở lần chấm nào. Rỗng = chưa thiết lập.
  late Map<String, List<int>> _punchSlots = widget.initialPunchSlots ?? const {};
  // Mở màn: bộ lọc thu gọn thành một dòng tóm tắt (ô số liệu vẫn hiện).
  bool _showOverviewPanel = false;

  // Sorting
  final bool _sortAscending = false;
  int _rowsPerPage = 50;
  int _currentPage = 0;
  bool _isExporting = false;

  // Memoization cache for _shiftData (O(n) grouping + shift matching)
  List<_DailyShiftRecord>? _cachedShiftData;
  int? _cachedShiftFp;

  final ScrollController _listScrollController = ScrollController();
  final ScrollController _desktopTableHScrollHeader = ScrollController();
  final ScrollController _desktopTableHScrollBody = ScrollController();
  final AttendanceViewportPreserve _viewportPreserve =
      AttendanceViewportPreserve();
  bool _desktopScrollLinked = false;

  static const _tableInnerScrollPhysics = ClampingScrollPhysics(
    parent: AlwaysScrollableScrollPhysics(),
  );

  void _ensureDesktopTableScrollLinked() {
    if (_desktopScrollLinked) return;
    _desktopScrollLinked = true;
    linkHorizontalScrollControllers(
      _desktopTableHScrollHeader,
      _desktopTableHScrollBody,
    );
  }

  double _tableBodyViewportHeight(BuildContext context) {
    final mq = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final reserved = pad.top + pad.bottom + 240;
    return (mq.height - reserved).clamp(260.0, 520.0);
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

  // Cached lookup maps built from props
  Map<String, String> _employeeCodeToGuid = {};
  Map<String, List<String>> _employeeGuidToShiftTemplateIds = {};
  Map<String, Map<String, dynamic>> _shiftTemplateMap = {};
  Map<String, int> _employeeGuidToShiftsPerDay = {};
  // Rest day & holiday coefficient maps
  Map<String, String> _employeeCodeToWeeklyOffDays =
      {}; // empCode → 'Sunday' | 'Saturday,Sunday' etc.
  Map<String, String> _employeeCodeToPaidLeaveType = {};
  Map<String, double> _employeeCodeToHolidayMultiplier =
      {}; // empCode → 2.0 (x2) etc.
  Map<String, int> _employeeCodeToHolidayOvertimeType =
      {}; // empCode → 0=fixed, 1=legal coefficient
  Set<String> _scheduleDayOffKeys = {};
  Set<String> _scheduleWorkDayKeys = {};
  Set<String> _employeesWithSchedule = {};
  // Mã NV / GUID / PIN → loại lương (0 = giờ, 1 = tháng, 2 = ngày, 3 = ca).
  Map<String, int> _employeeCodeToRateType = {};
  // Mobile: danh sách NV — tìm / sắp / lọc.
  final TextEditingController _mobileSearchCtrl = TextEditingController();
  String _mobileQuery = '';
  String _mobileSort = 'issue';
  String _mobileFilter = 'all';
  int? _shiftAggFp;
  List<_ShiftEmpAgg>? _shiftAggCache;
  // Mobile: «Theo ngày» (null = tự chọn: kỳ 1 ngày → theo ngày).
  bool? _mobileByDay;
  DateTime? _mobileDay;
  String _dayChip = 'all';
  final ScrollController _dayStripCtrl = ScrollController();
  // Mobile: biểu đồ thu gọn mặc định — danh sách lên gần đầu trang.
  bool _showMobileCharts = false;

  bool get _showTravelColumns => isTravelFeatureVisible(
        storeSalarySettings: widget.storeSalarySettings,
        salaryProfiles: widget.salaryProfiles,
      );

  bool get _showPunchBranchColumn =>
      BranchFilterHelper.hasMultipleBranches(widget.branches);

  int get _excelPunchStartCol => _showPunchBranchColumn ? 4 : 3;

  /// Cột bảng trên màn hình / file Excel (ẩn hiện + thứ tự, nhớ theo máy).
  static const _colPrefKey = 'attendance_by_shift_cols_v1';
  static const _excelColPrefKey = 'attendance_by_shift_excel_cols_v1';
  static const _columnDefs = <ReportColumnDef>[
    ReportColumnDef('stt', 'STT', locked: true),
    ReportColumnDef('name', 'Tên nhân viên'),
    ReportColumnDef('code', 'Mã nhân viên'),
    ReportColumnDef('dept', 'Phòng ban', defaultVisible: false),
    ReportColumnDef('weekday', 'Thứ'),
    ReportColumnDef('date', 'Ngày', locked: true),
    ReportColumnDef('branch', 'Chi nhánh chấm', hint: '(khi có nhiều chi nhánh)'),
    ReportColumnDef('punch', 'Giờ chấm', hint: '(Lần 1, Lần 2…)'),
    ReportColumnDef('late', 'Đi trễ'),
    ReportColumnDef('early', 'Về sớm'),
    ReportColumnDef('overtime', 'Tăng ca'),
    ReportColumnDef('total', 'Tổng giờ'),
    ReportColumnDef('travel', 'Đi đường', hint: '(khi bật lương đi đường)'),
    ReportColumnDef('decimal', 'Giờ thập phân'),
    ReportColumnDef('work', 'Công'),
    ReportColumnDef('shiftName', 'Tên ca'),
    ReportColumnDef('status', 'Trạng thái'),
  ];

  /// Excel: mỗi nhân viên một khối đã có tên / mã / phòng ban ở phần đầu → mặc định ẩn 3 cột này.
  static const _excelColumnDefs = <ReportColumnDef>[
    ReportColumnDef('stt', 'STT', locked: true),
    ReportColumnDef('name', 'Tên nhân viên', defaultVisible: false),
    ReportColumnDef('code', 'Mã nhân viên', defaultVisible: false),
    ReportColumnDef('dept', 'Phòng ban', defaultVisible: false),
    ReportColumnDef('weekday', 'Thứ'),
    ReportColumnDef('date', 'Ngày', locked: true),
    ReportColumnDef('branch', 'Chi nhánh chấm', hint: '(khi có nhiều chi nhánh)'),
    ReportColumnDef('punch', 'Giờ chấm', hint: '(Lần 1, Lần 2…)'),
    ReportColumnDef('late', 'Đi trễ'),
    ReportColumnDef('early', 'Về sớm'),
    ReportColumnDef('overtime', 'Tăng ca'),
    ReportColumnDef('total', 'Tổng giờ'),
    ReportColumnDef('travel', 'Đi đường', hint: '(khi bật lương đi đường)'),
    ReportColumnDef('decimal', 'Giờ thập phân'),
    ReportColumnDef('work', 'Công'),
    ReportColumnDef('shiftName', 'Tên ca'),
    ReportColumnDef('status', 'Trạng thái'),
  ];
  ReportColumnLayout _colLayout = ReportColumnLayout.defaults(_columnDefs);

  /// Khóa cột của từng ô theo thứ tự gốc của bảng (trước khi sắp theo [_colLayout]).
  List<String> _shiftCellKeys(int punchCols) => [
        'stt', 'name', 'code', 'dept', 'weekday', 'date',
        if (_showPunchBranchColumn) 'branch',
        for (var i = 0; i < punchCols; i++) 'punch',
        'late', 'early', 'overtime', 'total',
        if (_showTravelColumns) 'travel',
        'decimal', 'work', 'shiftName', 'status',
      ];

  /// Ô của một dòng (thứ tự gốc) → đúng cột đang hiện, đúng thứ tự người dùng chọn.
  List<T> _projectCells<T>(List<T> cells, int punchCols) =>
      projectReportColumns(cells, _shiftCellKeys(punchCols), _colLayout.visibleOrder);

  String _departmentOfInfo(Map<String, dynamic>? info) =>
      info?['department']?.toString() ?? info?['departmentName']?.toString() ?? '';

  /// Nút «Chọn cột» — áp cho bảng trên màn hình.
  Future<void> showColumnPicker() async {
    final r = await showReportColumnPicker(
      context,
      title: 'Chọn cột hiển thị',
      defs: _columnDefs,
      initial: _colLayout,
    );
    if (r == null || !mounted) return;
    setState(() => _colLayout = r.layout);
    await ReportColumnPrefs.save(_colPrefKey, r.layout);
  }

  /// Hàng đang rê chuột trên bảng máy tính.
  final ValueNotifier<String?> _hoveredRow = ValueNotifier<String?>(null);

  /// Dấu «đã sửa tay» theo attendanceId.
  Map<String, Map<String, dynamic>> _editMarks = {};

  Future<void> _loadPunchSlots() async {
    try {
      final r = await ApiService().getAppSetting(AttendancePunchSlots.settingKey);
      if (!mounted || r['isSuccess'] != true) return;
      final data = r['data'];
      final slots = AttendancePunchSlots.parse(data is Map ? data['value']?.toString() : null);
      if (slots.isEmpty) return;
      setState(() {
        _punchSlots = slots;
        _slotLayoutCache = Expando();
      });
    } catch (_) {}
  }

  /// Mọi mẫu ca của cửa hàng, xếp theo giờ bắt đầu.
  List<PunchSlotShift> _punchSlotShifts() {
    final templates = _shiftTemplateMap.entries.toList()
      ..sort((a, b) => _parseTimeSpanToMinutes(a.value['startTime']?.toString())
          .compareTo(_parseTimeSpanToMinutes(b.value['startTime']?.toString())));
    return [
      for (final e in templates)
        (id: e.key, name: e.value['name']?.toString() ?? '', halves: _dailySlotsOf([e.value])),
    ];
  }

  bool get _canEditPunchSlots {
    try {
      final perm = Provider.of<PermissionProvider>(context, listen: false);
      return perm.canEdit('SystemSettings') || perm.canEdit('SalarySettings');
    } catch (_) {
      return false;
    }
  }

  Future<void> _openPunchSlotsDialog() async {
    final shifts = _punchSlotShifts();
    if (shifts.isEmpty) {
      NotificationOverlayManager().showError(title: tr('Chưa có ca'), message: tr('Cửa hàng chưa có mẫu ca nào.'));
      return;
    }
    final picked = await showShiftPunchSlotsDialog(context, shifts: shifts, saved: _punchSlots);
    if (picked == null || !mounted) return;
    final r = await ApiService().upsertAppSetting(
      key: AttendancePunchSlots.settingKey,
      value: AttendancePunchSlots.encode(picked),
      description: 'Lần chấm của từng ca khi xếp giờ chấm theo ca',
      group: 'Attendance',
      dataType: 'json',
    );
    if (!mounted) return;
    if (r['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: tr('Chưa lưu được'),
        message: tr(r['message']?.toString() ?? 'Không lưu được thiết lập lần chấm.'),
      );
      return;
    }
    setState(() {
      _punchSlots = picked;
      _slotLayoutCache = Expando();
    });
    NotificationOverlayManager().showSuccess(title: tr('Đã lưu'), message: tr('Đã lưu thiết lập lần chấm theo ca.'));
  }

  int _editMarksGen = 0;

  Future<void> _loadEditMarks() async {
    // Đổi kỳ liên tục: chỉ nhận kết quả của lần gọi mới nhất (lần cũ về sau không ghi đè).
    final gen = ++_editMarksGen;
    try {
      final r = await ApiService().getAttendanceEditMarks(widget.fromDate, widget.toDate);
      if (!mounted || gen != _editMarksGen || r['isSuccess'] != true) return;
      final list = r['data'] as List? ?? const [];
      setState(() {
        _editMarks = {
          for (final x in list)
            if (x is Map && x['attendanceId'] != null)
              x['attendanceId'].toString().toLowerCase(): Map<String, dynamic>.from(x),
        };
      });
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _selectedPreset = widget.dateRangePreset ?? 'month';
    _buildLookupMaps();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadEditMarks());
    if (widget.initialPunchSlots == null) _loadPunchSlots();
    ReportColumnPrefs.load(_colPrefKey, _columnDefs).then((l) {
      if (mounted) setState(() => _colLayout = l);
    });
    AttendanceDayScope.load(_dayScopePrefKey).then((v) {
      if (mounted && v != _dayScope) setState(() => _dayScope = v);
    });
    AttendancePunchLayout.load(_punchLayoutPrefKey).then((v) {
      if (mounted && v != _punchLayout) {
        setState(() {
          _punchLayout = v;
          _slotLayoutCache = Expando();
        });
      }
    });
  }

  void _notifyDataChanged() {
    _viewportPreserve.capture(listScroll: _listScrollController);
    widget.onDataChanged?.call();
    _loadEditMarks();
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

  bool _recordMatchesShiftStatusFilter(_DailyShiftRecord r) {
    switch (_shiftFilter) {
      case 'valid':
        return r.status == 'Hợp lệ';
      case 'late':
        return r.lateMinutes > 0;
      case 'early':
        return r.earlyMinutes > 0;
      case 'late_early':
        return r.lateMinutes > 0 && r.earlyMinutes > 0;
      case 'ot':
        return r.overtimeMinutes > 0;
      case 'missing':
        if (!attendanceFillMatchesMissingFilter(r.fillKind)) return false;
        return _statusHasMissingPunch(r.status) ||
            r.punchTimes.isEmpty ||
            r.punchTimes.length % 2 != 0;
      case 'complete':
        return !_statusHasMissingPunch(r.status) &&
            r.punchTimes.length >= 2 &&
            r.punchTimes.length % 2 == 0;
      default:
        return true;
    }
  }

  String _shiftStatusFilterLabel() {
    switch (_shiftFilter) {
      case 'valid':
        return 'Hợp lệ';
      case 'late':
        return 'Đi trễ';
      case 'early':
        return 'Về sớm';
      case 'late_early':
        return 'Đi trễ & Về sớm';
      case 'ot':
        return 'Tăng ca';
      case 'missing':
        return 'Thiếu chấm';
      case 'complete':
        return 'Đủ chấm công';
      default:
        return 'Tất cả trạng thái';
    }
  }

  int get _shiftFp => Object.hash(
        _selectedPreset,
        widget.dateRangePreset,
        widget.fromDate.millisecondsSinceEpoch,
        widget.toDate.millisecondsSinceEpoch,
        Object.hashAll(_selectedEmployeeIds),
        _shiftFilter,
        _dayScope,
        _sortAscending,
        identityHashCode(widget.attendances),
        widget.shiftTemplates.length,
        widget.salaryProfiles.length,
        widget.holidays.length,
        // Đổi phòng ban / chi nhánh cùng số NV: danh sách mới → phải tính lại dòng lấp «Vắng».
        identityHashCode(widget.employeesList),
        identityHashCode(widget.approvedLeaves),
        identityHashCode(widget.holidays),
        widget.employeesList?.length,
        widget.approvedLeaves.length,
        widget.workSchedules.length,
      );

  @override
  void didUpdateWidget(covariant AttendanceByShiftTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final preset = widget.dateRangePreset;
    if (preset != null &&
        preset != _selectedPreset &&
        preset != oldWidget.dateRangePreset) {
      _selectedPreset = preset;
      _cachedShiftData = null;
      _currentPage = 0;
    }
    if (oldWidget.fromDate != widget.fromDate ||
        oldWidget.toDate != widget.toDate) {
      _cachedShiftData = null;
      _loadEditMarks();
    }
    // Đổi chi nhánh / phòng ban: bỏ NV đã chọn không còn trong phạm vi mới — nếu không ô lọc vẫn ghi
    // «N nhân viên đã chọn» mà bảng trống.
    if (oldWidget.orgFilterLabel != widget.orgFilterLabel &&
        _selectedEmployeeIds.isNotEmpty) {
      final valid = _allEmployees.map((e) => e.id).toSet();
      _selectedEmployeeIds = _selectedEmployeeIds.where(valid.contains).toSet();
      _cachedShiftData = null;
      _currentPage = 0;
    }
    if (oldWidget.shiftTemplates != widget.shiftTemplates ||
        oldWidget.shiftSalaryLevels != widget.shiftSalaryLevels ||
        oldWidget.salaryProfiles != widget.salaryProfiles ||
        oldWidget.workSchedules != widget.workSchedules) {
      _buildLookupMaps(); // already nulls _cachedShiftData
    } else if (oldWidget.attendances != widget.attendances ||
        oldWidget.holidays != widget.holidays) {
      _cachedShiftData = null;
      _viewportPreserve.restore(listScroll: _listScrollController);
    }
  }

  void _buildLookupMaps() {
    _cachedShiftData = null; // lookup maps changed → results invalid
    // Build shift template map: shiftTemplateId → template data
    _shiftTemplateMap = {};
    for (final st in widget.shiftTemplates) {
      final id = st['id']?.toString() ?? '';
      if (id.isNotEmpty) _shiftTemplateMap[id] = st;
    }

    // Build a normalized shift name → templateId map for resolving names from
    // salary profile descriptions (e.g. "shifts:Ca sáng, Ca chiều")
    String normalizeShiftName(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    final Map<String, String> shiftNameToId = {};
    for (final st in widget.shiftTemplates) {
      final id = st['id']?.toString() ?? '';
      final name = st['name']?.toString() ?? '';
      if (id.isNotEmpty && name.isNotEmpty) {
        shiftNameToId[normalizeShiftName(name)] = id;
      }
    }

    // Parse "k1:v1|k2:v2" description format used by salary profile UI
    String parseDescField(String? description, String key) {
      if (description == null || description.isEmpty) return '';
      for (final part in description.split('|')) {
        final idx = part.indexOf(':');
        if (idx <= 0) continue;
        if (part.substring(0, idx).trim() == key) {
          return part.substring(idx + 1).trim();
        }
      }
      return '';
    }

    // Build employeeCode → employeeGuid and employeeGuid → shiftsPerDay from salary profiles.
    // Also extract assigned shift names from profile description and map them to templateIds.
    _employeeCodeToGuid = {};
    _employeeGuidToShiftsPerDay = {};
    _employeeCodeToWeeklyOffDays = {};
    _employeeCodeToPaidLeaveType = {};
    _employeeCodeToHolidayMultiplier = {};
    _employeeCodeToHolidayOvertimeType = {};
    _employeeGuidToShiftTemplateIds = {};
    _employeeCodeToRateType = {};
    for (final profile in widget.salaryProfiles) {
      // Máy chủ / bộ nhớ đệm có thể trả số dạng double hoặc chuỗi — «as int?» ném lỗi làm vỡ màn.
      final shiftsPerDay = (profile['shiftsPerDay'] is num)
          ? (profile['shiftsPerDay'] as num).toInt()
          : int.tryParse('${profile['shiftsPerDay'] ?? ''}') ?? 1;
      final rateType = _parseRateType(profile['rateType']);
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
      final holidayMultiplier = profile['holidayMultiplier'] is num
          ? (profile['holidayMultiplier'] as num).toDouble()
          : double.tryParse('${profile['holidayMultiplier'] ?? ''}') ?? 2.0;
      final holidayOvertimeType = profile['holidayOvertimeType'] is num
          ? (profile['holidayOvertimeType'] as num).toInt()
          : int.tryParse('${profile['holidayOvertimeType'] ?? ''}') ?? 1;

      // Resolve shift names from profile description → list of templateIds
      final shiftsStr =
          parseDescField(profile['description']?.toString(), 'shifts');
      final List<String> profileShiftIds = [];
      if (shiftsStr.isNotEmpty) {
        for (final raw in shiftsStr.split(',')) {
          final norm = normalizeShiftName(raw);
          if (norm.isEmpty) continue;
          final id = shiftNameToId[norm];
          if (id != null && !profileShiftIds.contains(id)) {
            profileShiftIds.add(id);
          }
        }
      }

      final employees = profile['employees'] as List? ?? [];
      for (final emp in employees) {
        if (emp is Map<String, dynamic>) {
          final guid = emp['id']?.toString() ?? '';
          final code = emp['employeeCode']?.toString() ?? '';
          if (guid.isNotEmpty && code.isNotEmpty) {
            _employeeCodeToGuid[code] = guid;
            _employeeGuidToShiftsPerDay[guid] = shiftsPerDay;
            _employeeCodeToWeeklyOffDays[code] = weeklyOffDays;
            _employeeCodeToPaidLeaveType[code] = paidLeaveType;
            _employeeCodeToPaidLeaveType[guid] = paidLeaveType;
            _employeeCodeToHolidayMultiplier[code] = holidayMultiplier;
            _employeeCodeToHolidayOvertimeType[code] = holidayOvertimeType;
            _employeeCodeToRateType[code] = rateType;
            _employeeCodeToRateType[guid] = rateType;
            if (profileShiftIds.isNotEmpty) {
              final list =
                  _employeeGuidToShiftTemplateIds.putIfAbsent(guid, () => []);
              for (final id in profileShiftIds) {
                if (!list.contains(id)) list.add(id);
              }
            }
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
    for (final emp in widget.employeesList ?? const <Map<String, dynamic>>[]) {
      final code = emp['employeeCode']?.toString() ?? '';
      final pin = emp['pin']?.toString() ?? '';
      final rate = _employeeCodeToRateType[code];
      if (pin.isNotEmpty && rate != null) _employeeCodeToRateType.putIfAbsent(pin, () => rate);
    }

    // Merge in legacy assignments from ShiftSalaryLevels (kept as a fallback
    // source so older configurations still resolve correctly).
    for (final ssl in widget.shiftSalaryLevels) {
      final shiftTemplateId = ssl['shiftTemplateId']?.toString() ?? '';
      if (shiftTemplateId.isEmpty) continue;
      final employeeIdsRaw = ssl['employeeIds'];
      List<String> empIds = [];
      if (employeeIdsRaw is String && employeeIdsRaw.isNotEmpty) {
        try {
          final parsed = json.decode(employeeIdsRaw);
          if (parsed is List) {
            empIds = parsed.map((e) => e.toString()).toList();
          }
        } catch (_) {}
      } else if (employeeIdsRaw is List) {
        empIds = employeeIdsRaw.map((e) => e.toString()).toList();
      }
      for (final empGuid in empIds) {
        _employeeGuidToShiftTemplateIds.putIfAbsent(empGuid, () => []);
        if (!_employeeGuidToShiftTemplateIds[empGuid]!
            .contains(shiftTemplateId)) {
          _employeeGuidToShiftTemplateIds[empGuid]!.add(shiftTemplateId);
        }
      }
    }
  }

  /// Parse TimeSpan string "HH:mm:ss" to minutes since midnight
  int _parseTimeSpanToMinutes(String? timeStr) {
    if (timeStr == null || timeStr.isEmpty) return 0;
    final parts = timeStr.split(':');
    if (parts.length < 2) return 0;
    // tryParse: giờ lạ («1.07:00:00», rỗng…) trước đây ném FormatException làm vỡ cả màn.
    final h = int.tryParse(parts[0].trim()) ?? 0;
    final m = int.tryParse(parts[1].trim()) ?? 0;
    return h * 60 + m;
  }

  /// Convert DateTime to minutes since midnight
  int _dateTimeToMinutes(DateTime dt) {
    return dt.hour * 60 + dt.minute;
  }

  /// Find the best matching shift for a punch pair among assigned templates.
  Map<String, dynamic>? _findMatchingShift(
    int punchInMinutes,
    List<String> assignedShiftIds, {
    int? punchOutMinutes,
    Set<String> usedShiftIds = const {},
    int pairIndex = 0,
  }) {
    if (assignedShiftIds.isEmpty) return null;
    return findBestMatchingShift(
      punchInMinutes: punchInMinutes,
      punchOutMinutes: punchOutMinutes,
      candidateIds: assignedShiftIds,
      shiftTemplateMap: _shiftTemplateMap,
      usedShiftIds: usedShiftIds,
      pairIndex: pairIndex,
    );
  }

  void _addMissingPunchHint(
    List<_MissingPunchHint> hints,
    _MissingPunchHint hint,
  ) {
    final exists = hints.any((h) =>
        h.shiftName == hint.shiftName && h.isCheckIn == hint.isCheckIn);
    if (!exists) hints.add(hint);
  }

  Map<String, dynamic>? _shiftTemplateForName(String name) {
    final key = name.toLowerCase().trim();
    for (final st in _shiftTemplateMap.values) {
      final n = (st['name']?.toString() ?? '').toLowerCase().trim();
      if (n == key || key.contains(n) || n.contains(key)) return st;
    }
    return null;
  }

  void _enrichMissingPunchHints({
    required List<_MissingPunchHint> hints,
    required bool hasMissingPunch,
    required List<String> missingOutShiftNames,
    required List<DateTime> punchTimes,
    required List<String> candidateIds,
    required int shiftsPerDay,
  }) {
    if (!hasMissingPunch) return;

    for (final name in missingOutShiftNames) {
      final st = _shiftTemplateForName(name);
      if (st != null) {
        final endMin = _parseTimeSpanToMinutes(st['endTime']?.toString());
        _addMissingPunchHint(
          hints,
          _MissingPunchHint(
            shiftName: st['name']?.toString() ?? name,
            isCheckIn: false,
            suggestedTime:
                TimeOfDay(hour: endMin ~/ 60, minute: endMin % 60),
          ),
        );
      }
    }

    if (punchTimes.isEmpty && hints.isEmpty && candidateIds.isNotEmpty) {
      final ordered = candidateIds.toList()
        ..sort((a, b) {
          final sa = _parseTimeSpanToMinutes(
              _shiftTemplateMap[a]?['startTime']?.toString());
          final sb = _parseTimeSpanToMinutes(
              _shiftTemplateMap[b]?['startTime']?.toString());
          return sa.compareTo(sb);
        });
      final limit = shiftsPerDay.clamp(1, ordered.length);
      for (var i = 0; i < limit; i++) {
        final st = _shiftTemplateMap[ordered[i]];
        if (st == null) continue;
        final startMin = _parseTimeSpanToMinutes(st['startTime']?.toString());
        _addMissingPunchHint(
          hints,
          _MissingPunchHint(
            shiftName: st['name']?.toString() ?? 'Ca ${i + 1}',
            isCheckIn: true,
            suggestedTime:
                TimeOfDay(hour: startMin ~/ 60, minute: startMin % 60),
          ),
        );
      }
    }

    if (punchTimes.length.isOdd && hints.isEmpty) {
      final isIn = punchTimes.length.isEven;
      final last = punchTimes.last;
      _addMissingPunchHint(
        hints,
        _MissingPunchHint(
          shiftName: 'Ca hiện tại',
          isCheckIn: isIn,
          suggestedTime: TimeOfDay(hour: last.hour, minute: last.minute),
        ),
      );
    }
  }

  bool _statusHasMissingPunch(String status) =>
      status.contains('Thiếu chấm') ||
      status.contains('Thiếu ra') ||
      status.contains('Thiếu vào') ||
      status == AttendanceFillDayKind.absent.label ||
      status == AttendanceFillDayKind.notYet.label;

  void _onMissingStatusTap(_DailyShiftRecord record) {
    if (!widget.allowCorrection) return;
    if (!_statusHasMissingPunch(record.status)) return;

    if (record.punchTimes.isEmpty) {
      _showManualPunchDialog(record, isIn: true);
      return;
    }

    if (record.missingPunchHints.isEmpty) {
      _showManualPunchDialog(record);
      return;
    }
    if (record.missingPunchHints.length == 1) {
      final h = record.missingPunchHints.first;
      _showManualPunchDialog(
        record,
        isIn: h.isCheckIn,
        initialTime: h.suggestedTime,
        initialReason:
            'Bổ sung chấm ${h.isCheckIn ? "vào" : "ra"} ca ${h.shiftName}',
        shiftContextLabel: h.shiftName,
      );
      return;
    }
    _showMissingPunchQuickAddDialog(record);
  }

  void _showMissingPunchQuickAddDialog(_DailyShiftRecord record) {
    if (!widget.allowCorrection) return;
    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Row(
          children: [
            Icon(Icons.playlist_add, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(child: Text(tr('Bổ sung chấm công thiếu'))),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${record.employeeName} · ${DateFormat('dd/MM/yyyy').format(record.date)}',
                style: const TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                tr(record.status),
                style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
              ),
              const SizedBox(height: 16),
              Text(tr('Chọn gợi ý để thêm nhanh:'),
                style: TextStyle(fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 10),
              ...record.missingPunchHints.map((h) {
                final timeStr =
                    '${h.suggestedTime.hour.toString().padLeft(2, '0')}:${h.suggestedTime.minute.toString().padLeft(2, '0')}';
                final label =
                    '${h.isCheckIn ? "Vào" : "Ra"} $timeStr — ${h.shiftName}';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showManualPunchDialog(
                        record,
                        isIn: h.isCheckIn,
                        initialTime: h.suggestedTime,
                        initialReason:
                            'Bổ sung chấm ${h.isCheckIn ? "vào" : "ra"} ca ${h.shiftName}',
                        shiftContextLabel: h.shiftName,
                      );
                    },
                    icon: Icon(
                      h.isCheckIn ? Icons.login : Icons.logout,
                      size: 18,
                      color: h.isCheckIn ? SboxColors.okSwatch : Colors.red,
                    ),
                    label: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(tr(label)),
                    ),
                    style: OutlinedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đóng')),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _showManualPunchDialog(record);
            },
            child: Text(tr('Tùy chỉnh khác')),
          ),
        ],
      ),
    );
  }

  /// Check if a date is a weekly off day for a given employee
  /// RateType: chuỗi («Hourly»…) hoặc số; thiếu → lương tháng (như payroll_engine).
  static int _parseRateType(dynamic v) {
    if (v == null) return 1;
    if (v is num) return v.toInt();
    final s = v.toString().toLowerCase();
    if (s == 'hourly' || s == '0') return 0;
    if (s == 'daily' || s == '2') return 2;
    if (s == 'shift' || s == '3') return 3;
    return 1;
  }

  /// NV hưởng lương theo giờ: không quy ra «công», chỉ tính giờ.
  bool _isHourlyPay(String codeOrPin) =>
      codeOrPin.isNotEmpty && _employeeCodeToRateType[codeOrPin] == 0;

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
    final weekday = date.weekday; // 1=Mon, 7=Sun
    if (weeklyOff.contains('Sunday') && weekday == DateTime.sunday) return true;
    if (weeklyOff.contains('Saturday') && weekday == DateTime.saturday) {
      return true;
    }
    return false;
  }

  /// Check if a date is a holiday, returns the holiday's salaryRate or null.
  /// API stores GUIDs in `employeeIds`, so also try the employee's GUID.
  double? _getHolidayRate(DateTime date, String employeeCode) {
    final empGuid = _employeeCodeToGuid[employeeCode];
    for (final h in widget.holidays) {
      if (h is! Map<String, dynamic>) continue;
      final holidayDate = DateTime.tryParse(h['date']?.toString() ?? '');
      if (holidayDate == null) continue;
      final isRecurring = h['isRecurring'] == true;
      bool dateMatch = isRecurring
          ? holidayDate.month == date.month && holidayDate.day == date.day
          : holidayDate.year == date.year &&
              holidayDate.month == date.month &&
              holidayDate.day == date.day;
      if (!dateMatch) continue;
      // Check employee scope (combine codes + GUIDs)
      final employeeCodes = h['employeeCodes'] as List?;
      final employeeIds = h['employeeIds'] as List?;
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

  /// Ngày công: day_end cho ca đêm; NV ca ngày giữ ngày lịch (xem resolveAttendanceWorkDay).
  DateTime _getLogicalDate(DateTime punchTime, {String? employeeKey}) {
    final key = employeeKey ?? '';
    final guid = _employeeCodeToGuid[key] ?? '';
    final assigned = _employeeGuidToShiftTemplateIds[guid] ??
        _employeeGuidToShiftTemplateIds[key] ??
        const <String>[];
    // Dùng bản đồ mẫu ca dựng sẵn ([_buildLookupMaps]) — trước đây dựng lại cho TỪNG log chấm công.
    return resolveAttendanceWorkDay(
      punchTime,
      dayEndHour: widget.dayEndHour,
      dayEndMinute: widget.dayEndMinute,
      assignedShiftIds: assigned,
      shiftTemplateMap: _shiftTemplateMap,
    );
  }

  /// Unique employees: punches + HR roster (để hiện NV chưa chấm).
  /// Tên đầy đủ trên hồ sơ nhân viên (null nếu không có).
  String? _rosterNameOf(Map<String, dynamic>? info) {
    if (info == null) return null;
    final full = info['fullName']?.toString().trim() ?? '';
    if (full.isNotEmpty) return full;
    final ln = info['lastName']?.toString().trim() ?? '';
    final fn = info['firstName']?.toString().trim() ?? '';
    final joined = '$ln $fn'.trim();
    return joined.isNotEmpty ? joined : null;
  }

  /// So mã nhân viên: phần số so theo giá trị (NV2 < NV10), còn lại theo chữ.
  static int _compareEmployeeCodes(String a, String b) {
    final re = RegExp(r'(\d+)|(\D+)');
    final pa = re.allMatches(a).map((m) => m.group(0)!).toList();
    final pb = re.allMatches(b).map((m) => m.group(0)!).toList();
    for (var i = 0; i < pa.length && i < pb.length; i++) {
      final na = int.tryParse(pa[i]), nb = int.tryParse(pb[i]);
      final c = na != null && nb != null ? na.compareTo(nb) : pa[i].toLowerCase().compareTo(pb[i].toLowerCase());
      if (c != 0) return c;
    }
    return pa.length.compareTo(pb.length);
  }

  List<_EmployeeOption> get _allEmployees {
    final Map<String, _EmployeeOption> map = {};
    final infoLookup = _employeeInfoLookup();
    for (final att in widget.attendances) {
      final id = att.employeeId ?? att.enrollNumber ?? 'unknown';
      if (!map.containsKey(id)) {
        map[id] = _EmployeeOption(
          id: id,
          name: _rosterNameOf(infoLookup[id]) ??
              (att.employeeName?.isNotEmpty == true
                  ? att.employeeName!
                  : (att.deviceUserName?.isNotEmpty == true
                      ? att.deviceUserName!
                      : '-')),
          code: att.employeeId ?? att.enrollNumber ?? '-',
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
        map[id] = _EmployeeOption(
          id: id,
          name: name,
          code: code.isNotEmpty ? code : id,
        );
      }
    }
    final list = map.values.toList();
    list.sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  /// Kỳ đang hiện = kỳ của dữ liệu màn cha đã tải ([widget.fromDate]–[widget.toDate]).
  /// Trước đây tính lại từ preset vừa chọn → trong lúc đang tải (hoặc tải lỗi) bảng ghép log kỳ cũ với
  /// khoảng ngày kỳ mới: cả kỳ mới hiện «Vắng», thẻ số liệu / file xuất sai.
  DateTimeRange get _selectedDateRange {
    final from = widget.fromDate, to = widget.toDate;
    if (!to.isBefore(from)) {
      return DateTimeRange(start: DateTime(from.year, from.month, from.day), end: to);
    }
    return AttendanceDateRangePresets.resolve(
      _selectedPreset,
      customFrom: widget.fromDate,
      customTo: widget.toDate,
    );
  }

  /// Lọc attendances theo preset và selected employees
  List<Attendance> get _filteredAttendances {
    final range = _selectedDateRange;
    var result = widget.attendances.where((att) {
      final empKey = att.employeeId ?? att.enrollNumber ?? 'unknown';
      final logical = _getLogicalDate(att.punchTime, employeeKey: empKey);
      return AttendanceDateRangePresets.isLogicalDayInRange(logical, range);
    }).toList();

    // Filter theo selected employees
    if (_selectedEmployeeIds.isNotEmpty) {
      result = result.where((att) {
        final id = att.employeeId ?? att.enrollNumber ?? 'unknown';
        return _selectedEmployeeIds.contains(id);
      }).toList();
    }

    return result;
  }

  static const String _punchBranchHeader = 'Chi nhánh chấm';

  String _assignedBranchFor(_DailyShiftRecord r) {
    final info = _employeeInfoFor(r);
    return info?['branchName']?.toString() ?? '';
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

  List<_DailyShiftRecord> get _shiftData {
    final fp = _shiftFp;
    if (_cachedShiftData != null && _cachedShiftFp == fp) {
      return _cachedShiftData!;
    }
    final range = _selectedDateRange;
    final computed = computeDailyShiftRecords(
      attendances: _filteredAttendances,
      fromDate: range.start,
      toDate: range.end,
      shiftTemplates: widget.shiftTemplates,
      shiftSalaryLevels: widget.shiftSalaryLevels,
      salaryProfiles: widget.salaryProfiles
          .whereType<Map>()
          .map((p) => Map<String, dynamic>.from(p))
          .toList(),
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
    final attById = <String, Attendance>{
      for (final a in widget.attendances)
        if (a.id.isNotEmpty) a.id: a,
    };
    final infoLookup = _employeeInfoLookup();
    final records = computed
        .map(
          (r) => _DailyShiftRecord(
            employeeId: r.employeeId,
            // Tên theo hồ sơ nhân viên — giờ chấm thêm tay / máy có thể mang tên khác («Thủ công»).
            employeeName: _rosterNameOf(infoLookup[r.employeeCode] ?? infoLookup[r.employeeId]) ?? r.employeeName,
            employeeCode: r.employeeCode,
            date: r.date,
            dayOfWeek: r.dayOfWeek,
            punchTimes: r.punchTimes,
            displayPunchTimes: List<DateTime>.from(r.punchTimes),
            attendanceIds: r.attendanceIds,
            shiftNames: r.shiftNames,
            lateMinutes: r.lateMinutes,
            earlyMinutes: r.earlyMinutes,
            overtimeMinutes: r.overtimeMinutes,
            workHours: r.workHours,
            decimalHours: r.decimalHours,
            status: r.status,
            statusColor: r.statusColor,
            // Lương theo giờ: không quy ra công (bảng lương tính theo giờ thực tế).
            workCount: _isHourlyPay(r.employeeCode) || _isHourlyPay(r.employeeId) ? 0 : r.workCount,
            hourlyPay: _isHourlyPay(r.employeeCode) || _isHourlyPay(r.employeeId),
            hoursByShiftName: Map<String, double>.from(r.hoursByShiftName),
            punchLocation: punchLocationsForDay(
              punches: r.attendanceIds
                  .map((id) => attById[id])
                  .whereType<Attendance>(),
              devices: widget.devices,
              branches: widget.branches,
            ),
          ),
        )
        .toList();

    _appendDayScopeShiftRows(records);

    // Gom theo mã nhân viên (40001, 40002… — so số khi mã là số), trong mỗi người theo ngày.
    records.sort((a, b) {
      final codeComp = _compareEmployeeCodes(a.employeeCode, b.employeeCode);
      if (codeComp != 0) return codeComp;
      final idComp = a.employeeId.compareTo(b.employeeId);
      if (idComp != 0) return idComp;
      final cmp = a.date.compareTo(b.date);
      return _sortAscending ? cmp : -cmp;
    });

    final result = _shiftFilter == 'all'
        ? records
        : records.where(_recordMatchesShiftStatusFilter).toList();
    _cachedShiftData = result;
    _cachedShiftFp = fp;
    return result;
  }

  /// Đủ ngày trong kỳ: thêm dòng cho NV × ngày không chấm (Vắng / Nghỉ phép / Nghỉ tuần / Ngày lễ…).
  /// Chỉ ngày có chấm: không thêm gì.
  void _appendDayScopeShiftRows(List<_DailyShiftRecord> records) {
    final roster = widget.employeesList;
    if (roster == null || roster.isEmpty) return;

    final existing = <String>{};
    for (final r in records) {
      final dk = DateFormat('yyyy-MM-dd').format(r.date);
      existing.add('${r.employeeId}|$dk');
      if (r.employeeCode.isNotEmpty) existing.add('${r.employeeCode}|$dk');
    }

    final leaveCtx = _verticalShiftLeaveContext();
    final dates = attendanceDaysInRange(_selectedDateRange);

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

      // Hồ sơ có fullName rỗng (chỉ khoảng trắng) → ghép họ + tên, không để tên trống.
      final name = _rosterNameOf(emp) ??
          emp['name']?.toString() ??
          emp['employeeName']?.toString() ??
          '-';
      final hrCode = code.isNotEmpty ? code : empId;
      final hourlyPay = _isHourlyPay(hrCode) || _isHourlyPay(empId);

      final fills = attendanceFillDays(
        scope: _dayScope,
        dates: dates,
        hasRow: (date) {
          final dateKey = DateFormat('yyyy-MM-dd').format(date);
          return existing.contains('$empId|$dateKey') ||
              (code.isNotEmpty && existing.contains('$code|$dateKey')) ||
              (pin.isNotEmpty && existing.contains('$pin|$dateKey'));
        },
        classify: (date) => _rosterFillKind(emp, date, leaveCtx),
      );

      for (final f in fills) {
        records.add(_DailyShiftRecord(
          employeeId: empId,
          employeeName: name,
          employeeCode: hrCode,
          date: f.day,
          dayOfWeek: _dailyWeekdayLabel(f.day),
          punchTimes: const [],
          displayPunchTimes: const [],
          lateMinutes: 0,
          earlyMinutes: 0,
          overtimeMinutes: 0,
          workHours: 0,
          decimalHours: 0,
          status: f.kind.label,
          statusColor: f.kind.color,
          workCount: 0,
          hourlyPay: hourlyPay,
          fillKind: f.kind,
        ));
      }
    }
  }

  /// Loại ngày không chấm của NV trong danh sách ([emp]): Vắng / Nghỉ phép / Nghỉ tuần / Lễ / Không xếp lịch.
  /// null = không tính ngày đó (trước «Ngày vào làm» / sau «Ngày nghỉ việc»).
  /// Dùng chung cho dòng lấp (đủ ngày) và ô «Người có vắng» (chỉ ngày có chấm) — hai chế độ ra cùng số.
  AttendanceFillDayKind? _rosterFillKind(
      Map<String, dynamic> emp, DateTime date, _ShiftLeaveCtx leaveCtx) {
    if (!_employedOn(emp, date)) return null;
    final code = emp['employeeCode']?.toString() ?? '';
    final pin = emp['pin']?.toString() ?? '';
    final empId = code.isNotEmpty ? code : pin;
    final hrCode = code.isNotEmpty ? code : empId;
    final guid = _employeeCodeToGuid[hrCode] ??
        _employeeCodeToGuid[empId] ??
        emp['id']?.toString() ??
        '';
    final paidLeaveType = _employeeCodeToPaidLeaveType[hrCode] ??
        _employeeCodeToPaidLeaveType[empId] ??
        _employeeCodeToPaidLeaveType[guid] ??
        '';
    final hourlyPay = _isHourlyPay(hrCode) || _isHourlyPay(empId);
    // Lương giờ: như tính phép theo lịch — chỉ ngày xếp ca mà không chấm mới là Vắng.
    final scheduleMode = isSchedulePaidLeaveType(paidLeaveType) || hourlyPay;
    final hasAnySchedule = _employeesWithSchedule.contains(hrCode) ||
        _employeesWithSchedule.contains(empId) ||
        _employeesWithSchedule.contains(pin) ||
        (guid.isNotEmpty && _employeesWithSchedule.contains(guid));
    final ids = <String>[
      hrCode,
      empId,
      if (pin.isNotEmpty) pin,
      if (guid.isNotEmpty) guid,
    ];
    final kind = leaveCtx.leaveLookup.classify(
      day: date,
      employeeCode: hrCode,
      employeeUserId:
          leaveCtx.empUserIdMap[hrCode] ?? leaveCtx.empUserIdMap[empId],
      hrEmployeeId: leaveCtx.hrEmpIdMap[hrCode] ?? leaveCtx.hrEmpIdMap[empId],
      displayEmployeeId: empId,
      isHoliday: _getHolidayRate(date, hrCode) != null ||
          _getHolidayRate(date, empId) != null,
      isWeeklyOff:
          _isWeeklyOffDay(date, hrCode) || _isWeeklyOffDay(date, empId),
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
  }

  _DailyShiftRecord _placeholderShiftForAbsent({
    required String empId,
    required String empName,
    required String empCode,
    required DateTime date,
  }) {
    return _DailyShiftRecord(
      employeeId: empId,
      employeeName: empName,
      employeeCode: empCode,
      date: date,
      dayOfWeek: _dailyWeekdayLabel(date),
      punchTimes: const [],
      displayPunchTimes: const [],
      lateMinutes: 0,
      earlyMinutes: 0,
      overtimeMinutes: 0,
      workHours: 0,
      decimalHours: 0,
      status: 'Vắng',
      statusColor: SboxColors.danger,
      workCount: 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final records = _shiftData;
    final range = _selectedDateRange;

    final uniqueEmployees = records.map((r) => r.employeeId).toSet().length;

    final isMobileLayout = MediaQuery.sizeOf(context).width < 600;

    Widget buildOverviewSection() {
      // Số liệu + biểu đồ luôn hiện; chỉ phần bộ lọc thu gọn thành một dòng tóm tắt.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (records.isNotEmpty && (!isMobileLayout || _showMobileCharts)) _buildShiftInsight(records),
          _buildStatsRow(records),
          if (isMobileLayout && records.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _showMobileCharts = !_showMobileCharts),
                icon: Icon(_showMobileCharts ? Icons.expand_less : Icons.bar_chart_rounded, size: 18),
                label: Text(tr(_showMobileCharts ? 'Ẩn biểu đồ' : 'Xem biểu đồ')),
              ),
            ),
          const SizedBox(height: 10),
          HrmCollapsibleOverview(
            title: 'Bộ lọc',
            subtitle: _filterSummaryText(range),
            expanded: _showOverviewPanel,
            onToggle: () =>
                setState(() => _showOverviewPanel = !_showOverviewPanel),
            child: _buildFilters(range),
          ),
        ],
      );
    }

    Widget buildPageHeader() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.mobileLeadingSections != null) ...[
            ...widget.mobileLeadingSections!,
            const SizedBox(height: 12),
          ],
          buildOverviewSection(),
          const SizedBox(height: 12),
        ],
      );
    }

    if (isMobileLayout) {
      final useVerticalLayout = preferMobileVerticalAttendanceView(
        userRole: Provider.of<AuthProvider>(context, listen: false).userRole,
        uniqueEmployeeCount: uniqueEmployees,
      );
      return CustomScrollView(
        controller: _listScrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(child: buildPageHeader()),
          ),
          if (records.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(child: _buildEmptyTableCard()),
            )
          else if (useVerticalLayout)
            ..._buildMobileVerticalShiftSlivers(records)
          else ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              sliver: SliverToBoxAdapter(
                child: AttendanceViewToggle(
                  byDay: _mobileByDayResolved,
                  onChanged: (v) => setState(() => _mobileByDay = v),
                ),
              ),
            ),
            if (_mobileByDayResolved)
              ..._buildMobileShiftDaySlivers(records)
            else
              ..._buildMobileEmployeeShiftSummarySlivers(records),
          ],
        ],
      );
    }

    return CustomScrollView(
      controller: _listScrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          sliver: SliverToBoxAdapter(
            child: buildPageHeader(),
          ),
        ),
        ..._buildTableSlivers(records),
        const SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverToBoxAdapter(child: SizedBox(height: 8)),
        ),
      ],
    );
  }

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

  Widget _buildFilters(DateTimeRange range) {
    final isMobile = MediaQuery.of(context).size.width < 768;

    final datePreset = _buildDropdown<String>(
      value: _selectedPreset,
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
      icon: Icons.calendar_today,
      width: isMobile ? 120 : null,
    );

    final dateRange = _tappableRange(_buildDateRangeDisplay(range, compact: isMobile));

    final employeeFilter = _buildEmployeeFilter();

    final shiftFilter = _buildDropdown<String>(
      value: _shiftFilter,
      items: [
        DropdownMenuItem(value: 'all', child: Text(tr('Tất cả trạng thái'))),
        DropdownMenuItem(value: 'valid', child: Text(tr('Hợp lệ'))),
        DropdownMenuItem(value: 'late', child: Text(tr('Đi trễ'))),
        DropdownMenuItem(value: 'early', child: Text(tr('Về sớm'))),
        DropdownMenuItem(
            value: 'late_early', child: Text(tr('Đi trễ & Về sớm'))),
        DropdownMenuItem(value: 'ot', child: Text(tr('Tăng ca'))),
        DropdownMenuItem(value: 'missing', child: Text(tr('Thiếu chấm'))),
        DropdownMenuItem(value: 'complete', child: Text(tr('Đủ chấm công'))),
      ],
      onChanged: (v) {
        if (v != null) {
          setState(() {
            _shiftFilter = v;
            _currentPage = 0;
          });
        }
      },
      icon: Icons.filter_list_rounded,
      width: isMobile ? 168 : null,
    );

    final dayScopeFilter = _buildDropdown<AttendanceDayScope>(
      value: _dayScope,
      items: [
        for (final v in AttendanceDayScope.values)
          DropdownMenuItem(value: v, child: Text(tr(v.label))),
      ],
      onChanged: (v) {
        if (v == null || v == _dayScope) return;
        setState(() {
          _dayScope = v;
          _currentPage = 0;
        });
        AttendanceDayScope.save(_dayScopePrefKey, v);
      },
      icon: Icons.event_note_outlined,
    );

    final punchLayoutDropdown = _buildDropdown<AttendancePunchLayout>(
      value: _punchLayout,
      items: [
        for (final v in AttendancePunchLayout.values)
          DropdownMenuItem(value: v, child: Text(tr(v.label))),
      ],
      onChanged: (v) {
        if (v == null || v == _punchLayout) return;
        setState(() {
          _punchLayout = v;
          _slotLayoutCache = Expando();
        });
        AttendancePunchLayout.save(_punchLayoutPrefKey, v);
      },
      icon: Icons.view_column_outlined,
    );
    final punchLayoutFilter = _punchLayout == AttendancePunchLayout.byShift && _canEditPunchSlots
        ? Row(children: [
            Expanded(child: punchLayoutDropdown),
            IconButton(
              tooltip: tr('Thiết lập lần chấm theo ca'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.tune, size: 18),
              onPressed: _openPunchSlotsDialog,
            ),
          ])
        : punchLayoutDropdown;

    final summaryChip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.calendar_view_day,
              color: Theme.of(context).primaryColor, size: 16),
          const SizedBox(width: 6),
          Text(tr('Theo ca · ${_shiftData.length} bản ghi'),
            style: TextStyle(
              color: Theme.of(context).primaryColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: isMobile
          ? Column(
              children: [
                Row(children: [summaryChip]),
                ...[
                  const SizedBox(height: 8),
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
                  Row(
                    children: [
                      Expanded(child: dayScopeFilter),
                      const SizedBox(width: 8),
                      Expanded(child: punchLayoutFilter),
                    ],
                  ),
                ],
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
                Expanded(child: punchLayoutFilter),
                const SizedBox(width: 12),
                summaryChip,
              ],
            ),
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required IconData icon,
    double? width,
  }) {
    return Container(
      width: width,
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 8),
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
                          ),
                        ),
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
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color),
                          overflow: TextOverflow.ellipsis,
                          child: item.child,
                        ),
                      ),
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
      padding: const EdgeInsets.symmetric(horizontal: 10),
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

  Widget _buildEmployeeFilter() {
    final employees = _allEmployees;
    final selectedCount = _selectedEmployeeIds.length;

    return InkWell(
      onTap: () => _showEmployeeSelectionDialog(employees),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 36,
        constraints: const BoxConstraints(minWidth: 100),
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

  void _showManualPunchDialog(
    _DailyShiftRecord record, {
    bool? isIn,
    TimeOfDay? initialTime,
    String? initialReason,
    String? shiftContextLabel,
  }) {
    if (!widget.allowCorrection) return;
    DateTime selectedDate = record.date;
    final resolvedIsIn =
        isIn ?? (record.punchTimes.length).isEven;
    TimeOfDay selectedTime = initialTime ?? TimeOfDay.now();
    final int punchIndex = record.punchTimes.length + 1;
    final reasonController =
        TextEditingController(text: initialReason ?? '');
    final canFine = Provider.of<PermissionProvider>(context, listen: false)
        .canCreate('PenaltyTickets');

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => ScrollableAlertDialog(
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
                        Text(tr('Nhân viên: ${record.employeeName}'),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        Text(tr('Mã NV: ${record.employeeCode}')),
                        Text(tr('Ngày: ${DateFormat('dd/MM/yyyy').format(selectedDate)}')),
                        if (shiftContextLabel != null &&
                            shiftContextLabel.isNotEmpty)
                          Text(tr('Ca: $shiftContextLabel'),
                              style: TextStyle(
                                  color: SboxColors.brand700,
                                  fontWeight: FontWeight.w500)),
                        Text(tr('Lần chấm: $punchIndex (${resolvedIsIn ? "Vào" : "Ra"})')),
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
                      context: ctx,
                      initialDate: selectedDate,
                      firstDate: record.date,
                      lastDate: record.date.add(const Duration(days: 1)),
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
                        Text(tr(DateFormat('dd/MM/yyyy').format(selectedDate)),
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                        if (selectedDate != record.date) ...[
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
                        context: ctx, initialTime: selectedTime);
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
                        Icon(resolvedIsIn ? Icons.login : Icons.logout,
                            color: resolvedIsIn ? SboxColors.okSwatch : Colors.red),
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
                  suggestions: _shiftSuggestions(record, resolvedIsIn),
                  selected: selectedTime,
                  onPick: (sg) => setDialogState(() {
                    selectedTime = sg.time;
                    selectedDate = sg.nextDay ? record.date.add(const Duration(days: 1)) : record.date;
                  }),
                ),
                const SizedBox(height: 16),
                AttendanceCorrectionReasonField(
                  controller: reasonController,
                  kind: AttendanceCorrectionReasonKind.add,
                  employeeName: record.employeeName,
                  employeeCode: record.employeeCode,
                  date: selectedDate,
                  timeText:
                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}',
                  punchLabel: resolvedIsIn ? 'Vào' : 'Ra',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            if (canFine)
              OutlinedButton.icon(
                icon: const Icon(Icons.gavel, size: 16, color: Colors.orange),
                label: Text(tr('Thêm công và phạt'),
                    style: TextStyle(color: Colors.orange)),
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.orange)),
                onPressed: () async {
                  if (reasonController.text.trim().isEmpty) {
                    NotificationOverlayManager().showWarning(
                        title: 'Chưa nhập lý do', message: 'Nhập lý do bổ sung chấm công.');
                    return;
                  }
                  final timeStr =
                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}';
                  final api = ApiService();
                  final result = await api.createAttendanceCorrection(
                    action: 0,
                    pin: record.employeeCode,
                    employeeName: record.employeeName,
                    employeeCode: record.employeeCode,
                    newDate: DateTime(
                      selectedDate.year,
                      selectedDate.month,
                      selectedDate.day,
                    ),
                    newTime: '$timeStr:00',
                    newType: resolvedIsIn ? 'CheckIn' : 'CheckOut',
                    reason: reasonController.text.trim(),
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (result['isSuccess'] != true) {
                    if (mounted) {
                      NotificationOverlayManager().showError(
                          title: 'Không bổ sung được chấm công',
                          message: attendanceCorrectionErrorMessage(result));
                    }
                    return;
                  }
                  _notifyDataChanged();
                  if (!isAttendanceCorrectionAutoApplied(result)) {
                    // Chờ duyệt: người duyệt quyết định phạt («Duyệt và phạt»).
                    NotificationOverlayManager().showSuccess(
                        title: 'Đã gửi yêu cầu', message: attendanceCorrectionSuccessMessage(result, expectedDirect: true));
                    return;
                  }
                  final fined = await _createForgotCheckPenaltyTicket(
                    employeeCode: record.employeeCode,
                    employeeName: record.employeeName,
                    violationDate: selectedDate,
                  );
                  if (mounted) {
                    NotificationOverlayManager().showSuccess(
                        title: 'Thành công',
                        message: fined
                            ? 'Đã bổ sung chấm công và tạo phiếu phạt quên chấm công'
                            : 'Đã bổ sung chấm công (chưa tạo được phiếu phạt)');
                  }
                },
              ),
            FilledButton.icon(
              icon: const Icon(Icons.send),
              label: Text(tr('Xác nhận')),
              onPressed: () async {
                if (reasonController.text.trim().isEmpty) {
                  NotificationOverlayManager().showWarning(
                      title: 'Chưa nhập lý do', message: 'Nhập lý do bổ sung chấm công.');
                  return;
                }
                final timeStr =
                    '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}';
                final api = ApiService();
                final result = await api.createAttendanceCorrection(
                  action: 0,
                  pin: record.employeeCode,
                  employeeName: record.employeeName,
                  employeeCode: record.employeeCode,
                  newDate: DateTime(
                    selectedDate.year,
                    selectedDate.month,
                    selectedDate.day,
                  ),
                  newTime: '$timeStr:00',
                  newType: resolvedIsIn ? 'CheckIn' : 'CheckOut',
                  reason: reasonController.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (result['isSuccess'] == true && mounted) {
                  final auth = Provider.of<AuthProvider>(context, listen: false);
                  final perm =
                      Provider.of<PermissionProvider>(context, listen: false);
                  final expectedDirect = canDirectAttendanceCorrection(
                    role: auth.user?.role,
                    allowManualSetting: true,
                    permissions: perm,
                  );
                  NotificationOverlayManager().showSuccess(
                      title: 'Thành công',
                      message: attendanceCorrectionSuccessMessage(
                        result,
                        expectedDirect: expectedDirect,
                      ));
                  _notifyDataChanged();
                } else if (mounted) {
                  NotificationOverlayManager().showError(
                      title: 'Không bổ sung được chấm công',
                      message: attendanceCorrectionErrorMessage(result));
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Tạo phiếu phạt "Quên chấm công" theo mức phạt trong Thiết lập phạt, cho
  /// nhân viên [employeeCode] vào ngày [violationDate]. Dùng cho nút "Thêm
  /// công và phạt" khi bổ sung chấm công thủ công. Trả về `true` nếu tạo
  /// (và duyệt, nếu có quyền) thành công.
  Future<bool> _createForgotCheckPenaltyTicket({
    required String employeeCode,
    required String employeeName,
    required DateTime violationDate,
  }) async {
    try {
      final employeeId = _employeeCodeToGuid[employeeCode];
      if (employeeId == null || employeeId.isEmpty) {
        NotificationOverlayManager().showWarning(
            title: 'Không tạo được phiếu phạt',
            message: tr('Không xác định được hồ sơ nhân viên để tạo phiếu phạt'));
        return false;
      }

      final api = ApiService();
      final settingsResult = await api.getPenaltySettings();
      // Chưa đọc được mức phạt thì nói vậy, đừng báo «chưa được cấu hình».
      if (!apiDone(settingsResult, failed: 'Không tạo được phiếu phạt')) return false;
      final amount = double.tryParse(
              (settingsResult['data']?['forgotCheckPenalty'] ?? 0)
                  .toString()) ??
          0;
      if (amount <= 0) {
        NotificationOverlayManager().showWarning(
            title: 'Không tạo được phiếu phạt',
            message: tr('Mức phạt "Quên chấm công" chưa được cấu hình (0đ). Vào Thiết lập SBOX › Mức phạt để đặt.'));
        return false;
      }

      final createResult = await api.createPenaltyTicket({
        'employeeId': employeeId,
        'type': 'ForgotCheck',
        'amount': amount,
        'violationDate': violationDate.toIso8601String(),
        'description': 'Quên chấm công - bổ sung chấm công thủ công ($employeeName)',
      });
      if (createResult['isSuccess'] != true) {
        NotificationOverlayManager().showWarning(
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
      NotificationOverlayManager()
          .showWarning(title: 'Không tạo được phiếu phạt', message: AppErrorUtils.userMessage(e));
      return false;
    }
  }

  /// Summary totals bar
  String _formatHoursMinutes(double hours) {
    final h = hours.floor();
    final m = ((hours - h) * 60).round();
    return '${h}h${m > 0 ? '${m}p' : ''}';
  }

  /// Cột «Tên ca»: chỉ tên ca (giờ đã có ở cột Tổng giờ / Giờ thập phân).
  String _shiftHoursDetailLabel(_DailyShiftRecord r) {
    final seen = <String>{};
    final parts = <String>[];
    for (final name in [...r.shiftNames, ...r.hoursByShiftName.keys]) {
      if (name.isEmpty || !seen.add(name)) continue;
      parts.add(name);
    }
    return parts.join(', ');
  }

  List<String> _orderedShiftHourLabels(Iterable<_DailyShiftRecord> records) {
    final seen = <String>{};
    final out = <String>[];
    for (final r in records) {
      for (final name in r.shiftNames) {
        if (name.isNotEmpty && seen.add(name)) out.add(name);
      }
      for (final name in r.hoursByShiftName.keys) {
        if (name.isNotEmpty && seen.add(name)) out.add(name);
      }
    }
    return out;
  }

  List<String> _shiftHourCells(_DailyShiftRecord? r, List<String> labels) {
    return [
      for (final name in labels)
        (r != null && (r.hoursByShiftName[name] ?? 0) > 0)
            ? trDuration(_formatHoursMinutes(r.hoursByShiftName[name]!))
            : '—',
    ];
  }

  double _travelHoursForShiftRecord(_DailyShiftRecord r) {
    if (!_showTravelColumns) return 0;
    final emp = _employeeMapForShiftRecord(r);
    return lookupTravelHoursForDay(
      widget.travelHoursByEmployeeDateKey,
      date: r.date,
      employeeId: r.employeeId,
      employeeCode: r.employeeCode,
      applicationUserId: emp?['applicationUserId']?.toString(),
      employeeGuid: emp?['id']?.toString(),
      pin: emp?['pin']?.toString(),
    );
  }

  double _travelHoursTotalForShiftEmployee({
    required String employeeId,
    required String employeeCode,
  }) {
    if (!_showTravelColumns) return 0;
    final emp = _employeeMapForKeys(employeeId, employeeCode);
    return lookupTravelHoursTotal(
      widget.travelHoursByEmployeeKey,
      employeeId: employeeId,
      employeeCode: employeeCode,
      applicationUserId: emp?['applicationUserId']?.toString(),
      employeeGuid: emp?['id']?.toString(),
      pin: emp?['pin']?.toString(),
    );
  }

  Map<String, dynamic>? _employeeMapForShiftRecord(_DailyShiftRecord r) =>
      _employeeMapForKeys(r.employeeId, r.employeeCode);

  Map<String, dynamic>? _employeeMapForKeys(
      String employeeId, String employeeCode) {
    final list = widget.employeesList;
    if (list == null || list.isEmpty) return null;
    for (final e in list) {
      final id = e['id']?.toString() ?? '';
      final code = e['employeeCode']?.toString() ?? '';
      final pin = e['pin']?.toString() ?? '';
      final uid = e['applicationUserId']?.toString() ?? '';
      if (id == employeeId ||
          code == employeeId ||
          code == employeeCode ||
          pin == employeeId ||
          pin == employeeCode ||
          uid == employeeId) {
        return e;
      }
    }
    return null;
  }

  Widget _buildTravelHoursCell(
    double hours, {
    bool bold = false,
    _DailyShiftRecord? record,
  }) {
    final canManageTravel = widget.allowCorrection &&
        record != null &&
        (widget.employeesList?.isNotEmpty ?? false);
    final label = hours <= 0
        ? (canManageTravel ? '+' : '—')
        : trDuration(_formatHoursMinutes(hours));
    final color = hours <= 0
        ? (canManageTravel ? HrmPageChrome.primaryNavy : SboxColors.slate400)
        : HrmPageChrome.chipLight;

    final text = Text(
      tr(label),
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: hours <= 0 && canManageTravel ? 14 : 12,
        fontWeight: bold || canManageTravel ? FontWeight.w700 : FontWeight.w600,
        color: color,
      ),
    );

    if (!canManageTravel) return text;

    return InkWell(
      onTap: () => _showTravelSlipsForShiftDay(record),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: text,
      ),
    );
  }

  Future<void> _showTravelSlipsForShiftDay(_DailyShiftRecord record) async {
    final emps = widget.employeesList;
    if (emps == null || emps.isEmpty) return;

    String? empId;
    for (final e in emps) {
      final id = e['id']?.toString() ?? '';
      final code = e['employeeCode']?.toString() ?? '';
      final pin = e['pin']?.toString() ?? '';
      final uid = e['applicationUserId']?.toString() ?? '';
      if (id == record.employeeId ||
          code == record.employeeId ||
          code == record.employeeCode ||
          pin == record.employeeId ||
          uid == record.employeeId) {
        empId = id.isNotEmpty ? id : record.employeeId;
        break;
      }
    }
    empId ??= record.employeeId;

    final ok = await showTravelDaySlipsSheet(
      context,
      api: ApiService(),
      employees: emps,
      employeeId: empId,
      employeeName: record.employeeName,
      day: record.date,
      canEdit: widget.allowCorrection,
    );
    if (ok) _notifyDataChanged();
  }

  Widget _buildColumnHeaderWithTotal(String title, String total, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(tr(title),
            style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: SboxColors.slate500)),
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(tr(total),
              style: TextStyle(
                  fontSize: 10, fontWeight: FontWeight.w600, color: color)),
        ),
      ],
    );
  }

  /// Biểu đồ đầu báo cáo: lượt ca đúng giờ / trễ / sớm theo ngày + giờ công theo ca.
  Widget _buildShiftInsight(List<_DailyShiftRecord> records) {
    final ok = <DateTime, double>{}, late = <DateTime, double>{}, early = <DateTime, double>{};
    final byShift = <String, double>{};
    for (final r in records) {
      final d = DateTime(r.date.year, r.date.month, r.date.day);
      ok.putIfAbsent(d, () => 0);
      late.putIfAbsent(d, () => 0);
      early.putIfAbsent(d, () => 0);
      if (r.lateMinutes > 0) {
        late[d] = late[d]! + 1;
      } else if (r.earlyMinutes > 0) {
        early[d] = early[d]! + 1;
      } else if (r.workHours > 0) {
        ok[d] = ok[d]! + 1;
      }
      r.hoursByShiftName.forEach((k, v) => byShift[k] = (byShift[k] ?? 0) + v);
    }
    final days = ok.keys.toList()..sort();
    return SboxInsightPanel(
      charts: [
        SboxChartCard(
          title: 'Lượt ca theo ngày',
          child: SboxBarChart(
            stacked: true,
            valueFormat: (v) => '${SboxFmt.number(v)} lượt',
            axisFormat: (v) => SboxFmt.number(v),
            // Bấm một ngày → lượt ca từng nhân viên ngày đó (cùng cách đếm với cột).
            onTapIndex: (i) {
              if (i < 0 || i >= days.length) return;
              final day = days[i];
              final counted = records.where((r) =>
                  r.date.year == day.year &&
                  r.date.month == day.month &&
                  r.date.day == day.day &&
                  (r.lateMinutes > 0 || r.earlyMinutes > 0 || r.workHours > 0));
              final labels = EmployeeLabels([for (final r in counted) (r.employeeName, r.employeeCode)]);
              showReportBreakdownSheet(
                context,
                title: 'Lượt ca ngày ${DateFormat('dd/MM/yyyy').format(day)}',
                subtitle:
                    'Đúng giờ ${SboxFmt.number(ok[day]!)} · Đi trễ ${SboxFmt.number(late[day]!)} · Về sớm ${SboxFmt.number(early[day]!)}',
                rows: reportGroupBreakdown<_DailyShiftRecord>(
                  counted,
                  keyOf: (r) => labels.of(r.employeeName, r.employeeCode),
                  captionOf: (n, g) {
                    final lt = g.where((r) => r.lateMinutes > 0).length;
                    final er = g.where((r) => r.lateMinutes <= 0 && r.earlyMinutes > 0).length;
                    return [
                      if (n - lt - er > 0) '${n - lt - er} đúng giờ',
                      if (lt > 0) '$lt đi trễ',
                      if (er > 0) '$er về sớm',
                    ].join(' · ');
                  },
                  valueTextOf: (v, _) => '$v lượt',
                ),
              );
            },
            labels: [for (final d in days) sboxDayLabel(d)],
            series: [
              SboxSeries(name: 'Đúng giờ', values: [for (final d in days) ok[d]!], color: SboxColors.success),
              SboxSeries(name: 'Đi trễ', values: [for (final d in days) late[d]!], color: SboxColors.warning),
              SboxSeries(name: 'Về sớm', values: [for (final d in days) early[d]!], color: SboxColors.violet),
            ],
          ),
        ),
        if (byShift.isNotEmpty)
          SboxChartCard(
            title: 'Giờ công theo ca',
            child: SboxDonutChart(
              valueFormat: (v) => '${SboxFmt.number(v)} giờ',
              slices: [for (final e in byShift.entries) SboxSlice(e.key, e.value)],
            ),
          ),
      ],
    );
  }

  Widget _buildStatsRow(List<_DailyShiftRecord> records) {
    final aggs = _shiftAggregates(records);
    final working = aggs.where((a) => a.presentDays > 0).toList();
    final late = aggs.where((a) => a.lateCount > 0).toList()
      ..sort((a, b) => b.lateMinutes.compareTo(a.lateMinutes));
    final early = aggs.where((a) => a.earlyCount > 0).toList()
      ..sort((a, b) => b.earlyMinutes.compareTo(a.earlyMinutes));
    final ot = aggs.where((a) => a.otCount > 0).toList()
      ..sort((a, b) => b.otMinutes.compareTo(a.otMinutes));
    final absent = aggs.where((a) => a.absentDays.isNotEmpty).toList()
      ..sort((a, b) => b.absentDays.length.compareTo(a.absentDays.length));
    final totalHours = aggs.fold<double>(0, (s, a) => s + a.hours);
    int sum(List<_ShiftEmpAgg> l, int Function(_ShiftEmpAgg a) f) => l.fold<int>(0, (s, a) => s + f(a));
    final cards = [
      _buildModernStatCard('Nhân viên đi làm', '${working.length}', Icons.people_outline, HrmPageChrome.primaryNavy,
          onTap: () => _showShiftPeople(
                title: 'Nhân viên đi làm',
                subtitle: aggs.length > working.length ? '${aggs.length - working.length} người không chấm trong kỳ' : null,
                people: List.of(working)..sort((a, b) => a.name.compareTo(b.name)),
                line: (a) => _shiftAggParts(a).map((p) => p.text).join(' · '),
                trailing: _shiftAggPrimary,
              )),
      _buildModernStatCard('Tổng giờ', '${_fmtHourNum(totalHours)}h', Icons.schedule, HrmPageChrome.primaryNavy,
          onTap: () => _showShiftPeople(
                title: 'Giờ làm theo nhân viên',
                people: List.of(working)..sort((a, b) => b.hours.compareTo(a.hours)),
                line: (a) => a.hourly ? '${a.presentDays} buổi' : '${_fmtWorkShort(a.work)} công · ${a.presentDays} ngày',
                trailing: (a) => '${_fmtHourNum(a.hours)} giờ',
              )),
      _buildModernStatCard('Người đi trễ · ${sum(late, (a) => a.lateCount)} lượt', '${late.length}',
          Icons.timer_off_outlined, HrmPageChrome.chipLight,
          onTap: () => _showShiftPeople(
                title: 'Nhân viên đi trễ',
                people: late,
                line: (a) => '${a.lateCount} lượt · ngày ${_dayList(a.lateDays)}',
                trailing: (a) => '${a.lateMinutes} phút',
                trailingColor: SboxColors.warningText,
              )),
      _buildModernStatCard('Người về sớm · ${sum(early, (a) => a.earlyCount)} lượt', '${early.length}',
          Icons.exit_to_app, SboxColors.danger,
          onTap: () => _showShiftPeople(
                title: 'Nhân viên về sớm',
                people: early,
                line: (a) => '${a.earlyCount} lượt',
                trailing: (a) => '${a.earlyMinutes} phút',
                trailingColor: SboxColors.danger,
              )),
      _buildModernStatCard('Người tăng ca · ${sum(ot, (a) => a.otCount)} lượt', '${ot.length}', Icons.more_time,
          HrmPageChrome.primaryNavy,
          onTap: () => _showShiftPeople(
                title: 'Nhân viên tăng ca',
                people: ot,
                line: (a) => '${a.otCount} lượt',
                trailing: (a) => trDuration(_formatHoursMinutes(a.otMinutes / 60)),
              )),
      _buildModernStatCard('Người có vắng · ${sum(absent, (a) => a.absentDays.length)} ngày', '${absent.length}',
          Icons.event_busy_outlined, SboxColors.danger,
          onTap: () => _showShiftPeople(
                title: 'Nhân viên có ngày vắng',
                people: absent,
                line: (a) => 'Vắng ${_dayList(a.absentDays)}',
                trailing: (a) => '${a.absentDays.length} ngày',
                trailingColor: SboxColors.danger,
              )),
    ];
    final screenW = MediaQuery.of(context).size.width;
    final isMobile = screenW < 768;
    if (screenW < 420) {
      // Điện thoại hẹp: 3 ô / hàng chỉ còn ~45px cho chữ → số «123.5h» và nhãn bị cắt. 2 ô / hàng.
      return Column(
        children: [
          for (var i = 0; i < cards.length; i += 2) ...[
            if (i > 0) const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: cards[i]),
                const SizedBox(width: 8),
                Expanded(child: i + 1 < cards.length ? cards[i + 1] : const SizedBox.shrink()),
              ],
            ),
          ],
        ],
      );
    }
    if (isMobile) {
      // 3 columns x 2 rows
      return Column(
        children: [
          Row(
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 8),
              Expanded(child: cards[1]),
              const SizedBox(width: 8),
              Expanded(child: cards[2]),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: cards[3]),
              const SizedBox(width: 8),
              Expanded(child: cards[4]),
              const SizedBox(width: 8),
              Expanded(child: cards[5]),
            ],
          ),
        ],
      );
    }
    return Row(
      children: cards
          .map((c) => Expanded(
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: c)))
          .toList(),
    );
  }

  Widget _buildModernStatCard(
      String label, String value, IconData icon, Color color, {VoidCallback? onTap}) {
    final card = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.10),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 16, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr(value),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: color),
                    overflow: TextOverflow.ellipsis),
                Text(tr(label),
                    style:
                        const TextStyle(fontSize: 10, color: SboxColors.slate400),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(14), child: card),
    );
  }

  void _showRecordDetail(_DailyShiftRecord record) {
    final dateStr = DateFormat('dd/MM/yyyy').format(record.date);
    final dayOfWeek = trWeekday(record.date.weekday);

    showAppSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.3,
        maxChildSize: 0.85,
        expand: false,
        builder: (_, scrollController) => SingleChildScrollView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                      color: SboxColors.slate300,
                      borderRadius: BorderRadius.circular(2)),
                ),
              ),
              Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                      color: record.statusColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14)),
                  child: Center(
                      child: Text(dayOfWeek,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: record.statusColor))),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(trName(record.employeeName),
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16)),
                      Text(tr('${record.employeeCode} · $dayOfWeek $dateStr'),
                          style: const TextStyle(
                              color: SboxColors.slate500, fontSize: 13)),
                    ])),
                // Badge ngắn (≤ 14 ký tự) thì giữ ở header. Badge dài ("Thiếu
                // ra Ca chiều", "Đi trễ • Thiếu ra Ca sáng") sẽ xuống dòng
                // riêng phía dưới để không chèn ép tên + ngày.
                if (record.status.length <= 14)
                  _buildStatusBadge(record.status, record.statusColor,
                      record: record),
              ]),
              if (record.status.length > 14) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _buildStatusBadge(record.status, record.statusColor,
                      record: record),
                ),
              ],
              if (_statusHasMissingPunch(record.status) &&
                  widget.allowCorrection &&
                  record.missingPunchHints.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: record.missingPunchHints.map((h) {
                    final t =
                        '${h.suggestedTime.hour.toString().padLeft(2, '0')}:${h.suggestedTime.minute.toString().padLeft(2, '0')}';
                    return ActionChip(
                      avatar: Icon(
                        h.isCheckIn ? Icons.login : Icons.logout,
                        size: 16,
                        color: h.isCheckIn ? SboxColors.okSwatch : Colors.red,
                      ),
                      label: Text(tr('Thêm ${h.isCheckIn ? "vào" : "ra"} $t — ${h.shiftName}')),
                      onPressed: () => _showManualPunchDialog(
                        record,
                        isIn: h.isCheckIn,
                        initialTime: h.suggestedTime,
                        initialReason:
                            'Bổ sung chấm ${h.isCheckIn ? "vào" : "ra"} ca ${h.shiftName}',
                        shiftContextLabel: h.shiftName,
                      ),
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 16),
              // Shift names
              if (record.shiftNames.isNotEmpty ||
                  record.hoursByShiftName.isNotEmpty) ...[
                _detailRow(
                  'Ca làm việc',
                  _shiftHoursDetailLabel(record).isNotEmpty
                      ? _shiftHoursDetailLabel(record)
                      : record.shiftNames.join(', '),
                ),
                const SizedBox(height: 10),
              ],
              if (_showPunchBranchColumn && record.punchLocation.isNotEmpty) ...[
                _detailRow(_punchBranchHeader, record.punchLocation),
                const SizedBox(height: 10),
              ],
              // Punch times
              _detailLabel('Giờ chấm công'),
              const SizedBox(height: 6),
              if (record.punchTimes.isEmpty && !widget.allowCorrection)
                Text(tr('Không có dữ liệu'),
                    style: TextStyle(color: SboxColors.slate400, fontSize: 13))
              else ...[
                ...List.generate(
                  record.punchTimes.isEmpty ? 1 : record.punchTimes.length,
                  (i) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: (i.isEven ? SboxColors.okSwatch : Colors.orange)
                                .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            i.isEven ? Icons.login : Icons.logout,
                            size: 15,
                            color: i.isEven ? SboxColors.okSwatch : Colors.orange,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(tr('Lần ${i + 1} (${i.isEven ? "Vào" : "Ra"})'),
                            style: TextStyle(
                                fontSize: 13, color: SboxColors.slate700),
                          ),
                        ),
                        _buildPunchTimeCell(record, i),
                      ],
                    ),
                  ),
                ),
                if (widget.allowCorrection)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand500.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            record.punchTimes.length.isEven
                                ? Icons.login
                                : Icons.logout,
                            size: 15,
                            color: SboxColors.isBoss ? SboxColors.iconOnBox : SboxColors.brand500,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(tr('Lần ${record.punchTimes.length + 1} (${record.punchTimes.length.isEven ? "Vào" : "Ra"})'),
                            style: TextStyle(
                                fontSize: 13, color: SboxColors.slate700),
                          ),
                        ),
                        _buildPunchTimeCell(record, record.punchTimes.length),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 16),
              // Summary grid
              Row(children: [
                Expanded(
                    child: _detailSummaryCard(
                        'Đi trễ', trDuration('${record.lateMinutes}P'), Colors.orange)),
                const SizedBox(width: 8),
                Expanded(
                    child: _detailSummaryCard(
                        'Về sớm', trDuration('${record.earlyMinutes}P'), Colors.red)),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: _detailSummaryCard('Tăng ca',
                        trDuration('${record.overtimeMinutes}P'), Colors.purple)),
                const SizedBox(width: 8),
                Expanded(
                    child: _detailSummaryCard('Tổng giờ',
                        trDuration(_formatHoursMinutes(record.workHours)), SboxColors.okSwatch)),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: _detailSummaryCard('Giờ (thập phân)',
                        record.decimalHours.toStringAsFixed(2), (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch))),
                const SizedBox(width: 8),
                Expanded(
                    child: _detailSummaryCard(
                        'Công',
                        record.hourlyPay ? 'Theo giờ' : _congLabel(record.workCount),
                        SboxColors.brand500)),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Row(children: [
      Text(tr(label),
          style: const TextStyle(color: SboxColors.slate500, fontSize: 13)),
      const Spacer(),
      Text(tr(value),
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
    ]);
  }

  Widget _detailLabel(String label) {
    return Text(tr(label),
        style: const TextStyle(
            color: SboxColors.slate500,
            fontSize: 13,
            fontWeight: FontWeight.w500));
  }

  Widget _detailSummaryCard(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.15)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr(label),
            style:
                TextStyle(color: color.withValues(alpha: 0.7), fontSize: 11)),
        const SizedBox(height: 2),
        Text(tr(value),
            style: TextStyle(
                fontWeight: FontWeight.bold, fontSize: 16, color: color)),
      ]),
    );
  }

  Widget _buildShiftDeckItem(_DailyShiftRecord record) {
    final dayOfWeek = trWeekday(record.date.weekday);
    final dateStr = DateFormat('dd/MM/yyyy').format(record.date);
    // Status dài (vd "Đi trễ • Thiếu ra Ca chiều", "Thiếu ra ca lúc 13:15")
    // sẽ xuống dòng riêng bên dưới để không chèn ép tên + chevron.
    final isLongStatus = record.status.length > 14;

    final statusBadge = _buildStatusBadge(
      record.status,
      record.statusColor,
      record: record,
    );

    return InkWell(
      onTap: () => _showRecordDetail(record),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: record.statusColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10)),
            child: Center(
                child: Text(dayOfWeek,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: record.statusColor))),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(trName(record.employeeName),
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 14),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(
                  tr([
                    dateStr,
                    if (_showPunchBranchColumn && record.punchLocation.isNotEmpty)
                      record.punchLocation,
                    record.shiftNames.join(', '),
                    '${record.workHours.toStringAsFixed(1)}h'
                  ].where((s) => s.isNotEmpty).join(' \u00b7 ')),
                  style:
                      const TextStyle(color: SboxColors.slate500, fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              if (isLongStatus) ...[
                const SizedBox(height: 6),
                Align(alignment: Alignment.centerLeft, child: statusBadge),
              ],
            ]),
          ),
          if (!isLongStatus) ...[
            statusBadge,
            const SizedBox(width: 4),
          ],
          const Icon(Icons.chevron_right, size: 18, color: SboxColors.slate400),
        ]),
      ),
    );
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

  /// Dialog sửa giờ chấm công
  void _showEditPunchDialog(_DailyShiftRecord record, int punchIndex) {
    if (!widget.allowCorrection) return;
    if (punchIndex >= record.punchTimes.length) return;
    final originalTime = record.punchTimes[punchIndex];
    final preferredId = punchIndex < record.attendanceIds.length
        ? record.attendanceIds[punchIndex]
        : null;
    final attendanceId = resolveAttendanceIdForPunch(
      attendances: widget.attendances,
      employeeKey: record.employeeId,
      employeeCode: record.employeeCode,
      workDate: record.date,
      punchTime: originalTime,
      preferredId: preferredId,
      logicalDayOf: (t) =>
          _getLogicalDate(t, employeeKey: record.employeeId),
    );
    DateTime selectedDate =
        DateTime(originalTime.year, originalTime.month, originalTime.day);
    TimeOfDay selectedTime =
        TimeOfDay(hour: originalTime.hour, minute: originalTime.minute);
    final bool isIn = punchIndex.isEven;
    final reasonController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => ScrollableAlertDialog(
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
                        Text(tr('Nhân viên: ${record.employeeName}'),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        Text(tr('Mã NV: ${record.employeeCode}')),
                        Text(tr('Ngày: ${DateFormat('dd/MM/yyyy').format(record.date)}')),
                        Text(tr('Lần chấm: ${punchIndex + 1} (${isIn ? "Vào" : "Ra"})')),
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
                                tr(DateFormat('HH:mm').format(originalTime)),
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

                // Chọn ngày
                Text(tr('Ngày:'),
                    style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: selectedDate,
                      firstDate: record.date,
                      lastDate: record.date.add(const Duration(days: 1)),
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
                        Text(tr(DateFormat('dd/MM/yyyy').format(selectedDate)),
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                        if (selectedDate !=
                            DateTime(record.date.year, record.date.month,
                                record.date.day)) ...[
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

                // Chọn giờ mới
                Text(tr('Sửa thành giờ mới:'),
                    style: TextStyle(fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showTimePicker(
                        context: ctx, initialTime: selectedTime);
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
                  suggestions: _shiftSuggestions(record, isIn),
                  selected: selectedTime,
                  onPick: (sg) => setDialogState(() {
                    selectedTime = sg.time;
                    if (sg.nextDay) selectedDate = record.date.add(const Duration(days: 1));
                  }),
                ),
                const SizedBox(height: 16),
                AttendanceCorrectionReasonField(
                  controller: reasonController,
                  kind: AttendanceCorrectionReasonKind.edit,
                  employeeName: record.employeeName,
                  employeeCode: record.employeeCode,
                  date: record.date,
                  originalTimeText: DateFormat('HH:mm').format(originalTime),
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
                Navigator.pop(ctx);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _confirmDeletePunch(record, punchIndex);
                });
              },
              icon: const Icon(Icons.delete, color: Colors.red),
              label: Text(tr('Xóa'), style: TextStyle(color: Colors.red)),
            ),
            const SizedBox(width: 16),
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton.icon(
              icon: const Icon(Icons.send),
              label: Text(tr('Lưu')),
              style: FilledButton.styleFrom(backgroundColor: Colors.orange),
              onPressed: () async {
                if (reasonController.text.trim().isEmpty) {
                  NotificationOverlayManager().showWarning(
                      title: 'Chưa nhập lý do', message: 'Nhập lý do sửa giờ chấm công.');
                  return;
                }
                final t =
                    '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}:00';
                final api = ApiService();
                final result = await api.createAttendanceCorrection(
                  action: 1,
                  pin: record.employeeCode,
                  employeeName: record.employeeName,
                  employeeCode: record.employeeCode,
                  attendanceId: attendanceId,
                  oldDate: DateTime(
                    originalTime.year,
                    originalTime.month,
                    originalTime.day,
                  ),
                  oldTime: correctionTimeOnly(originalTime),
                  newDate: DateTime(
                    selectedDate.year,
                    selectedDate.month,
                    selectedDate.day,
                  ),
                  newTime: t,
                  newType: isIn ? 'CheckIn' : 'CheckOut',
                  reason: reasonController.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (result['isSuccess'] == true && mounted) {
                  final auth = Provider.of<AuthProvider>(ctx, listen: false);
                  final perm =
                      Provider.of<PermissionProvider>(ctx, listen: false);
                  final expectedDirect = canDirectAttendanceCorrection(
                    role: auth.user?.role,
                    allowManualSetting: true,
                    permissions: perm,
                  );
                  NotificationOverlayManager().showSuccess(
                      title: 'Thành công',
                      message: attendanceCorrectionSuccessMessage(
                        result,
                        expectedDirect: expectedDirect,
                      ));
                  _notifyDataChanged();
                } else if (mounted) {
                  final msg = result['message']?.toString();
                  NotificationOverlayManager().showError(
                      title: 'Không sửa được giờ chấm công',
                      message: msg != null && msg.isNotEmpty
                          ? msg
                          : 'Kiểm tra kết nối rồi thử lại.');
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeletePunch(
      _DailyShiftRecord record, int punchIndex) async {
    if (punchIndex >= record.punchTimes.length) return;
    final punchTime = record.punchTimes[punchIndex];
    final rowId = punchIndex < record.attendanceIds.length
        ? record.attendanceIds[punchIndex]
        : null;
    if (rowId != null && rowId.startsWith('manual_')) {
      NotificationOverlayManager().showError(
        title: 'Không xóa được giờ chấm công',
        message: 'Giờ này vừa thêm trên máy, chưa lên máy chủ. Tải lại dữ liệu rồi xóa lại.',
      );
      return;
    }

    Attendance? matchedLog;
    if (rowId != null && isValidAttendanceGuid(rowId)) {
      for (final a in widget.attendances) {
        if (a.id == rowId) {
          matchedLog = a;
          break;
        }
      }
    }
    matchedLog ??= findAttendanceForPunch(
      attendances: widget.attendances,
      employeeKey: record.employeeId,
      employeeCode: record.employeeCode,
      workDate: record.date,
      punchTime: punchTime,
      preferredId: rowId,
      logicalDayOf: (t) =>
          _getLogicalDate(t, employeeKey: record.employeeId),
    );

    final preferredId = matchedLog?.id ?? rowId;
    final punchRef = preferredId != null && isValidAttendanceGuid(preferredId)
        ? AttendancePunchRef(
            id: preferredId,
            pin: matchedLog?.pin?.trim().isNotEmpty == true
                ? matchedLog!.pin!.trim()
                : null,
          )
        : resolveAttendancePunchRef(
            attendances: widget.attendances,
            employeeKey: record.employeeId,
            employeeCode: record.employeeCode,
            workDate: record.date,
            punchTime: punchTime,
            preferredId: preferredId,
            logicalDayOf: (t) =>
                _getLogicalDate(t, employeeKey: record.employeeId),
          );

    final actualPunchTime = matchedLog?.punchTime ?? punchTime;
    final devicePin = matchedLog?.pin?.trim();
    final bool isIn = punchIndex.isEven;

    final reason = await showAttendanceDeleteConfirmDialog(
      context: context,
      employeeName: record.employeeName,
      employeeCode: record.employeeCode,
      date: record.date,
      punchIndex: punchIndex + 1,
      punchTime: punchTime,
      isIn: isIn,
      directApply: true,
    );
    if (reason == null || !mounted) return;

    if (punchRef == null || !isValidAttendanceGuid(punchRef.id)) {
      NotificationOverlayManager().showError(
        title: 'Không xóa được giờ chấm công',
        message: 'Máy chủ không có giờ chấm này. Tải lại dữ liệu để xem số mới nhất.',
      );
      return;
    }

    final auth = Provider.of<AuthProvider>(context, listen: false);
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final expectedDirect = canDirectAttendanceCorrection(
      role: auth.user?.role,
      allowManualSetting: true,
      permissions: perm,
    );
    final api = ApiService();
    final result = await submitAttendanceDelete(
      api: api,
      expectedDirect: expectedDirect,
      attendanceId: punchRef.id,
      createCorrection: () => api.createAttendanceCorrection(
        action: 2,
        pin: devicePin ?? punchRef.pin ?? record.employeeCode,
        employeeName: record.employeeName,
        employeeCode: record.employeeCode,
        attendanceId: punchRef.id,
        oldDate: DateTime(
          actualPunchTime.year,
          actualPunchTime.month,
          actualPunchTime.day,
        ),
        oldTime: correctionTimeOnly(actualPunchTime),
        reason: reason,
      ),
    );
    if (result['isSuccess'] == true && mounted) {
      NotificationOverlayManager().showSuccess(
          title: 'Thành công',
          message: result['directDelete'] == true
              ? 'Đã xóa chấm công'
              : attendanceCorrectionSuccessMessage(
                  result,
                  expectedDirect: expectedDirect,
                ));
      _notifyDataChanged();
    } else if (mounted) {
      NotificationOverlayManager().showError(
          title: 'Không xóa được giờ chấm công',
          message: attendanceCorrectionErrorMessage(result));
    }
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

  List<String> _shiftExcelDetailHeaders(int punchCols) {
    final headers = <String>[
      'STT',
      'Thứ',
      'Ngày',
      if (_showPunchBranchColumn) _punchBranchHeader,
    ];
    for (var i = 1; i <= punchCols; i++) {
      headers.add('Lần $i');
    }
    headers.addAll([
      'Đi trễ',
      'Về sớm',
      'Tăng ca',
      'Tổng giờ',
    ]);
    if (_showTravelColumns) headers.add('Đi đường');
    headers.addAll([
      'Giờ thập phân',
      'Công',
      'Tên ca',
      'Trạng thái',
    ]);
    return headers;
  }

  /// Cột Excel cụ thể theo lựa chọn: (khóa, chỉ số) — nhóm «punch» trải thành Lần 1…N.
  List<(String, int)> _excelColumnsFor(ReportColumnLayout layout, int punchCols) {
    final cols = <(String, int)>[];
    for (final k in layout.visibleOrder) {
      switch (k) {
        case 'punch':
          for (var i = 1; i <= punchCols; i++) {
            cols.add(('punch', i));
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
        'late' => 'Đi trễ',
        'early' => 'Về sớm',
        'overtime' => 'Tăng ca',
        'total' => 'Tổng giờ',
        'travel' => 'Đi đường',
        'decimal' => 'Giờ thập phân',
        'work' => 'Công',
        'shiftName' => 'Tên ca',
        _ => 'Trạng thái',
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
        'shiftName' => 18,
        'status' => 14,
        _ => 11,
      };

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

  String _excelRef(int col, int row) => '${_excelColLetter(col)}${row + 1}';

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

  int _excelWriteEmployeeShiftBlock({
    required excel_lib.Sheet sheet,
    required int startRow,
    required List<_DailyShiftRecord> empRows,
    required _ShiftEmployeePeriodTotals totals,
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
    final totalNumStyle = _excelCenterStyle(
      bold: true,
      backgroundHex: '#EFF6FF',
      numberFormat: excel_lib.NumFormat.standard_2,
    );
    final sigTitleStyle = _excelCenterStyle(bold: true);
    final sigHintStyle = _excelCenterStyle(fontSize: 10, italic: true);

    final colCount = columns.length;
    final lastCol = colCount - 1;
    final department = _departmentOfInfo(empInfo);

    var row = startRow;

    _excelMergedText(
      sheet,
      row: row,
      colStart: 0,
      colEnd: lastCol,
      text: tr('BẢNG CHẤM CÔNG THEO CA'),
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

    for (final line in _shiftExportInfoLines(empInfo, empRows.first)) {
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

    excel_lib.CellValue text(String v) => excel_lib.TextCellValue(v);
    excel_lib.CellValue minutes(int v) =>
        v > 0 ? excel_lib.IntCellValue(v) : excel_lib.TextCellValue('');
    excel_lib.CellValue num2(double v) =>
        excel_lib.DoubleCellValue(double.parse(v.toStringAsFixed(2)));

    final firstDataRow = row;
    for (var i = 0; i < empRows.length; i++) {
      final r = empRows[i];
      for (var c = 0; c < colCount; c++) {
        final (key, idx) = columns[c];
        final (value, style) = switch (key) {
          'stt' => (excel_lib.IntCellValue(i + 1), dataStyle),
          'name' => (text(r.employeeName), _excelLeftStyle()),
          'code' => (text(r.employeeCode), dataStyle),
          'dept' => (text(department), _excelLeftStyle()),
          'weekday' => (text(r.dayOfWeek), dataStyle),
          'date' => (text(DateFormat('dd/MM/yyyy').format(r.date)), dataStyle),
          'branch' => (text(r.punchLocation), _excelLeftStyle()),
          'punch' => (text(_punchTextAtColumn(r, idx - 1)), dataStyle),
          'late' => (minutes(r.lateMinutes), dataStyle),
          'early' => (minutes(r.earlyMinutes), dataStyle),
          'overtime' => (minutes(r.overtimeMinutes), dataStyle),
          // Giờ để kiểu số (giờ thập phân, 2 chữ số) — chuỗi «8h30p» trước đây không cộng / lọc được trong Excel.
          'total' => (r.workHours > 0 ? num2(r.workHours) : text(''), numStyle),
          'travel' => (() {
              final travelH = _travelHoursForShiftRecord(r);
              return (travelH > 0 ? num2(travelH) : text(''), numStyle);
            })(),
          'decimal' => (num2(r.decimalHours), numStyle),
          'work' => r.hourlyPay
              ? (text(tr('Theo giờ')), dataStyle)
              : (excel_lib.DoubleCellValue(_congRound(r.workCount)), numStyle),
          'shiftName' => (text(_shiftHoursDetailLabel(r)), _excelLeftStyle()),
          _ => (text(r.status), dataStyle),
        };
        _excelSetCell(sheet, row, c, value, style: style);
      }
      row++;
    }

    final lastDataRow = row - 1;
    final totalRow = row;
    // Số ngày có chấm: đếm theo dữ liệu, không COUNTIF cột «Lần 1» — ô trống ghi chuỗi rỗng vẫn bị COUNTIF «<>»
    // đếm (dòng Vắng / Nghỉ cũng thành ngày công), và khi xếp giờ theo ca cột Lần 1 có thể trống dù ngày có chấm.
    final presentDays = {
      for (final r in empRows)
        if (r.displayPunchTimes.isNotEmpty) DateTime(r.date.year, r.date.month, r.date.day),
    }.length;
    final travelTotal = _showTravelColumns
        ? _travelHoursTotalForShiftEmployee(
            employeeId: totals.employeeId,
            employeeCode: totals.employeeCode,
          )
        : 0.0;

    for (var c = 0; c < colCount; c++) {
      final key = columns[c].$1;
      excel_lib.CellValue sumCol() => excel_lib.FormulaCellValue(
          'SUM(${_excelRef(c, firstDataRow)}:${_excelRef(c, lastDataRow)})');
      final excel_lib.CellValue value = switch (key) {
        'stt' => text('TỔNG CỘNG'),
        'date' => text(tr('$presentDays ngày')),
        'late' || 'early' || 'overtime' || 'decimal' || 'work' || 'total' =>
          empRows.isNotEmpty ? sumCol() : text(''),
        // Tổng đi đường lấy theo kỳ (có thể gồm phiếu ngày không có dòng) — vẫn để kiểu số.
        'travel' => travelTotal > 0 ? num2(travelTotal) : text(''),
        _ => text(''),
      };
      final isHours = key == 'total' || key == 'travel' || key == 'decimal' || key == 'work';
      _excelSetCell(sheet, totalRow, c, value, style: isHours ? totalNumStyle : totalStyle);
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

  // ───── Mẫu Excel «Chấm công hằng ngày»: bảng liền, Vào/Ra theo từng nửa ca ─────

  static const _dailyMissingBg = '#FEE2E2';
  static const _dailyMissingFg = '#B91C1C';
  static const _dailyOddBg = '#FEF3C7';
  static const _dailyOddFg = '#92400E';
  static const _dailyWeeklyOffBg = '#DCFCE7';
  static const _dailyRestWorkBg = '#CFFAFE';
  static const _dailyRestWorkFg = '#0E7490';
  static const _dailyHolidayBg = '#EDE9FE';
  static const _dailyLeaveBg = '#DBEAFE';
  static const _dailyLeaveFg = '#1D4ED8';
  static const _dailyEditedBg = '#F3E8FF';
  static const _dailyEditedFg = '#6D28D9';
  static const _dailyPendingBg = '#FFEDD5';
  static const _dailyPendingFg = '#C2410C';
  static const _dailyZebraBg = '#F8FAFC';
  static const _dailyTotalBg = '#E0E7FF';
  static const _dailyBorder = '#CBD5E1';

  /// Mẫu ca của nhân viên trong ngày: ca đã khớp giờ chấm, không có thì ca được gán.
  List<Map<String, dynamic>> _dailyTemplatesFor(String employeeId, String employeeCode, List<String> shiftNames) {
    final out = <Map<String, dynamic>>[];
    for (final n in shiftNames) {
      final st = _shiftTemplateForName(n);
      if (st != null && !out.contains(st)) out.add(st);
    }
    // Bổ sung ca được gán cho đủ số ca/ngày — ca không khớp giờ chấm (vd. thiếu vào chiều) vẫn có cột
    // Vào / Ra riêng để báo thiếu đúng ca, không đẩy giờ chấm ra «Ngoài ca».
    final guid = _employeeCodeToGuid[employeeCode] ?? employeeId;
    final ids = _employeeGuidToShiftTemplateIds[guid] ??
        _employeeGuidToShiftTemplateIds[employeeId] ??
        const <String>[];
    final assigned = [
      for (final id in ids)
        if (_shiftTemplateMap[id] != null) _shiftTemplateMap[id]!,
    ]..sort((a, b) => _parseTimeSpanToMinutes(a['startTime']?.toString())
        .compareTo(_parseTimeSpanToMinutes(b['startTime']?.toString())));
    final perDay = math.max(1, _employeeGuidToShiftsPerDay[guid] ?? assigned.length);
    for (final st in assigned) {
      if (out.length >= perDay) break;
      if (!out.contains(st)) out.add(st);
    }
    out.sort((a, b) => _parseTimeSpanToMinutes(a['startTime']?.toString())
        .compareTo(_parseTimeSpanToMinutes(b['startTime']?.toString())));
    return out;
  }

  /// Khung giờ (phút tính từ 0h ngày công) từng nửa ca: ca có nghỉ trưa tách thành 2 nửa (sáng / chiều).
  List<({int start, int end})> _dailySlotsOf(List<Map<String, dynamic>> templates) {
    final slots = <({int start, int end})>[];
    for (final st in templates) {
      final s = _parseTimeSpanToMinutes(st['startTime']?.toString());
      var e = _parseTimeSpanToMinutes(st['endTime']?.toString());
      if (e <= s) e += 1440;
      var ls = _parseTimeSpanToMinutes(st['lunchBreakStartTime']?.toString());
      var le = _parseTimeSpanToMinutes(st['lunchBreakEndTime']?.toString());
      if (ls > 0 && ls < s) ls += 1440;
      if (le > 0 && le < s) le += 1440;
      if (ls > s && le > ls && le < e) {
        slots.add((start: s, end: ls));
        slots.add((start: le, end: e));
      } else {
        slots.add((start: s, end: e));
      }
    }
    return slots;
  }

  String _dailyShiftLabel(List<Map<String, dynamic>> templates) => templates.map((st) {
        String hm(String? t) {
          final m = _parseTimeSpanToMinutes(t);
          return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
        }
        return '${st['name'] ?? ''} [${hm(st['startTime']?.toString())} - ${hm(st['endTime']?.toString())}]';
      }).join(' + ');

  /// Ghép giờ chấm vào mốc Vào / Ra gần nhất của từng nửa ca (không theo thứ tự lần chấm) — nghỉ nửa nào
  /// thì nửa đó trống, thiếu một lần chấm không làm các giờ sau dồn lên. Giờ cách mọi mốc quá 4 tiếng → ngoài ca.
  ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) _dailyAssignPunches(
      List<DateTime> punches, DateTime day, List<({int start, int end})> slots) {
    final base = DateTime(day.year, day.month, day.day);
    final ins = List<DateTime?>.filled(slots.length, null);
    final outs = List<DateTime?>.filled(slots.length, null);
    final bounds = <int>[for (final sl in slots) ...[sl.start, sl.end]];
    final pm = [for (final p in punches) p.difference(base).inMinutes];
    final cands = <(int, int, int)>[
      for (var pi = 0; pi < pm.length; pi++)
        for (var bi = 0; bi < bounds.length; bi++)
          if ((pm[pi] - bounds[bi]).abs() <= 240) (pi, bi, (pm[pi] - bounds[bi]).abs()),
    ]..sort((a, b) => a.$3 != b.$3 ? a.$3.compareTo(b.$3) : a.$2.compareTo(b.$2));
    final punchToBound = <int, int>{};
    final usedBounds = <int>{};
    for (final (pi, bi, _) in cands) {
      if (punchToBound.containsKey(pi) || usedBounds.contains(bi)) continue;
      // Giữ đúng thứ tự: giờ sớm hơn phải nằm ở mốc sớm hơn.
      final ok = punchToBound.entries.every((e) => (e.key < pi) == (e.value < bi) && e.key != pi);
      if (!ok) continue;
      punchToBound[pi] = bi;
      usedBounds.add(bi);
    }
    // Lần chấm cuối muộn hơn hết ca cuối (làm liền 06:58 – 16:05 với ca sáng) / lần đầu sớm hơn đầu ca đầu:
    // vẫn là ra / vào của ca đó nếu mốc còn trống, không đẩy ra «Ngoài ca».
    if (pm.isNotEmpty && bounds.isNotEmpty) {
      final last = pm.length - 1, lastB = bounds.length - 1;
      if (!punchToBound.containsKey(last) && !usedBounds.contains(lastB) && pm[last] > bounds[lastB] &&
          punchToBound.values.every((b) => b < lastB)) {
        punchToBound[last] = lastB;
        usedBounds.add(lastB);
      }
      if (!punchToBound.containsKey(0) && !usedBounds.contains(0) && pm[0] < bounds[0] &&
          punchToBound.values.every((b) => b > 0)) {
        punchToBound[0] = 0;
        usedBounds.add(0);
      }
    }
    final extra = <DateTime>[];
    for (var pi = 0; pi < punches.length; pi++) {
      final bi = punchToBound[pi];
      if (bi == null) {
        extra.add(punches[pi]);
      } else if (bi.isEven) {
        ins[bi ~/ 2] = punches[pi];
      } else {
        outs[bi ~/ 2] = punches[pi];
      }
    }
    return (ins: ins, outs: outs, extra: extra);
  }

  String _dailyLeaveTypeName(dynamic t) => switch (t?.toString().toLowerCase()) {
        'annualleave' || '0' => 'Phép năm',
        'holiday' || '1' => 'Nghỉ lễ',
        'personalpaid' || '2' => 'Phép có lương',
        'personalunpaid' || '3' => 'Phép không lương',
        'sickleave' || '4' => 'Nghỉ ốm',
        'maternityleave' || '5' => 'Thai sản',
        'compensatoryleave' || '6' => 'Nghỉ bù',
        'longtermleave' || '7' => 'Nghỉ dài hạn',
        _ => t?.toString() ?? '',
      };

  /// Đơn nghỉ (đã duyệt / chờ duyệt) của nhân viên phủ ngày [day].
  Map<String, dynamic>? _dailyLeaveFor(String employeeId, String employeeCode, DateTime day) {
    final info = _employeeInfoLookup()[employeeCode] ?? _employeeInfoLookup()[employeeId];
    final ids = <String>{
      employeeCode,
      employeeId,
      if (info?['applicationUserId'] != null) info!['applicationUserId'].toString(),
      if (info?['id'] != null) info!['id'].toString(),
    }..removeWhere((e) => e.isEmpty);
    final d = DateTime(day.year, day.month, day.day);
    for (final lv in widget.approvedLeaves) {
      if (lv is! Map) continue;
      final st = lv['status'];
      final approved = st == 1 || '$st'.toLowerCase() == 'approved';
      final pending = st == 0 || '$st'.toLowerCase() == 'pending';
      if (!approved && !pending) continue;
      final owner = lv['employeeId']?.toString() ?? '';
      if (!ids.contains(owner) &&
          !ids.contains(lv['employeeCode']?.toString() ?? '') &&
          (owner.isNotEmpty && info != null || !ids.contains(lv['employeeUserId']?.toString() ?? ''))) {
        continue;
      }
      final from = DateTime.tryParse('${lv['startDate'] ?? lv['fromDate'] ?? ''}');
      final to = DateTime.tryParse('${lv['endDate'] ?? lv['toDate'] ?? ''}') ?? from;
      if (from == null || to == null) continue;
      if (d.isBefore(DateTime(from.year, from.month, from.day)) || d.isAfter(DateTime(to.year, to.month, to.day))) {
        continue;
      }
      return Map<String, dynamic>.from(lv);
    }
    return null;
  }

  /// Chế độ chấm công trong hồ sơ lương («both», «checkin», «checkout», «any»…) — '' nếu không rõ.
  String _dailyAttendanceModeOf(String employeeCode) {
    for (final p in widget.salaryProfiles) {
      final emps = p['employees'];
      if (emps is! List || !emps.any((e) => e is Map && e['employeeCode']?.toString() == employeeCode)) continue;
      var mode = p['attendanceMode']?.toString() ?? '';
      if (mode.isEmpty) {
        for (final part in (p['description']?.toString() ?? '').split('|')) {
          if (part.startsWith('attendanceType:')) mode = part.substring('attendanceType:'.length);
        }
      }
      return mode.trim().toLowerCase();
    }
    return '';
  }

  /// Phiếu bổ sung giờ chấm đang chờ duyệt trong kỳ: «mã NV|yyyy-MM-dd» → (phút trong ngày, lý do).
  Future<Map<String, List<({int minute, String reason})>>> _dailyPendingAdds(DateTimeRange range) async {
    final out = <String, List<({int minute, String reason})>>{};
    try {
      final r = await ApiService().getAttendanceCorrections(
          page: 1,
          pageSize: 1000,
          status: 'Pending',
          fromDate: DateTime(range.start.year, range.start.month, range.start.day),
          toDate: DateTime(range.end.year, range.end.month, range.end.day, 23, 59, 59),
          filterByWorkDate: true);
      if (r['isSuccess'] != true) return out;
      final data = r['data'];
      final items = data is Map ? (data['items'] as List? ?? const []) : (data is List ? data : const []);
      final seen = <String>{};
      for (final it in items) {
        if (it is! Map || '${it['action']}'.toLowerCase() != 'add') continue;
        // Máy chủ có thể trả cả phiếu đã duyệt / từ chối — chỉ giữ phiếu chờ duyệt, bỏ trùng.
        final st = '${it['status']}'.toLowerCase();
        if (st != 'pending' && st != '0') continue;
        if (!seen.add('${it['id']}')) continue;
        final d = DateTime.tryParse('${it['newDate'] ?? ''}');
        final tm = '${it['newTime'] ?? ''}'.split(':');
        if (d == null || tm.length < 2) continue;
        final minute = (int.tryParse(tm[0]) ?? 0) * 60 + (int.tryParse(tm[1]) ?? 0);
        out
            .putIfAbsent('${it['employeeCode']}|${_shiftDateKeyFmt.format(d)}', () => [])
            .add((minute: minute, reason: '${it['reason'] ?? ''}'.trim()));
      }
    } catch (_) {}
    return out;
  }

  Future<void> _exportDailySheetExcel(List<_DailyShiftRecord> records) async {
    final range = _selectedDateRange;
    final pendingAdds = await _dailyPendingAdds(range);
    // Dấu «đã sửa tay» đúng kỳ xuất (kỳ trên màn hình có thể khác kỳ đã tải dấu).
    var editMarks = _editMarks;
    try {
      final m = await ApiService().getAttendanceEditMarks(range.start, range.end);
      if (m['isSuccess'] == true) {
        editMarks = {
          for (final x in (m['data'] as List? ?? const []))
            if (x is Map && x['attendanceId'] != null)
              x['attendanceId'].toString().toLowerCase(): Map<String, dynamic>.from(x),
        };
      }
    } catch (_) {}
    final byEmp = <String, Map<String, _DailyShiftRecord>>{};
    for (final r in records) {
      byEmp.putIfAbsent(r.employeeId, () => {})[_shiftDateKeyFmt.format(r.date)] = r;
    }
    final orderedIds = _orderedUniqueEmployeeIds(records);
    final today = DateTime.now();
    final todayD = DateTime(today.year, today.month, today.day);

    // Dựng từng dòng trước để biết số nửa ca nhiều nhất (số nhóm cột Vào / Ra).
    final rows = <({
      _DailyShiftRecord? r,
      String empId,
      String code,
      String name,
      String dept,
      DateTime day,
      String shiftLabel,
      List<({int start, int end})> slots,
      ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) a,
      bool noShift,
    })>[];
    var maxSlots = 2;
    var exportedEmployees = 0;
    for (final empId in orderedIds) {
      final days = byEmp[empId] ?? {};
      final sample = days.values.first;
      exportedEmployees++;
      final dept = _departmentOfInfo(_employeeInfoFor(sample));
      // Đúng các dòng trên màn hình: đủ ngày trong kỳ (dòng Vắng / Nghỉ / Lễ lấp sẵn) hoặc chỉ ngày có chấm,
      // sau bộ lọc nhân viên / trạng thái.
      final dates = days.values.map((r) => r.date).toList()..sort();
      for (final day in dates) {
        final r = days[_shiftDateKeyFmt.format(day)];
        final templates = _dailyTemplatesFor(empId, sample.employeeCode, r?.shiftNames ?? const []);
        var slots = _dailySlotsOf(templates);
        final punches = r?.displayPunchTimes ?? const <DateTime>[];
        final noShift = slots.isEmpty;
        var shiftLabel = _dailyShiftLabel(templates);
        ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) a;
        final configured =
            noShift ? null : _dailyConfiguredRow(empId, sample.employeeCode, r?.shiftNames ?? const [], punches, day);
        if (configured != null) {
          slots = configured.slots;
          a = configured.a;
          shiftLabel = configured.label;
        } else if (noShift) {
          // Chưa gán ca: ghép theo thứ tự lần chấm (Vào 1, Ra 1, Vào 2…).
          final n = math.max(1, (punches.length + 1) ~/ 2);
          slots = [for (var i = 0; i < n; i++) (start: 0, end: 0)];
          a = (
            ins: [for (var i = 0; i < n; i++) 2 * i < punches.length ? punches[2 * i] : null],
            outs: [for (var i = 0; i < n; i++) 2 * i + 1 < punches.length ? punches[2 * i + 1] : null],
            extra: const <DateTime>[],
          );
        } else {
          a = _dailyAssignPunches(punches, day, slots);
        }
        if (slots.length > maxSlots) maxSlots = slots.length;
        rows.add((
          r: r,
          empId: empId,
          code: sample.employeeCode,
          name: sample.employeeName,
          dept: dept,
          day: day,
          shiftLabel: shiftLabel,
          slots: slots,
          a: a,
          noShift: noShift,
        ));
      }
    }

    final headers = <String>[
      'Mã NV', 'Tên nhân viên', 'Ngày', 'Thứ', 'Phòng ban', 'Ca làm việc',
      for (var k = 1; k <= maxSlots; k++) ...['Vào $k', 'Ra $k', 'Giờ công $k'],
      'Tổng giờ', 'Công', 'Đi trễ (phút)', 'Về sớm (phút)',
      'Loại nghỉ phép', 'Trạng thái nghỉ phép', 'Số giờ nghỉ phép', 'Trạng thái giờ vào-ra',
    ];
    final slotCol0 = 6;
    final afterSlots = slotCol0 + maxSlots * 3;
    final lastCol = headers.length - 1;

    final wb = ExcelReportBuilder.createWorkbook(sheetName: 'Chấm công hằng ngày');
    final sheet = wb['Chấm công hằng ngày'];
    final border = excel_lib.Border(
        borderStyle: excel_lib.BorderStyle.Thin,
        borderColorHex: excel_lib.ExcelColor.fromHexString(_dailyBorder));
    excel_lib.CellStyle st({
      String? bg,
      String? fg,
      bool bold = false,
      bool left = false,
      bool italic = false,
      excel_lib.NumFormat? fmt,
      bool boxed = true,
    }) =>
        excel_lib.CellStyle(
          bold: bold,
          italic: italic,
          fontSize: 10,
          fontColorHex: fg != null ? excel_lib.ExcelColor.fromHexString(fg) : excel_lib.ExcelColor.black,
          backgroundColorHex: bg != null ? excel_lib.ExcelColor.fromHexString(bg) : excel_lib.ExcelColor.none,
          horizontalAlign: left ? excel_lib.HorizontalAlign.Left : excel_lib.HorizontalAlign.Center,
          verticalAlign: excel_lib.VerticalAlign.Center,
          numberFormat: fmt ?? excel_lib.NumFormat.standard_0,
          leftBorder: boxed ? border : null,
          rightBorder: boxed ? border : null,
          topBorder: boxed ? border : null,
          bottomBorder: boxed ? border : null,
        );
    final hours = excel_lib.NumFormat.custom(formatCode: '#,##0.00');
    // Công: kiểu «General» — 1 hiện «1», 0.5 hiện «0.5» ('#,##0.##' để lại dấu chấm «1.»).
    final work = excel_lib.NumFormat.standard_0;

    var row = 0;
    _excelMergedText(sheet,
        row: row++,
        colStart: 0,
        colEnd: lastCol,
        text: tr('BẢNG CHẤM CÔNG HẰNG NGÀY'),
        style: ExcelReportBuilder.titleStyle());
    _excelMergedText(sheet,
        row: row++,
        colStart: 0,
        colEnd: lastCol,
        text: tr('Từ ngày ${DateFormat('dd/MM/yyyy').format(range.start)} đến ngày ${DateFormat('dd/MM/yyyy').format(range.end)}'),
        style: _excelCenterStyle(fontSize: 11));
    final filterDesc = _excelFilterDescription();
    if (filterDesc != null) {
      _excelMergedText(sheet,
          row: row++,
          colStart: 0,
          colEnd: lastCol,
          text: tr('Bộ lọc: $filterDesc'),
          style: _excelCenterStyle(fontSize: 10, italic: true));
    }
    // Chú thích màu.
    final legend = <(String, String?, String?)>[
      ('Chú thích:', null, null),
      ('Thiếu giờ chấm', _dailyMissingBg, _dailyMissingFg),
      ('Giờ chấm lẻ (thiếu cặp)', _dailyOddBg, _dailyOddFg),
      ('Ngày nghỉ tuần', _dailyWeeklyOffBg, null),
      ('Đi làm ngày nghỉ / lễ', _dailyRestWorkBg, _dailyRestWorkFg),
      ('Ngày lễ', _dailyHolidayBg, null),
      ('Nghỉ phép', _dailyLeaveBg, null),
      ('Giờ bổ sung / đã sửa', _dailyEditedBg, _dailyEditedFg),
      ('Chờ duyệt bổ sung', _dailyPendingBg, _dailyPendingFg),
    ];
    row++;
    var lc = 0;
    for (final (label, bg, fg) in legend) {
      // Nhãn dài (cột Vào/Ra hẹp) chiếm 3 ô cho khỏi cắt chữ.
      final span = bg == null ? 1 : (tr(label).length > 16 && lc >= 6 ? 3 : 2);
      _excelMergedText(sheet,
          row: row,
          colStart: lc,
          colEnd: math.min(lastCol, lc + span - 1),
          text: tr(label),
          style: st(bg: bg, fg: fg, bold: bg == null, boxed: bg != null));
      lc += span;
    }
    row += 2;

    final headerRow = row;
    for (var c = 0; c < headers.length; c++) {
      _excelSetCell(sheet, headerRow, c, excel_lib.TextCellValue(tr(headers[c])),
          style: ExcelReportBuilder.headerStyle());
    }
    sheet.setRowHeight(headerRow, 30);
    row++;

    final firstDataRow = row;
    String? zebraEmp;
    var zebra = false;
    for (final x in rows) {
      final r = x.r;
      if (zebraEmp != x.empId) {
        zebraEmp = x.empId;
        zebra = !zebra;
      }
      final holiday = _getHolidayRate(x.day, x.code) != null;
      // Tính công theo lịch, ngày không xếp ca làm: như ngày nghỉ tuần.
      // Nghỉ tuần chỉ theo thiết lập của NV (chưa thiết lập → Chủ nhật vẫn là ngày làm, không chấm là Vắng).
      final scheduleOff = r?.fillKind == AttendanceFillDayKind.scheduleOff;
      final weeklyOff = !holiday && (scheduleOff || _isWeeklyOffDay(x.day, x.code));
      final leave = _dailyLeaveFor(x.empId, x.code, x.day);
      final future = x.day.isAfter(todayD);
      final hasAnyPunch = (r?.displayPunchTimes.isNotEmpty ?? false);
      // Đi làm ngày nghỉ tuần / ngày lễ: màu riêng và vẫn kiểm thiếu chấm như ngày thường.
      final restDayWork = (holiday || weeklyOff) && hasAnyPunch;
      final rowBg = restDayWork
          ? _dailyRestWorkBg
          : holiday
              ? _dailyHolidayBg
              : weeklyOff
                  ? _dailyWeeklyOffBg
                  : leave != null
                      ? _dailyLeaveBg
                      : (zebra ? null : _dailyZebraBg);
      final halfLeave = leave?['isHalfShift'] == true;
      // Chế độ chỉ chấm vào / chỉ chấm ra / chấm bất kỳ trong ca: một lần chấm là đủ → không báo thiếu cặp.
      final mode = _dailyAttendanceModeOf(x.code);
      final pairMode = mode.isEmpty || mode == 'both';
      // Nghỉ nửa ca: nửa còn lại vẫn kiểm thiếu chấm.
      final checkMissing = (!(holiday || weeklyOff) || restDayWork) &&
          (leave == null || halfLeave) &&
          !future &&
          !x.noShift &&
          pairMode;
      final leaveLabel = leave == null ? '' : tr(_dailyLeaveTypeName(leave['type'] ?? leave['leaveType']));
      // Nửa ca nghỉ phép: nửa không có giờ chấm nào (nghỉ cả ngày → mọi nửa).
      var leaveSlots = <int>{};
      if (leave != null && !x.noShift) {
        final empty = [
          for (var k = 0; k < x.slots.length; k++)
            if (x.slots[k].start >= 0 && x.a.ins[k] == null && x.a.outs[k] == null) k,
        ];
        leaveSlots = halfLeave ? empty.take(1).toSet() : empty.toSet();
      }

      void put(int c, excel_lib.CellValue v, {String? bg, String? fg, bool left = false, excel_lib.NumFormat? fmt}) =>
          _excelSetCell(sheet, row, c, v, style: st(bg: bg ?? rowBg, fg: fg, left: left, fmt: fmt));
      excel_lib.CellValue t(String v) => excel_lib.TextCellValue(v);
      String fmtT(DateTime d) => DateFormat('HH:mm').format(d);

      // Giờ chấm đã bổ sung / sửa tay (đã duyệt): giờ → lý do.
      final edited = <DateTime, String>{};
      if (r != null) {
        for (var i = 0; i < r.punchTimes.length && i < r.attendanceIds.length; i++) {
          final m = editMarks[r.attendanceIds[i].toLowerCase()];
          if (m != null && '${m['action']}'.toLowerCase() != 'delete') {
            edited[r.punchTimes[i]] = '${m['reason'] ?? ''}'.trim();
          }
        }
      }
      // Gom giờ cùng lý do: «Bổ sung 07:56, 12:02: mất điện».
      final byReason = <String, List<String>>{};
      for (final e in edited.entries) {
        byReason.putIfAbsent(e.value, () => []).add(fmtT(e.key));
      }
      final editNotes = <String>[
        for (final e in byReason.entries) 'Bổ sung ${e.value.join(', ')}${e.key.isEmpty ? '' : ': ${e.key}'}',
      ];
      // Phiếu chờ duyệt: gắn vào ô thiếu (mốc Vào / Ra) gần giờ xin bổ sung nhất.
      final pendingAt = <int, String>{}; // mốc: 2k = Vào k+1, 2k+1 = Ra k+1
      final pendingNotes = <String>[];
      int boundMin(int bi) => bi.isEven ? x.slots[bi ~/ 2].start : x.slots[bi ~/ 2].end;
      final dayBase = DateTime(x.day.year, x.day.month, x.day.day);
      final punchMins = [for (final p in r?.displayPunchTimes ?? const <DateTime>[]) p.difference(dayBase).inMinutes];
      final seenPending = <String>{};
      for (final pa in pendingAdds['${x.code}|${_shiftDateKeyFmt.format(x.day)}'] ??
          const <({int minute, String reason})>[]) {
        // Bỏ phiếu xin bổ sung đúng giờ đã có trong máy, và phiếu trùng nhau.
        if (punchMins.any((m) => (m - pa.minute).abs() <= 1)) continue;
        if (!seenPending.add('${pa.minute}|${pa.reason}')) continue;
        int? best;
        for (var k = 0; k < x.slots.length && !x.noShift; k++) {
          if (leaveSlots.contains(k) || x.slots[k].start < 0) continue;
          for (final (bi, miss) in [(2 * k, x.a.ins[k] == null), (2 * k + 1, x.a.outs[k] == null)]) {
            if (!miss || pendingAt.containsKey(bi)) continue;
            if (best == null || (pa.minute - boundMin(bi)).abs() < (pa.minute - boundMin(best)).abs()) best = bi;
          }
        }
        if (best != null) pendingAt[best] = pa.reason.isEmpty ? tr('Chờ duyệt') : pa.reason;
        final hm = '${(pa.minute ~/ 60).toString().padLeft(2, '0')}:${(pa.minute % 60).toString().padLeft(2, '0')}';
        pendingNotes.add('Chờ duyệt bổ sung $hm${pa.reason.isEmpty ? '' : ': ${pa.reason}'}');
      }
      void putPunch(int c, DateTime? v, int bi, bool odd, bool missing, String missText) {
        if (v != null) {
          final ed = edited.containsKey(v);
          put(c, t(fmtT(v)),
              bg: ed ? _dailyEditedBg : (odd ? _dailyOddBg : null),
              fg: ed ? _dailyEditedFg : (odd ? _dailyOddFg : null));
        } else if (pendingAt.containsKey(bi)) {
          // Giống mẫu khách («mất điện»): ghi lý do xin bổ sung ngay ô thiếu.
          put(c, t(pendingAt[bi]!), bg: _dailyPendingBg, fg: _dailyPendingFg);
        } else if (missing) {
          put(c, t(missText), bg: _dailyMissingBg, fg: _dailyMissingFg);
        } else {
          put(c, t(''));
        }
      }

      put(0, t(x.code));
      put(1, t(x.name), left: true);
      put(2, t(DateFormat('dd/MM/yyyy').format(x.day)));
      put(3, t(r?.dayOfWeek ?? _dailyWeekdayLabel(x.day)));
      put(4, t(x.dept), left: true);
      put(5, t(x.noShift ? '' : x.shiftLabel), left: true);

      final notes = <String>[];
      for (var k = 0; k < maxSlots; k++) {
        final c = slotCol0 + k * 3;
        if (k >= x.slots.length || (!x.noShift && x.slots[k].start < 0)) {
          put(c, t(''));
          put(c + 1, t(''));
          put(c + 2, t(''));
          continue;
        }
        final inT = x.a.ins[k];
        final outT = x.a.outs[k];
        final odd = (inT == null) != (outT == null);
        // Hôm nay: nửa ca chưa kết thúc thì chưa báo thiếu.
        final slotOpen = x.day == todayD && today.hour * 60 + today.minute < x.slots[k].end;
        final checkSlot = checkMissing && !slotOpen && !leaveSlots.contains(k);
        if (leaveSlots.contains(k)) {
          // Giống mẫu khách: ghi loại nghỉ ngay ô Vào / Ra của nửa ca nghỉ.
          // Gộp ô Vào + Ra cho đủ chỗ tên loại nghỉ.
          _excelMergedText(sheet,
              row: row,
              colStart: c,
              colEnd: c + 1,
              text: leaveLabel,
              style: st(bg: _dailyLeaveBg, fg: _dailyLeaveFg));
          put(c + 2, excel_lib.DoubleCellValue(0), fmt: hours);
          continue;
        }
        // Nghỉ cả ca (không chấm vào lẫn ra) → để trống ca đó, chỉ ghi chú; thiếu một lần chấm mới tô đỏ.
        if (inT == null && outT == null && checkSlot && hasAnyPunch &&
            !pendingAt.containsKey(2 * k) && !pendingAt.containsKey(2 * k + 1)) {
          notes.add('Không chấm ca ${k + 1}');
        }
        final missText = tr('Thiếu');
        final missing = checkSlot && odd;
        putPunch(c, inT, 2 * k, odd, missing, missText);
        if (inT == null && missing && !pendingAt.containsKey(2 * k)) notes.add('Thiếu vào ${k + 1}');
        putPunch(c + 1, outT, 2 * k + 1, odd, missing, missText);
        if (outT == null && missing && !pendingAt.containsKey(2 * k + 1)) notes.add('Thiếu ra ${k + 1}');
        var h = 0.0;
        if (inT != null && outT != null) {
          final base = DateTime(x.day.year, x.day.month, x.day.day);
          final sl = x.slots[k];
          var a0 = inT.difference(base).inMinutes;
          var b0 = outT.difference(base).inMinutes;
          if (!x.noShift) {
            a0 = math.max(a0, sl.start);
            b0 = math.min(b0, sl.end);
          }
          h = math.max(0, b0 - a0) / 60.0;
        }
        put(c + 2, excel_lib.DoubleCellValue(double.parse(h.toStringAsFixed(2))), fmt: hours);
      }

      var c = afterSlots;
      put(c++, excel_lib.DoubleCellValue(double.parse((r?.workHours ?? 0).toStringAsFixed(2))), fmt: hours);
      put(c++, excel_lib.DoubleCellValue(_congRound(r?.workCount ?? 0)), fmt: work);
      put(c++, excel_lib.IntCellValue(r?.lateMinutes ?? 0));
      put(c++, excel_lib.IntCellValue(r?.earlyMinutes ?? 0));
      final st0 = leave?['status'];
      final leaveApproved = st0 == 1 || '$st0'.toLowerCase() == 'approved';
      put(c++, t(leaveLabel), left: true);
      put(c++, t(leave == null ? '' : (leaveApproved ? 'Đã duyệt' : 'Chờ duyệt')));
      put(c++,
          excel_lib.DoubleCellValue(leave == null
              ? 0
              : double.parse((widget.standardWorkHours * (halfLeave ? 0.5 : 1)).toStringAsFixed(2))),
          fmt: hours);
      // Ngày màn hình ghi Vắng (dòng lấp) → file cũng ghi Vắng, kể cả NV chưa gán ca / chấm một lần mỗi ngày
      // (hai trường hợp này không kiểm thiếu cặp nên checkMissing = false).
      final absentFill = r?.fillKind == AttendanceFillDayKind.absent;
      final status = <String>[
        if (holiday) restDayWork ? 'Đi làm ngày lễ' : 'Ngày lễ',
        if (weeklyOff) restDayWork ? 'Đi làm ngày nghỉ' : (scheduleOff ? r!.fillKind!.label : 'Nghỉ tuần'),
        if (leave != null)
          [
            halfLeave ? 'Nghỉ phép nửa ca' : 'Nghỉ phép',
            if ('${leave['reason'] ?? ''}'.trim().isNotEmpty) '${leave['reason']}'.trim(),
          ].join(': '),
        if (x.noShift && hasAnyPunch) 'Chưa gán ca',
        if ((checkMissing || absentFill) && !hasAnyPunch && x.day != todayD && pendingNotes.isEmpty) 'Vắng' else ...notes,
        if (r?.fillKind == AttendanceFillDayKind.notYet && notes.isEmpty && pendingNotes.isEmpty) r!.fillKind!.label,
        ...editNotes,
        ...pendingNotes,
        if (x.a.extra.isNotEmpty) 'Ngoài ca: ${x.a.extra.map((d) => DateFormat('HH:mm').format(d)).join(', ')}',
      ];
      final bad = notes.isNotEmpty || ((checkMissing || absentFill) && !hasAnyPunch && x.day != todayD);
      put(c, t(status.map(tr).join(' · ')),
          left: true, fg: bad ? _dailyMissingFg : null);
      row++;
    }
    final lastDataRow = row - 1;

    // Dòng tổng.
    final sumCols = <int>[
      for (var k = 0; k < maxSlots; k++) slotCol0 + k * 3 + 2,
      afterSlots, afterSlots + 1, afterSlots + 2, afterSlots + 3, afterSlots + 6,
    ];
    for (var c = 0; c <= lastCol; c++) {
      final excel_lib.CellValue v;
      // Cột Mã NV hẹp → «TỔNG CỘNG» ở cột Tên, số NV / dòng ở cột Ca làm việc (rộng) cho khỏi đè chữ.
      if (c == 1) {
        v = excel_lib.TextCellValue(tr('TỔNG CỘNG'));
      } else if (c == 5) {
        v = excel_lib.TextCellValue(tr('$exportedEmployees nhân viên · ${rows.length} dòng'));
      } else if (sumCols.contains(c) && lastDataRow >= firstDataRow) {
        v = excel_lib.FormulaCellValue('SUM(${_excelRef(c, firstDataRow)}:${_excelRef(c, lastDataRow)})');
      } else {
        v = excel_lib.TextCellValue('');
      }
      final isInt = c == afterSlots + 2 || c == afterSlots + 3;
      _excelSetCell(sheet, row, c, v,
          style: st(
              bg: _dailyTotalBg,
              bold: true,
              left: c == 1 || c == 5,
              fmt: c == afterSlots + 1 ? work : (sumCols.contains(c) && !isInt ? hours : null)));
    }

    final widths = <double>[
      10, 22, 11, 7, 18, 26,
      for (var k = 0; k < maxSlots; k++) ...[8, 8, 9],
      9, 7, 9, 9, 15, 13, 10, 30,
    ];
    for (var i = 0; i < widths.length; i++) {
      sheet.setColumnWidth(i, widths[i]);
    }

    final encoded = wb.encode();
    if (encoded == null) return;
    final bytes = ExcelReportBuilder.fitSheetToA4Landscape(encoded, pagesTall: math.max(1, (rows.length / 40).ceil()));
    final fileName =
        'Cham_cong_hang_ngay_${DateFormat('ddMMyyyy').format(range.start)}_${DateFormat('ddMMyyyy').format(range.end)}.xlsx';
    await file_saver.saveAndOpenFileBytes(
        bytes, fileName, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    if (mounted) {
      NotificationOverlayManager().showSuccess(
          title: 'Xuất Excel', message: tr('Đã lưu $exportedEmployees nhân viên vào Tải về/SBOX HRM: $fileName'));
    }
  }

  /// Trong tệp Excel, luôn tiếng Việt; trên màn hình dùng [trWeekday].
  String _dailyWeekdayLabel(DateTime d) =>
      const ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'][d.weekday - 1];

  /// Chọn mẫu file Excel: theo từng nhân viên (cũ) hay bảng liền chấm công hằng ngày.
  Future<String?> _pickShiftExcelTemplate() => showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(tr('Chọn mẫu Excel')),
          children: [
            ListTile(
              leading: const Icon(Icons.view_list_outlined),
              title: Text(tr('Chấm công hằng ngày (bảng liền)')),
              subtitle: Text(tr('Mỗi ngày một dòng · Vào/Ra theo ca sáng – chiều · tô màu thiếu chấm, ngày nghỉ')),
              onTap: () => Navigator.pop(ctx, 'daily'),
            ),
            ListTile(
              leading: const Icon(Icons.people_outline),
              title: Text(tr('Theo từng nhân viên')),
              subtitle: Text(tr('Mỗi nhân viên một khối · có thông tin và ô ký tên')),
              onTap: () => Navigator.pop(ctx, 'blocks'),
            ),
          ],
        ),
      );

  String? _excelFilterDescription() {
    final parts = <String>[
      if ((widget.orgFilterLabel ?? '').isNotEmpty) widget.orgFilterLabel!,
    ];
    if (_selectedEmployeeIds.isNotEmpty) {
      parts.add('${_selectedEmployeeIds.length} nhân viên được chọn');
    }
    if (_shiftFilter != 'all') {
      parts.add(_shiftStatusFilterLabel());
    }
    if (_dayScope == AttendanceDayScope.punchedOnly) parts.add(_dayScope.label);
    if (_punchLayout == AttendancePunchLayout.byShift) parts.add(_punchLayout.label);
    return parts.isEmpty ? null : parts.join(' · ');
  }

  List<String> _shiftPngDetailRowCells(
      _DailyShiftRecord r, int stt, int punchCols) {
    final cells = <String>[
      '$stt',
      r.dayOfWeek,
      DateFormat('dd/MM/yyyy').format(r.date),
      if (_showPunchBranchColumn) r.punchLocation,
    ];
    for (var p = 0; p < punchCols; p++) {
      cells.add(_punchTextAtColumn(r, p));
    }
    cells.addAll([
      r.lateMinutes > 0 ? '${r.lateMinutes}P' : '',
      r.earlyMinutes > 0 ? '${r.earlyMinutes}P' : '',
      r.overtimeMinutes > 0 ? '${r.overtimeMinutes}P' : '',
      r.workHours > 0 ? _formatHoursMinutes(r.workHours) : '',
      if (_showTravelColumns)
        _travelHoursForShiftRecord(r) > 0
            ? _formatHoursMinutes(_travelHoursForShiftRecord(r))
            : '',
      r.decimalHours > 0 ? r.decimalHours.toStringAsFixed(2) : '',
      r.hourlyPay ? 'Theo giờ' : (r.workCount > 0 ? _congLabel(r.workCount) : ''),
      _shiftHoursDetailLabel(r),
      r.status,
    ]);
    return cells;
  }

  List<String> _shiftPngTotalRowCells(
      _ShiftEmployeePeriodTotals totals, int punchCols) {
    final cells = <String>[
      '',
      'TỔNG CỘNG',
      '${totals.presentDays} ngày',
      if (_showPunchBranchColumn) '',
    ];
    for (var p = 0; p < punchCols; p++) {
      cells.add('');
    }
    cells.addAll([
      totals.lateMinutes > 0 ? '${totals.lateMinutes}P' : '',
      totals.earlyMinutes > 0 ? '${totals.earlyMinutes}P' : '',
      totals.overtimeMinutes > 0 ? '${totals.overtimeMinutes}P' : '',
      totals.workHours > 0 ? _formatHoursMinutes(totals.workHours) : '',
      if (_showTravelColumns)
        _travelHoursTotalForShiftEmployee(
                  employeeId: totals.employeeId,
                  employeeCode: totals.employeeCode) >
              0
            ? _formatHoursMinutes(_travelHoursTotalForShiftEmployee(
                employeeId: totals.employeeId, employeeCode: totals.employeeCode))
            : '',
      totals.decimalHours > 0 ? totals.decimalHours.toStringAsFixed(2) : '',
      totals.totalWork > 0 ? _congLabel(totals.totalWork) : '',
      '',
      '',
    ]);
    return cells;
  }

  static const double _pngPad = 12.0;

  List<List<String>> _pngShiftBuildSampleRows({
    required List<String> orderedIds,
    required Map<String, List<_DailyShiftRecord>> byEmployee,
    required Map<String, _ShiftEmployeePeriodTotals> empTotals,
    required int punchCols,
  }) {
    final rows = <List<String>>[];
    for (final id in orderedIds) {
      final empRows = byEmployee[id] ?? [];
      for (var i = 0; i < empRows.length; i++) {
        rows.add(_shiftPngDetailRowCells(empRows[i], i + 1, punchCols));
      }
      final totals = empTotals[id];
      if (totals != null) {
        rows.add(_shiftPngTotalRowCells(totals, punchCols));
      }
    }
    return rows;
  }

  List<double> _pngShiftRawColWidths(
    List<String> headers,
    List<List<String>> allRows,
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
      // Cột trạng thái / tên ca cần rộng hơn để không đè chữ.
      final maxW = (_showPunchBranchColumn && c == 3) || c >= headers.length - 2
          ? 180.0
          : 130.0;
      widths.add(w.clamp(52, maxW));
    }
    return widths;
  }

  String _pngFitText(
    dynamic ctx,
    String text,
    double maxWidth,
    String font,
  ) {
    if (text.isEmpty || maxWidth <= 8) return text;
    ctx.font = font;
    try {
      if (ctx.measureText(text).width <= maxWidth - 8) return text;
      var s = text;
      while (s.length > 1 && ctx.measureText('$s…').width > maxWidth - 8) {
        s = s.substring(0, s.length - 1);
      }
      return '$s…';
    } catch (_) {
      return text.length > 18 ? '${text.substring(0, 17)}…' : text;
    }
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
    double maxWidth = 0,
  }) {
    final display = maxWidth > 0 ? _pngFitText(ctx, text, maxWidth, font) : text;
    ctx.fillStyle = color;
    ctx.font = font;
    ctx.textAlign = 'center';
    ctx.fillText(display, cx, cy);
    ctx.textAlign = 'left';
  }

  void _pngDrawShiftExport(
    dynamic ctx, {
    required double width,
    required double height,
    required Map<String, _ShiftEmployeePeriodTotals> empTotals,
    required List<String> orderedIds,
    required Map<String, List<_DailyShiftRecord>> byEmployee,
    required int punchCols,
    required DateTimeRange range,
    required List<double> colWidths,
    required double tableWidth,
    String? filterDesc,
  }) {
    const rowH = 28.0;
    const headerH = 34.0;
    const infoH = 22.0;
    const titleH = 34.0;
    const periodH = 26.0;
    const gap = 10.0;
    const sigBlockH = 88.0;
    const pad = _pngPad;

    final headers = _shiftExcelDetailHeaders(punchCols);

    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, width, height);

    var y = pad;
    if (filterDesc != null) {
      _pngDrawCenteredText(ctx, 'Bộ lọc: $filterDesc', width / 2, y + 12,
          color: '#71717A', font: 'italic 11px Arial, sans-serif');
      y += 24;
    }

    final tableLeft = pad;
    final punchStart = _excelPunchStartCol;
    final shiftNameCol = punchStart + punchCols + (_showTravelColumns ? 7 : 6);
    const cellFont = '11px Arial, sans-serif';
    const cellFontBold = 'bold 11px Arial, sans-serif';

    for (var ei = 0; ei < orderedIds.length; ei++) {
      final empId = orderedIds[ei];
      final empRows = byEmployee[empId] ?? [];
      final totals = empTotals[empId];
      if (empRows.isEmpty || totals == null) continue;
      final empInfo = _employeeInfoFor(empRows.first);
      final infoLines = _shiftExportInfoLines(empInfo, empRows.first);

      _pngDrawCenteredText(
          ctx, 'BẢNG CHẤM CÔNG THEO CA', width / 2, y + 20,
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
          font: cellFontBold,
          maxWidth: colWidths[c],
        );
        x += colWidths[c];
      }
      y += headerH;

      for (var ri = 0; ri < empRows.length; ri++) {
        final cells =
            _shiftPngDetailRowCells(empRows[ri], ri + 1, punchCols);
        if (ri.isOdd) {
          ctx.fillStyle = '#F8FAFC';
          ctx.fillRect(tableLeft, y, tableWidth, rowH);
        }
        x = tableLeft;
        for (var c = 0; c < cells.length; c++) {
          final punchCol = c >= punchStart && c < punchStart + punchCols;
          String color = '#334155';
          if (punchCol && cells[c].isNotEmpty) {
            color = (c - (punchStart - 1)).isOdd ? '#059669' : '#DC2626';
          } else if (c == cells.length - 4 && cells[c].isNotEmpty) {
            color = '#16A34A';
          } else if (c >= cells.length - 3 && cells[c].isNotEmpty) {
            color = '#1D4ED8';
          }
          if (c == shiftNameCol && cells[c].isNotEmpty) {
            ctx.fillStyle = color;
            ctx.font = cellFont;
            ctx.textAlign = 'left';
            ctx.fillText(
              _pngFitText(ctx, cells[c], colWidths[c] - 8, cellFont),
              x + 6,
              y + rowH / 2 + 5,
            );
            ctx.textAlign = 'left';
          } else {
            _pngDrawCenteredText(
              ctx,
              cells[c],
              x + colWidths[c] / 2,
              y + rowH / 2 + 5,
              color: color,
              font: cellFont,
              maxWidth: colWidths[c],
            );
          }
          x += colWidths[c];
        }
        ctx.strokeStyle = '#E2E8F0';
        ctx.beginPath();
        ctx.moveTo(tableLeft, y + rowH);
        ctx.lineTo(tableLeft + tableWidth, y + rowH);
        ctx.stroke();
        y += rowH;
      }

      final totalCells = _shiftPngTotalRowCells(totals, punchCols);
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
          font: cellFontBold,
          maxWidth: colWidths[c],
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

  /// Export to Excel — mỗi nhân viên một khối: tiêu đề, thông tin, bảng chi tiết, ký.
  Future<void> exportToExcel() async {
    if (!ensureCanExport(context, 'AttendanceByShift')) return;
    if (_isExporting) return;
    final records = _shiftData;
    if (records.isEmpty) {
      // Trước đây bấm «Xuất Excel» khi không có dòng thì không có phản hồi gì.
      NotificationOverlayManager().showWarning(
          title: 'Không có dữ liệu', message: tr('Không có dữ liệu để xuất'));
      return;
    }

    final template = await _pickShiftExcelTemplate();
    if (template == null || !mounted) return;
    if (template == 'daily') {
      setState(() => _isExporting = true);
      try {
        await _exportDailySheetExcel(records);
      } catch (e) {
        debugPrint('Error exporting daily Excel: $e');
        if (mounted) {
          NotificationOverlayManager().showError(title: 'Không xuất được Excel', message: AppErrorUtils.userMessage(e));
        }
      } finally {
        if (mounted) setState(() => _isExporting = false);
      }
      return;
    }

    // Chọn cột + thứ tự trước khi xuất (nhớ theo máy nếu tích «Nhớ lựa chọn»).
    final saved = await ReportColumnPrefs.load(_excelColPrefKey, _excelColumnDefs);
    if (!mounted) return;
    final pick = await showReportColumnPicker(
      context,
      title: 'Xuất Excel — chọn cột',
      defs: _excelColumnDefs,
      initial: saved,
      confirmLabel: 'Xuất Excel',
      showRemember: true,
    );
    if (pick == null || !mounted) return;
    if (pick.remember) await ReportColumnPrefs.save(_excelColPrefKey, pick.layout);
    setState(() => _isExporting = true);

    try {
      final punchCols = _shiftPunchColCount(records);
      final columns = _excelColumnsFor(pick.layout, punchCols);
      final colCount = columns.length;
      final range = _selectedDateRange;

      final excelFile =
          ExcelReportBuilder.createWorkbook(sheetName: 'Theo ca');
      final sheet = excelFile['Theo ca'];

      for (var c = 0; c < colCount; c++) {
        sheet.setColumnWidth(c, _excelColumnWidth(columns[c].$1));
      }

      final empTotals = _employeeTotalsFrom(records);
      final byEmployee = <String, List<_DailyShiftRecord>>{};
      for (final r in records) {
        byEmployee.putIfAbsent(r.employeeId, () => []).add(r);
      }
      // File xuất: mỗi nhân viên xếp ngày tăng dần (1 → 31), không theo chiều sắp của bảng trên màn hình.
      for (final l in byEmployee.values) {
        l.sort((a, b) => a.date.compareTo(b.date));
      }
      final orderedIds = _orderedUniqueEmployeeIds(records);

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
        row = _excelWriteEmployeeShiftBlock(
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
            'Bang_cham_cong_theo_ca_${DateFormat('ddMMyyyy').format(range.start)}_${DateFormat('ddMMyyyy').format(range.end)}.xlsx';
        await file_saver.saveAndOpenFileBytes(bytes, fileName,
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        if (mounted) {
          NotificationOverlayManager().showSuccess(
              title: 'Xuất Excel',
              message: tr('Đã lưu ${orderedIds.length} nhân viên vào Tải về/SBOX HRM: $fileName'));
        }
      }
    } catch (e) {
      debugPrint('Error exporting Excel: $e');
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không xuất được Excel', message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  /// Export to PNG — cùng bố cục Excel: từng nhân viên, thông tin, bảng, ký.
  Future<void> exportToPng() async {
    if (!ensureCanExport(context, 'AttendanceByShift')) return;
    if (_isExporting) return;
    final records = _shiftData;
    if (records.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Không có dữ liệu', message: tr('Không có dữ liệu để xuất'));
      return;
    }
    setState(() => _isExporting = true);

    try {
      final punchCols = _shiftPunchColCount(records);
      final range = _selectedDateRange;
      final empTotals = _employeeTotalsFrom(records);
      final byEmployee = <String, List<_DailyShiftRecord>>{};
      for (final r in records) {
        byEmployee.putIfAbsent(r.employeeId, () => []).add(r);
      }
      // File xuất: mỗi nhân viên xếp ngày tăng dần (1 → 31), không theo chiều sắp của bảng trên màn hình.
      for (final l in byEmployee.values) {
        l.sort((a, b) => a.date.compareTo(b.date));
      }
      final orderedIds = _orderedUniqueEmployeeIds(records);
      final filterDesc = _excelFilterDescription();

      final headers = _shiftExcelDetailHeaders(punchCols);
      final sampleRows = _pngShiftBuildSampleRows(
        orderedIds: orderedIds,
        byEmployee: byEmployee,
        empTotals: empTotals,
        punchCols: punchCols,
      );
      final rawColWidths = _pngShiftRawColWidths(headers, sampleRows);
      final naturalTableW =
          rawColWidths.fold<double>(0, (sum, w) => sum + w);
      final totalWidth = math.max(1100.0, naturalTableW + 2 * _pngPad);
      final tableWidth = totalWidth - 2 * _pngPad;
      final scale = tableWidth / naturalTableW;
      final colWidths = rawColWidths.map((w) => w * scale).toList();

      var totalHeight = _pngPad;
      if (filterDesc != null) totalHeight += 24;
      for (var i = 0; i < orderedIds.length; i++) {
        final empRows = byEmployee[orderedIds[i]] ?? [];
        if (empRows.isEmpty) continue;
        final infoCount = _shiftExportInfoLines(
                _employeeInfoFor(empRows.first), empRows.first)
            .length;
        totalHeight += _pngEmployeeBlockHeight(
          infoLineCount: infoCount,
          dataRowCount: empRows.length + 1,
          addSpacer: i < orderedIds.length - 1,
        );
      }
      totalHeight += _pngPad + 16;

      void drawFn(dynamic ctx) => _pngDrawShiftExport(
            ctx,
            width: totalWidth,
            height: totalHeight,
            empTotals: empTotals,
            orderedIds: orderedIds,
            byEmployee: byEmployee,
            punchCols: punchCols,
            range: range,
            colWidths: colWidths,
            tableWidth: tableWidth,
            filterDesc: filterDesc,
          );

      final rangeLabel =
          '${DateFormat('ddMMyyyy').format(range.start)}_${DateFormat('ddMMyyyy').format(range.end)}';
      final fileName = 'Bang_cham_cong_theo_ca_$rangeLabel.png';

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

  List<Widget> _buildTableSlivers(List<_DailyShiftRecord> records) {
    if (records.isEmpty) {
      return [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(child: _buildEmptyTableCard()),
        ),
      ];
    }
    return _buildDesktopShiftSlivers(records);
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
            SizedBox(height: 12),
            Text(tr('Không có dữ liệu'),
                style: TextStyle(color: SboxColors.slate400)),
          ],
        ),
      ),
    );
  }

  static final DateFormat _shiftDateKeyFmt = DateFormat('yyyy-MM-dd');

  String _shiftRecordRowKey(_DailyShiftRecord r) =>
      '${r.employeeId}|${_shiftDateKeyFmt.format(r.date)}';

  int _shiftPunchColCount(List<_DailyShiftRecord> records) {
    var maxPunches = records.fold(
        0, (m, r) => r.punchTimes.length > m ? r.punchTimes.length : m);
    // Xếp theo ca: ô của ca trống vẫn chiếm cột (chỉ làm chiều → giờ ở Lần 3–4).
    if (_punchLayout == AttendancePunchLayout.byShift) {
      for (final r in records) {
        final n = _shiftSlotLayout(r)?.cols.length ?? 0;
        if (n > maxPunches) maxPunches = n;
      }
    }
    if (maxPunches < 4) maxPunches = 4;
    return maxPunches.isEven ? maxPunches : maxPunches + 1;
  }

  int _shiftTableColumnCount(int punchCols) =>
      _projectCells(_shiftCellKeys(punchCols), punchCols).length;

  Map<int, TableColumnWidth> _shiftDesktopColumnWidths(int punchCols) {
    final widths = <int, TableColumnWidth>{
      0: const FixedColumnWidth(44),
      1: const FixedColumnWidth(150),
      2: const FixedColumnWidth(90),
      3: const FixedColumnWidth(150),
      4: const FixedColumnWidth(56),
      5: const FixedColumnWidth(96),
    };
    var idx = 6;
    if (_showPunchBranchColumn) {
      widths[idx++] = const FixedColumnWidth(132);
    }
    for (var i = 0; i < punchCols; i++) {
      widths[idx++] = const FixedColumnWidth(64);
    }
    final base = idx;
    widths[base] = const FixedColumnWidth(64);
    widths[base + 1] = const FixedColumnWidth(64);
    widths[base + 2] = const FixedColumnWidth(64);
    widths[base + 3] = const FixedColumnWidth(72);
    idx = base + 4;
    if (_showTravelColumns) {
      widths[idx++] = const FixedColumnWidth(68);
    }
    widths[idx++] = const FixedColumnWidth(68);
    widths[idx++] = const FixedColumnWidth(56);
    widths[idx++] = const FixedColumnWidth(120);
    widths[idx] = const FixedColumnWidth(140);
    final keys = widths.keys.toList()..sort();
    final projected = _projectCells([for (final k in keys) widths[k]!], punchCols);
    return {for (var i = 0; i < projected.length; i++) i: projected[i]};
  }

  double _shiftDesktopTableMinWidth(int punchCols) => _shiftDesktopColumnWidths(punchCols)
      .values
      .fold<double>(0, (sum, w) => sum + (w as FixedColumnWidth).value);

  /// Co giãn tỷ lệ từng cột để bảng khớp [targetWidth] (fullscreen).
  Map<int, TableColumnWidth> _shiftColumnWidthsForTargetWidth(
    int punchCols,
    double targetWidth,
  ) {
    final base = _shiftDesktopColumnWidths(punchCols);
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

  Widget _shiftTableCell(Widget child, {Alignment alignment = Alignment.center}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: Align(alignment: alignment, child: child),
    );
  }

  Widget _shiftHeaderText(String text) => Text(
        tr(text),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: SboxColors.slate600,
        ),
      );

  List<String> _shiftDetailHeaders(int punchCols) {
    final headers = <String>[
      'STT',
      'Tên nhân viên',
      'Mã nhân viên',
      'Phòng ban',
      'Thứ',
      'Ngày',
      if (_showPunchBranchColumn) _punchBranchHeader,
    ];
    for (var i = 1; i <= punchCols; i++) {
      headers.add('Lần $i');
    }
    headers.addAll([
      'Đi trễ',
      'Về sớm',
      'Tăng ca',
      'Tổng giờ',
    ]);
    if (_showTravelColumns) headers.add('Đi đường');
    headers.addAll([
      'Giờ thập phân',
      'Công',
      'Tên ca',
      'Trạng thái',
    ]);
    return _projectCells(headers, punchCols);
  }

  Map<String, Map<String, int>> _employeeDaySttMap(
      List<_DailyShiftRecord> records) {
    final map = <String, Map<String, int>>{};
    final counters = <String, int>{};
    for (final r in records) {
      final n = (counters[r.employeeId] ?? 0) + 1;
      counters[r.employeeId] = n;
      map.putIfAbsent(r.employeeId, () => {})[_shiftRecordRowKey(r)] = n;
    }
    return map;
  }

  Map<String, _ShiftEmployeePeriodTotals> _employeeTotalsFrom(
      List<_DailyShiftRecord> records) {
    final map = <String, _ShiftEmployeePeriodTotals>{};
    for (final r in records) {
      map
          .putIfAbsent(
            r.employeeId,
            () => _ShiftEmployeePeriodTotals(
              employeeId: r.employeeId,
              employeeName: r.employeeName,
              employeeCode: r.employeeCode,
            ),
          )
          .add(r);
    }
    return map;
  }

  Map<String, String> _employeeLastRowKeys(List<_DailyShiftRecord> records) {
    final last = <String, String>{};
    for (final r in records) {
      last[r.employeeId] = _shiftRecordRowKey(r);
    }
    return last;
  }

  List<Map<String, dynamic>>? _infoLookupSrc;
  Map<String, Map<String, dynamic>> _infoLookupCache = const {};

  /// Mã NV / PIN / id / user id → hồ sơ. Nhớ theo danh sách NV (trước đây dựng lại cho từng dòng bảng —
  /// cửa hàng đông NV × kỳ tháng làm màn giật).
  Map<String, Map<String, dynamic>> _employeeInfoLookup() {
    final list = widget.employeesList;
    if (list == null) return <String, Map<String, dynamic>>{};
    if (identical(list, _infoLookupSrc)) return _infoLookupCache;
    final map = <String, Map<String, dynamic>>{};
    for (final emp in list) {
      void reg(String? key) {
        if (key != null && key.isNotEmpty) map[key] = emp;
      }
      reg(emp['employeeCode']?.toString());
      reg(emp['pin']?.toString());
      reg(emp['id']?.toString());
      reg(emp['applicationUserId']?.toString());
    }
    _infoLookupSrc = list;
    _infoLookupCache = map;
    return map;
  }

  /// Ngày [day] nằm trong thời gian làm việc của NV (từ «Ngày vào làm» đến «Ngày nghỉ việc»).
  /// NV mới vào / nghỉ việc giữa kỳ: ngày ngoài khoảng đó không phải ngày vắng.
  static bool _employedOn(Map<String, dynamic>? info, DateTime day) {
    if (info == null) return true;
    DateTime? dateOnly(dynamic v) {
      final p = DateTime.tryParse('${v ?? ''}');
      if (p == null) return null;
      final l = p.isUtc ? p.toLocal() : p;
      return DateTime(l.year, l.month, l.day);
    }
    final d = DateTime(day.year, day.month, day.day);
    final join = dateOnly(info['joinDate']);
    if (join != null && d.isBefore(join)) return false;
    final resign = dateOnly(info['resignationDate']);
    if (resign != null && d.isAfter(resign)) return false;
    return true;
  }

  Map<String, dynamic>? _employeeInfoFor(_DailyShiftRecord r) {
    final lookup = _employeeInfoLookup();
    return lookup[r.employeeId] ??
        lookup[r.employeeCode] ??
        lookup[r.employeeId];
  }

  String _employeeDisplayName(Map<String, dynamic>? info, _DailyShiftRecord r) {
    if (info == null) return r.employeeName;
    // Họ trước tên sau (lastName = họ, firstName = tên); ưu tiên fullName trên hồ sơ.
    final fullName = info['fullName']?.toString().trim() ?? '';
    if (fullName.isNotEmpty) return fullName;
    final fn = info['firstName']?.toString() ?? '';
    final ln = info['lastName']?.toString() ?? '';
    final full = '$ln $fn'.trim();
    return full.isNotEmpty ? full : r.employeeName;
  }

  List<String> _shiftExportInfoLines(
    Map<String, dynamic>? empInfo,
    _DailyShiftRecord sample,
  ) {
    final displayName = _employeeDisplayName(empInfo, sample);
    final department = empInfo?['department']?.toString() ??
        empInfo?['departmentName']?.toString() ??
        '';
    final phone =
        empInfo?['phoneNumber']?.toString() ?? empInfo?['phone']?.toString() ?? '';
    final branch = empInfo?['branchName']?.toString() ?? '';
    final position = empInfo?['position']?.toString() ?? '';
    final pin = empInfo?['pin']?.toString() ?? '';
    final lines = <String>[
      'Họ và tên: ${displayName.isNotEmpty ? displayName : '—'}',
      'Mã nhân viên: ${sample.employeeCode.isNotEmpty ? sample.employeeCode : '—'}',
    ];
    if (pin.isNotEmpty && pin != sample.employeeCode) {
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

  List<String> _orderedUniqueEmployeeIds(List<_DailyShiftRecord> records) {
    final seen = <String>{};
    final order = <String>[];
    for (final r in records) {
      if (seen.add(r.employeeId)) order.add(r.employeeId);
    }
    return order;
  }

  TableRow _buildShiftHeaderTableRow(int punchCols) {
    final cells = _shiftDetailHeaders(punchCols)
        .map((h) => _shiftTableCell(_shiftHeaderText(h)))
        .toList();
    return TableRow(
      decoration: const BoxDecoration(color: SboxColors.slate50),
      children: cells,
    );
  }

  Widget _buildShiftPunchCell(_DailyShiftRecord r, int punchIndex) {
    final layout = _shiftSlotLayout(r);
    if (layout != null) return Center(child: _buildSlotPunchCell(r, punchIndex, layout));
    return Center(child: _buildPunchTimeCell(r, punchIndex, inTable: true));
  }

  /// Màu nền dòng — cùng bảng màu mẫu Excel hằng ngày: đi làm ngày nghỉ / lễ (xanh ngọc), ngày lễ (tím nhạt),
  /// ngày nghỉ tuần không đi làm (xanh lá nhạt). Ngày thường: null (giữ màu xen kẽ).
  Color? _shiftRowTint(_DailyShiftRecord r) {
    final fill = r.fillKind;
    if (fill != null && fill != AttendanceFillDayKind.absent && fill != AttendanceFillDayKind.notYet) return fill.rowTint;
    final holiday = _getHolidayRate(r.date, r.employeeCode) != null;
    final weeklyOff = !holiday && _isWeeklyOffDay(r.date, r.employeeCode);
    if (!holiday && !weeklyOff) return null;
    if (r.punchTimes.isNotEmpty) return const Color(0xFFCFFAFE);
    return holiday ? const Color(0xFFEDE9FE) : (SboxColors.posApp ? SboxColors.brand50 : Color(0xFFDCFCE7));
  }

  /// Chú thích màu nền dòng (cùng màu mẫu Excel hằng ngày).
  Widget _shiftRowLegend() {
    Widget item(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: SboxColors.slate200),
            ),
          ),
          const SizedBox(width: 6),
          Text(tr(label), style: const TextStyle(fontSize: 11, color: SboxColors.slate600)),
        ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(spacing: 16, runSpacing: 6, children: [
        item((SboxColors.posApp ? SboxColors.brand50 : Color(0xFFDCFCE7)), 'Ngày nghỉ tuần'),
        item(const Color(0xFFCFFAFE), 'Đi làm ngày nghỉ / lễ'),
        item(const Color(0xFFEDE9FE), 'Ngày lễ'),
        if (_dayScope == AttendanceDayScope.allDays) ...[
          item(AttendanceFillDayKind.approvedLeave.rowTint!, 'Nghỉ phép'),
          item(AttendanceFillDayKind.pendingLeave.rowTint!, 'Phép chờ duyệt'),
        ],
      ]),
    );
  }

  /// Xếp giờ chấm theo ca (Lần 1–2 ca thứ nhất, Lần 3–4 ca thứ hai…): mọi dòng khi chọn «Giờ chấm theo ca»
  /// (chỉ làm chiều → Lần 3–4), còn không thì chỉ ngày thiếu chấm để ô thiếu nằm đúng chỗ — vd. thiếu ra ca
  /// sáng thì Lần 2 báo thiếu, giờ vào chiều ở Lần 3 (không dồn lên Lần 2).
  /// Trả về chỉ số giờ chấm cho từng ô; null = không xếp được (giờ ngoài ca, chưa gán ca…) → hiển thị theo thứ tự.
  ShiftPunchColumns? _shiftSlotLayout(_DailyShiftRecord r) {
    final cached = _slotLayoutCache[r];
    if (cached != null) return cached.$1;
    final layout = _computeShiftSlotLayout(r);
    _slotLayoutCache[r] = (layout,);
    return layout;
  }

  /// Giờ (HH:mm) ở cột Lần [col + 1] — cùng cách xếp với bảng trên màn hình (Excel / PNG).
  String _punchTextAtColumn(_DailyShiftRecord r, int col) {
    final layout = _shiftSlotLayout(r);
    final pi = layout == null ? col : (col < layout.cols.length ? layout.cols[col] : null);
    if (pi == null || pi >= r.displayPunchTimes.length) return '';
    return DateFormat('HH:mm').format(r.displayPunchTimes[pi]);
  }

  /// Ghép giờ chấm vào ca theo thiết lập lần chấm của cửa hàng. Ca trong ngày của nhân viên ([_dailyTemplatesFor])
  /// nhận hết các giờ thì theo các ca đó (đúng cột «Tên ca»). Còn lại (giờ ngoài các ca đó: đi trễ quá mức bị coi là ca
  /// khác, làm ca không được gán…) so thêm ca được gán và mọi ca của cửa hàng, chọn cách khớp giờ nhất.
  /// [isFirst]: kết quả là các ca trong ngày của nhân viên. null = không có ca nào để xếp.
  ({
    List<Map<String, dynamic>> templates,
    List<({int start, int end})> slots,
    List<({int inCol, int outCol})> columns,
    ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) a,
    bool isFirst,
  })? _configuredPlacement(String employeeId, String employeeCode, List<String> shiftNames, List<DateTime> punches, DateTime day) {
    final columnsOf = AttendancePunchSlots.withDefaults(_punchSlotShifts(), _punchSlots);
    final base = DateTime(day.year, day.month, day.day);
    final first = _dailyTemplatesFor(employeeId, employeeCode, shiftNames);
    final guid = _employeeCodeToGuid[employeeCode] ?? employeeId;
    final ids = _employeeGuidToShiftTemplateIds[guid] ??
        _employeeGuidToShiftTemplateIds[employeeId] ??
        const <String>[];
    final attempts = [
      first,
      <Map<String, dynamic>>[
        ...first,
        for (final id in ids)
          if (_shiftTemplateMap[id] != null && !first.contains(_shiftTemplateMap[id])) _shiftTemplateMap[id]!,
      ],
      _shiftTemplateMap.values.toList(),
    ];
    ({
      List<Map<String, dynamic>> templates,
      List<({int start, int end})> slots,
      List<({int inCol, int outCol})> columns,
      ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) a,
      bool isFirst,
    })? best;
    var bestCost = 0;
    for (var i = 0; i < attempts.length; i++) {
      // Cùng giờ thì ưu tiên ca không nghỉ trưa (Ca sáng + Ca chiều) trước ca cả ngày có nghỉ trưa.
      final sorted = [...attempts[i]]
        ..sort((a, b) {
          final split = _dailySlotsOf([a]).length.compareTo(_dailySlotsOf([b]).length);
          if (split != 0) return split;
          return _parseTimeSpanToMinutes(a['startTime']?.toString())
              .compareTo(_parseTimeSpanToMinutes(b['startTime']?.toString()));
        });
      final slots = <({int start, int end})>[];
      final columns = <({int inCol, int outCol})>[];
      for (final st in sorted) {
        final cols = columnsOf[st['id']?.toString()];
        if (cols == null) continue;
        final halves = _dailySlotsOf([st]);
        for (var h = 0; h < halves.length; h++) {
          slots.add(halves[h]);
          columns.add((inCol: cols[h * 2] - 1, outCol: cols[h * 2 + 1] - 1));
        }
      }
      if (slots.isEmpty) continue;
      final a = _dailyAssignPunches(punches, day, slots);
      final placed = (templates: sorted, slots: slots, columns: columns, a: a, isFirst: i == 0);
      if (i == 0 && a.extra.isEmpty) return placed;
      // Điểm phạt (phút): lệch giờ ca + ca chỉ có một lần chấm + giờ không thuộc ca nào.
      var cost = a.extra.length * 1000;
      for (var k = 0; k < slots.length; k++) {
        final pIn = a.ins[k], pOut = a.outs[k];
        if (pIn != null) cost += (pIn.difference(base).inMinutes - slots[k].start).abs();
        if (pOut != null) cost += (pOut.difference(base).inMinutes - slots[k].end).abs();
        if ((pIn == null) != (pOut == null)) cost += 240;
      }
      if (best == null || cost < bestCost) {
        best = placed;
        bestCost = cost;
      }
    }
    return best;
  }

  ShiftPunchColumns? _configuredSlotLayout(_DailyShiftRecord r) {
    final p = _configuredPlacement(r.employeeId, r.employeeCode, r.shiftNames, r.punchTimes, r.date);
    if (p == null) return null;
    return ShiftPunchColumns.place(
      punches: r.punchTimes,
      ins: p.a.ins,
      outs: p.a.outs,
      extra: p.a.extra,
      columns: p.columns,
    );
  }

  /// Excel hằng ngày theo thiết lập lần chấm: Lần 1–2 là Vào 1 / Ra 1, Lần 3–4 là Vào 2 / Ra 2… để ca chiều luôn ở Vào 2,
  /// kể cả người chỉ làm chiều. Nhóm cột theo lần chấm vào của khung ca. Nhóm không thuộc ca nào trong ngày: start < 0.
  ({
    String label,
    List<({int start, int end})> slots,
    ({List<DateTime?> ins, List<DateTime?> outs, List<DateTime> extra}) a,
  })? _dailyConfiguredRow(String employeeId, String employeeCode, List<String> shiftNames, List<DateTime> punches, DateTime day) {
    if (_punchSlots.isEmpty) return null;
    final p = _configuredPlacement(employeeId, employeeCode, shiftNames, punches, day);
    if (p == null) return null;
    final groupOf = [for (final c in p.columns) c.inCol ~/ 2];
    final n = groupOf.fold<int>(0, (m, g) => g + 1 > m ? g + 1 : m);
    const unused = (start: -1, end: -1);
    final slots = List<({int start, int end})>.filled(n, unused);
    final ins = List<DateTime?>.filled(n, null);
    final outs = List<DateTime?>.filled(n, null);
    final extra = [...p.a.extra];
    bool filled(int k) => p.a.ins[k] != null || p.a.outs[k] != null;
    for (var k = 0; k < p.slots.length; k++) {
      if (!filled(k)) continue;
      final g = groupOf[k];
      if (slots[g].start >= 0) {
        // Hai ca cùng một nhóm cột mà đều có giờ: giờ ca sau ghi ở ô «Ngoài ca», không làm mất.
        extra.addAll([if (p.a.ins[k] != null) p.a.ins[k]!, if (p.a.outs[k] != null) p.a.outs[k]!]);
        continue;
      }
      slots[g] = p.slots[k];
      ins[g] = p.a.ins[k];
      outs[g] = p.a.outs[k];
    }
    // Ca trong ngày của nhân viên không có giờ chấm: vẫn giữ nhóm cột để báo «Không chấm ca».
    if (p.isFirst) {
      for (var k = 0; k < p.slots.length; k++) {
        if (!filled(k) && slots[groupOf[k]].start < 0) slots[groupOf[k]] = p.slots[k];
      }
    }
    extra.sort();
    // Ca ghi ở cột «Ca làm việc»: ca trong ngày của nhân viên, hoặc các ca thật sự có giờ chấm khi phải xét thêm ca khác.
    final shown = <Map<String, dynamic>>[];
    var idx = 0;
    for (final st in p.templates) {
      final halves = _dailySlotsOf([st]).length;
      var any = p.isFirst;
      for (var h = 0; h < halves && idx + h < p.slots.length; h++) {
        if (filled(idx + h)) any = true;
      }
      idx += halves;
      if (any) shown.add(st);
    }
    shown.sort((a, b) => _parseTimeSpanToMinutes(a['startTime']?.toString())
        .compareTo(_parseTimeSpanToMinutes(b['startTime']?.toString())));
    return (label: _dailyShiftLabel(shown), slots: slots, a: (ins: ins, outs: outs, extra: extra));
  }

  ShiftPunchColumns? _computeShiftSlotLayout(_DailyShiftRecord r) {
    if (r.punchTimes.isEmpty) return null;
    if (_punchLayout == AttendancePunchLayout.byShift && _punchSlots.isNotEmpty) {
      final configured = _configuredSlotLayout(r);
      if (configured != null) return configured;
    }
    if (_punchLayout != AttendancePunchLayout.byShift && !r.status.contains('Thiếu')) return null;
    final templates = _dailyTemplatesFor(r.employeeId, r.employeeCode, r.shiftNames);
    final slots = _dailySlotsOf(templates);
    if (slots.isEmpty || r.punchTimes.length > slots.length * 2) return null;
    final a = _dailyAssignPunches(r.punchTimes, r.date, slots);
    if (a.extra.isNotEmpty) return null;
    final layout = <int?>[
      for (var k = 0; k < slots.length; k++) ...[
        a.ins[k] == null ? null : r.punchTimes.indexOf(a.ins[k]!),
        a.outs[k] == null ? null : r.punchTimes.indexOf(a.outs[k]!),
      ],
    ];
    // Đã đúng thứ tự (vd. chỉ thiếu ra ca cuối) → giữ cách hiển thị cũ.
    final positional = [for (var i = 0; i < layout.length; i++) i < r.punchTimes.length ? i : null];
    if (listEquals(layout, positional)) return null;
    return ShiftPunchColumns(layout, {for (var i = 0; i < layout.length; i++) i: i.isEven ? i + 1 : i - 1});
  }

  Widget _buildSlotPunchCell(_DailyShiftRecord record, int col, ShiftPunchColumns layout) {
    if (col >= layout.cols.length) {
      return const Text('—', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: SboxColors.slate300));
    }
    final pi = layout.cols[col];
    if (pi != null) return _buildPunchTimeCell(record, pi, inTable: true, slotCol: col);
    final isIn = col.isEven;
    final pairCol = layout.pairOf[col];
    final now = DateTime.now();
    final past = DateTime(record.date.year, record.date.month, record.date.day)
        .isBefore(DateTime(now.year, now.month, now.day));
    // Ca có một lần chấm → ô còn lại là thiếu chấm; ca trống cả hai → nghỉ ca đó, để trống.
    final missing = past && pairCol != null && pairCol < layout.cols.length && layout.cols[pairCol] != null;
    final onTap = widget.allowCorrection ? () => _showManualPunchDialog(record) : null;
    final canQuickAdd = widget.allowCorrection && widget.directApplyCorrections;
    final sugg = canQuickAdd ? _shiftSuggestions(record, isIn) : const <TimeSuggestion>[];
    Future<bool> Function(TimeSuggestion)? quickAdd =
        canQuickAdd ? (sg) => _quickAddShiftPunch(record, isIn, sg) : null;
    final rowKey = _shiftRecordRowKey(record);
    return ValueListenableBuilder<String?>(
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
    );
  }

  /// Ô giờ chấm — click để thêm (ô trống kế tiếp) hoặc sửa/xóa (đã có giờ).
  List<TimeSuggestion> _shiftSuggestions(_DailyShiftRecord record, bool isIn) =>
      shiftTimeSuggestions(widget.shiftTemplates, isIn: isIn, preferredNames: record.shiftNames);

  /// Phiếu chờ duyệt (vd quản lý sửa công của chính mình) thì giờ CHƯA đổi — không báo «Đã sửa giờ».
  void _showQuickPunchSaved(Map<String, dynamic> result, String title, String message) {
    final applied = isAttendanceCorrectionAutoApplied(result);
    NotificationOverlayManager().showSuccess(
        title: applied ? title : 'Đã gửi yêu cầu',
        message: applied ? message : attendanceCorrectionSuccessMessage(result, expectedDirect: true));
  }

  /// Thêm nhanh giờ từ gợi ý ca.
  Future<bool> _quickAddShiftPunch(_DailyShiftRecord record, bool isIn, TimeSuggestion sg) async {
    final day = sg.nextDay ? record.date.add(const Duration(days: 1)) : record.date;
    final result = await ApiService().createAttendanceCorrection(
      action: 0,
      pin: record.employeeCode,
      employeeName: record.employeeName,
      employeeCode: record.employeeCode,
      newDate: DateTime(day.year, day.month, day.day),
      newTime: '${sg.hm}:00',
      newType: isIn ? 'CheckIn' : 'CheckOut',
      reason: 'Thêm nhanh trên bảng theo ca: ${sg.hm} (${sg.label})',
    );
    if (!mounted) return false;
    if (result['isSuccess'] == true) {
      _showQuickPunchSaved(result, 'Đã thêm giờ', '${record.employeeName}: ${sg.hm}');
      _notifyDataChanged();
      return true;
    }
    NotificationOverlayManager().showError(title: 'Không thêm được giờ chấm công', message: attendanceCorrectionErrorMessage(result));
    return false;
  }

  /// Sửa nhanh trong ô (bấm đúp → gõ giờ → Enter) — chỉ khi quyền áp dụng trực tiếp.
  Future<bool> _quickEditShiftPunch(_DailyShiftRecord record, int punchIndex, TimeOfDay t) async {
    final originalTime = record.punchTimes[punchIndex];
    final preferredId = punchIndex < record.attendanceIds.length ? record.attendanceIds[punchIndex] : null;
    final attendanceId = resolveAttendanceIdForPunch(
      attendances: widget.attendances,
      employeeKey: record.employeeId,
      employeeCode: record.employeeCode,
      workDate: record.date,
      punchTime: originalTime,
      preferredId: preferredId,
      logicalDayOf: (x) => _getLogicalDate(x, employeeKey: record.employeeId),
    );
    final newTime = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';
    final result = await ApiService().createAttendanceCorrection(
      action: 1,
      pin: record.employeeCode,
      employeeName: record.employeeName,
      employeeCode: record.employeeCode,
      attendanceId: attendanceId,
      oldDate: DateTime(originalTime.year, originalTime.month, originalTime.day),
      oldTime: correctionTimeOnly(originalTime),
      newDate: DateTime(originalTime.year, originalTime.month, originalTime.day),
      newTime: newTime,
      newType: punchIndex.isEven ? 'CheckIn' : 'CheckOut',
      reason: 'Sửa nhanh trên bảng theo ca: ${DateFormat('HH:mm').format(originalTime)} → ${newTime.substring(0, 5)}',
    );
    if (!mounted) return false;
    if (result['isSuccess'] == true) {
      _showQuickPunchSaved(result, 'Đã sửa giờ', '${record.employeeName}: ${newTime.substring(0, 5)}');
      _notifyDataChanged();
      return true;
    }
    final msg = result['message']?.toString();
    NotificationOverlayManager()
        .showError(title: 'Không sửa được giờ chấm công', message: msg != null && msg.isNotEmpty ? msg : 'Kiểm tra kết nối rồi thử lại.');
    return false;
  }

  /// Ô giờ chấm — bấm để sửa / xoá, bấm đúp sửa nhanh; ô trống kế tiếp để thêm.
  Widget _buildPunchTimeCell(_DailyShiftRecord record, int punchIndex, {bool inTable = false, int? slotCol}) {
    // Xếp theo ca: vào / ra theo vị trí ô ([slotCol]), không theo thứ tự lần chấm.
    final isIn = (slotCol ?? punchIndex).isEven;

    if (punchIndex < record.punchTimes.length) {
      final displayTime = punchIndex < record.displayPunchTimes.length
          ? record.displayPunchTimes[punchIndex]
          : record.punchTimes[punchIndex];
      var tone = PunchTone.normal;
      String? hint;
      if (isIn && punchIndex == 0 && record.lateMinutes > 0) {
        tone = PunchTone.warn;
        hint = 'Đi muộn ${record.lateMinutes} phút';
      } else if (!isIn && punchIndex == record.punchTimes.length - 1 && record.earlyMinutes > 0) {
        tone = PunchTone.warn;
        hint = 'Về sớm ${record.earlyMinutes} phút';
      }
      final id = punchIndex < record.attendanceIds.length ? record.attendanceIds[punchIndex].toLowerCase() : null;
      return PunchTimeChip(
        time: displayTime,
        isIn: isIn,
        tone: tone,
        toneHint: hint,
        editMarkTooltip: id == null ? null : editMarkTooltip(_editMarks[id]),
        readOnly: !widget.allowCorrection,
        onTap: widget.allowCorrection ? () => _showEditPunchDialog(record, punchIndex) : null,
        onQuickSave: widget.allowCorrection && widget.directApplyCorrections
            ? (t) => _quickEditShiftPunch(record, punchIndex, t)
            : null,
        suggestions: widget.allowCorrection && widget.directApplyCorrections
            ? _shiftSuggestions(record, isIn)
            : const [],
      );
    }

    if (punchIndex == record.punchTimes.length) {
      final now = DateTime.now();
      final past = DateTime(record.date.year, record.date.month, record.date.day)
          .isBefore(DateTime(now.year, now.month, now.day));
      // Số lần chấm lẻ chưa chắc là thiếu (bấm trùng / chấm thêm đã được ghép theo ca) — theo kết quả tính công.
      // Ô trống kế tiếp là ô «Ra» — chỉ báo khi thật sự thiếu giờ ra (thiếu vào đã báo ở cột trạng thái).
      final missing = past &&
          record.punchTimes.length.isOdd &&
          (record.status.contains('Thiếu ra') || record.status.contains('Thiếu chấm'));
      final onTap = widget.allowCorrection ? () => _showManualPunchDialog(record) : null;
      final canQuickAdd = widget.allowCorrection && widget.directApplyCorrections;
      final sugg = canQuickAdd ? _shiftSuggestions(record, isIn) : const <TimeSuggestion>[];
      Future<bool> Function(TimeSuggestion)? quickAdd =
          canQuickAdd ? (sg) => _quickAddShiftPunch(record, isIn, sg) : null;
      if (!inTable) {
        return EmptyPunchCell(isIn: isIn, missing: missing, onTap: onTap, suggestions: sugg, onQuickAdd: quickAdd);
      }
      final rowKey = _shiftRecordRowKey(record);
      return ValueListenableBuilder<String?>(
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
      );
    }

    return const Text('—', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: SboxColors.slate300));
  }

  TableRow _buildShiftEmployeeSubtotalRow(
    _ShiftEmployeePeriodTotals totals,
    int punchCols,
    String department,
  ) {
    final cells = <Widget>[
      _shiftTableCell(const SizedBox.shrink()),
      _shiftTableCell(
        Text(tr('Σ ${totals.employeeName}'),
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 12, fontWeight: FontWeight.w700, color: SboxColors.slate900)),
      ),
      _shiftTableCell(Text(tr(totals.employeeCode),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, color: SboxColors.slate500))),
      _shiftTableCell(Text(tr(department),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, color: SboxColors.slate500))),
      _shiftTableCell(Text(tr('Tổng'),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700, color: SboxColors.brand700))),
      _shiftTableCell(Text(tr('${totals.presentDays} ngày'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
      if (_showPunchBranchColumn)
        _shiftTableCell(Text(tr('—'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: SboxColors.slate400))),
    ];
    for (var i = 0; i < punchCols; i++) {
      cells.add(_shiftTableCell(Text(tr('—'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: SboxColors.slate400))));
    }
    cells.addAll([
      _shiftTableCell(Text(trDuration(totals.lateMinutes > 0 ? '${totals.lateMinutes}P' : '—'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
      _shiftTableCell(Text(trDuration(totals.earlyMinutes > 0 ? '${totals.earlyMinutes}P' : '—'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
      _shiftTableCell(Text(trDuration(totals.overtimeMinutes > 0 ? '${totals.overtimeMinutes}P' : '—'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
      _shiftTableCell(Text(
          trDuration(totals.workHours > 0 ? _formatHoursMinutes(totals.workHours) : '—'),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: totals.workHours > 0 ? SboxColors.okSwatch : SboxColors.slate400))),
      if (_showTravelColumns)
        _shiftTableCell(_buildTravelHoursCell(
          _travelHoursTotalForShiftEmployee(
            employeeId: totals.employeeId,
            employeeCode: totals.employeeCode,
          ),
          bold: true,
        )),
      _shiftTableCell(Text(
          tr(totals.decimalHours > 0 ? totals.decimalHours.toStringAsFixed(2) : '—'),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: totals.decimalHours > 0
                  ? SboxColors.brand700
                  : SboxColors.slate400))),
      _shiftTableCell(Text(
          tr(totals.totalWork > 0 ? _congLabel(totals.totalWork) : '—'),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: totals.totalWork > 0
                  ? SboxColors.brand700
                  : SboxColors.slate400))),
      _shiftTableCell(Text(tr('—'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: SboxColors.slate400))),
      _shiftTableCell(Text(tr('—'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: SboxColors.slate400))),
    ]);
    return TableRow(
      decoration: const BoxDecoration(
        color: SboxColors.brand50,
        border: Border(
          top: BorderSide(color: SboxColors.brand200),
          bottom: BorderSide(color: SboxColors.brand200, width: 2),
        ),
      ),
      children: _projectCells(cells, punchCols),
    );
  }

  List<TableRow> _buildShiftDataTableRows(
    List<_DailyShiftRecord> paged,
    List<_DailyShiftRecord> allRecords,
    int punchCols,
    Map<String, Map<String, int>> daySttMap,
  ) {
    final empTotals = _employeeTotalsFrom(allRecords);
    final empLastKeys = _employeeLastRowKeys(allRecords);
    final infoLookup = _employeeInfoLookup();
    String deptOf(String id, String code) => _departmentOfInfo(infoLookup[id] ?? infoLookup[code]);
    final rows = <TableRow>[];
    String? zebraEmp;
    var zebraOdd = false;

    for (final r in paged) {
      final stt = daySttMap[r.employeeId]?[_shiftRecordRowKey(r)] ?? 1;
      final cells = <Widget>[
        _shiftTableCell(Text(tr('$stt'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: SboxColors.slate500))),
        _shiftTableCell(
          InkWell(
            onTap: () => _showRecordDetail(r),
            child: Text(trName(r.employeeName),
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w500)),
          ),
        ),
        _shiftTableCell(Text(tr(r.employeeCode),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 12))),
        _shiftTableCell(Text(tr(deptOf(r.employeeId, r.employeeCode)),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: SboxColors.slate600))),
        _shiftTableCell(Text(trWeekday(r.date.weekday),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
        _shiftTableCell(Text(tr(DateFormat('dd/MM/yyyy').format(r.date)),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 12))),
        if (_showPunchBranchColumn)
          _shiftTableCell(_punchLocationCell(r.punchLocation,
              assignedBranch: _assignedBranchFor(r))),
      ];
      for (var i = 0; i < punchCols; i++) {
        cells.add(_shiftTableCell(_buildShiftPunchCell(r, i)));
      }
      cells.addAll([
        _shiftTableCell(Text(trDuration(r.lateMinutes > 0 ? '${r.lateMinutes}P' : '—'),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 11))),
        _shiftTableCell(Text(trDuration(r.earlyMinutes > 0 ? '${r.earlyMinutes}P' : '—'),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 11))),
        _shiftTableCell(Text(trDuration(r.overtimeMinutes > 0 ? '${r.overtimeMinutes}P' : '—'),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 11))),
        _shiftTableCell(Text(
            trDuration(r.workHours > 0 ? _formatHoursMinutes(r.workHours) : '—'),
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: r.workHours > 0 ? SboxColors.okSwatch : SboxColors.slate500))),
        if (_showTravelColumns)
          _shiftTableCell(_buildTravelHoursCell(_travelHoursForShiftRecord(r),
              record: r)),
        _shiftTableCell(Text(
            tr(r.decimalHours > 0 ? r.decimalHours.toStringAsFixed(2) : '—'),
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12,
                color: r.decimalHours > 0
                    ? SboxColors.brand700
                    : SboxColors.slate500))),
        _shiftTableCell(Text(
            tr(r.hourlyPay ? 'Theo giờ' : (r.workCount > 0 ? _congLabel(r.workCount) : '—')),
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: r.workCount > 0 ? SboxColors.brand700 : SboxColors.slate500))),
        _shiftTableCell(
          Text(tr(_shiftHoursDetailLabel(r)),
              textAlign: TextAlign.left,
              style: const TextStyle(fontSize: 10)),
          alignment: Alignment.centerLeft,
        ),
        _shiftTableCell(
          Center(
            child: _buildStatusBadge(r.status, r.statusColor, record: r),
          ),
        ),
      ]);
      final rowKey = _shiftRecordRowKey(r);
      if (zebraEmp != r.employeeId) {
        zebraEmp = r.employeeId;
        zebraOdd = !zebraOdd;
      }
      rows.add(TableRow(
        decoration: BoxDecoration(
          color: _shiftRowTint(r) ?? (zebraOdd ? Colors.white : const Color(0xFFF7FAFC)),
          border: const Border(bottom: BorderSide(color: Color(0xFFEFF3F7))),
        ),
        children: [
          for (final c in _projectCells(cells, punchCols))
            HoverRowCell(rowKey: rowKey, hovered: _hoveredRow, child: c),
        ],
      ));

      if (empLastKeys[r.employeeId] == _shiftRecordRowKey(r)) {
        final totals = empTotals[r.employeeId];
        if (totals != null) {
          rows.add(_buildShiftEmployeeSubtotalRow(
              totals, punchCols, deptOf(totals.employeeId, totals.employeeCode)));
        }
      }
    }
    return rows;
  }

  Widget _buildShiftDesktopTable({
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

  void _openDetailTableFullscreen({
    required List<_DailyShiftRecord> allRecords,
    required int punchCols,
  }) {
    if (allRecords.isEmpty) return;
    final vBody = ScrollController();
    final daySttMap = _employeeDaySttMap(allRecords);
    final headerRow = _buildShiftHeaderTableRow(punchCols);
    final dataRows = _buildShiftDataTableRows(
      allRecords,
      allRecords,
      punchCols,
      daySttMap,
    );

    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) => Dialog.fullscreen(
        child: Scaffold(
          backgroundColor: SboxColors.slate50,
          appBar: AppBar(
            title: Text(tr('Bảng chấm công theo ca'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
          body: LayoutBuilder(
            builder: (context, constraints) {
              final viewportWidth = constraints.maxWidth;
              final columnWidths =
                  _shiftColumnWidthsForTargetWidth(punchCols, viewportWidth);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: viewportWidth,
                    decoration: const BoxDecoration(
                      color: SboxColors.slate50,
                      border: Border(
                          bottom: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: _buildShiftDesktopTable(
                      columnWidths: columnWidths,
                      rows: [headerRow],
                    ),
                  ),
                  Expanded(
                    child: Scrollbar(
                      thumbVisibility: true,
                      controller: vBody,
                      child: SingleChildScrollView(
                        controller: vBody,
                        primary: false,
                        child: SizedBox(
                          width: viewportWidth,
                          child: _buildShiftDesktopTable(
                            columnWidths: columnWidths,
                            rows: dataRows,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      border:
                          Border(top: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: Text(tr('${allRecords.length} bản ghi · ${daySttMap.length} nhân viên'),
                      style: TextStyle(
                          fontSize: 12, color: SboxColors.slate600),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ).whenComplete(vBody.dispose);
  }

  List<Widget> _buildDesktopShiftSlivers(List<_DailyShiftRecord> records) {
    _ensureDesktopTableScrollLinked();
    final totalRows = records.length;
    final totalPages = (totalRows / _rowsPerPage).ceil();
    if (_currentPage >= totalPages && totalPages > 0) {
      _currentPage = totalPages - 1;
    }
    final startIndex = _currentPage * _rowsPerPage;
    final endIndex = (startIndex + _rowsPerPage).clamp(0, totalRows);
    final paged = totalRows > 0
        ? records.sublist(startIndex, endIndex)
        : <_DailyShiftRecord>[];
    final punchCols = _shiftPunchColCount(records);
    final columnWidths = _shiftDesktopColumnWidths(punchCols);
    final tableMinWidth = _shiftDesktopTableMinWidth(punchCols);
    final daySttMap = _employeeDaySttMap(records);
    final headerRow = _buildShiftHeaderTableRow(punchCols);
    final dataRows = _buildShiftDataTableRows(
      paged,
      records,
      punchCols,
      daySttMap,
    );
    const headerH = 44.0;

    Widget buildHeaderTable() => _buildShiftDesktopTable(
          columnWidths: columnWidths,
          rows: [headerRow],
        );
    Widget buildBodyTable() => _buildShiftDesktopTable(
          columnWidths: columnWidths,
          rows: dataRows,
        );

    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverPersistentHeader(
          pinned: true,
          delegate: PinnedBoxHeaderDelegate(
            extent: headerH,
            backgroundColor: SboxColors.slate50,
            child: LayoutBuilder(
              builder: (context, constraints) => Scrollbar(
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
              ),
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12)),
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
                                  child: buildBodyTable(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  _shiftRowLegend(),
                  _buildPaginationBar(
                    totalRows,
                    totalPages,
                    onOpenFullscreen: () => _openDetailTableFullscreen(
                      allRecords: records,
                      punchCols: punchCols,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      const SliverPadding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
        sliver: SliverToBoxAdapter(child: SizedBox(height: 8)),
      ),
    ];
  }

  _ShiftLeaveCtx _verticalShiftLeaveContext() {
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

  String _verticalShiftPunchText(_DailyShiftRecord r) {
    final p1 =
        r.displayPunchTimes.isNotEmpty ? r.displayPunchTimes.first : null;
    final p2 = r.displayPunchTimes.length >= 2 ? r.displayPunchTimes[1] : null;
    final inStr = p1 != null ? DateFormat('HH:mm').format(p1) : '—';
    final outStr = p2 != null ? DateFormat('HH:mm').format(p2) : '—';
    final lines = <String>['$inStr·$outStr'];
    if (r.shiftNames.isNotEmpty) {
      lines.add(r.shiftNames.join(' · '));
    }
    if (_showPunchBranchColumn && r.punchLocation.isNotEmpty) {
      lines.add(r.punchLocation);
    }
    return lines.join('\n');
  }

  String _verticalShiftMinutesLabel(int minutes) =>
      minutes > 0 ? trDuration('${minutes}p') : '—';

  String _verticalShiftWorkCountLabel(double workCount) {
    if (workCount <= 0) return '—';
    return _congLabel(workCount);
  }

  /// Số công: làm tròn 1 chữ số thập phân, số tròn không có phần lẻ (1 · 0.5 · 4.5).
  static double _congRound(double v) => (v * 10).round() / 10;
  static String _congLabel(double v) {
    final r = _congRound(v);
    return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(1);
  }

  Widget _verticalShiftAbsenceCell({
    required DateTime date,
    required String empId,
    required String empName,
    required String empCode,
    required AttendanceLeaveLookup leaveLookup,
    required Map<String, String> empUserIdMap,
    required Map<String, String> hrEmpIdMap,
  }) {
    // Ngày trước khi vào làm / sau khi nghỉ việc: không phải ngày vắng.
    final info = _employeeInfoLookup()[empCode] ?? _employeeInfoLookup()[empId];
    if (!_employedOn(info, date)) {
      return mobileAttendanceAbsenceLabel('—', color: SboxColors.slate400);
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
                        final record = _placeholderShiftForAbsent(
                          empId: empId,
                          empName: empName,
                          empCode: empCode,
                          date: date,
                        );
                        _showManualPunchDialog(record, isIn: true);
                      }
                    : null,
              );
            }
          : null,
    );
  }

  MobileAttendanceShiftVerticalTable _buildVerticalShiftTable({
    required String empId,
    required String empName,
    required String empCode,
    required List<_DailyShiftRecord> records,
    String? title,
  }) {
    final lookup = <String, _DailyShiftRecord>{};
    for (final r in records) {
      if (r.employeeId == empId) {
        lookup[DateFormat('yyyy-MM-dd').format(r.date)] = r;
      }
    }
    // Chỉ ngày có chấm: bỏ ngày không có dòng (bảng dọc mặc định hiện đủ ngày trong kỳ).
    final dates = attendanceDaysInRange(_selectedDateRange)
        .where((d) =>
            _dayScope == AttendanceDayScope.allDays ||
            lookup.containsKey(DateFormat('yyyy-MM-dd').format(d)))
        .toList();
    final empRecords = records.where((r) => r.employeeId == empId);
    final shiftLabels = _orderedShiftHourLabels(empRecords);
    final leaveCtx = _verticalShiftLeaveContext();
    final today = DateTime.now();

    final rows = dates.map((date) {
      final record = lookup[DateFormat('yyyy-MM-dd').format(date)];
      final isToday = date.year == today.year &&
          date.month == today.month &&
          date.day == today.day;
      return MobileAttendanceShiftVerticalRow(
        day: attendanceVerticalDateShort(date),
        weekday: trWeekday(date.weekday),
        attendance: record == null || record.punchTimes.isEmpty
            ? _verticalShiftAbsenceCell(
                date: date,
                empId: empId,
                empName: empName,
                empCode: empCode,
                leaveLookup: leaveCtx.leaveLookup,
                empUserIdMap: leaveCtx.empUserIdMap,
                hrEmpIdMap: leaveCtx.hrEmpIdMap,
              )
            : mobileAttendancePunchText(_verticalShiftPunchText(record)),
        shiftHours: _shiftHourCells(record, shiftLabels),
        totalWork: record != null
            ? _verticalShiftWorkCountLabel(record.workCount)
            : '—',
        totalHours: record != null && record.workHours > 0
            ? trDuration(_formatHoursMinutes(record.workHours))
            : '—',
        travelHours: record != null
            ? (_travelHoursForShiftRecord(record) > 0
                ? trDuration(_formatHoursMinutes(_travelHoursForShiftRecord(record)))
                : (widget.allowCorrection ? '+' : '—'))
            : '—',
        late: record != null
            ? _verticalShiftMinutesLabel(record.lateMinutes)
            : '—',
        early: record != null
            ? _verticalShiftMinutesLabel(record.earlyMinutes)
            : '—',
        overtime: record != null
            ? _verticalShiftMinutesLabel(record.overtimeMinutes)
            : '—',
        isToday: isToday,
        onTap: record != null ? () => _showRecordDetail(record) : null,
      );
    }).toList();

    var totalWork = 0.0;
    var totalHours = 0.0;
    var totalTravel = 0.0;
    var lateMinutes = 0;
    var earlyMinutes = 0;
    var overtimeMinutes = 0;
    var presentDays = 0;
    final shiftTotals = <String, double>{};
    for (final r in records) {
      if (r.employeeId != empId) continue;
      totalWork += r.workCount;
      totalHours += r.workHours;
      totalTravel += _travelHoursForShiftRecord(r);
      lateMinutes += r.lateMinutes;
      earlyMinutes += r.earlyMinutes;
      overtimeMinutes += r.overtimeMinutes;
      if (r.displayPunchTimes.isNotEmpty) presentDays++;
      r.hoursByShiftName.forEach((name, hours) {
        shiftTotals[name] = (shiftTotals[name] ?? 0) + hours;
      });
    }

    final totalRow = rows.isEmpty
        ? null
        : MobileAttendanceShiftVerticalRow(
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
              for (final name in shiftLabels)
                (shiftTotals[name] ?? 0) > 0
                    ? trDuration(_formatHoursMinutes(shiftTotals[name]!))
                    : '—',
            ],
            totalWork:
                totalWork > 0 ? _verticalShiftWorkCountLabel(totalWork) : '—',
            totalHours: totalHours > 0
                ? trDuration(_formatHoursMinutes(totalHours))
                : '—',
            travelHours: totalTravel > 0
                ? trDuration(_formatHoursMinutes(totalTravel))
                : '—',
            late: _verticalShiftMinutesLabel(lateMinutes),
            early: _verticalShiftMinutesLabel(earlyMinutes),
            overtime: _verticalShiftMinutesLabel(overtimeMinutes),
          );

    return MobileAttendanceShiftVerticalTable(
      title: title ?? 'Bảng dọc · $empName',
      rows: rows,
      totalRow: totalRow,
      shiftHourLabels: shiftLabels,
      showTravel: _showTravelColumns,
    );
  }

  void _showEmployeeVerticalShiftSheet({
    required String empId,
    required String empName,
    required String empCode,
    required List<_DailyShiftRecord> records,
    _ShiftEmpAgg? agg,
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
                if (agg != null) _shiftEmployeeDetailHeader(agg),
                _buildVerticalShiftTable(
                  empId: empId,
                  empName: empName,
                  empCode: empCode,
                  records: records,
                  title: 'Chi tiết theo ca',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildMobileVerticalShiftSlivers(List<_DailyShiftRecord> records) {
    if (records.isEmpty) return const [];
    final empId = records.first.employeeId;
    final empName = records.first.employeeName;
    final empCode = records.first.employeeCode;

    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        sliver: SliverToBoxAdapter(
          child: _buildVerticalShiftTable(
            empId: empId,
            empName: empName,
            empCode: empCode,
            records: records,
          ),
        ),
      ),
    ];
  }

  // ─── Mobile: danh sách NV theo ca (tap xem chi tiết) ─────────────────────

  String _mobileShiftEmployeeInitials(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    String first(String s) => s.isNotEmpty ? s[0] : '';
    if (parts.length == 1) return first(parts[0]).toUpperCase();
    return '${first(parts[0])}${first(parts.last)}'.toUpperCase();
  }

  Widget _mobileShiftMetricChip({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Column(
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(height: 3),
            Text(
              tr(value),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            Text(
              tr(label),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 8,
                color: color.withValues(alpha: 0.85),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileShiftHourChip({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Text(
        tr('$label $value'),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  List<_DailyShiftRecord> _shiftRecordsForEmployee(
    List<_DailyShiftRecord> records,
    String empId,
  ) =>
      records.where((r) => r.employeeId == empId).toList();

  /// Gom bản ghi ca → mỗi NV một bản tổng (danh sách mobile + ô số bấm được).
  List<_ShiftEmpAgg> _shiftAggregates(List<_DailyShiftRecord> records) {
    final fp = Object.hash(identityHashCode(records), records.length, _selectedEmployeeIds.length, _dayScope,
        _shiftFilter, identityHashCode(widget.employeesList));
    if (_shiftAggFp == fp && _shiftAggCache != null) return _shiftAggCache!;

    final names = <String, String>{};
    final codes = <String, String>{};
    final byEmp = <String, List<_DailyShiftRecord>>{};
    for (final r in records) {
      names[r.employeeId] = r.employeeName;
      codes[r.employeeId] = r.employeeCode;
      byEmp.putIfAbsent(r.employeeId, () => []).add(r);
    }
    final infoLookup = _employeeInfoLookup();
    final rosterById = <String, Map<String, dynamic>>{};
    final roster = widget.employeesList;
    if (roster != null) {
      for (final emp in roster) {
        final code = emp['employeeCode']?.toString() ?? '';
        final pin = emp['pin']?.toString() ?? '';
        final id = code.isNotEmpty ? code : pin;
        if (id.isEmpty) continue;
        rosterById[id] = emp;
        if (names.containsKey(id)) continue;
        if (_selectedEmployeeIds.isNotEmpty &&
            !_selectedEmployeeIds.contains(id) &&
            !_selectedEmployeeIds.contains(code) &&
            !_selectedEmployeeIds.contains(pin)) {
          continue;
        }
        names[id] = _rosterNameOf(emp) ??
            emp['name']?.toString() ??
            emp['employeeName']?.toString() ??
            '-';
        codes[id] = code.isNotEmpty ? code : id;
      }
    }
    // «Chỉ ngày có chấm» không có dòng lấp → phân loại ngày không chấm như dòng lấp (phép / lễ / lịch / ngày vào làm),
    // chỉ khi không lọc trạng thái (hoặc lọc «Thiếu chấm» — dòng Vắng thuộc bộ lọc đó).
    final classifyUnpunched = _dayScope == AttendanceDayScope.punchedOnly &&
        (_shiftFilter == 'all' || _shiftFilter == 'missing');
    final leaveCtx = classifyUnpunched ? _verticalShiftLeaveContext() : null;

    final dates = attendanceDaysInRange(_selectedDateRange);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final out = <_ShiftEmpAgg>[];
    for (final e in names.entries) {
      final id = e.key;
      final code = codes[id] ?? id;
      final hourly = _isHourlyPay(code) || _isHourlyPay(id);
      final rs = byEmp[id] ?? const <_DailyShiftRecord>[];
      final agg = _ShiftEmpAgg(id: id, name: e.value, code: code, hourly: hourly, records: rs);
      final empInfo = rosterById[id] ?? infoLookup[id] ?? infoLookup[code];
      final byDay = <DateTime, List<_DailyShiftRecord>>{};
      for (final r in rs) {
        byDay.putIfAbsent(DateTime(r.date.year, r.date.month, r.date.day), () => []).add(r);
        agg.hours += r.workHours;
        agg.work += r.workCount;
        if (r.lateMinutes > 0) {
          agg.lateMinutes += r.lateMinutes;
          agg.lateCount++;
        }
        if (r.earlyMinutes > 0) {
          agg.earlyMinutes += r.earlyMinutes;
          agg.earlyCount++;
        }
        if (r.overtimeMinutes > 0) {
          agg.otMinutes += r.overtimeMinutes;
          agg.otCount++;
        }
      }
      for (final d in dates) {
        final day = DateTime(d.year, d.month, d.day);
        final list = byDay[day] ?? const <_DailyShiftRecord>[];
        final isPast = day.isBefore(today);
        final punched = list.where((r) => r.displayPunchTimes.isNotEmpty).toList();
        AttendanceDayState state;
        if (punched.isNotEmpty) {
          agg.presentDays++;
          final missing = isPast &&
              punched.any((r) => r.missingPunchHints.isNotEmpty || r.displayPunchTimes.length.isOdd);
          if (missing) agg.missingDays.add(day);
          final late = punched.any((r) => r.lateMinutes > 0);
          if (late) agg.lateDays.add(day);
          final wc = punched.fold<double>(0, (a, r) => a + r.workCount);
          state = late || punched.any((r) => r.earlyMinutes > 0)
              ? AttendanceDayState.late
              : missing
                  ? AttendanceDayState.partial
                  : (hourly || wc >= 1)
                      ? AttendanceDayState.full
                      : AttendanceDayState.partial;
        } else if (day.isAfter(today)) {
          state = AttendanceDayState.future;
        } else {
          final fill = list.map((r) => r.fillKind).whereType<AttendanceFillDayKind>().firstOrNull;
          if (fill != null) {
            switch (fill) {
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
          } else if (!_employedOn(empInfo, day) || hourly || _isWeeklyOffDay(day, code)) {
            state = AttendanceDayState.off;
          } else if (!isPast) {
            state = AttendanceDayState.future;
          } else if (leaveCtx != null && empInfo != null) {
            // Trước đây mọi ngày không chấm (kể cả nghỉ phép, ngày lễ, ngày chưa vào làm, hoặc mọi ngày không
            // khớp bộ lọc trạng thái) đều bị đếm «Vắng».
            switch (_rosterFillKind(empInfo, day, leaveCtx)) {
              case AttendanceFillDayKind.absent:
                agg.absentDays.add(day);
                state = AttendanceDayState.absent;
              case AttendanceFillDayKind.approvedLeave:
              case AttendanceFillDayKind.pendingLeave:
                agg.leaveDays++;
                state = AttendanceDayState.off;
              default:
                state = AttendanceDayState.off;
            }
          } else {
            state = AttendanceDayState.off;
          }
        }
        if (list.isNotEmpty) agg.byDay[day] = list;
        agg.dayStates.add((day, state));
      }
      if (!hourly) {
        agg.expected = expectedWorkDaysSoFar(
            dates, (d) => !_employedOn(empInfo, d) || _isWeeklyOffDay(d, code));
      }
      out.add(agg);
    }
    _shiftAggFp = fp;
    _shiftAggCache = out;
    return out;
  }

  static String _fmtWorkShort(double w) => w <= 0
      ? '0'
      : (w % 1 == 0 ? w.toInt().toString() : w.toStringAsFixed(1));

  static String _fmtHourNum(double h) => SboxFmt.number(double.parse(h.toStringAsFixed(1)));

  static String _dayList(List<DateTime> days) {
    final shown = days.take(6).map((d) => '${d.day}/${d.month}').join(', ');
    return days.length > 6 ? '$shown…' : shown;
  }

  String _shiftAggPrimary(_ShiftEmpAgg a) => a.hourly
      ? '${_fmtHourNum(a.hours)} giờ'
      : (a.expected > 0 ? '${_fmtWorkShort(a.work)}/${a.expected} công' : '${_fmtWorkShort(a.work)} công');

  List<AttendanceMetricPart> _shiftAggParts(_ShiftEmpAgg a) => [
        if (a.hourly)
          AttendanceMetricPart('${a.presentDays} buổi')
        else ...[
          AttendanceMetricPart('${_fmtHourNum(a.hours)} giờ'),
          AttendanceMetricPart('${a.presentDays} ngày'),
        ],
        if (a.absentDays.isNotEmpty) AttendanceMetricPart('${a.absentDays.length} vắng', color: SboxColors.danger),
        if (a.lateCount > 0) AttendanceMetricPart('${a.lateCount} trễ', color: SboxColors.warningText),
        if (a.missingDays.isNotEmpty)
          AttendanceMetricPart('${a.missingDays.length} thiếu chấm', color: SboxColors.warningText),
        if (a.earlyCount > 0) AttendanceMetricPart('${a.earlyCount} về sớm'),
        if (a.leaveDays > 0) AttendanceMetricPart('${a.leaveDays} phép'),
      ];

  void _openShiftEmployeeDetail(_ShiftEmpAgg a) {
    _showEmployeeVerticalShiftSheet(
      empId: a.id,
      empName: a.name,
      empCode: a.code,
      records: a.records,
      agg: a,
    );
  }

  /// Ô số bấm → danh sách người.
  void _showShiftPeople({
    required String title,
    String? subtitle,
    required List<_ShiftEmpAgg> people,
    required String Function(_ShiftEmpAgg a) line,
    required String Function(_ShiftEmpAgg a) trailing,
    Color? trailingColor,
  }) {
    showAttendancePeopleSheet(
      context,
      title: title,
      subtitle: subtitle,
      rows: [
        for (final a in people)
          AttendancePersonRow(
            name: a.name,
            subtitle: [line(a), if (a.hourly) 'Lương theo giờ'].join(' · '),
            trailing: trailing(a),
            trailingColor: trailingColor,
            onTap: () => _openShiftEmployeeDetail(a),
          ),
      ],
    );
  }

  static const _mobileSortLabels = {
    'issue': 'Nhiều vấn đề trước',
    'absent': 'Vắng nhiều',
    'late': 'Trễ nhiều',
    'lowWork': 'Ít công',
    'hours': 'Nhiều giờ',
    'name': 'Tên A→Z',
  };

  List<_ShiftEmpAgg> _sortedShiftAggs(List<_ShiftEmpAgg> list) {
    int issueScore(_ShiftEmpAgg a) => a.absentDays.length * 2 + a.missingDays.length + a.lateCount;
    final out = List<_ShiftEmpAgg>.from(list);
    out.sort((a, b) {
      int c;
      switch (_mobileSort) {
        case 'issue':
          c = issueScore(b).compareTo(issueScore(a));
        case 'absent':
          c = b.absentDays.length.compareTo(a.absentDays.length);
        case 'late':
          c = b.lateMinutes.compareTo(a.lateMinutes);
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


  /// Kỳ chỉ 1 ngày (Hôm nay / Hôm qua) → mặc định xem theo ngày.
  bool get _mobileByDayResolved {
    if (_mobileByDay != null) return _mobileByDay!;
    final r = _selectedDateRange;
    return DateTime(r.start.year, r.start.month, r.start.day) ==
        DateTime(r.end.year, r.end.month, r.end.day);
  }

  AttendanceDayEntry _shiftDayEntryFor(_ShiftEmpAgg a, DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final list = a.byDay[d] ?? const <_DailyShiftRecord>[];
    final punched = list.where((r) => r.displayPunchTimes.isNotEmpty).toList();
    final state = a.dayStates
        .firstWhere((x) => x.$1 == d, orElse: () => (d, AttendanceDayState.none))
        .$2;
    if (punched.isNotEmpty) {
      final times = [for (final r in punched) ...r.displayPunchTimes]..sort();
      String hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      final odd = punched.any((r) => r.displayPunchTimes.length.isOdd);
      return AttendanceDayEntry(
        name: a.name,
        hourly: a.hourly,
        punchText: times.map(hm).join(' – '),
        hours: punched.fold<double>(0, (s, r) => s + r.workHours),
        lateMinutes: punched.fold<int>(0, (s, r) => s + r.lateMinutes),
        earlyMinutes: punched.fold<int>(0, (s, r) => s + r.earlyMinutes),
        present: true,
        working: d == today && odd,
        missing: d.isBefore(today) && odd,
        onTap: () => _showRecordDetail(punched.first),
      );
    }
    final fill = list.map((r) => r.fillKind).whereType<AttendanceFillDayKind>().firstOrNull;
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
      onTap: () => _openShiftEmployeeDetail(a),
    );
  }

  List<Widget> _buildMobileShiftDaySlivers(List<_DailyShiftRecord> records) {
    final aggs = _shiftAggregates(records);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dates = attendanceDaysInRange(_selectedDateRange).where((d) => !d.isAfter(today)).toList();
    if (dates.isEmpty) return const [];
    var day = _mobileDay;
    if (day == null || !dates.contains(day)) day = dates.last;
    final issues = <DateTime, Set<String>>{};
    for (final a in aggs) {
      for (final d in [...a.absentDays, ...a.missingDays, ...a.lateDays]) {
        (issues[d] ??= {}).add(a.id);
      }
    }
    if (_mobileDay == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_dayStripCtrl.hasClients) _dayStripCtrl.jumpTo(_dayStripCtrl.position.maxScrollExtent);
      });
    }
    return attendanceDayViewSlivers(
      context: context,
      dates: dates,
      selectedDay: day,
      onDay: (d) => setState(() => _mobileDay = d),
      issuesByDay: {for (final e in issues.entries) e.key: e.value.length},
      entries: [for (final a in aggs) _shiftDayEntryFor(a, day)],
      chipKey: _dayChip,
      onChip: (k) => setState(() => _dayChip = _dayChip == k ? 'all' : k),
      dayStripController: _dayStripCtrl,
    );
  }

  List<Widget> _buildMobileEmployeeShiftSummarySlivers(
    List<_DailyShiftRecord> records,
  ) {
    final all = _shiftAggregates(records);
    bool hasIssue(_ShiftEmpAgg a) => a.absentDays.isNotEmpty || a.missingDays.isNotEmpty || a.lateCount > 0;
    final filters = [
      AttendanceListFilter('all', 'Tất cả', all.length),
      AttendanceListFilter('issue', 'Có vấn đề', all.where(hasIssue).length, danger: true),
      AttendanceListFilter('absent', 'Có vắng', all.where((a) => a.absentDays.isNotEmpty).length, danger: true),
      AttendanceListFilter('late', 'Đi trễ', all.where((a) => a.lateCount > 0).length),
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
        case 'late':
          if (a.lateCount == 0) return false;
        case 'missing':
          if (a.missingDays.isEmpty) return false;
        case 'hourly':
          if (!a.hourly) return false;
      }
      return q.isEmpty || attendanceFoldVi('${a.name} ${a.code}').contains(q);
    }).toList();
    list = _sortedShiftAggs(list);

    final workGroup = list.where((a) => !a.hourly).toList();
    final hourGroup = list.where((a) => a.hourly).toList();
    final grouped = workGroup.isNotEmpty && hourGroup.isNotEmpty;

    Widget row(_ShiftEmpAgg a) => AttendanceEmployeeRow(
          name: a.name,
          hourly: a.hourly,
          parts: _shiftAggParts(a),
          primary: _shiftAggPrimary(a),
          primaryColor: a.hourly
              ? HrmPageChrome.chipMid
              : (a.expected > 0 && a.work >= a.expected ? SboxColors.successText : null),
          onTap: () => _openShiftEmployeeDetail(a),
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
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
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
                Text(tr(hourlyCount > 0 ? '${_fmtWorkShort(grandWork)} công (không gồm lương giờ)' : '${_fmtWorkShort(grandWork)} công'),
                    style: const TextStyle(fontSize: 11, color: SboxColors.slate600)),
              ]),
            ]),
          ),
        ),
      ),
    ];
  }

  /// Đầu trang chi tiết NV (theo ca): số tổng + lịch tháng màu.
  Widget _shiftEmployeeDetailHeader(_ShiftEmpAgg a) {
    Widget metric(String label, String value, Color color) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: color.withValues(alpha: 0.18)),
            ),
            child: Column(children: [
              Text(tr(value),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
              Text(tr(label), style: TextStyle(fontSize: 10, color: color.withValues(alpha: 0.85))),
            ]),
          ),
        );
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
          metric('Giờ làm', a.hours > 0 ? trDuration(_formatHoursMinutes(a.hours)) : '—', HrmPageChrome.chipMid),
          const SizedBox(width: 6),
          a.hourly
              ? metric('Buổi làm', '${a.presentDays}', SboxColors.success)
              : metric('Ngày công', a.expected > 0 ? '${_fmtWorkShort(a.work)}/${a.expected}' : _fmtWorkShort(a.work),
                  SboxColors.success),
          const SizedBox(width: 6),
          metric('Vắng', a.absentDays.isEmpty ? '—' : '${a.absentDays.length}',
              a.absentDays.isEmpty ? SboxColors.slate400 : SboxColors.danger),
          const SizedBox(width: 6),
          metric('Đi trễ', a.lateCount == 0 ? '—' : '${a.lateMinutes} phút',
              a.lateCount == 0 ? SboxColors.slate400 : SboxColors.warningText),
        ]),
        if (a.absentDays.isNotEmpty || a.lateDays.isNotEmpty || a.missingDays.isNotEmpty) ...[
          const SizedBox(height: 8),
          if (a.absentDays.isNotEmpty)
            Text(tr('Vắng: ${_dayList(a.absentDays)}'), style: const TextStyle(fontSize: 12, color: SboxColors.dangerText)),
          if (a.lateDays.isNotEmpty)
            Text(tr('Đi trễ: ${_dayList(a.lateDays)}'), style: const TextStyle(fontSize: 12, color: SboxColors.warningText)),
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

  Widget _shiftSummaryBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        tr(label),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
  Widget _buildDayBadge(String day, int weekday) {
    final color = weekday == DateTime.sunday
        ? Colors.red
        : weekday == DateTime.saturday
            ? Colors.orange
            : SboxColors.slate500;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(tr(day),
          style: TextStyle(
              color: color, fontWeight: FontWeight.w600, fontSize: 11)),
    );
  }

  /// Punch time badge with background, border and icon matching summary tab style
  Widget _buildPunchTimeBadge(DateTime time, bool isIn) {
    final color = isIn ? SboxColors.okSwatch : Colors.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isIn ? Icons.login : Icons.logout, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            tr(DateFormat('HH:mm').format(time)),
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w500, color: color),
          ),
          const SizedBox(width: 2),
          Icon(Icons.edit, size: 10, color: color.withValues(alpha: 0.5)),
        ],
      ),
    );
  }

  Widget _buildShiftNameBadge(String? name) {
    if (name == null || name.isEmpty) {
      return Text(tr('-'), style: TextStyle(fontSize: 12));
    }
    // Assign colors based on common shift name patterns
    Color color = SboxColors.brand500;
    final lower = name.toLowerCase();
    if (lower.contains('sáng') || lower.contains('sang')) {
      color = SboxColors.brand500;
    } else if (lower.contains('chiều') || lower.contains('chieu')) {
      color = Colors.purple;
    } else if (lower.contains('tối') || lower.contains('toi')) {
      color = (SboxColors.isBoss ? SboxColors.brandSwatch : Colors.indigo);
    } else if (lower.contains('đêm') ||
        lower.contains('dem') ||
        lower.contains('qua đêm')) {
      color = Colors.deepPurple;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(trName(name),
          style: TextStyle(
              color: color, fontWeight: FontWeight.w600, fontSize: 11)),
    );
  }

  Widget _buildMinutesBadge(int minutes, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        trDuration('${minutes}P'),
        style:
            TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 11),
      ),
    );
  }

  Widget _buildHoursBadge(double hours) {
    if (hours <= 0) return Text(tr('-'), style: TextStyle(fontSize: 12));
    final h = hours.floor();
    final m = ((hours - h) * 60).round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: SboxColors.okSwatch.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        trDuration('${h}h${m > 0 ? '${m}p' : ''}'),
        style: const TextStyle(
            color: SboxColors.okSwatch, fontWeight: FontWeight.w600, fontSize: 11),
      ),
    );
  }

  Widget _buildStatusBadge(
    String status,
    Color color, {
    _DailyShiftRecord? record,
  }) {
    IconData icon = Icons.check_circle;
    if (status == AttendanceFillDayKind.absent.label || status == AttendanceFillDayKind.notYet.label) {
      icon = Icons.add_circle_outline;
    }
    if (status.contains('Thiếu chấm') || status.contains('Thiếu ra')) {
      icon = Icons.touch_app;
    }
    if (status.contains('Đi trễ')) icon = Icons.timer_off;
    if (status.contains('Về sớm')) icon = Icons.exit_to_app;
    if (status.contains('Đi trễ') && status.contains('Về sớm')) {
      icon = Icons.warning;
    }
    if (status.contains('Tăng ca ngày nghỉ')) icon = Icons.event_busy;
    if (status.contains('Tăng ca ngày lễ')) icon = Icons.celebration;

    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(tr(status),
                style: TextStyle(
                    color: color, fontWeight: FontWeight.w600, fontSize: 11)),
          ),
        ],
      ),
    );

    final tappable = record != null &&
        widget.allowCorrection &&
        _statusHasMissingPunch(status);
    if (!tappable) return badge;

    return Tooltip(
      message: record.punchTimes.isEmpty
          ? 'Bấm để thêm công'
          : 'Bấm để bổ sung chấm công thiếu',
      child: InkWell(
        onTap: () => _onMissingStatusTap(record),
        borderRadius: BorderRadius.circular(4),
        child: badge,
      ),
    );
  }

  Widget _buildWorkCountBadge(double count) {
    final color = count > 0 ? SboxColors.brand500 : SboxColors.slate500;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(count == count.roundToDouble()
            ? '${count.toInt()}'
            : count.toStringAsFixed(2)),
        style:
            TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12),
      ),
    );
  }

  Widget _buildDecimalHoursBadge(double hours) {
    if (hours <= 0) return Text(tr('-'), style: TextStyle(fontSize: 12));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: SboxColors.okSwatch.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(hours.toStringAsFixed(2)),
        style: const TextStyle(
            color: SboxColors.okSwatch, fontWeight: FontWeight.w600, fontSize: 11),
      ),
    );
  }
}

typedef _ShiftLeaveCtx = ({
  AttendanceLeaveLookup leaveLookup,
  Map<String, String> empUserIdMap,
  Map<String, String> hrEmpIdMap,
});

class _ShiftEmployeePeriodTotals {
  final String employeeId;
  final String employeeName;
  final String employeeCode;
  int lateMinutes = 0;
  int earlyMinutes = 0;
  int overtimeMinutes = 0;
  double workHours = 0;
  double decimalHours = 0;
  double totalWork = 0;
  int presentDays = 0;
  final Map<String, double> hoursByShiftName = {};

  _ShiftEmployeePeriodTotals({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
  });

  void add(_DailyShiftRecord r) {
    lateMinutes += r.lateMinutes;
    earlyMinutes += r.earlyMinutes;
    overtimeMinutes += r.overtimeMinutes;
    workHours += r.workHours;
    decimalHours += r.decimalHours;
    totalWork += r.workCount;
    if (r.punchTimes.isNotEmpty) presentDays++;
    r.hoursByShiftName.forEach((name, hours) {
      hoursByShiftName[name] = (hoursByShiftName[name] ?? 0) + hours;
    });
  }
}

/// Tổng một NV trong kỳ (theo ca) — danh sách mobile, ô số bấm được.
class _ShiftEmpAgg {
  _ShiftEmpAgg({
    required this.id,
    required this.name,
    required this.code,
    required this.hourly,
    required this.records,
  });

  final String id;
  final String name;
  final String code;
  final bool hourly;
  final List<_DailyShiftRecord> records;
  double hours = 0;
  double work = 0;
  int presentDays = 0;
  int leaveDays = 0;
  int expected = 0;
  int lateCount = 0;
  int lateMinutes = 0;
  int earlyCount = 0;
  int earlyMinutes = 0;
  int otCount = 0;
  int otMinutes = 0;
  final List<DateTime> absentDays = [];
  final List<DateTime> missingDays = [];
  final List<DateTime> lateDays = [];
  final List<(DateTime, AttendanceDayState)> dayStates = [];
  final Map<DateTime, List<_DailyShiftRecord>> byDay = {};
}

class _DailyShiftRecord {
  final String employeeId;
  final String employeeName;
  final String employeeCode;
  final DateTime date;
  final String dayOfWeek;
  final List<DateTime> punchTimes;
  final List<DateTime> displayPunchTimes;
  final List<String> attendanceIds;
  final List<String> shiftNames;
  final int lateMinutes;
  final int earlyMinutes;
  final int overtimeMinutes;
  final double workHours;
  final double decimalHours;
  final String status;
  final Color statusColor;
  final double workCount;
  /// NV lương theo giờ — [workCount] luôn 0, hiển thị giờ thay cho công.
  final bool hourlyPay;
  final Map<String, double> hoursByShiftName;
  final List<_MissingPunchHint> missingPunchHints;
  /// Chi nhánh / địa điểm thực tế chấm trong ngày (máy hoặc GPS).
  final String punchLocation;
  /// Dòng lấp thêm cho ngày không chấm (Vắng / Nghỉ phép / Nghỉ tuần…); null = ngày có giờ chấm.
  final AttendanceFillDayKind? fillKind;

  _DailyShiftRecord({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
    required this.date,
    required this.dayOfWeek,
    required this.punchTimes,
    required this.displayPunchTimes,
    this.attendanceIds = const [],
    this.shiftNames = const [],
    required this.lateMinutes,
    required this.earlyMinutes,
    required this.overtimeMinutes,
    required this.workHours,
    required this.decimalHours,
    required this.status,
    required this.statusColor,
    required this.workCount,
    this.hourlyPay = false,
    this.hoursByShiftName = const {},
    this.missingPunchHints = const [],
    this.punchLocation = '',
    this.fillKind,
  });
}

class _MissingPunchHint {
  final String shiftName;
  final bool isCheckIn;
  final TimeOfDay suggestedTime;

  const _MissingPunchHint({
    required this.shiftName,
    required this.isCheckIn,
    required this.suggestedTime,
  });
}

class _EmployeeOption {
  final String id;
  final String name;
  final String code;
  _EmployeeOption({required this.id, required this.name, required this.code});
}
