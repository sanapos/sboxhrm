import 'package:flutter/material.dart';
import '../utils/app_error_utils.dart';
import '../utils/work_schedule_load_utils.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/device.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/attendance_date_range_presets.dart';
import '../utils/attendance_load_utils.dart';
import '../utils/new_penalty.dart';
import '../utils/paid_leave_schedule_utils.dart';
import '../utils/report_access_utils.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/responsive_helper.dart';
import '../utils/salary_profile_load_utils.dart';
import '../utils/shift_records_calculator.dart';
import '../utils/vietnamese_font.dart';
import '../widgets/api_action.dart';
import '../widgets/app_responsive_dialog.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/reports/hrm_report_widgets.dart';
import '../widgets/reports/no_shift_notice_banner.dart';
import '../widgets/reports/report_breakdown_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_report.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../utils/branch_filter_helper.dart';
/// Brand blue shades — cùng tông, đậm/nhạt khác để phân biệt trễ / sớm.
const _theme = HrmPageChrome.primaryNavy; // #0056B3
const _lateColor = (SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF00408A)); // đậm hơn — đi trễ
const _earlyColor = SboxColors.brand400; // nhạt hơn — về sớm

/// Báo cáo tổng hợp đi trễ / về sớm — cùng thuật toán [computeDailyShiftPairs]
/// với màn Tổng hợp chấm công theo ca.
class LateEarlyReportScreen extends StatefulWidget {
  const LateEarlyReportScreen({super.key});

  @override
  State<LateEarlyReportScreen> createState() => _LateEarlyReportScreenState();
}

class _LateEarlyReportScreenState extends State<LateEarlyReportScreen> {
  final ApiService _api = ApiService();
  final _branchFilter = ReportBranchFilter();
  final _timeFmt = DateFormat('HH:mm');
  final _dateFmt = DateFormat('dd/MM/yyyy');

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  /// all | late | early
  String _kindFilter = 'all';
  /// all | fined | unfined
  String _penaltyFilter = 'all';
  int _minMinutes = 1;
  String _empSearch = '';
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  String? _selectedDepartmentId;
  int _viewTab = 0; // 0 chi tiết, 1 theo NV
  int _page = 1;
  static const _pageSize = 40;

  bool _loading = false;
  bool _showOverviewPanel = true;
  String? _loadError;
  List<DailyShiftLateEntry> _entries = [];
  /// NV chưa gán ca trong Thiết lập lương (máy chủ) — không tính trễ / sớm, hiện băng thông báo.
  NoShiftNotice? _noShift;
  int _noShiftGen = 0;
  List<Map<String, dynamic>> _penaltyTickets = [];
  Map<String, dynamic> _penaltySettings = {};
  /// Mã NV / PIN → GUID nhân viên (tạo phiếu phạt).
  final Map<String, String> _empCodeToGuid = {};
  /// Giải trình nháp khi chưa có phiếu: `code|yyyy-MM-dd|Late|EarlyLeave`
  final Map<String, String> _draftExplanations = {};
  bool _actionBusy = false;
  final _pngKey = GlobalKey();
  /// Mã lượt tải — đổi kỳ / chi nhánh khi đang tải thì bỏ kết quả lượt cũ.
  int _loadGen = 0;

  bool get _teamView {
    final role = Provider.of<AuthProvider>(context, listen: false).userRole;
    return isTeamReportView(role: role);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      if (_teamView) {
        _branchFilter.loadOrgFilters(_api).then((_) {
          if (mounted) setState(() {});
        });
      }
    });
  }

  Future<void> _load() async {
    if (!mounted) return;
    final gen = ++_loadGen;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    // Chụp kỳ của lượt này: [_from]/[_to] có thể đổi trong lúc chờ API (đổi kỳ liên tục).
    final range = _resolvePresetRange();
    final from = range.start;
    final to = range.end;
    _from = from;
    _to = to;
    try {
      final isEmployee = isEmployeeUserRole(
        context.read<AuthProvider>().user?.role,
      );
      await _branchFilter.ensureEmployees(
        _api,
        branchId: _teamView ? _selectedBranchId : null,
      );

      final List<Device> devices;
      if (isEmployee) {
        devices = [];
      } else {
        final devicesRaw = await _api.getDevices(storeOnly: true);
        devices = devicesRaw
            .map((d) => Device.fromJson(d as Map<String, dynamic>))
            .toList();
      }
      final deviceIds = devices.map((d) => d.id).toList();

      final dayEndResult = await _api
          .getAppSetting('day_end_time')
          .catchError((_) => <String, dynamic>{});
      var deh = 0, dem = 0;
      if (dayEndResult['isSuccess'] == true && dayEndResult['data'] is Map) {
        final value =
            (dayEndResult['data'] as Map)['value']?.toString() ?? '00:00:00';
        final parts = value.split(':');
        if (parts.length >= 2) {
          deh = int.tryParse(parts[0]) ?? 0;
          dem = int.tryParse(parts[1]) ?? 0;
        }
      }

      final attLoad = await loadAttendancesForPeriodResult(
        _api,
        deviceIds: deviceIds,
        fromDate: from,
        toDate: to,
        dayEndHour: deh,
        dayEndMinute: dem,
        nextMorning: true, // giờ ra ca đêm của ngày cuối kỳ
        pageSize: 1000,
      );

      final p2 = await Future.wait([
        _api.getShifts().catchError((_) => <dynamic>[]),
        _api.getShiftSalaryLevels().catchError((_) => <String, dynamic>{}),
        loadAttendanceSalaryProfiles(
          _api,
          preferSelfServiceApi: isEmployee,
        ),
        // Tải đủ mọi trang lịch (một trang 1.000 dòng không đủ cho cửa hàng đông NV).
        loadAllWorkSchedulesResponse(_api,
                fromDate: from, toDate: to, mine: isEmployee)
            .catchError((_) => <String, dynamic>{}),
        _api
            .getPenaltyTickets(
              fromDate: from,
              toDate: to,
              pageSize: 2000,
            )
            .catchError((_) => <String, dynamic>{}),
        _api.getPenaltySettings().catchError((_) => <String, dynamic>{}),
        _fetchNoShift(from, to),
      ]);

      final shifts = (p2[0] as List)
          .map((s) => Map<String, dynamic>.from(s as Map))
          .toList();
      final levelsRaw = p2[1] as Map<String, dynamic>;
      final levels = ((levelsRaw['data']?['items'] ??
              levelsRaw['data'] ??
              []) as List)
          .map((s) => Map<String, dynamic>.from(s as Map))
          .toList();
      final profiles = List<Map<String, dynamic>>.from(p2[2] as List);
      final schedules = extractWorkScheduleItems(
        p2[3] is Map<String, dynamic>
            ? p2[3] as Map<String, dynamic>
            : <String, dynamic>{},
      );

      final ticketRaw = p2[4] as Map<String, dynamic>;
      final tickets = <Map<String, dynamic>>[];
      final ticketData = ticketRaw['data'];
      final ticketItems = ticketData is Map
          ? (ticketData['items'] ?? ticketData['data'])
          : (ticketRaw['items'] ?? ticketData);
      if (ticketItems is List) {
        for (final t in ticketItems) {
          if (t is Map) tickets.add(Map<String, dynamic>.from(t));
        }
      }

      final settingsRaw = p2[5] as Map<String, dynamic>;
      final settings = settingsRaw['data'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(settingsRaw['data'] as Map)
          : (settingsRaw.isNotEmpty
              ? Map<String, dynamic>.from(settingsRaw)
              : <String, dynamic>{});

      final codeToGuid = <String, String>{};
      for (final e in _branchFilter.employees) {
        final id = e['id']?.toString() ?? '';
        final code = e['employeeCode']?.toString() ??
            e['code']?.toString() ??
            e['pin']?.toString() ??
            '';
        if (id.isEmpty) continue;
        if (code.isNotEmpty) codeToGuid[code] = id;
        codeToGuid[id] = id;
      }
      for (final p in profiles) {
        final id = p['employeeId']?.toString() ??
            p['id']?.toString() ??
            '';
        final code = p['employeeCode']?.toString() ??
            p['code']?.toString() ??
            '';
        if (id.isEmpty) continue;
        if (code.isNotEmpty) codeToGuid[code] = id;
        codeToGuid[id] = id;
      }

      final attendances = attLoad.items;
      // Cùng cách dựng khóa ngày nghỉ lịch với Bảng tổng hợp công (kèm alias mã NV → GUID).
      final dayOffKeys = buildScheduleDayOffKeys(
        schedules,
        employeeCodeToGuid: codeToGuid,
      );

      final entries = computeDailyShiftLateEntries(
        attendances: attendances,
        fromDate: from,
        toDate: to,
        shiftTemplates: shifts,
        shiftSalaryLevels: levels,
        salaryProfiles: profiles,
        employeesList: _branchFilter.employees
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        dayEndHour: deh,
        dayEndMinute: dem,
        scheduleDayOffKeys: dayOffKeys,
      );

      if (!mounted || gen != _loadGen) return;
      setState(() {
        _entries = entries;
        _noShift = p2[6] as NoShiftNotice?;
        _penaltyTickets = tickets;
        _penaltySettings = settings;
        _empCodeToGuid
          ..clear()
          ..addAll(codeToGuid);
        _page = 1;
        _loading = false;
        if (attLoad.truncated) {
          _loadError =
              'Đã tải ${attendances.length} log — thu hẹp kỳ nếu thiếu ngày gần đây.';
        }
      });
    } catch (e) {
      if (mounted && gen == _loadGen) {
        setState(() {
          _loading = false;
          _loadError = 'Không tải được báo cáo đi trễ/về sớm. ${AppErrorUtils.userMessage(e)}';
          // Kỳ đã đổi mà tải lỗi: không giữ dòng của kỳ cũ dưới nhãn kỳ mới.
          _entries = [];
          _page = 1;
        });
      }
    }
  }

  /// NV chưa gán ca theo bộ lọc chi nhánh / phòng ban đang chọn (lỗi mạng → không hiện băng).
  Future<NoShiftNotice?> _fetchNoShift(DateTime from, DateTime to) async {
    try {
      final res = await _api.getNoShiftEmployees(
        fromDate: from,
        toDate: to,
        branchId: _teamView ? _selectedBranchId : null,
        departmentId: _teamView ? _selectedDepartmentId : null,
      );
      if (res['isSuccess'] != true) return null;
      return NoShiftNotice.fromJson(res['data']);
    } catch (_) {
      return null;
    }
  }

  /// Đổi phòng ban chỉ lọc ở máy — tải lại riêng thông tin «chưa gán ca» cho phòng ban mới.
  Future<void> _reloadNoShift() async {
    final gen = ++_noShiftGen;
    final n = await _fetchNoShift(_from, _to);
    if (!mounted || gen != _noShiftGen) return;
    setState(() => _noShift = n);
  }

  DateTimeRange _resolvePresetRange() {
    switch (_datePreset) {
      case 'today':
        return AttendanceDateRangePresets.resolve('today');
      case 'yesterday':
        return AttendanceDateRangePresets.resolve('yesterday');
      case 'this_week':
        return AttendanceDateRangePresets.resolve('week');
      case 'last_week':
        return AttendanceDateRangePresets.resolve('lastWeek');
      case 'last_month':
        return AttendanceDateRangePresets.resolve('lastMonth');
      case 'custom':
        return DateTimeRange(start: _from, end: _to);
      case 'this_month':
      default:
        return AttendanceDateRangePresets.resolve('month');
    }
  }

  List<DailyShiftLateEntry> get _filteredEntries {
    var list = _entries;
    if (_kindFilter == 'late') {
      list = list.where((e) => e.lateMinutes >= _minMinutes).toList();
    } else if (_kindFilter == 'early') {
      list = list.where((e) => e.earlyMinutes >= _minMinutes).toList();
    } else {
      list = list
          .where((e) =>
              e.lateMinutes >= _minMinutes || e.earlyMinutes >= _minMinutes)
          .toList();
    }

    if (_teamView) {
      final keys = _branchFilter.scopeIdentityKeys(
        branchId: _selectedBranchId,
        departmentId: _selectedDepartmentId,
      );
      if (keys != null) {
        if (keys.isEmpty) return [];
        list = list
            .where((e) =>
                keys.contains(e.employeeCode) || keys.contains(e.employeeId))
            .toList();
      }
    }

    if (_teamView && _empSearch.trim().isNotEmpty) {
      final q = _empSearch.trim().toLowerCase();
      list = list
          .where((e) =>
              e.employeeName.toLowerCase().contains(q) ||
              e.employeeCode.toLowerCase().contains(q))
          .toList();
    }

    if (_penaltyFilter == 'fined') {
      list = list.where(_isFullyPenalized).toList();
    } else if (_penaltyFilter == 'unfined') {
      list = list.where((e) => !_isFullyPenalized(e)).toList();
    }

    list = List.of(list)
      ..sort((a, b) {
        final d = b.date.compareTo(a.date);
        if (d != 0) return d;
        return a.employeeName.compareTo(b.employeeName);
      });
    return list;
  }

  /// Phút trễ / sớm đạt ngưỡng «Tối thiểu» — cùng quy tắc thẻ KPI, biểu đồ, bảng theo NV và file xuất
  /// (trước: bảng theo NV / file cộng cả lượt dưới ngưỡng → tổng lệch thẻ KPI khi chọn ≥ 5/10… phút).
  int _lateOf(DailyShiftLateEntry e) =>
      e.lateMinutes >= _minMinutes ? e.lateMinutes : 0;
  int _earlyOf(DailyShiftLateEntry e) =>
      e.earlyMinutes >= _minMinutes ? e.earlyMinutes : 0;

  String _empKey(DailyShiftLateEntry e) =>
      e.employeeCode.isNotEmpty ? e.employeeCode : e.employeeId;

  String _dayStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _draftKey(DailyShiftLateEntry e, String type) =>
      '${_empKey(e)}|${_dayStr(e.date)}|$type';

  bool _isCancelledStatus(String? st) {
    final s = (st ?? '').toLowerCase();
    return s == 'cancelled' || s == '2';
  }

  bool _isActiveTicket(Map<String, dynamic> t) =>
      !_isCancelledStatus(t['status']?.toString());

  bool _ticketMatchesEmp(Map<String, dynamic> t, DailyShiftLateEntry e) {
    final tid = t['employeeId']?.toString() ?? '';
    final tcode = t['employeeCode']?.toString() ?? '';
    final code = e.employeeCode;
    final id = e.employeeId;
    final guid = _resolveEmployeeGuid(e);
    if (tcode.isNotEmpty &&
        (tcode == code || tcode == id)) {
      return true;
    }
    if (tid.isEmpty) return false;
    return tid == code ||
        tid == id ||
        tid == guid ||
        _empCodeToGuid[code] == tid ||
        _empCodeToGuid[id] == tid;
  }

  bool _ticketMatchesDay(Map<String, dynamic> t, DateTime day) {
    final vd = t['violationDate'];
    DateTime? d;
    if (vd is DateTime) {
      d = vd;
    } else if (vd != null) {
      d = DateTime.tryParse(vd.toString());
    }
    if (d == null) return false;
    return d.year == day.year && d.month == day.month && d.day == day.day;
  }

  String _normalizeType(String? type) {
    final t = (type ?? '').toLowerCase();
    if (t == 'late' || t == '1') return 'Late';
    if (t == 'earlyleave' || t == 'early' || t == '2') return 'EarlyLeave';
    return type ?? '';
  }

  List<Map<String, dynamic>> _ticketsFor(
    DailyShiftLateEntry e, {
    String? type,
    bool activeOnly = false,
  }) {
    return _penaltyTickets.where((t) {
      if (!_ticketMatchesEmp(t, e)) return false;
      if (!_ticketMatchesDay(t, e.date)) return false;
      if (activeOnly && !_isActiveTicket(t)) return false;
      if (type != null) {
        if (_normalizeType(t['type']?.toString()) != type) return false;
      } else {
        final nt = _normalizeType(t['type']?.toString());
        final okLate = e.lateMinutes > 0 && nt == 'Late';
        final okEarly = e.earlyMinutes > 0 && nt == 'EarlyLeave';
        if (!okLate && !okEarly) return false;
      }
      return true;
    }).toList();
  }

  List<String> _neededTypes(DailyShiftLateEntry e) {
    final types = <String>[];
    if (e.lateMinutes > 0) types.add('Late');
    if (e.earlyMinutes > 0) types.add('EarlyLeave');
    return types;
  }

  bool _hasActiveType(DailyShiftLateEntry e, String type) =>
      _ticketsFor(e, type: type, activeOnly: true).isNotEmpty;

  bool _isFullyPenalized(DailyShiftLateEntry e) {
    final needed = _neededTypes(e);
    if (needed.isEmpty) return false;
    return needed.every((t) => _hasActiveType(e, t));
  }

  bool _hasAnyActivePenalty(DailyShiftLateEntry e) =>
      _neededTypes(e).any((t) => _hasActiveType(e, t));

  String _penaltyLabel(DailyShiftLateEntry e) {
    final needed = _neededTypes(e);
    if (needed.isEmpty) return '—';
    final done = needed.where((t) => _hasActiveType(e, t)).length;
    if (done == 0) {
      // Trễ / sớm chưa tới bậc 1 của Thiết lập phạt: máy chủ không tự tạo phiếu — ghi rõ để không tưởng là lỗi.
      final under = needed.every(
          (t) => _amountFor(t, t == 'Late' ? e.lateMinutes : e.earlyMinutes) <= 0);
      if (under && _penaltySettings.isNotEmpty) {
        final first = needed.first;
        final m1 = _toInt(
            _penaltySettings[first == 'Late' ? 'lateMinutes1' : 'earlyMinutes1'], 15);
        return 'Dưới mức phạt ($m1 phút)';
      }
      return 'Chưa phạt';
    }
    if (done == needed.length) return 'Đã phạt';
    return 'Một phần';
  }

  Color _penaltyLabelColor(DailyShiftLateEntry e) {
    final label = _penaltyLabel(e);
    if (label == 'Đã phạt') return SboxColors.successText;
    if (label == 'Một phần') return SboxColors.warningText;
    return SboxColors.slate500;
  }

  bool _isAutoDescription(String? desc) {
    if (desc == null || desc.trim().isEmpty) return true;
    final d = desc.trim().toLowerCase();
    return d.startsWith('đi trễ') ||
        d.startsWith('về sớm') ||
        d.startsWith('di tre') ||
        d.startsWith('ve som');
  }

  String _explanationText(DailyShiftLateEntry e) {
    final parts = <String>[];
    for (final type in _neededTypes(e)) {
      final draft = _draftExplanations[_draftKey(e, type)];
      if (draft != null && draft.trim().isNotEmpty) {
        parts.add(draft.trim());
        continue;
      }
      final tickets = _ticketsFor(e, type: type);
      String? found;
      for (final t in tickets) {
        final cancel = t['cancellationReason']?.toString().trim();
        if (cancel != null && cancel.isNotEmpty) {
          found = cancel;
          break;
        }
      }
      if (found == null) {
        for (final t in tickets) {
          final desc = t['description']?.toString().trim();
          if (desc != null &&
              desc.isNotEmpty &&
              !_isAutoDescription(desc)) {
            found = desc;
            break;
          }
        }
      }
      if (found != null && found.isNotEmpty) parts.add(found);
    }
    if (parts.isEmpty) return '';
    return parts.toSet().join(' · ');
  }

  String? _resolveEmployeeGuid(DailyShiftLateEntry e) {
    for (final key in [e.employeeId, e.employeeCode]) {
      if (key.isEmpty) continue;
      final g = _empCodeToGuid[key];
      if (g != null && g.isNotEmpty) return g;
      if (key.contains('-') && key.length > 30) return key; // GUID-like
    }
    return null;
  }

  double _toDouble(dynamic v, [double fallback = 0]) {
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? fallback;
  }

  int _toInt(dynamic v, [int fallback = 0]) {
    if (v == null) return fallback;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString()) ?? fallback;
  }

  double _amountFor(String type, int minutes) {
    if (minutes <= 0) return 0;
    final isLate = type == 'Late';
    final m1 = _toInt(
        _penaltySettings[isLate ? 'lateMinutes1' : 'earlyMinutes1'], 15);
    final m2 = _toInt(
        _penaltySettings[isLate ? 'lateMinutes2' : 'earlyMinutes2'], 30);
    final m3 = _toInt(
        _penaltySettings[isLate ? 'lateMinutes3' : 'earlyMinutes3'], 60);
    final p1 = _toDouble(
        _penaltySettings[isLate ? 'latePenalty1' : 'earlyPenalty1']);
    final p2 = _toDouble(
        _penaltySettings[isLate ? 'latePenalty2' : 'earlyPenalty2']);
    final p3 = _toDouble(
        _penaltySettings[isLate ? 'latePenalty3' : 'earlyPenalty3']);
    if (minutes >= m3 && p3 > 0) return p3;
    if (minutes >= m2 && p2 > 0) return p2;
    if (minutes >= m1 && p1 > 0) return p1;
    // Legacy flat
    final flat = _toDouble(_penaltySettings[
        isLate ? 'lateDeduction' : 'earlyLeaveDeduction']);
    return flat > 0 ? flat : 0;
  }

  Future<void> _applyPenalty(DailyShiftLateEntry e) async {
    if (_actionBusy) return;
    final canApprove =
        context.read<PermissionProvider>().canApprove('PenaltyTickets');
    final needed = _neededTypes(e)
        .where((t) => !_hasActiveType(e, t))
        .toList();
    if (needed.isEmpty) {
      appNotification.showWarning(
          title: 'Đã phạt', message: tr('Các lỗi của dòng này đã có phiếu phạt'));
      return;
    }
    final guid = _resolveEmployeeGuid(e);
    if (guid == null || guid.isEmpty) {
      appNotification.showWarning(
          title: 'Không tạo được phiếu',
          message: tr('Không xác định được hồ sơ nhân viên'));
      return;
    }

    // Số tiền theo bậc phạt cài đặt; dưới bậc 1 (VD trễ 10P, bậc 1 = 15P) → 0,
    // người phạt tự nhập (không phải lỗi "chưa cấu hình").
    final payloads = <Map<String, dynamic>>[];
    final amountCtrls = <TextEditingController>[];
    final hints = <String>[];
    for (final type in needed) {
      final mins = type == 'Late' ? e.lateMinutes : e.earlyMinutes;
      final amount = _amountFor(type, mins);
      final label = type == 'Late' ? 'Đi trễ' : 'Về sớm';
      final draft = _draftExplanations[_draftKey(e, type)]?.trim();
      final desc = (draft != null && draft.isNotEmpty)
          ? draft
          : '$label $mins phút — ${e.employeeName}';
      final m1 = _toInt(
          _penaltySettings[type == 'Late' ? 'lateMinutes1' : 'earlyMinutes1'], 15);
      hints.add(amount > 0
          ? '$label $mins phút — theo bậc phạt'
          : '$label $mins phút — dưới bậc 1 ($m1 phút), nhập số tiền nếu vẫn phạt');
      amountCtrls.add(TextEditingController(
          text: amount > 0 ? NumberFormat('#,###', 'vi_VN').format(amount.round()) : ''));
      payloads.add({
        'employeeId': guid,
        'type': type,
        'amount': amount,
        'violationDate': e.date.toIso8601String(),
        'minutesLateOrEarly': mins,
        'description': desc,
      });
    }
    double parseAmount(String t) =>
        double.tryParse(t.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;

    final explanationCtrl = TextEditingController(
      text: _explanationText(e),
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Tạo phiếu phạt'),
            style: const TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${e.employeeName} · ${_dateFmt.format(e.date)}',
                style: vietnameseTextStyle(
                    const TextStyle(fontWeight: FontWeight.w600))),
            const SizedBox(height: 8),
            for (var i = 0; i < payloads.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TextField(
                  controller: amountCtrls[i],
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: tr('Số tiền phạt (đ)'),
                    helperText: tr(hints[i]),
                    helperMaxLines: 2,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            TextField(
              controller: explanationCtrl,
              decoration: InputDecoration(
                labelText: tr('Giải trình / ghi chú'),
                hintText: tr('Lý do đi trễ / về sớm (nếu có)'),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy'),
                style: const TextStyle(color: SboxColors.slate500)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _theme),
            child: Text(tr('Phạt')),
          ),
        ],
      ),
    );
    final note = explanationCtrl.text.trim();
    explanationCtrl.dispose();
    for (var i = 0; i < payloads.length; i++) {
      payloads[i]['amount'] = parseAmount(amountCtrls[i].text);
      amountCtrls[i].dispose();
    }
    if (confirmed != true) return;
    if (payloads.any((p) => (p['amount'] as double) <= 0)) {
      appNotification.showWarning(
          title: 'Chưa nhập số tiền',
          message: tr('Nhập số tiền phạt lớn hơn 0 cho từng lỗi'));
      return;
    }

    setState(() => _actionBusy = true);
    try {
      var made = 0;
      var approved = true;
      for (final p in payloads) {
        if (note.isNotEmpty) p['description'] = note;
        final res = await _api.createPenaltyTicket(p);
        if (!apiDone(res,
            failed: made == 0 ? 'Không tạo được phiếu phạt' : 'Mới tạo được $made/${payloads.length} phiếu phạt')) {
          // Phiếu trước đã tạo: tải lại để bấm «Phạt» lần nữa không tạo trùng.
          if (made > 0) await _reloadTicketsOnly();
          return;
        }
        made++;
        final id = res['data']?['id']?.toString();
        if (id != null && canApprove && !await approveNewPenalty(_api, id)) approved = false;
        final type = p['type']?.toString() ?? '';
        _draftExplanations.remove(_draftKey(e, type));
      }
      if (approved) {
        appNotification.showSuccess(
            title: 'Thành công', message: tr('Đã tạo phiếu phạt'));
      }
      await _reloadTicketsOnly();
    } catch (err) {
      appNotification.showError(title: 'Không tạo được phiếu phạt', message: AppErrorUtils.userMessage(err));
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _cancelPenalty(DailyShiftLateEntry e) async {
    if (_actionBusy) return;
    final active = <Map<String, dynamic>>[];
    for (final type in _neededTypes(e)) {
      active.addAll(_ticketsFor(e, type: type, activeOnly: true));
    }
    if (active.isEmpty) {
      appNotification.showWarning(
          title: 'Chưa phạt', message: tr('Chưa có phiếu phạt để hủy'));
      return;
    }

    final reasonCtrl = TextEditingController(text: _explanationText(e));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Hủy phiếu phạt'),
            style: const TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Hủy ${active.length} phiếu · ${e.employeeName} · ${_dateFmt.format(e.date)}'),
              style: vietnameseTextStyle(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: tr('Giải trình / lý do hủy'),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Không'),
                style: const TextStyle(color: SboxColors.slate500)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Hủy phạt')),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed != true) return;

    setState(() => _actionBusy = true);
    try {
      var cancelled = 0;
      for (final t in active) {
        final id = t['id']?.toString();
        if (id == null) continue;
        final res =
            await _api.cancelPenaltyTicket(id, reason: reason);
        if (!apiDone(res,
            failed: cancelled == 0 ? 'Không hủy được phiếu phạt' : 'Mới hủy được $cancelled/${active.length} phiếu phạt')) {
          if (cancelled > 0) await _reloadTicketsOnly();
          return;
        }
        cancelled++;
      }
      appNotification.showSuccess(
          title: 'Thành công', message: tr('Đã hủy phiếu phạt'));
      await _reloadTicketsOnly();
    } catch (err) {
      appNotification.showError(title: 'Không hủy được phiếu phạt', message: AppErrorUtils.userMessage(err));
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _editExplanation(DailyShiftLateEntry e) async {
    final ctrl = TextEditingController(text: _explanationText(e));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Giải trình'),
            style: const TextStyle(fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr('Giải trình của nhân sự'),
            hintText: tr('Lý do đi trễ / về sớm'),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          maxLines: 4,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _theme),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    final text = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true) return;

    setState(() {
      for (final type in _neededTypes(e)) {
        if (text.isEmpty) {
          _draftExplanations.remove(_draftKey(e, type));
        } else {
          _draftExplanations[_draftKey(e, type)] = text;
        }
      }
    });

    // Đồng bộ lên phiếu Pending nếu có
    final pending = _ticketsFor(e, activeOnly: true)
        .where((t) {
          final st = (t['status']?.toString() ?? '').toLowerCase();
          return st == 'pending' || st == '0';
        })
        .toList();
    for (final t in pending) {
      final id = t['id']?.toString();
      if (id == null) continue;
      final res = await _api.updatePenaltyTicket(id, {
        'description': text.isEmpty
            ? (t['description'] ?? '')
            : text,
      });
      if (!apiDone(res, failed: 'Chưa ghi được giải trình vào phiếu phạt')) break;
    }
    if (pending.isNotEmpty) await _reloadTicketsOnly();
  }

  Future<void> _reloadTicketsOnly() async {
    try {
      final ticketRaw = await _api.getPenaltyTickets(
        fromDate: _from,
        toDate: _to,
        pageSize: 2000,
      );
      final tickets = <Map<String, dynamic>>[];
      final ticketData = ticketRaw['data'];
      final ticketItems = ticketData is Map
          ? (ticketData['items'] ?? ticketData['data'])
          : (ticketRaw['items'] ?? ticketData);
      if (ticketItems is List) {
        for (final t in ticketItems) {
          if (t is Map) tickets.add(Map<String, dynamic>.from(t));
        }
      }
      if (mounted) setState(() => _penaltyTickets = tickets);
    } catch (_) {}
  }

  /// Tổng số lần vi phạm (trễ hoặc sớm) của NV trong kỳ đã lọc.
  Map<String, int> get _violationCountByEmp {
    final map = <String, int>{};
    for (final e in _filteredEntries) {
      final k = _empKey(e);
      map[k] = (map[k] ?? 0) + 1;
    }
    return map;
  }

  /// Thứ tự lần vi phạm theo thời gian tăng dần trong kỳ (1 = lần đầu, ≥2 = tái phạm).
  Map<DailyShiftLateEntry, int> get _occurrenceIndexByEntry {
    final chronological = List<DailyShiftLateEntry>.from(_filteredEntries)
      ..sort((a, b) {
        final d = a.date.compareTo(b.date);
        if (d != 0) return d;
        final ai = a.checkIn ?? a.checkOut ?? a.date;
        final bi = b.checkIn ?? b.checkOut ?? b.date;
        return ai.compareTo(bi);
      });
    final counters = <String, int>{};
    final out = <DailyShiftLateEntry, int>{};
    for (final e in chronological) {
      final k = _empKey(e);
      final n = (counters[k] ?? 0) + 1;
      counters[k] = n;
      out[e] = n;
    }
    return out;
  }

  List<_EmpAgg> get _byEmployee {
    final map = <String, _EmpAgg>{};
    for (final e in _filteredEntries) {
      final key = _empKey(e);
      final agg = map.putIfAbsent(
        key,
        () => _EmpAgg(
          code: e.employeeCode,
          name: e.employeeName,
        ),
      );
      agg.totalEvents++;
      final late = _lateOf(e);
      final early = _earlyOf(e);
      if (late > 0) {
        agg.lateCount++;
        agg.lateMinutes += late;
      }
      if (early > 0) {
        agg.earlyCount++;
        agg.earlyMinutes += early;
      }
    }
    final list = map.values.toList()
      ..sort((a, b) {
        final t = b.totalEvents.compareTo(a.totalEvents);
        if (t != 0) return t;
        final m = (b.lateMinutes + b.earlyMinutes)
            .compareTo(a.lateMinutes + a.earlyMinutes);
        if (m != 0) return m;
        return a.name.compareTo(b.name);
      });
    return list;
  }

  /// Nhãn NV cho bảng chi tiết — thêm mã khi trùng tên để không cộng dồn 2 người.
  String Function(DailyShiftLateEntry) _empLabeler(Iterable<DailyShiftLateEntry> rows) {
    final keysByName = <String, Set<String>>{};
    for (final e in rows) {
      keysByName.putIfAbsent(e.employeeName, () => {}).add(_empKey(e));
    }
    return (e) {
      final n = e.employeeName.trim().isEmpty ? _empKey(e) : e.employeeName;
      return (keysByName[e.employeeName]?.length ?? 0) > 1 && e.employeeCode.isNotEmpty
          ? '$n · ${e.employeeCode}'
          : n;
    };
  }

  /// Bấm một NV trong bảng chi tiết → xem danh sách vi phạm của NV đó.
  List<ReportBreakdownRow> _withEmpFilterTap(
    List<ReportBreakdownRow> rows,
    Map<String, String> searchByLabel,
  ) {
    if (!_teamView) return rows;
    return [
      for (final r in rows)
        ReportBreakdownRow(
          label: r.label,
          value: r.value,
          caption: r.caption,
          valueText: r.valueText,
          onTap: () {
            Navigator.pop(context);
            setState(() {
              _viewTab = 0;
              _empSearch = searchByLabel[r.label] ?? r.label;
              _page = 1;
            });
          },
        ),
    ];
  }

  void _showEntriesBreakdown({
    required String title,
    required Iterable<DailyShiftLateEntry> entries,
    required num Function(DailyShiftLateEntry e) valueOf,
    required String Function(int count, List<DailyShiftLateEntry> g) captionOf,
    required String Function(num v) valueFormat,
    String? subtitle,
    String emptyText = 'Không có lượt vi phạm trong kỳ',
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final list = entries.toList();
    final labelOf = _empLabeler(list);
    final searchByLabel = <String, String>{
      for (final e in list) labelOf(e): e.employeeName,
    };
    final rows = reportGroupBreakdown(
      list,
      keyOf: labelOf,
      valueOf: valueOf,
      captionOf: captionOf,
    );
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle ?? reportPeriodSubtitle(_from, _to, team: _teamView),
      rows: _withEmpFilterTap(rows, searchByLabel),
      valueFormat: valueFormat,
      emptyText: emptyText,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  void _applyKindFilter(String kind) => setState(() {
        _kindFilter = kind;
        _viewTab = 0;
        _page = 1;
      });

  /// Chi tiết thẻ KPI — cùng tập bản ghi [rows] và cùng công thức với số trên thẻ.
  void _showKpiBreakdown(String kpi, List<DailyShiftLateEntry> rows) {
    String lateEarly(List<DailyShiftLateEntry> g) {
      final l = g.where((e) => e.lateMinutes >= _minMinutes).length;
      final s = g.where((e) => e.earlyMinutes >= _minMinutes).length;
      return 'Trễ $l lần · sớm $s lần';
    }

    switch (kpi) {
      case 'Lần đi trễ':
        _showEntriesBreakdown(
          title: kpi,
          entries: rows.where((e) => e.lateMinutes >= _minMinutes),
          valueOf: (_) => 1,
          captionOf: (_, g) => 'Tổng ${g.fold<int>(0, (s, e) => s + e.lateMinutes)} phút',
          valueFormat: (v) => '${SboxFmt.number(v)} lần',
          emptyText: 'Không có lượt đi trễ trong kỳ',
          actionLabel: _kindFilter == 'late' ? null : 'Lọc danh sách theo mục này',
          onAction: _kindFilter == 'late' ? null : () => _applyKindFilter('late'),
        );
        break;
      case 'TB phút/lần trễ':
        final late = rows.where((e) => e.lateMinutes >= _minMinutes).toList();
        final labelOf = _empLabeler(late);
        final groups = <String, List<DailyShiftLateEntry>>{};
        for (final e in late) {
          groups.putIfAbsent(labelOf(e), () => []).add(e);
        }
        final out = <ReportBreakdownRow>[];
        groups.forEach((label, g) {
          final total = g.fold<int>(0, (s, e) => s + e.lateMinutes);
          final avg = (total / g.length).round();
          out.add(ReportBreakdownRow(
            label: label,
            value: avg,
            valueText: '$avg phút',
            caption: '${g.length} lần · tổng $total phút',
          ));
        });
        out.sort((a, b) => b.value.compareTo(a.value));
        showReportBreakdownSheet(
          context,
          title: kpi,
          subtitle: reportPeriodSubtitle(_from, _to, team: _teamView),
          rows: _withEmpFilterTap(out, {
            for (final e in late) labelOf(e): e.employeeName,
          }),
          emptyText: 'Không có lượt đi trễ trong kỳ',
        );
        break;
      case 'Lần về sớm':
        _showEntriesBreakdown(
          title: kpi,
          entries: rows.where((e) => e.earlyMinutes >= _minMinutes),
          valueOf: (_) => 1,
          captionOf: (_, g) => 'Tổng ${g.fold<int>(0, (s, e) => s + e.earlyMinutes)} phút',
          valueFormat: (v) => '${SboxFmt.number(v)} lần',
          emptyText: 'Không có lượt về sớm trong kỳ',
          actionLabel: _kindFilter == 'early' ? null : 'Lọc danh sách theo mục này',
          onAction: _kindFilter == 'early' ? null : () => _applyKindFilter('early'),
        );
        break;
      case 'NV vi phạm':
        _showEntriesBreakdown(
          title: kpi,
          entries: rows,
          valueOf: (_) => 1,
          captionOf: (n, g) => n >= 2 ? '${lateEarly(g)} · tái phạm' : lateEarly(g),
          valueFormat: (v) => '${SboxFmt.number(v)} lần',
          emptyText: 'Không ai vi phạm trong kỳ',
          actionLabel: _teamView ? 'Xem bảng theo nhân viên' : null,
          onAction: _teamView
              ? () => setState(() {
                    _viewTab = 1;
                    _page = 1;
                  })
              : null,
        );
        break;
    }
  }

  /// Chi tiết một nhóm lượt vi phạm trên biểu đồ (theo ngày / thứ / ca): gom theo NV.
  void _showChartEntries(String title, Iterable<DailyShiftLateEntry> entries, {String? subtitle}) {
    _showEntriesBreakdown(
      title: title,
      subtitle: subtitle,
      entries: entries,
      valueOf: (_) => 1,
      captionOf: (_, g) {
        final lm = g.where((e) => e.lateMinutes >= _minMinutes).fold<int>(0, (s, e) => s + e.lateMinutes);
        final em = g.where((e) => e.earlyMinutes >= _minMinutes).fold<int>(0, (s, e) => s + e.earlyMinutes);
        return [
          if (lm > 0) 'Trễ $lm phút',
          if (em > 0) 'Sớm $em phút',
        ].join(' · ');
      },
      valueFormat: (v) => '${SboxFmt.number(v)} lượt',
    );
  }

  /// Bấm một NV trong «Đi trễ nhiều nhất» → từng ngày trễ của NV đó.
  void _showEmployeeLateDays(String empKey, String name, List<DailyShiftLateEntry> rows) {
    final mine = rows.where((e) => _empKey(e) == empKey && e.lateMinutes >= _minMinutes).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    showReportBreakdownSheet(
      context,
      title: name,
      subtitle: 'Các lượt đi trễ trong kỳ',
      rows: [
        for (final e in mine)
          ReportBreakdownRow(
            label: _dateFmt.format(e.date),
            value: e.lateMinutes,
            valueText: '${e.lateMinutes} phút',
            caption: [
              if (e.shiftName.trim().isNotEmpty) e.shiftName.trim(),
              if (e.checkIn != null) 'Vào ${_timeFmt.format(e.checkIn!)}',
            ].join(' · '),
          ),
      ],
      actionLabel: _teamView ? 'Xem danh sách của nhân viên này' : null,
      onAction: _teamView
          ? () => setState(() {
                _viewTab = 0;
                _empSearch = mine.isNotEmpty ? mine.first.employeeName : name;
                _page = 1;
              })
          : null,
    );
  }

  List<ReportKpiItem> _buildKpis(List<DailyShiftLateEntry> rows) {
    final lateEvents = rows.where((e) => e.lateMinutes >= _minMinutes).length;
    final earlyEvents = rows.where((e) => e.earlyMinutes >= _minMinutes).length;
    final lateMin =
        rows.fold<int>(0, (s, e) => s + (e.lateMinutes >= _minMinutes ? e.lateMinutes : 0));
    final earlyMin = rows.fold<int>(
        0, (s, e) => s + (e.earlyMinutes >= _minMinutes ? e.earlyMinutes : 0));
    final counts = _violationCountByEmp;
    final empCount = counts.length;
    final repeatEmp = counts.values.where((c) => c >= 2).length;
    final avgLate =
        lateEvents > 0 ? (lateMin / lateEvents).round() : 0;
    return [
      ReportKpiItem(
        label: 'Lần đi trễ',
        onTap: () => _showKpiBreakdown('Lần đi trễ', rows),
        value: '$lateEvents',
        note: lateEvents > 0 ? 'Tổng $lateMin phút' : null,
        icon: Icons.timer_off_outlined,
        color: _lateColor,
        tone: SboxTone.warning,
      ),
      ReportKpiItem(
        label: 'TB phút/lần trễ',
        onTap: () => _showKpiBreakdown('TB phút/lần trễ', rows),
        value:lateEvents > 0 ? '$avgLate phút' : '—',
        icon: Icons.hourglass_bottom,
        color: _theme,
      ),
      ReportKpiItem(
        label: 'Lần về sớm',
        onTap: () => _showKpiBreakdown('Lần về sớm', rows),
        value: '$earlyEvents',
        note: earlyEvents > 0 ? 'Tổng $earlyMin phút' : null,
        icon: Icons.logout,
        color: _earlyColor,
        tone: SboxTone.violet,
      ),
      if (_teamView)
        ReportKpiItem(
          label: 'NV vi phạm',
          onTap: () => _showKpiBreakdown('NV vi phạm', rows),
          value: '$empCount',
          note: repeatEmp > 0 ? '$repeatEmp người tái phạm (≥ 2 lần)' : 'Không ai tái phạm',
          icon: Icons.people_outline,
          color: SboxColors.danger,
          tone: repeatEmp > 0 ? SboxTone.danger : SboxTone.success,
        ),
    ];
  }

  Widget _analysisBanner(List<DailyShiftLateEntry> rows) {
    if (rows.isEmpty || !_teamView) return const SizedBox.shrink();
    final counts = _violationCountByEmp;
    final repeatEmp = counts.entries.where((e) => e.value >= 2).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = _byEmployee.take(3).toList();
    if (repeatEmp.isEmpty && top.isEmpty) return const SizedBox.shrink();

    String nameOf(String key) {
      final hit = rows.where((e) => _empKey(e) == key);
      return hit.isEmpty ? key : hit.first.employeeName;
    }

    final tips = <String>[];
    if (repeatEmp.isNotEmpty) {
      final topRepeat = repeatEmp.take(2).map((e) {
        final n = nameOf(e.key);
        return '$n (${e.value} lần)';
      }).join(', ');
      tips.add('Tái phạm nhiều: $topRepeat');
    }
    if (top.isNotEmpty) {
      tips.add(
          'Cần chú ý: ${top.map((e) => '${e.name} (${e.totalEvents} lần)').join(', ')}');
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: SboxColors.warningSoft,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFDE68A)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.analytics_outlined,
                size: 18, color: SboxColors.warningText),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr(tips.join(' · ')),
                style: vietnameseTextStyle(const TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: SboxColors.warningText,
                )),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportExcel({bool png = false}) async {
    final occ = _occurrenceIndexByEntry;
    final totals = _violationCountByEmp;
    final filtered = _filteredEntries;
    final detail = _viewTab == 0 || !_teamView;
    // Ô trống để null (không phải chuỗi '') để cột phút vẫn là kiểu số trong Excel.
    int? minutesCell(int v) => v > 0 ? v : null;
    final List<List<dynamic>> rows;
    final List<String> headers;
    if (detail) {
      // Cùng cột với bảng chi tiết trên màn (cột «Lần trong kỳ / Tái phạm» chỉ có ở chế độ quản lý).
      headers = [
        'STT',
        'Ngày',
        if (_teamView) 'Nhân viên',
        if (_teamView) 'Mã NV',
        'Ca',
        'Giờ vào',
        'Giờ ra',
        'Đi trễ (phút)',
        'Về sớm (phút)',
        if (_teamView) 'Lần trong kỳ',
        if (_teamView) 'Tái phạm',
        'Đã phạt',
        'Giải trình',
      ];
      rows = [
        for (var i = 0; i < filtered.length; i++)
          () {
            final r = filtered[i];
            final n = occ[r] ?? 1;
            final total = totals[_empKey(r)] ?? 1;
            return <dynamic>[
              i + 1,
              _dateFmt.format(r.date),
              if (_teamView) r.employeeName,
              if (_teamView) r.employeeCode,
              r.shiftName,
              r.checkIn != null ? _timeFmt.format(r.checkIn!) : '',
              r.checkOut != null ? _timeFmt.format(r.checkOut!) : '',
              minutesCell(_lateOf(r)),
              minutesCell(_earlyOf(r)),
              if (_teamView) '$n/$total',
              if (_teamView) total >= 2 ? 'Có' : '',
              _penaltyLabel(r),
              _explanationText(r),
            ];
          }(),
      ];
      if (rows.isNotEmpty) {
        // Dòng tổng = số trên thẻ «Lần đi trễ» / «Lần về sớm» (tổng phút).
        final lateSum = filtered.fold<int>(0, (s, e) => s + _lateOf(e));
        final earlySum = filtered.fold<int>(0, (s, e) => s + _earlyOf(e));
        rows.add(<dynamic>[
          '',
          'TỔNG CỘNG',
          if (_teamView) '${_violationCountByEmp.length} NV',
          if (_teamView) '',
          '${filtered.length} lượt',
          '',
          '',
          lateSum,
          earlySum,
          if (_teamView) '',
          if (_teamView) '',
          '',
          '',
        ]);
      }
    } else {
      // Cùng thứ tự cột với bảng «Theo nhân viên» trên màn.
      headers = [
        'STT',
        'Nhân viên',
        'Mã NV',
        'Tổng lần',
        'Tái phạm',
        'Lần trễ',
        'Phút trễ',
        'Lần sớm',
        'Phút sớm',
      ];
      final list = _byEmployee;
      rows = [
        for (var i = 0; i < list.length; i++)
          <dynamic>[
            i + 1,
            list[i].name,
            list[i].code,
            list[i].totalEvents,
            list[i].totalEvents >= 2 ? list[i].totalEvents - 1 : 0,
            list[i].lateCount,
            list[i].lateMinutes,
            list[i].earlyCount,
            list[i].earlyMinutes,
          ],
      ];
      if (rows.isNotEmpty) {
        int sum(int Function(_EmpAgg a) f) => list.fold<int>(0, (s, a) => s + f(a));
        rows.add(<dynamic>[
          '',
          'TỔNG CỘNG',
          '${list.length} NV',
          sum((a) => a.totalEvents),
          sum((a) => a.totalEvents >= 2 ? a.totalEvents - 1 : 0),
          sum((a) => a.lateCount),
          sum((a) => a.lateMinutes),
          sum((a) => a.earlyCount),
          sum((a) => a.earlyMinutes),
        ]);
      }
    }

    final periodLabel = reportPeriodSubtitle(_from, _to, team: _teamView);
    final filterLabel = _exportFilterLabel();
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Báo cáo đi trễ / về sớm',
        filePrefix: 'DiTreVeSom',
        headers: headers,
        rows: rows,
        periodLabel: periodLabel,
        summaryLines: [if (filterLabel != null) 'Bộ lọc: $filterLabel'],
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Báo cáo đi trễ / về sớm',
      sheetName: detail ? 'Chi tiet' : 'Theo NV',
      filePrefix: 'DiTreVeSom',
      headers: headers,
      rows: rows,
      periodLabel: periodLabel,
      filterLabel: filterLabel,
    );
  }

  /// Dòng «Bộ lọc» của file xuất (chi nhánh / phòng ban / loại / phạt / ngưỡng / tìm NV); null = không lọc.
  String? _exportFilterLabel() {
    final parts = <String>[
      if (_teamView)
        if (_branchFilter.filterLabel(
          branchId: _selectedBranchId,
          departmentId: _selectedDepartmentId,
        ) case final org?)
          org,
      if (_kindSummary() case final k?) k,
      if (_teamView && _empSearch.trim().isNotEmpty) 'Tìm: ${_empSearch.trim()}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _exportPng() => _exportExcel(png: true);

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canExport = perm.canExport('LateEarlyReport') ||
        perm.canExport('AttendanceByShift');
    final filtered = _filteredEntries;
    final isMobile = Responsive.isMobile(context);
    final useTable = Responsive.preferTableListLayout(context);

    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: filtered.isEmpty ? null : _exportPng,
            pinOnMobile: false,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.file_download_outlined,
            label: 'Xuất Excel',
            onPressed: filtered.isEmpty ? null : _exportExcel,
          ),
      ],
      child: Theme(
        data: vietnameseThemeOverlay(context),
        child: Scaffold(
          backgroundColor: HrmPageChrome.background,
          body: Column(
            children: [
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      RepaintBoundary(
                        key: _pngKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                      ReportCollapsibleChrome(
                        expanded: _showOverviewPanel,
                        onToggle: () => setState(
                            () => _showOverviewPanel = !_showOverviewPanel),
                        betweenKpiAndFilter: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                            child: Row(
                              children: [
                                Text(tr('Tối thiểu'),
                                    style: vietnameseTextStyle(TextStyle(
                                        fontSize: 12,
                                        color: SboxColors.slate700))),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 104,
                                  child: DropdownButtonFormField<int>(
                                    value: _minMinutes,
                                    isDense: true,
                                    isExpanded: true,
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      contentPadding: EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 8),
                                      border: OutlineInputBorder(),
                                    ),
                                    items: [
                                      DropdownMenuItem(
                                          value: 1, child: Text(tr('≥ 1 phút'))),
                                      DropdownMenuItem(
                                          value: 5, child: Text(tr('≥ 5 phút'))),
                                      DropdownMenuItem(
                                          value: 10, child: Text(tr('≥ 10 phút'))),
                                      DropdownMenuItem(
                                          value: 15, child: Text(tr('≥ 15 phút'))),
                                      DropdownMenuItem(
                                          value: 30, child: Text(tr('≥ 30 phút'))),
                                    ],
                                    onChanged: (v) => setState(() {
                                      _minMinutes = v ?? 1;
                                      _page = 1;
                                    }),
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  tr('Theo ca · ân hạn đã trừ'),
                                  style: vietnameseTextStyle(TextStyle(
                                      fontSize: 11,
                                      color: SboxColors.slate600)),
                                ),
                              ],
                            ),
                          ),
                        ],
                        filter: ReportFilterSection(
                          embedded: true,
                          showApplyButton: false,
                          from: _from,
                          to: _to,
                          datePreset: _datePreset,
                          onDateChanged: (f, t, p) {
                            setState(() {
                              _from = f;
                              _to = t;
                              _datePreset = p;
                              _page = 1;
                            });
                            _load();
                          },
                          statusFilter: _kindChips(),
                          statusSummary: _kindSummary(),
                          showTeamFilters: _teamView,
                          branchFilter: _teamView ? _branchFilter : null,
                          selectedBranchId: _selectedBranchId,
                          // Trễ / sớm tính theo NV của chi nhánh lúc tải (PIN → hồ sơ → ca gán) → đổi chi
                          // nhánh phải tính lại (trước: sang «Tất cả» thiếu / sai số NV chi nhánh khác).
                          onBranchChanged: (v) {
                            if (!mounted) return;
                            setState(() {
                              _selectedBranchId = v;
                              _page = 1;
                            });
                            _load();
                          },
                          selectedDepartmentId: _selectedDepartmentId,
                          onDepartmentChanged: (v) {
                            if (mounted) {
                              setState(() {
                                _selectedDepartmentId = v;
                                _page = 1;
                              });
                              _reloadNoShift();
                            }
                          },
                          empSearch: _empSearch,
                          onEmpSearchChanged: (v) => setState(() {
                            _empSearch = v;
                            _page = 1;
                          }),
                          empSuggestions: _entries
                              .map((e) => e.employeeName)
                              .where((n) => n.isNotEmpty)
                              .toSet()
                              .toList()
                            ..sort(),
                          onApply: () {},
                          onClearFilters: _teamView
                              ? () {
                                  final branchChanged = _selectedBranchId !=
                                      BranchFilterHelper.viewBranchId;
                                  setState(() {
                                    _empSearch = '';
                                    _selectedBranchId = BranchFilterHelper.viewBranchId;
                                    _selectedDepartmentId = null;
                                    _kindFilter = 'all';
                                    _penaltyFilter = 'all';
                                    _minMinutes = 1;
                                    _page = 1;
                                  });
                                  if (branchChanged) {
                                    _load();
                                  } else {
                                    _reloadNoShift();
                                  }
                                }
                              : null,
                        ),
                      ),
                      reportLoadErrorBanner(_loadError),
                      if (!_loading)
                        NoShiftNoticeBanner(
                          notice: _noShift,
                          margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                        ),
                      if (!_loading)
                        ReportDashboard(
                          storageKey: 'late_early',
                          subtitle: reportPeriodSubtitle(_from, _to, team: _teamView),
                          kpis: _buildKpis(filtered),
                          charts: _buildCharts(filtered),
                        ),
                      if (!_loading) _analysisBanner(filtered),
                      if (_teamView)
                        ReportViewModeTabs(
                          index: _viewTab,
                          tabs: const [
                            (label: 'Chi tiết', icon: Icons.list_alt),
                            (label: 'Theo nhân viên', icon: Icons.people_outline),
                          ],
                          onChanged: (i) => setState(() {
                            _viewTab = i;
                            _page = 1;
                          }),
                        ),
                      if (_loading)
                        const Padding(
                          padding: EdgeInsets.all(48),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: HrmPageChrome.primaryNavy,
                            ),
                          ),
                        )
                      else if (_viewTab == 1 && _teamView)
                        _buildEmployeeSection(isMobile || !useTable)
                      else
                        _buildDetailSection(
                          filtered,
                          useTable: useTable && !isMobile,
                        ),
                      if (!isMobile) const SizedBox(height: 12),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_viewTab == 0)
                ReportPaginationBar(
                  page: _page,
                  pageSize: _pageSize,
                  totalCount: filtered.length,
                  onPageChanged: (p) => setState(() => _page = p),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String? _kindSummary() {
    final parts = <String>[];
    switch (_kindFilter) {
      case 'late':
        parts.add('Chỉ đi trễ');
        break;
      case 'early':
        parts.add('Chỉ về sớm');
        break;
    }
    switch (_penaltyFilter) {
      case 'fined':
        parts.add('Đã phạt');
        break;
      case 'unfined':
        parts.add('Chưa phạt');
        break;
    }
    // Ô «Tối thiểu» nằm trong phần bộ lọc (ẩn khi thu gọn) — hiện trong dòng tóm tắt.
    if (_minMinutes > 1) parts.add('≥ $_minMinutes phút');
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _kindChips() {
    Widget chip(String value, String label, {required bool selected, required VoidCallback onTap}) {
      return FilterChip(
        label: Text(tr(label),
            style: vietnameseTextStyle(TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? _theme : SboxColors.slate700,
            ))),
        selected: selected,
        onSelected: (_) => onTap(),
        selectedColor: _theme.withValues(alpha: 0.12),
        checkmarkColor: _theme,
        side: BorderSide(
          color: selected ? _theme : SboxColors.slate300,
        ),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        chip('all', 'Trễ & sớm',
            selected: _kindFilter == 'all',
            onTap: () => setState(() {
                  _kindFilter = 'all';
                  _page = 1;
                })),
        chip('late', 'Chỉ đi trễ',
            selected: _kindFilter == 'late',
            onTap: () => setState(() {
                  _kindFilter = 'late';
                  _page = 1;
                })),
        chip('early', 'Chỉ về sớm',
            selected: _kindFilter == 'early',
            onTap: () => setState(() {
                  _kindFilter = 'early';
                  _page = 1;
                })),
        chip('pen_all', 'Tất cả phạt',
            selected: _penaltyFilter == 'all',
            onTap: () => setState(() {
                  _penaltyFilter = 'all';
                  _page = 1;
                })),
        chip('fined', 'Đã phạt',
            selected: _penaltyFilter == 'fined',
            onTap: () => setState(() {
                  _penaltyFilter = 'fined';
                  _page = 1;
                })),
        chip('unfined', 'Chưa phạt',
            selected: _penaltyFilter == 'unfined',
            onTap: () => setState(() {
                  _penaltyFilter = 'unfined';
                  _page = 1;
                })),
      ],
    );
  }

  List<DailyShiftLateEntry> _paged(List<DailyShiftLateEntry> all) {
    if (all.isEmpty) return [];
    final start = (_page - 1) * _pageSize;
    if (start >= all.length) return [];
    final end = (start + _pageSize).clamp(0, all.length);
    return all.sublist(start, end);
  }

  Widget _buildDetailSection(
    List<DailyShiftLateEntry> all, {
    required bool useTable,
  }) {
    if (all.isEmpty) {
      // Trống vì chưa gán ca: nói rõ lý do thay vì «không có dữ liệu».
      final noShift = _noShift;
      if (noShift != null && noShift.hasIssue) {
        return ReportEmptyState(
          icon: Icons.schedule_outlined,
          title: noShift.storeHasShifts
              ? 'Không có đi trễ / về sớm'
              : 'Chưa tính đi trễ / về sớm',
          subtitle: noShift.emptyStateMessage(),
        );
      }
      return ReportEmptyState(
        title: 'Không có đi trễ / về sớm',
        subtitle:
            'Trong kỳ này không có ca vượt ân hạn (hoặc đổi bộ lọc / kỳ ngày)',
      );
    }
    final pageRows = _paged(all);
    if (useTable) {
      return _buildDesktopDetailTable(pageRows, all.length);
    }
    // Tính 1 lần cho cả trang — trước mỗi thẻ tự lọc + sắp xếp lại toàn bộ danh sách (chậm khi nhiều dòng).
    final occ = _occurrenceIndexByEntry;
    final totals = _violationCountByEmp;
    return Column(
      children: [for (final r in pageRows) _mobileDetailCard(r, occ, totals)],
    );
  }

  Widget _buildDesktopDetailTable(
      List<DailyShiftLateEntry> rows, int totalCount) {
    final occ = _occurrenceIndexByEntry;
    final totals = _violationCountByEmp;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canFine = perm.canCreate('PenaltyTickets');
    final canCancel = perm.canApprove('PenaltyTickets');
    final cols = <DataColumn>[
      DataColumn(label: Text(tr('STT'))),
      DataColumn(label: Text(tr('Ngày'))),
      if (_teamView) DataColumn(label: Text(tr('Nhân viên'))),
      if (_teamView) DataColumn(label: Text(tr('Mã'))),
      DataColumn(label: Text(tr('Ca'))),
      DataColumn(label: Text(tr('Vào'))),
      DataColumn(label: Text(tr('Ra'))),
      DataColumn(label: Text(tr('Trễ (p)'))),
      DataColumn(label: Text(tr('Sớm (p)'))),
      if (_teamView) DataColumn(label: Text(tr('Tái phạm'))),
      DataColumn(label: Text(tr('Đã phạt'))),
      DataColumn(label: Text(tr('Giải trình'))),
      if (_teamView && (canFine || canCancel))
        DataColumn(label: Text(tr('Thao tác'))),
    ];
    final start = (_page - 1) * _pageSize;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: Text(
              tr('Chi tiết theo ca ($totalCount dòng)'),
              style: vietnameseTextStyle(
                  const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            ),
          ),
          const Divider(height: 1),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 40,
              dataRowMinHeight: 44,
              dataRowMaxHeight: 64,
              columns: cols
                  .map((c) => DataColumn(
                        label: DefaultTextStyle(
                          style: vietnameseTextStyle(const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w600)),
                          child: c.label,
                        ),
                      ))
                  .toList(),
              rows: rows.asMap().entries.map((e) {
                final i = e.key;
                final r = e.value;
                final key = _empKey(r);
                final n = occ[r] ?? 1;
                final total = totals[key] ?? 1;
                final isRepeat = n >= 2;
                final explain = _explanationText(r);
                final needFine = !_isFullyPenalized(r);
                final canCancelRow = _hasAnyActivePenalty(r);
                return DataRow(cells: [
                  DataCell(Text('${start + i + 1}')),
                  DataCell(Text(_dateFmt.format(r.date))),
                  if (_teamView)
                    DataCell(SizedBox(
                      width: 140,
                      child: Text(r.employeeName,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                    )),
                  if (_teamView) DataCell(Text(r.employeeCode)),
                  DataCell(Text(r.shiftName.isEmpty ? '—' : trLabel(r.shiftName))),
                  DataCell(Text(
                      r.checkIn != null ? _timeFmt.format(r.checkIn!) : '—')),
                  DataCell(Text(
                      r.checkOut != null ? _timeFmt.format(r.checkOut!) : '—')),
                  DataCell(Text(
                    _lateOf(r) > 0 ? '${_lateOf(r)}' : '—',
                    style: TextStyle(
                      color: _lateOf(r) > 0 ? _lateColor : null,
                      fontWeight:
                          _lateOf(r) > 0 ? FontWeight.w700 : FontWeight.normal,
                    ),
                  )),
                  DataCell(Text(
                    _earlyOf(r) > 0 ? '${_earlyOf(r)}' : '—',
                    style: TextStyle(
                      color: _earlyOf(r) > 0 ? _earlyColor : null,
                      fontWeight: _earlyOf(r) > 0
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  )),
                  if (_teamView)
                    DataCell(Text(
                      '$n/$total',
                      style: TextStyle(
                        color: isRepeat
                            ? SboxColors.warningText
                            : SboxColors.slate500,
                        fontWeight:
                            isRepeat ? FontWeight.w700 : FontWeight.w500,
                      ),
                    )),
                  DataCell(Text(
                    tr(_penaltyLabel(r)),
                    style: TextStyle(
                      color: _penaltyLabelColor(r),
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  )),
                  DataCell(
                    InkWell(
                      onTap: () => _editExplanation(r),
                      child: SizedBox(
                        width: 160,
                        child: Text(
                          explain.isEmpty ? tr('Nhập giải trình…') : explain,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: vietnameseTextStyle(TextStyle(
                            fontSize: 12,
                            color: explain.isEmpty
                                ? SboxColors.slate400
                                : SboxColors.slate700,
                            fontStyle: explain.isEmpty
                                ? FontStyle.italic
                                : FontStyle.normal,
                          )),
                        ),
                      ),
                    ),
                  ),
                  if (_teamView && (canFine || canCancel))
                    DataCell(Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (canFine && needFine)
                          TextButton(
                            onPressed:
                                _actionBusy ? null : () => _applyPenalty(r),
                            style: TextButton.styleFrom(
                              foregroundColor: _theme,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(tr('Phạt'),
                                style: vietnameseTextStyle(const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700))),
                          ),
                        if (canCancel && canCancelRow)
                          TextButton(
                            onPressed:
                                _actionBusy ? null : () => _cancelPenalty(r),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.red.shade700,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(tr('Hủy phạt'),
                                style: vietnameseTextStyle(const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700))),
                          ),
                      ],
                    )),
                ]);
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mobileDetailCard(
    DailyShiftLateEntry r,
    Map<DailyShiftLateEntry, int> occ,
    Map<String, int> totals,
  ) {
    final n = occ[r] ?? 1;
    final total = totals[_empKey(r)] ?? 1;
    final explain = _explanationText(r);
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canFine = perm.canCreate('PenaltyTickets');
    final canCancel = perm.canApprove('PenaltyTickets');
    final needFine = !_isFullyPenalized(r);
    final canCancelRow = _hasAnyActivePenalty(r);
    final parts = <String>[
      if (r.shiftName.isNotEmpty) r.shiftName,
      if (r.checkIn != null) 'Vào ${_timeFmt.format(r.checkIn!)}',
      if (r.checkOut != null) 'Ra ${_timeFmt.format(r.checkOut!)}',
      if (_teamView) 'Lần $n/$total trong kỳ',
      _penaltyLabel(r),
      if (explain.isNotEmpty) 'GT: $explain',
    ];
    final late = _lateOf(r);
    final early = _earlyOf(r);
    final lateEarly = late > 0 && early > 0
        ? 'Trễ ${late}p · Sớm ${early}p'
        : (late > 0 ? 'Đi trễ $late phút' : 'Về sớm $early phút');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReportTimelineCard(
          title: _teamView
              ? r.employeeName
              : (r.shiftName.isEmpty ? 'Ca' : r.shiftName),
          trailing: _dateFmt.format(r.date),
          subtitle: [
            if (_teamView && r.employeeCode.isNotEmpty) 'Mã ${r.employeeCode}',
            ...parts,
          ].where((s) => s.isNotEmpty).join(' · '),
          accentColor: late > 0 ? _lateColor : _earlyColor,
          statusLabel: _teamView && n >= 2
              ? '$lateEarly · Tái phạm'
              : lateEarly,
          statusColor: n >= 2
              ? SboxColors.warningText
              : (late > 0 ? _lateColor : _earlyColor),
          icon: late > 0 ? Icons.timer_off : Icons.logout,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => _editExplanation(r),
                icon: const Icon(Icons.edit_note, size: 16),
                label: Text(tr('Giải trình'),
                    style: vietnameseTextStyle(const TextStyle(fontSize: 12))),
              ),
              if (_teamView && canFine && needFine)
                TextButton.icon(
                  onPressed: _actionBusy ? null : () => _applyPenalty(r),
                  icon: const Icon(Icons.gavel, size: 16),
                  label: Text(tr('Phạt'),
                      style: vietnameseTextStyle(const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700))),
                ),
              if (_teamView && canCancel && canCancelRow)
                TextButton.icon(
                  onPressed: _actionBusy ? null : () => _cancelPenalty(r),
                  icon:
                      Icon(Icons.undo, size: 16, color: Colors.red.shade700),
                  label: Text(tr('Hủy phạt'),
                      style: vietnameseTextStyle(TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.red.shade700))),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Biểu đồ dashboard: lượt trễ / sớm theo ngày, mức độ trễ, theo thứ, theo ca, người trễ nhiều nhất.
  List<Widget> _buildCharts(List<DailyShiftLateEntry> rows) {
    if (rows.isEmpty) return const [];
    final late = <DateTime, double>{};
    final early = <DateTime, double>{};
    final lateMin = <String, double>{};
    final lateCnt = <String, int>{};
    final names = <String, String>{};
    // Mức độ trễ: 1–5, 6–15, 16–30, >30 phút.
    const bucketLabels = ['1–5 phút', '6–15 phút', '16–30 phút', 'Trên 30 phút'];
    const bucketColors = [SboxColors.warning, Color(0xFFF97316), SboxColors.danger, Color(0xFF991B1B)];
    final buckets = List<double>.filled(4, 0);
    // Thứ trong tuần (T2..CN) và theo ca.
    final lateByWd = List<double>.filled(7, 0);
    final earlyByWd = List<double>.filled(7, 0);
    final byShift = <String, double>{};
    for (final e in rows) {
      final d = DateTime(e.date.year, e.date.month, e.date.day);
      late.putIfAbsent(d, () => 0);
      early.putIfAbsent(d, () => 0);
      final wd = e.date.weekday - 1;
      if (e.lateMinutes >= _minMinutes) {
        late[d] = late[d]! + 1;
        final k = e.employeeCode.isNotEmpty ? e.employeeCode : e.employeeId;
        lateMin[k] = (lateMin[k] ?? 0) + e.lateMinutes;
        lateCnt[k] = (lateCnt[k] ?? 0) + 1;
        names[k] = e.employeeName;
        final m = e.lateMinutes;
        buckets[m <= 5 ? 0 : (m <= 15 ? 1 : (m <= 30 ? 2 : 3))]++;
        lateByWd[wd]++;
      }
      if (e.earlyMinutes >= _minMinutes) {
        early[d] = early[d]! + 1;
        earlyByWd[wd]++;
      }
      if (e.lateMinutes >= _minMinutes || e.earlyMinutes >= _minMinutes) {
        final s = e.shiftName.trim().isEmpty ? 'Không rõ ca' : e.shiftName.trim();
        byShift[s] = (byShift[s] ?? 0) + 1;
      }
    }
    final days = late.keys.toList()..sort();
    // Nhãn xếp hạng: thêm mã khi 2 NV trùng tên để bấm mở đúng người.
    final nameCount = <String, int>{};
    for (final n in names.values) {
      nameCount[n] = (nameCount[n] ?? 0) + 1;
    }
    String sliceLabel(String key) {
      final n = names[key] ?? key;
      return (nameCount[n] ?? 0) > 1 ? '$n · $key' : n;
    }
    final keyBySliceLabel = {for (final k in lateMin.keys) sliceLabel(k): k};
    return [
      SboxChartCard(
        title: 'Lượt đi trễ / về sớm theo ngày',
        wide: true,
        child: SboxBarChart(
          stacked: true,
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          axisFormat: (v) => SboxFmt.number(v),
          onTapIndex: (i) {
            if (i < 0 || i >= days.length) return;
            final d = days[i];
            _showChartEntries(
              'Ngày ${_dateFmt.format(d)}',
              rows.where((e) =>
                  e.date.year == d.year && e.date.month == d.month && e.date.day == d.day &&
                  (e.lateMinutes >= _minMinutes || e.earlyMinutes >= _minMinutes)),
              subtitle: 'Lượt đi trễ / về sớm trong ngày',
            );
          },
          labels: [for (final d in days) sboxDayLabel(d)],
          series: [
            SboxSeries(name: 'Đi trễ', values: [for (final d in days) late[d]!], color: SboxColors.warning),
            SboxSeries(name: 'Về sớm', values: [for (final d in days) early[d]!], color: SboxColors.violet),
          ],
        ),
      ),
      if (buckets.any((b) => b > 0))
        SboxChartCard(
          title: 'Mức độ đi trễ',
          subtitle: 'Số lượt theo số phút trễ',
          child: SboxDonutChart(
            valueFormat: (v) => '${SboxFmt.number(v)} lượt',
            centerValue: SboxFmt.number(buckets.fold<double>(0, (a, b) => a + b)),
            centerLabel: 'lượt trễ',
            slices: [
              for (var i = 0; i < 4; i++)
                if (buckets[i] > 0) SboxSlice(bucketLabels[i], buckets[i], color: bucketColors[i]),
            ],
          ),
        ),
      SboxChartCard(
        title: 'Theo thứ trong tuần',
        subtitle: 'Ngày nào hay vi phạm',
        child: SboxBarChart(
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          axisFormat: (v) => SboxFmt.number(v),
          onTapIndex: (i) {
            if (i < 0 || i > 6) return;
            _showChartEntries(
              const ['Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7', 'Chủ nhật'][i],
              rows.where((e) =>
                  e.date.weekday - 1 == i && (e.lateMinutes >= _minMinutes || e.earlyMinutes >= _minMinutes)),
            );
          },
          labels: [for (var wd = 1; wd <= 7; wd++) trWeekday(wd)],
          series: [
            SboxSeries(name: 'Đi trễ', values: lateByWd, color: SboxColors.warning),
            SboxSeries(name: 'Về sớm', values: earlyByWd, color: SboxColors.violet),
          ],
        ),
      ),
      if (byShift.length > 1)
        SboxChartCard(
          title: 'Theo ca làm việc',
          subtitle: 'Số lượt vi phạm',
          child: SboxRankList(
            color: SboxColors.brand500,
            valueFormat: (v) => '${SboxFmt.number(v)} lượt',
            onTap: (s) => _showChartEntries(
              s.label,
              rows.where((e) =>
                  (e.shiftName.trim().isEmpty ? 'Không rõ ca' : e.shiftName.trim()) == s.label &&
                  (e.lateMinutes >= _minMinutes || e.earlyMinutes >= _minMinutes)),
              subtitle: 'Lượt vi phạm theo ca',
            ),
            items: [for (final e in byShift.entries) SboxSlice(e.key, e.value)],
          ),
        ),
      if (_teamView && lateMin.isNotEmpty)
        SboxChartCard(
          title: 'Đi trễ nhiều nhất',
          subtitle: 'Tổng phút trễ trong kỳ',
          child: SboxRankList(
            color: SboxColors.warning,
            valueFormat: (v) => '${SboxFmt.number(v)} phút',
            onTap: (s) {
              final key = keyBySliceLabel[s.label];
              if (key != null) _showEmployeeLateDays(key, s.label, rows);
            },
            items: [for (final e in lateMin.entries) SboxSlice(sliceLabel(e.key), e.value, caption: '${lateCnt[e.key]} lần')],
          ),
        ),
    ];
  }

  Widget _buildEmployeeSection(bool compact) {
    final list = _byEmployee;
    if (list.isEmpty) {
      final noShift = _noShift;
      if (noShift != null && noShift.hasIssue) {
        return ReportEmptyState(
          icon: Icons.schedule_outlined,
          title: noShift.storeHasShifts
              ? 'Không có đi trễ / về sớm'
              : 'Chưa tính đi trễ / về sớm',
          subtitle: noShift.emptyStateMessage(),
        );
      }
      return const ReportEmptyState(
        title: 'Chưa có dữ liệu tổng hợp',
        subtitle: 'Thử đổi khoảng thời gian hoặc bộ lọc',
      );
    }
    if (!compact) {
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 40,
            columns: [
              'STT',
              'Nhân viên',
              'Mã',
              'Tổng lần',
              'Tái phạm',
              'Lần trễ',
              'Phút trễ',
              'Lần sớm',
              'Phút sớm',
            ]
                .map((h) => DataColumn(
                      label: Text(tr(h),
                          style: vietnameseTextStyle(const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w600))),
                    ))
                .toList(),
            rows: list.asMap().entries.map((e) {
              final i = e.key;
              final r = e.value;
              final repeats = r.totalEvents >= 2 ? r.totalEvents - 1 : 0;
              return DataRow(cells: [
                DataCell(Text('${i + 1}')),
                DataCell(SizedBox(
                    width: 160,
                    child: Text(r.name, maxLines: 2, overflow: TextOverflow.ellipsis))),
                DataCell(Text(r.code)),
                DataCell(Text('${r.totalEvents}',
                    style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Text(
                  repeats > 0 ? '$repeats' : '—',
                  style: TextStyle(
                    color: repeats > 0 ? SboxColors.warningText : null,
                    fontWeight:
                        repeats > 0 ? FontWeight.w700 : FontWeight.normal,
                  ),
                )),
                DataCell(Text('${r.lateCount}')),
                DataCell(Text('${r.lateMinutes}',
                    style: const TextStyle(
                        color: _lateColor, fontWeight: FontWeight.w700))),
                DataCell(Text('${r.earlyCount}')),
                DataCell(Text('${r.earlyMinutes}',
                    style: const TextStyle(
                        color: _earlyColor, fontWeight: FontWeight.w700))),
              ]);
            }).toList(),
          ),
        ),
      );
    }
    return Column(
      children: list
          .map((e) {
            final repeats = e.totalEvents >= 2 ? e.totalEvents - 1 : 0;
            return ReportEmployeeSummaryCard(
              name: e.name,
              meta: [
                if (e.code.isNotEmpty) 'Mã ${e.code}',
                '${e.totalEvents} lần trong kỳ',
                if (repeats > 0) 'Tái phạm $repeats',
              ].join(' · '),
              primaryValue: e.lateMinutes > 0
                  ? 'Trễ ${e.lateMinutes}p (${e.lateCount} lần)'
                  : '—',
              secondaryValue: e.earlyMinutes > 0
                  ? 'Sớm ${e.earlyMinutes}p (${e.earlyCount} lần)'
                  : 'Không về sớm',
              accentColor: repeats > 0 ? SboxColors.warningText : _theme,
              onTap: () => setState(() {
                _viewTab = 0;
                _empSearch = e.name;
                _page = 1;
              }),
            );
          })
          .toList(),
    );
  }
}

class _EmpAgg {
  final String code;
  final String name;
  int totalEvents = 0;
  int lateCount = 0;
  int lateMinutes = 0;
  int earlyCount = 0;
  int earlyMinutes = 0;

  _EmpAgg({required this.code, required this.name});
}
