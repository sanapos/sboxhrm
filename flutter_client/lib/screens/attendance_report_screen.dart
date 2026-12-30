import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/device.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/app_error_utils.dart';
import '../utils/attendance_leave_lookup.dart';
import '../utils/attendance_load_utils.dart';
import '../utils/attendance_report_helpers.dart';
import '../utils/paid_leave_schedule_utils.dart';
import '../utils/report_access_utils.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/salary_profile_load_utils.dart';
import '../utils/shift_records_calculator.dart';
import '../utils/vietnamese_font.dart';
import '../utils/work_schedule_load_utils.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/reports/hrm_report_widgets.dart';
import '../widgets/reports/no_shift_notice_banner.dart';
import '../widgets/reports/report_breakdown_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_report.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../utils/branch_filter_helper.dart';
/// Màu chủ đạo kiểu KiotViet (xanh dương #0070F4 + xanh lá #00B63E).
const _theme = PosTheme.kiotBlue;

enum _DayStatus {
  present,
  halfDay,
  missingPunch,
  unpaidAbsent,
  approvedLeave,
  pendingLeave,
  weeklyOff,
  holiday,
  future,
  /// Trước ngày vào làm / sau ngày nghỉ việc — không tính công, không tính vắng.
  notEmployed,
}

class AttendanceReportScreen extends StatefulWidget {
  const AttendanceReportScreen({super.key});

  @override
  State<AttendanceReportScreen> createState() => _AttendanceReportScreenState();
}

class _AttendanceReportScreenState extends State<AttendanceReportScreen> {
  final ApiService _api = ApiService();
  final _fmtDate = DateFormat('yyyy-MM-dd');
  final _fmtDay = DateFormat('dd');
  final _fmtWeekday = DateFormat('E', 'vi');
  final _fmtTime = DateFormat('HH:mm');
  final _branchFilter = ReportBranchFilter();

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  String _empSearch = '';
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  String? _selectedDepartmentId;
  String? _selectedEmployeeId;
  int _page = 1;
  static const _calEmpPageSize = 25;
  /// Sort employees in calendar: 0=name, 1=code
  int _empSortColumn = 0;
  bool _empSortAscending = true;

  bool _loading = false;
  bool _showOverviewPanel = true;
  String? _loadError;
  /// Mã lượt tải — đổi kỳ / chi nhánh khi đang tải thì bỏ kết quả lượt cũ (không hiện số kỳ cũ).
  int _loadGen = 0;
  /// NV chưa gán ca trong Thiết lập lương (máy chủ) — không tính trễ / sớm, hiện băng thông báo.
  NoShiftNotice? _noShift;
  int _noShiftGen = 0;

  List<Map<String, dynamic>> _employees = [];
  /// key: `$guid|$dateKey` (fallback code)
  final Map<String, Map<String, dynamic>> _dayCells = {};
  /// Giờ chuẩn store mặc định / 1 công.
  double _stdWorkHours = 8;
  /// % đủ 1 công (thiết lập hệ thống).
  double _minWorkDayPercent = 80;
  final _pngKey = GlobalKey();

  bool get _teamView {
    final role = Provider.of<AuthProvider>(context, listen: false).userRole;
    return isTeamReportView(role: role);
  }

  List<DateTime> get _daysInRange {
    final days = <DateTime>[];
    var d = DateTime(_from.year, _from.month, _from.day);
    final end = DateTime(_to.year, _to.month, _to.day);
    while (!d.isAfter(end)) {
      days.add(d);
      d = d.add(const Duration(days: 1));
    }
    return days;
  }

  List<Map<String, dynamic>> get _filteredEmployees {
    final q = _empSearch.trim().toLowerCase();
    return _employees.where((e) {
      if (_teamView &&
          !_branchFilter.mapRowInScope(
            e,
            branchId: _selectedBranchId,
            departmentId: _selectedDepartmentId,
          )) {
        return false;
      }
      final id = e['id']?.toString() ?? '';
      if (_selectedEmployeeId != null && id != _selectedEmployeeId) {
        return false;
      }
      if (q.isNotEmpty) {
        final name = (e['fullName'] ??
                '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim())
            .toString()
            .toLowerCase();
        final code = (e['employeeCode'] ?? '').toString().toLowerCase();
        if (!name.contains(q) && !code.contains(q)) return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final na = (a['fullName'] ??
                '${a['lastName'] ?? ''} ${a['firstName'] ?? ''}'.trim())
            .toString()
            .toLowerCase();
        final nb = (b['fullName'] ??
                '${b['lastName'] ?? ''} ${b['firstName'] ?? ''}'.trim())
            .toString()
            .toLowerCase();
        final ca = (a['employeeCode'] ?? '').toString().toLowerCase();
        final cb = (b['employeeCode'] ?? '').toString().toLowerCase();
        final c = _empSortColumn == 1 ? ca.compareTo(cb) : na.compareTo(nb);
        return _empSortAscending ? c : -c;
      });
  }

  List<String> get _empSuggestions {
    final names = <String>{};
    for (final e in _employees) {
      final n = (e['fullName'] ??
              '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim())
          .toString();
      if (n.isNotEmpty) names.add(n);
    }
    return names.toList()..sort();
  }

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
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
    // Chụp tham số lượt này: [_from]/[_to] có thể đổi trong lúc chờ API.
    final from = _from;
    final to = _to;

    try {
      final auth = Provider.of<AuthProvider>(context, listen: false);
      final isEmployee = isEmployeeUserRole(auth.userRole);

      await _branchFilter.ensureEmployees(
        _api,
        branchId: _teamView ? _selectedBranchId : null,
      );
      var employees = List<Map<String, dynamic>>.from(_branchFilter.employees);

      if (isEmployee) {
        final me = await _api.getMyEmployee();
        if (me['isSuccess'] == true && me['data'] is Map) {
          employees = [Map<String, dynamic>.from(me['data'] as Map)];
        }
      }

      final List<Device> devices;
      if (isEmployee) {
        devices = [];
      } else {
        final raw = await _api.getDevices(storeOnly: true);
        devices = raw
            .map((d) => Device.fromJson(d as Map<String, dynamic>))
            .toList();
      }
      final deviceIds = devices.map((d) => d.id).toList();

      final settings = await Future.wait([
        _api.getAppSetting('day_end_time').catchError((_) => <String, dynamic>{}),
        _api
            .getAppSetting('min_work_day_percent')
            .catchError((_) => <String, dynamic>{}),
        _api
            .getAppSetting('decimal_work_day_enabled')
            .catchError((_) => <String, dynamic>{}),
        _api
            .getAppSetting('standard_work_hours')
            .catchError((_) => <String, dynamic>{}),
        _api.getSalarySettings().catchError((_) => <String, dynamic>{}),
        _api
            .getAppSetting('min_hours_for_work_day')
            .catchError((_) => <String, dynamic>{}),
        _api
            .getAppSetting('min_half_day_hours')
            .catchError((_) => <String, dynamic>{}),
      ]);

      int deh = 0, dem = 0;
      final dayEnd = settings[0];
      if (dayEnd['isSuccess'] == true && dayEnd['data'] is Map) {
        final value =
            (dayEnd['data'] as Map)['value']?.toString() ?? '00:00:00';
        final parts = value.split(':');
        if (parts.length >= 2) {
          deh = int.tryParse(parts[0]) ?? 0;
          dem = int.tryParse(parts[1]) ?? 0;
        }
      }

      Map<String, dynamic>? salarySettings;
      final salaryRes = settings[4];
      if (salaryRes['isSuccess'] == true && salaryRes['data'] is Map) {
        salarySettings = Map<String, dynamic>.from(salaryRes['data'] as Map);
      }
      final minPercent = parseMinWorkDayPercent(
        salarySettings: salarySettings,
        percentAppSettingValue: _settingValue(settings[1]),
        legacyHoursAppSettingValue: _settingValue(settings[5]),
      );
      final minHalfHours = parseMinHalfDayHours(
        salarySettings: salarySettings,
        appSettingValue: _settingValue(settings[6]),
      );
      final decimalEnabled = parseDecimalWorkDayEnabled(
        salarySettings: salarySettings,
        appSettingValue: _settingValue(settings[2]),
      );
      // Ưu tiên app setting → thiết lập lương → mặc định 8h
      var stdHours =
          double.tryParse(_settingValue(settings[3]) ?? '') ?? 0;
      if (stdHours <= 0) {
        stdHours = parseStandardWorkHours(salarySettings: salarySettings);
      }
      if (stdHours <= 0) stdHours = 8;

      final fromStr = _fmtDate.format(from);
      final toStr = _fmtDate.format(to);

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

      final parallel = await Future.wait([
        _api.getShifts().catchError((_) => <dynamic>[]),
        loadAttendanceSalaryProfiles(
          _api,
          preferSelfServiceApi: isEmployee,
        ),
        _api.getHolidaySettings(0).catchError((_) => <dynamic>[]),
        loadLeavesForPeriod(
          _api,
          fromDate: fromStr,
          toDate: toStr,
          status: 'Approved',
        ).catchError((_) => <dynamic>[]),
        loadLeavesForPeriod(
          _api,
          fromDate: fromStr,
          toDate: toStr,
          status: 'Pending',
        ).catchError((_) => <dynamic>[]),
        _api
            .getShiftSalaryLevels()
            .catchError((_) => <String, dynamic>{}),
        // Lịch xếp ca: ngày nghỉ trên lịch (isDayOff) — NV «nghỉ theo lịch» trước bị đánh «V» vắng.
        loadAllWorkSchedulesResponse(_api,
                fromDate: from, toDate: to, mine: isEmployee)
            .catchError((_) => <String, dynamic>{}),
        _fetchNoShift(from, to),
      ]);

      final shifts = (parallel[0] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final salaryProfiles = parallel[1] as List<Map<String, dynamic>>;
      final holidays = parallel[2] as List;
      final approvedLeaves = parallel[3] as List;
      final pendingLeaves = parallel[4] as List;
      final allLeaves = [...approvedLeaves, ...pendingLeaves];
      final salaryLevelsResult = parallel[5] as Map<String, dynamic>;
      final shiftLevels = ((salaryLevelsResult['data']?['items'] ??
              salaryLevelsResult['data'] ??
              []) as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final schedules = extractWorkScheduleItems(
        parallel[6] is Map<String, dynamic>
            ? parallel[6] as Map<String, dynamic>
            : <String, dynamic>{},
      );
      final scheduleCodeToGuid = <String, String>{
        for (final e in employees)
          if ((e['employeeCode']?.toString() ?? '').isNotEmpty &&
              (e['id']?.toString() ?? '').isNotEmpty)
            e['employeeCode'].toString(): e['id'].toString(),
      };
      final scheduleDayOffKeys = buildScheduleDayOffKeys(
        schedules,
        employeeCodeToGuid: scheduleCodeToGuid,
      );

      final paidLeaveByCode = <String, String>{};
      final weeklyOffByCode = <String, String>{};
      final paidLeaveByGuid = <String, String>{};
      final weeklyOffByGuid = <String, String>{};
      for (final profile in salaryProfiles) {
        final plt = profile['paidLeaveType']?.toString();
        final weekly = profile['weeklyOffDays']?.toString() ?? 'Sunday';
        final emps = profile['employees'] as List? ?? [];
        for (final emp in emps) {
          if (emp is! Map) continue;
          final code = emp['employeeCode']?.toString() ?? '';
          final guid = emp['id']?.toString() ?? '';
          if (code.isNotEmpty) {
            if (plt != null && plt.isNotEmpty) paidLeaveByCode[code] = plt;
            weeklyOffByCode[code] = weekly;
          }
          if (guid.isNotEmpty) {
            if (plt != null && plt.isNotEmpty) paidLeaveByGuid[guid] = plt;
            weeklyOffByGuid[guid] = weekly;
          }
        }
      }

      final leaveLookup = AttendanceLeaveLookup.fromLeaves(
        allLeaves,
        employeesList: employees,
        includePending: true,
      );

      final punchKeys = buildAttendanceDayKeys(
        attLoad.items,
        dayEndHour: deh,
        dayEndMinute: dem,
      );

      final shiftRecords = computeDailyShiftRecords(
        attendances: attLoad.items,
        fromDate: from,
        toDate: to,
        shiftTemplates: shifts,
        shiftSalaryLevels: shiftLevels,
        salaryProfiles: salaryProfiles,
        employeesList: employees,
        holidays: holidays,
        dayEndHour: deh,
        dayEndMinute: dem,
        minWorkDayPercent: minPercent,
        minHalfDayHours: minHalfHours,
        decimalWorkDayEnabled: decimalEnabled,
        standardWorkHours: stdHours,
        scheduleDayOffKeys: scheduleDayOffKeys,
      );

      final shiftPairs = computeDailyShiftPairs(
        attendances: attLoad.items,
        fromDate: from,
        toDate: to,
        shiftTemplates: shifts,
        shiftSalaryLevels: shiftLevels,
        salaryProfiles: salaryProfiles,
        employeesList: employees,
        dayEndHour: deh,
        dayEndMinute: dem,
      );

      // Index theo mọi mã định danh NV (PIN / mã NV / GUID / userId)
      // để không miss record → báo nhầm "! thiếu chấm" khi đã có đủ vào-ra.
      final recordByKey = <String, DailyShiftRecord>{};
      for (final r in shiftRecords) {
        final dk = _fmtDate.format(r.date);
        for (final id in _employeeAliasIds(
          employees,
          punchKeys: {r.employeeCode, r.employeeId},
        )) {
          recordByKey['$id|$dk'] = r;
        }
      }

      // Lưu ý: DailyShiftPair.employeeId thường = employeeCode (mã chấm).
      // Gán cùng list cho alias — không .add() hai lần.
      final pairsByKey = <String, List<DailyShiftPair>>{};
      for (final p in shiftPairs) {
        final dk = _fmtDate.format(p.date);
        final aliases = _employeeAliasIds(
          employees,
          punchKeys: {p.employeeCode, p.employeeId},
        );
        if (aliases.isEmpty) continue;

        List<DailyShiftPair>? shared;
        for (final id in aliases) {
          final existing = pairsByKey['$id|$dk'];
          if (existing != null) {
            shared = existing;
            break;
          }
        }
        shared ??= <DailyShiftPair>[];

        final dup = shared.any((x) =>
            identical(x, p) ||
            (x.shiftTemplateId != null &&
                x.shiftTemplateId == p.shiftTemplateId &&
                x.checkIn == p.checkIn &&
                x.checkOut == p.checkOut) ||
            (x.shiftName == p.shiftName &&
                x.checkIn == p.checkIn &&
                x.checkOut == p.checkOut));
        if (!dup) shared.add(p);

        for (final id in aliases) {
          pairsByKey['$id|$dk'] = shared;
        }
      }

      final today = DateTime(
        DateTime.now().year,
        DateTime.now().month,
        DateTime.now().day,
      );

      final dayCells = <String, Map<String, dynamic>>{};

      for (final emp in employees) {
        final code = emp['employeeCode']?.toString() ?? '';
        final guid = emp['id']?.toString() ?? '';
        final userId = emp['applicationUserId']?.toString();
        final name = emp['fullName']?.toString() ??
            '${emp['lastName'] ?? ''} ${emp['firstName'] ?? ''}'.trim();
        if (code.isEmpty && guid.isEmpty) continue;

        final plt =
            paidLeaveByCode[code] ?? paidLeaveByGuid[guid] ?? 'sunday';
        final weekly =
            weeklyOffByCode[code] ?? weeklyOffByGuid[guid] ?? 'Sunday';
        final cellId = guid.isNotEmpty ? guid : code;
        final restIds = <String>[
          if (code.isNotEmpty) code,
          if (guid.isNotEmpty) guid,
          if (userId != null && userId.isNotEmpty) userId,
        ];
        // NV vào làm / nghỉ việc giữa kỳ: ngày ngoài thời gian làm việc không tính «V» vắng.
        final joinDay = _dateOnly(emp['joinDate']);
        final resignDay = _dateOnly(emp['resignationDate']);

        // Giờ chuẩn 1 công của NV (hồ sơ lương) — mặc định stdHours store (tính 1 lần / NV).
        double hoursPerDay = stdHours;
        for (final profile in salaryProfiles) {
          final emps = profile['employees'] as List? ?? [];
          final matched = emps.any((e) =>
              e is Map &&
              (e['id']?.toString() == guid ||
                  e['employeeCode']?.toString() == code));
          if (matched) {
            hoursPerDay = parseHoursPerWorkDay(
              profile: profile,
              fallbackHours: stdHours,
            );
            break;
          }
        }

        for (var d = DateTime(from.year, from.month, from.day);
            !d.isAfter(DateTime(to.year, to.month, to.day));
            d = d.add(const Duration(days: 1))) {
          final dk = _fmtDate.format(d);
          final cellKey = '$cellId|$dk';

          if (d.isAfter(today)) {
            dayCells[cellKey] = _emptyCell(
              d: d,
              dk: dk,
              guid: guid,
              code: code,
              name: name,
              status: _DayStatus.future,
            );
            continue;
          }

          final record = recordByKey['$code|$dk'] ??
              recordByKey['$guid|$dk'] ??
              (userId != null ? recordByKey['$userId|$dk'] : null);
          final pairs = _uniquePairs(
            pairsByKey['$code|$dk'] ??
                pairsByKey['$guid|$dk'] ??
                (userId != null ? pairsByKey['$userId|$dk'] : null) ??
                const <DailyShiftPair>[],
          );

          final hasPunch = employeeHasPunchOnDay(
            punchKeys: punchKeys,
            dateKey: dk,
            employeeCode: code.isEmpty ? null : code,
            employeeGuid: guid.isEmpty ? null : guid,
            applicationUserId: userId,
          );

          final hasCompletePair = pairs.any(
            (p) => p.checkIn != null && p.checkOut != null,
          );
          final hasIncompletePair = pairs.any(
            (p) => p.checkIn != null && p.checkOut == null,
          );

          // Giờ làm thực tế trong ngày (ưu tiên record, fallback tổng cặp vào-ra)
          var workHours = record?.decimalHours ?? 0.0;
          if (workHours <= 0) workHours = record?.workHours ?? 0.0;
          if (workHours <= 0) workHours = _hoursFromPairs(pairs);

          final dayCredit = computeDayWorkCredit(
            actualHours: workHours,
            hoursPerWorkDay: hoursPerDay,
            minPercent: minPercent,
            decimalWorkDayEnabled: decimalEnabled,
            minHalfDayHours: minHalfHours,
          );

          // X đủ công / X/2 / ! thiếu chấm
          _DayStatus? punchStatus;
          var workCount = 0.0;
          if (hasPunch || hasCompletePair || workHours > 0) {
            if (!hasCompletePair && workHours <= 0) {
              punchStatus = _DayStatus.missingPunch;
            } else if (dayCredit >= 0.95) {
              punchStatus = _DayStatus.present;
              workCount = dayCredit;
            } else if (dayCredit > 0) {
              punchStatus = _DayStatus.halfDay;
              workCount = dayCredit;
            } else {
              punchStatus = _DayStatus.missingPunch;
            }
            // Thứ 7 nửa buổi (sat-afternoon-sun) — tối đa X/2
            if (plt.toLowerCase() == 'sat-afternoon-sun' &&
                d.weekday == DateTime.saturday &&
                punchStatus == _DayStatus.present) {
              punchStatus = _DayStatus.halfDay;
              workCount = 0.5;
            }
          }

          if (punchStatus != null) {
            dayCells[cellKey] = {
              'date': d,
              'dateKey': dk,
              'employeeId': guid,
              'employeeCode': code,
              'employeeName': name.isEmpty ? code : name,
              'status': punchStatus.name,
              'workCount': workCount,
              'workHours': workHours,
              'stdWorkHours': stdHours,
              'lateMinutes': record?.lateMinutes ?? 0,
              'earlyMinutes': record?.earlyMinutes ?? 0,
              'hasIncompletePair': hasIncompletePair,
              'shiftNames': record?.shiftNames ??
                  pairs
                      .map((p) => p.shiftName)
                      .where((s) => s.isNotEmpty)
                      .toList(),
              'punchTimes':
                  record?.punchTimes ?? pairs.expand(_pairPunchTimes).toList(),
              'pairs': pairs
                  .map((p) => {
                        'shiftName': p.shiftName,
                        'checkIn': p.checkIn,
                        'checkOut': p.checkOut,
                        'lateMinutes': p.lateMinutes,
                        'earlyMinutes': p.earlyMinutes,
                      })
                  .toList(),
              'recordStatus': record?.status,
            };
            continue;
          }

          if ((joinDay != null && d.isBefore(joinDay)) ||
              (resignDay != null && d.isAfter(resignDay))) {
            dayCells[cellKey] = _emptyCell(
              d: d,
              dk: dk,
              guid: guid,
              code: code,
              name: name,
              status: _DayStatus.notEmployed,
            );
            continue;
          }

          final holiday = isHolidayDate(
            d,
            holidays,
            employeeCode: code.isEmpty ? null : code,
            employeeGuid: guid.isEmpty ? null : guid,
          );
          final rest = isEmployeeRestDayWithSchedule(
            d,
            paidLeaveType: plt,
            weeklyOffDays: weekly,
            scheduleDayOffKeys: scheduleDayOffKeys,
            employeeIds: restIds,
          );

          final kind = leaveLookup.classify(
            day: d,
            employeeCode: code.isEmpty ? null : code,
            employeeUserId: userId,
            hrEmployeeId: guid.isEmpty ? null : guid,
            displayEmployeeId: code.isEmpty ? guid : code,
            isHoliday: holiday,
            isWeeklyOff: rest,
          );

          final status = switch (kind) {
            AbsenceCellKind.holiday => _DayStatus.holiday,
            AbsenceCellKind.weeklyOff => _DayStatus.weeklyOff,
            AbsenceCellKind.approvedLeave => _DayStatus.approvedLeave,
            AbsenceCellKind.pendingLeave => _DayStatus.pendingLeave,
            AbsenceCellKind.unpaidAbsent => _DayStatus.unpaidAbsent,
          };

          dayCells[cellKey] = _emptyCell(
            d: d,
            dk: dk,
            guid: guid,
            code: code,
            name: name,
            // Hôm nay chưa có giờ chấm: ngày chưa hết (ca có thể chưa bắt đầu) — chưa tính vắng.
            status: status == _DayStatus.unpaidAbsent && d == today ? _DayStatus.future : status,
          );
        }
      }

      if (!mounted || gen != _loadGen) return;
      setState(() {
        _employees = employees;
        _noShift = parallel[7] as NoShiftNotice?;
        _stdWorkHours = stdHours;
        _minWorkDayPercent = minPercent;
        _dayCells
          ..clear()
          ..addAll(dayCells);
        _loading = false;
        _page = 1;
        if (_selectedEmployeeId != null &&
            !_employees.any((e) => e['id']?.toString() == _selectedEmployeeId)) {
          _selectedEmployeeId = null;
        }
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _loadError = 'Không tải được báo cáo chấm công. ${AppErrorUtils.userMessage(e)}';
        // Kỳ đã đổi mà tải lỗi: bỏ ô ngày của kỳ cũ để không hiện số cũ dưới nhãn kỳ mới.
        _dayCells.clear();
      });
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

  /// Ngày (không giờ) từ chuỗi ISO / DateTime của hồ sơ NV; null khi trống / sai định dạng.
  DateTime? _dateOnly(dynamic raw) {
    if (raw == null) return null;
    final DateTime? t =
        raw is DateTime ? raw : DateTime.tryParse(raw.toString());
    if (t == null || t.year < 1900) return null;
    final local = t.isUtc ? t.toLocal() : t;
    return DateTime(local.year, local.month, local.day);
  }

  String? _settingValue(dynamic result) {
    if (result is Map && result['isSuccess'] == true && result['data'] is Map) {
      return (result['data'] as Map)['value']?.toString();
    }
    return null;
  }

  Map<String, dynamic> _emptyCell({
    required DateTime d,
    required String dk,
    required String guid,
    required String code,
    required String name,
    required _DayStatus status,
  }) {
    return {
      'date': d,
      'dateKey': dk,
      'employeeId': guid,
      'employeeCode': code,
      'employeeName': name.isEmpty ? code : name,
      'status': status.name,
      'workCount': 0.0,
      'lateMinutes': 0,
      'earlyMinutes': 0,
      'shiftNames': const <String>[],
      'punchTimes': const <DateTime>[],
      'pairs': const <Map<String, dynamic>>[],
    };
  }

  List<DateTime> _pairPunchTimes(DailyShiftPair p) {
    return [
      if (p.checkIn != null) p.checkIn!,
      if (p.checkOut != null) p.checkOut!,
    ];
  }

  /// Các mã có thể khớp NV: mã NV, PIN, GUID, userId (và chính các punchKeys).
  Set<String> _employeeAliasIds(
    List<Map<String, dynamic>> employees, {
    required Set<String> punchKeys,
  }) {
    final keys = punchKeys.where((s) => s.isNotEmpty).toSet();
    if (keys.isEmpty) return {};
    final aliases = <String>{...keys};
    for (final emp in employees) {
      final ids = <String>[
        emp['employeeCode']?.toString() ?? '',
        emp['pin']?.toString() ?? '',
        emp['enrollNumber']?.toString() ?? '',
        emp['id']?.toString() ?? '',
        emp['applicationUserId']?.toString() ?? '',
      ].where((s) => s.isNotEmpty).toSet();
      if (ids.any(keys.contains)) {
        aliases.addAll(ids);
      }
    }
    return aliases;
  }

  double _hoursFromPairs(List<DailyShiftPair> pairs) {
    var minutes = 0;
    for (final p in pairs) {
      final cin = p.checkIn;
      var cout = p.checkOut;
      if (cin == null || cout == null) continue;
      if (cout.isBefore(cin)) cout = cout.add(const Duration(days: 1));
      final m = cout.difference(cin).inMinutes;
      if (m > 0) minutes += m;
    }
    return minutes / 60.0;
  }

  /// Bỏ ca trùng (cùng ca + cùng giờ vào/ra).
  List<DailyShiftPair> _uniquePairs(List<DailyShiftPair> pairs) {
    if (pairs.length <= 1) return pairs;
    final seen = <String>{};
    final out = <DailyShiftPair>[];
    for (final p in pairs) {
      final cin = p.checkIn?.millisecondsSinceEpoch ?? 0;
      final cout = p.checkOut?.millisecondsSinceEpoch ?? 0;
      final key =
          '${p.shiftTemplateId ?? p.shiftName}|$cin|$cout|${p.lateMinutes}|${p.earlyMinutes}';
      if (seen.add(key)) out.add(p);
    }
    // Sắp theo giờ vào tăng dần cho tooltip dễ đọc
    out.sort((a, b) {
      final ta = a.checkIn ?? a.checkOut ?? a.date;
      final tb = b.checkIn ?? b.checkOut ?? b.date;
      return ta.compareTo(tb);
    });
    return out;
  }

  /// Tên NV (dự phòng mã NV) — dùng chung cho thẻ KPI, biểu đồ và bảng chi tiết.
  String _empName(Map emp) {
    final n = (emp['fullName'] ??
            emp['name'] ??
            '${emp['lastName'] ?? ''} ${emp['firstName'] ?? ''}'.trim())
        .toString();
    return n.isEmpty ? (emp['employeeCode']?.toString() ?? '') : n;
  }

  /// Ô ngày trong kỳ của các NV đang lọc — đúng tập dùng để tính thẻ KPI / biểu đồ.
  /// [emp] là nhãn NV (thêm mã khi trùng tên), [id] là GUID / mã để lọc bảng lịch.
  List<({String emp, String id, DateTime day, Map<String, dynamic> cell})> _viewCells() {
    final emps = _filteredEmployees;
    final days = _daysInRange;
    final nameCount = <String, int>{};
    for (final e in emps) {
      final n = _empName(e);
      nameCount[n] = (nameCount[n] ?? 0) + 1;
    }
    final out = <({String emp, String id, DateTime day, Map<String, dynamic> cell})>[];
    for (final emp in emps) {
      final id = emp['id']?.toString() ?? '';
      final code = emp['employeeCode']?.toString() ?? '';
      final keyId = id.isNotEmpty ? id : code;
      final base = _empName(emp);
      final label = (nameCount[base] ?? 0) > 1 && code.isNotEmpty ? '$base · $code' : base;
      for (final d in days) {
        final cell = _dayCells['$keyId|${_fmtDate.format(d)}'];
        if (cell == null) continue;
        out.add((emp: label, id: id, day: d, cell: cell));
      }
    }
    return out;
  }

  static String _fmtWork(num v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(1).replaceAll('.', ',');

  String _statusLabel(String st) {
    switch (st) {
      case 'present':
        return 'Đủ công';
      case 'halfDay':
        return 'Nửa công';
      case 'missingPunch':
        return 'Thiếu chấm';
      case 'unpaidAbsent':
        return 'Vắng';
      case 'approvedLeave':
        return 'Nghỉ phép';
      case 'pendingLeave':
        return 'Chờ duyệt phép';
      case 'weeklyOff':
        return 'Nghỉ tuần';
      case 'holiday':
        return 'Ngày lễ';
      case 'notEmployed':
        return 'Chưa vào làm / đã nghỉ';
      default:
        return 'Chưa tới';
    }
  }

  /// Gắn thao tác «bấm NV → xem riêng NV đó trên bảng lịch» cho các dòng chi tiết.
  List<ReportBreakdownRow> _withEmployeeTap(
    List<ReportBreakdownRow> rows,
    Map<String, String> idByLabel,
  ) {
    if (!_teamView) return rows;
    return [
      for (final r in rows)
        ReportBreakdownRow(
          label: r.label,
          value: r.value,
          caption: r.caption,
          valueText: r.valueText,
          onTap: (idByLabel[r.label] ?? '').isEmpty
              ? null
              : () {
                  Navigator.pop(context);
                  setState(() {
                    _selectedEmployeeId = idByLabel[r.label];
                    _page = 1;
                  });
                },
        ),
    ];
  }

  /// Bảng chi tiết khi bấm thẻ KPI — gom theo nhân viên từ đúng các ô ngày tạo nên số trên thẻ.
  void _showKpiBreakdown(String kpi) {
    final cells = _viewCells();
    final idByLabel = {for (final c in cells) c.emp: c.id};
    final subtitle = reportPeriodSubtitle(_from, _to, team: _teamView);
    String st(Map<String, dynamic> cell) => cell['status']?.toString() ?? '';
    int countSt(List<({String emp, String id, DateTime day, Map<String, dynamic> cell})> g, Set<String> sts) =>
        g.where((c) => sts.contains(st(c.cell))).length;
    String summaryOf(List<({String emp, String id, DateTime day, Map<String, dynamic> cell})> g) {
      final p = countSt(g, {_DayStatus.present.name});
      final h = countSt(g, {_DayStatus.halfDay.name});
      final u = countSt(g, {_DayStatus.unpaidAbsent.name});
      final l = countSt(g, {_DayStatus.approvedLeave.name, _DayStatus.pendingLeave.name});
      return 'Đủ $p · nửa $h · vắng $u · phép $l';
    }

    List<ReportBreakdownRow> rows;
    String Function(num v)? valueFormat;
    var emptyText = 'Không có dữ liệu trong kỳ';
    switch (kpi) {
      case 'Nhân viên':
        rows = reportGroupBreakdown(
          cells,
          keyOf: (c) => c.emp,
          valueOf: (c) => _cellWorkCredit(c.cell),
          captionOf: (_, g) => summaryOf(g),
        );
        valueFormat = (v) => '${_fmtWork(v)} công';
        break;
      case 'Tổng công':
        rows = reportGroupBreakdown(
          cells.where((c) => _cellWorkCredit(c.cell) > 0),
          keyOf: (c) => c.emp,
          valueOf: (c) => _cellWorkCredit(c.cell),
          captionOf: (n, _) => '$n ngày có công',
        );
        valueFormat = (v) => '${_fmtWork(v)} công';
        emptyText = 'Chưa có ngày công trong kỳ';
        break;
      case 'Tỷ lệ chuyên cần':
        final groups = <String, List<({String emp, String id, DateTime day, Map<String, dynamic> cell})>>{};
        for (final c in cells) {
          groups.putIfAbsent(c.emp, () => []).add(c);
        }
        rows = [];
        groups.forEach((emp, g) {
          final p = countSt(g, {_DayStatus.present.name});
          final h = countSt(g, {_DayStatus.halfDay.name});
          final u = countSt(g, {_DayStatus.unpaidAbsent.name});
          final expected = p + h + u;
          if (expected == 0) return;
          final rate = ((p + h * 0.5) / expected * 100).round();
          rows.add(ReportBreakdownRow(
            label: emp,
            value: rate,
            valueText: '$rate%',
            caption: 'Đủ $p · nửa $h · vắng $u / $expected ngày phải làm',
          ));
        });
        // Thấp nhất lên đầu — người cần nhắc nhở.
        rows.sort((a, b) => a.value.compareTo(b.value));
        emptyText = 'Chưa có ngày phải làm trong kỳ';
        break;
      case 'Ngày đủ công':
        rows = reportGroupBreakdown(
          cells.where((c) => st(c.cell) == _DayStatus.present.name || st(c.cell) == _DayStatus.halfDay.name),
          keyOf: (c) => c.emp,
          valueOf: (c) => st(c.cell) == _DayStatus.present.name ? 1 : 0,
          captionOf: (_, g) {
            final h = countSt(g, {_DayStatus.halfDay.name});
            return h > 0 ? '$h ngày nửa công' : '';
          },
        );
        valueFormat = (v) => '${SboxFmt.number(v)} ngày';
        break;
      case 'Ngày vắng':
        rows = reportGroupBreakdown(
          cells.where((c) => st(c.cell) == _DayStatus.unpaidAbsent.name),
          keyOf: (c) => c.emp,
          captionOf: (_, g) => g.map((c) => DateFormat('dd/MM').format(c.day)).join(', '),
        );
        valueFormat = (v) => '${SboxFmt.number(v)} ngày';
        emptyText = 'Không có ngày vắng trong kỳ';
        break;
      case 'Ngày nghỉ phép':
        rows = reportGroupBreakdown(
          cells.where((c) =>
              st(c.cell) == _DayStatus.approvedLeave.name || st(c.cell) == _DayStatus.pendingLeave.name),
          keyOf: (c) => c.emp,
          captionOf: (_, g) {
            final a = countSt(g, {_DayStatus.approvedLeave.name});
            final p = countSt(g, {_DayStatus.pendingLeave.name});
            return p > 0 ? 'Đã duyệt $a · chờ duyệt $p' : 'Đã duyệt $a';
          },
        );
        valueFormat = (v) => '${SboxFmt.number(v)} ngày';
        emptyText = 'Không có ngày nghỉ phép trong kỳ';
        break;
      default:
        return;
    }
    showReportBreakdownSheet(
      context,
      title: kpi,
      subtitle: subtitle,
      rows: _withEmployeeTap(rows, idByLabel),
      valueFormat: valueFormat,
      emptyText: emptyText,
    );
  }

  /// Bấm một cột ngày trên biểu đồ → tình trạng từng NV trong ngày đó.
  void _showDayBreakdown(int index) {
    final days = _daysInRange;
    if (index < 0 || index >= days.length) return;
    final day = days[index];
    final cells = _viewCells().where((c) => c.day == day).toList();
    final idByLabel = {for (final c in cells) c.emp: c.id};
    final rows = <ReportBreakdownRow>[
      for (final c in cells)
        ReportBreakdownRow(
          label: c.emp,
          value: _cellWorkCredit(c.cell),
          valueText: _statusLabel(c.cell['status']?.toString() ?? ''),
          caption: [
            if (((c.cell['lateMinutes'] as num?) ?? 0) > 0) 'Trễ ${c.cell['lateMinutes']} phút',
            if (((c.cell['earlyMinutes'] as num?) ?? 0) > 0) 'Về sớm ${c.cell['earlyMinutes']} phút',
          ].join(' · '),
        ),
    ]..sort((a, b) => b.value.compareTo(a.value));
    showReportBreakdownSheet(
      context,
      title: 'Ngày ${DateFormat('dd/MM/yyyy').format(day)}',
      subtitle: 'Tình trạng đi làm từng nhân viên',
      rows: _withEmployeeTap(rows, idByLabel),
    );
  }

  /// Bấm một NV trong bảng xếp hạng → các ngày vắng / đi trễ của NV đó.
  void _showRankEmployeeDays(String empLabel, {required bool late}) {
    final cells = _viewCells().where((c) => c.emp == empLabel).where((c) => late
        ? ((c.cell['lateMinutes'] as num?) ?? 0) > 0
        : c.cell['status']?.toString() == _DayStatus.unpaidAbsent.name);
    final rows = <ReportBreakdownRow>[
      for (final c in cells)
        ReportBreakdownRow(
          label: trDate('EEEE dd/MM/yyyy', c.day),
          value: late ? ((c.cell['lateMinutes'] as num?) ?? 0) : 1,
          valueText: late ? '${c.cell['lateMinutes']} phút' : 'Vắng',
          caption: (c.cell['shiftNames'] as List?)?.join(', '),
        ),
    ];
    final id = cells.isEmpty ? '' : cells.first.id;
    showReportBreakdownSheet(
      context,
      title: empLabel,
      subtitle: late ? 'Các ngày đi trễ' : 'Các ngày vắng không phép',
      rows: rows,
      actionLabel: _teamView && id.isNotEmpty ? 'Xem nhân viên này trên bảng lịch' : null,
      onAction: _teamView && id.isNotEmpty
          ? () => setState(() {
                _selectedEmployeeId = id;
                _page = 1;
              })
          : null,
    );
  }

  /// Biểu đồ dashboard: tình trạng đi làm theo ngày, cơ cấu ngày công, vắng nhiều nhất, trễ nhiều nhất.
  List<Widget> _buildCharts() {
    final emps = _filteredEmployees;
    final days = _daysInRange;
    if (emps.isEmpty || days.isEmpty) return const [];
    final full = <double>[], half = <double>[], leave = <double>[], absent = <double>[];
    final lateBy = <String, double>{};
    final absentBy = <String, double>{};
    String nameOf(Map emp) => _empName(emp);
    // Nhân viên trùng tên (vd 4 «Ngân QA Thu») trước đây bị cộng dồn thành 1 dòng «96 ngày vắng» — thêm mã NV.
    final nameCount = <String, int>{};
    for (final emp in emps) {
      final n = nameOf(emp);
      nameCount[n] = (nameCount[n] ?? 0) + 1;
    }
    for (final d in days) {
      var f = 0.0, h = 0.0, l = 0.0, a = 0.0;
      for (final emp in emps) {
        final id = emp['id']?.toString() ?? '';
        final code = emp['employeeCode']?.toString() ?? '';
        final cell = _dayCells['${id.isNotEmpty ? id : code}|${_fmtDate.format(d)}'];
        if (cell == null) continue;
        final baseName = nameOf(emp);
        final n = (nameCount[baseName] ?? 0) > 1 && code.isNotEmpty ? '$baseName · $code' : baseName;
        final st = cell['status']?.toString() ?? '';
        if (st == _DayStatus.present.name) {
          f++;
        } else if (st == _DayStatus.halfDay.name || st == 'missingPunch') {
          h++;
        } else if (st == _DayStatus.approvedLeave.name || st == _DayStatus.pendingLeave.name) {
          l++;
        } else if (st == _DayStatus.unpaidAbsent.name) {
          a++;
          absentBy[n] = (absentBy[n] ?? 0) + 1;
        }
        final late = (cell['lateMinutes'] as num?)?.toDouble() ?? 0;
        if (late > 0) lateBy[n] = (lateBy[n] ?? 0) + late;
      }
      full.add(f);
      half.add(h);
      leave.add(l);
      absent.add(a);
    }
    double sum(List<double> x) => x.fold(0, (s, v) => s + v);
    return [
      SboxChartCard(
        title: 'Tình trạng đi làm theo ngày',
        subtitle: 'Số nhân viên',
        wide: true,
        child: SboxBarChart(
          stacked: true,
          valueFormat: (v) => '${SboxFmt.number(v)} NV',
          axisFormat: (v) => SboxFmt.number(v),
          onTapIndex: _showDayBreakdown,
          labels: [for (final d in days) sboxDayLabel(d)],
          series: [
            SboxSeries(name: 'Đủ công', values: full, color: SboxColors.success),
            SboxSeries(name: 'Nửa công / thiếu chấm', values: half, color: SboxColors.warning),
            SboxSeries(name: 'Nghỉ phép', values: leave, color: SboxColors.violet),
            SboxSeries(name: 'Vắng', values: absent, color: SboxColors.danger),
          ],
        ),
      ),
      SboxChartCard(
        title: 'Cơ cấu ngày công',
        subtitle: 'Tổng lượt ngày trong kỳ',
        child: SboxDonutChart(
          valueFormat: (v) => '${SboxFmt.number(v)} ngày',
          slices: [
            SboxSlice('Đủ công', sum(full), color: SboxColors.success),
            SboxSlice('Nửa công / thiếu chấm', sum(half), color: SboxColors.warning),
            SboxSlice('Nghỉ phép', sum(leave), color: SboxColors.violet),
            SboxSlice('Vắng', sum(absent), color: SboxColors.danger),
          ],
        ),
      ),
      if (_teamView && absentBy.isNotEmpty)
        SboxChartCard(
          title: 'Vắng nhiều nhất',
          subtitle: 'Vắng không phép',
          child: SboxRankList(
            color: SboxColors.danger,
            valueFormat: (v) => '${SboxFmt.number(v)} ngày',
            onTap: (s) => _showRankEmployeeDays(s.label, late: false),
            items: [for (final e in absentBy.entries) SboxSlice(e.key, e.value)],
          ),
        ),
      if (_teamView && lateBy.isNotEmpty)
        SboxChartCard(
          title: 'Đi trễ nhiều nhất',
          subtitle: 'Tổng phút trễ',
          child: SboxRankList(
            color: SboxColors.warning,
            valueFormat: (v) => '${SboxFmt.number(v)} phút',
            onTap: (s) => _showRankEmployeeDays(s.label, late: true),
            items: [for (final e in lateBy.entries) SboxSlice(e.key, e.value)],
          ),
        ),
    ];
  }

  List<ReportKpiItem> _buildKpis() {
    final emps = _filteredEmployees;
    final days = _daysInRange;
    var present = 0, half = 0, unpaid = 0, leave = 0;
    var totalWork = 0.0;
    for (final emp in emps) {
      final id = emp['id']?.toString() ?? '';
      final code = emp['employeeCode']?.toString() ?? '';
      final keyId = id.isNotEmpty ? id : code;
      for (final d in days) {
        final cell = _dayCells['$keyId|${_fmtDate.format(d)}'];
        if (cell == null) continue;
        final st = cell['status']?.toString() ?? '';
        final wc = (cell['workCount'] as num?)?.toDouble() ?? 0;
        if (st == _DayStatus.present.name) {
          present++;
          totalWork += wc > 0 ? wc : 1;
        } else if (st == _DayStatus.halfDay.name) {
          half++;
          totalWork += wc > 0 ? wc : 0.5;
        } else if (st == _DayStatus.unpaidAbsent.name) {
          unpaid++;
        } else if (st == _DayStatus.approvedLeave.name ||
            st == _DayStatus.pendingLeave.name) {
          leave++;
        }
      }
    }
    final workLabel = totalWork == totalWork.roundToDouble()
        ? totalWork.toInt().toString()
        : totalWork.toStringAsFixed(1).replaceAll('.', ',');
    // Chuyên cần = công thực tế / (ngày phải đi làm, không tính ngày nghỉ phép).
    final expected = present + half + unpaid;
    final rate = expected == 0 ? null : ((present + half * 0.5) / expected * 100).round();
    return [
      ReportKpiItem(
          label: 'Nhân viên',
          onTap: () => _showKpiBreakdown('Nhân viên'),
          value: emps.length.toString(),
          note: '${_daysInRange.length} ngày trong kỳ',
          icon: Icons.people_outline,
          color: Colors.blueGrey),
      ReportKpiItem(
          label: 'Tổng công',
          onTap: () => _showKpiBreakdown('Tổng công'),
          value: workLabel,
          note: emps.isEmpty ? null : 'TB ${(totalWork / emps.length).toStringAsFixed(1).replaceAll('.', ',')} công/NV',
          icon: Icons.calculate_outlined,
          color: _theme),
      ReportKpiItem(
          label: 'Tỷ lệ chuyên cần',
          onTap: () => _showKpiBreakdown('Tỷ lệ chuyên cần'),
          value: rate == null ? '—' : '$rate%',
          note: 'Đủ công + nửa công / ngày phải làm',
          icon: Icons.verified_outlined,
          color: SboxColors.success,
          tone: rate == null ? SboxTone.neutral : (rate >= 95 ? SboxTone.success : (rate >= 85 ? SboxTone.warning : SboxTone.danger))),
      ReportKpiItem(
          label: 'Ngày đủ công',
          onTap: () => _showKpiBreakdown('Ngày đủ công'),
          value: present.toString(),
          note: half > 0 ? '$half ngày nửa công' : null,
          icon: Icons.check_circle_outline,
          color: SboxColors.success),
      ReportKpiItem(
          label: 'Ngày vắng',
          onTap: () => _showKpiBreakdown('Ngày vắng'),
          value: unpaid.toString(),
          note: 'Không có đơn phép',
          icon: Icons.person_off_outlined,
          color: SboxColors.danger),
      ReportKpiItem(
          label: 'Ngày nghỉ phép',
          onTap: () => _showKpiBreakdown('Ngày nghỉ phép'),
          value: leave.toString(),
          icon: Icons.beach_access_outlined,
          color: SboxColors.violet),
    ];
  }

  Future<void> _exportExcel({bool png = false}) async {
    final days = _daysInRange;
    final emps = _filteredEmployees;
    final headers = <String>[
      'STT',
      'Mã NV',
      'Họ tên',
      ...days.map((d) => DateFormat('dd/MM').format(d)),
      'Tổng công',
    ];
    num workNum(double v) =>
        v == v.roundToDouble() ? v.toInt() : double.parse(v.toStringAsFixed(2));
    final rows = <List<dynamic>>[];
    var grandTotal = 0.0;
    for (var i = 0; i < emps.length; i++) {
      final emp = emps[i];
      final id = emp['id']?.toString() ?? '';
      final code = emp['employeeCode']?.toString() ?? '';
      // Cùng tên hiển thị với bảng (fullName → name → họ + tên → mã).
      final name = _empName(emp);
      final keyId = id.isNotEmpty ? id : code;
      final row = <dynamic>[i + 1, code, name];
      var total = 0.0;
      for (final d in days) {
        final cell = _dayCells['$keyId|${_fmtDate.format(d)}'];
        row.add(_cellExportLabel(cell));
        total += _cellWorkCredit(cell);
      }
      row.add(workNum(total));
      grandTotal += total;
      rows.add(row);
    }
    // Dòng tổng — khớp thẻ «Tổng công».
    if (rows.isNotEmpty) {
      rows.add(<dynamic>[
        '',
        '',
        'TỔNG CỘNG (${emps.length} NV)',
        for (var i = 0; i < days.length; i++) '',
        workNum(grandTotal),
      ]);
    }
    final periodLabel = reportPeriodSubtitle(_from, _to, team: _teamView);
    final filterLabel = _exportFilterLabel();
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Bảng lịch chấm công',
        filePrefix: 'BangLichChamCong',
        headers: headers,
        rows: rows,
        periodLabel: periodLabel,
        summaryLines: [if (filterLabel != null) 'Bộ lọc: $filterLabel'],
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Bảng lịch chấm công',
      sheetName: 'Bang lich',
      filePrefix: 'BangLichChamCong',
      headers: headers,
      rows: rows,
      periodLabel: periodLabel,
      filterLabel: filterLabel,
    );
  }

  /// Dòng «Bộ lọc» của file xuất: chi nhánh / phòng ban / NV đã chọn / từ khóa; null = không lọc.
  String? _exportFilterLabel() {
    final parts = <String>[
      if (_teamView)
        if (_branchFilter.filterLabel(
          branchId: _selectedBranchId,
          departmentId: _selectedDepartmentId,
        ) case final org?)
          org,
      if (_selectedEmployeeId != null)
        if (_employees.where((e) => e['id']?.toString() == _selectedEmployeeId).firstOrNull
            case final emp?)
          'Nhân viên: ${_empName(emp)}',
      if (_empSearch.trim().isNotEmpty) 'Tìm: ${_empSearch.trim()}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _exportPng() => _exportExcel(png: true);

  double _cellWorkCredit(Map<String, dynamic>? cell) {
    if (cell == null) return 0;
    final st = cell['status']?.toString() ?? '';
    final wc = (cell['workCount'] as num?)?.toDouble() ?? 0;
    if (st == _DayStatus.present.name) return wc > 0 ? wc : 1;
    if (st == _DayStatus.halfDay.name) return wc > 0 ? wc : 0.5;
    return 0;
  }

  String _cellExportLabel(Map<String, dynamic>? cell) {
    if (cell == null) return '';
    final st = cell['status']?.toString() ?? '';
    final late = (cell['lateMinutes'] as int?) ?? 0;
    final early = (cell['earlyMinutes'] as int?) ?? 0;
    switch (st) {
      case 'present':
        final parts = <String>['X'];
        if (late > 0) parts.add('T${late}p');
        if (early > 0) parts.add('S${early}p');
        return parts.join('/');
      case 'halfDay':
        final parts = <String>['X/2'];
        if (late > 0) parts.add('T${late}p');
        if (early > 0) parts.add('S${early}p');
        return parts.join('/');
      case 'missingPunch':
        return 'Thiếu chấm';
      case 'unpaidAbsent':
        return 'V';
      case 'approvedLeave':
        return 'Phép';
      case 'pendingLeave':
        return 'Chờ phép';
      case 'weeklyOff':
        return 'Nghỉ tuần';
      case 'holiday':
        return 'Lễ';
      default:
        return '';
    }
  }

  Widget _employeeDropdown() {
    if (!_teamView || _employees.length <= 1) {
      return const SizedBox.shrink();
    }
    final items = [
      DropdownMenuItem<String?>(
        value: null,
        child: Text(tr('Tất cả nhân viên')),
      ),
      ..._employees.map((e) {
        final id = e['id']?.toString();
        final code = e['employeeCode']?.toString() ?? '';
        final name = e['fullName']?.toString() ??
            '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim();
        final label = [
          if (code.isNotEmpty) code,
          if (name.isNotEmpty) name,
        ].join(' · ');
        return DropdownMenuItem<String?>(
          value: id,
          child: Text(tr(label), overflow: TextOverflow.ellipsis),
        );
      }),
    ];
    final validIds = _employees.map((e) => e['id']?.toString()).toSet();
    final value = validIds.contains(_selectedEmployeeId)
        ? _selectedEmployeeId
        : null;

    return DropdownButtonFormField<String?>(
      value: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('Nhân viên'),
        isDense: true,
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        prefixIcon: Icon(Icons.person_outline, size: 18),
      ),
      items: items,
      onChanged: (v) => setState(() {
        _selectedEmployeeId = v;
        _page = 1;
      }),
    );
  }

  Widget _calendarLegend() {
    final pctLabel = _minWorkDayPercent == _minWorkDayPercent.roundToDouble()
        ? '${_minWorkDayPercent.toInt()}%'
        : '${_minWorkDayPercent.toStringAsFixed(0)}%';
    final stdLabel = _stdWorkHours == _stdWorkHours.roundToDouble()
        ? '${_stdWorkHours.toInt()}h'
        : '${_stdWorkHours.toStringAsFixed(1)}h';
    final items = <({String code, String label, Color fg})>[
      (
        code: 'X',
        label: 'Đủ công (≥ $pctLabel × $stdLabel)',
        fg: HrmPageChrome.chipDark
      ),
      (code: 'X/2', label: 'Nửa công (< $pctLabel)', fg: HrmPageChrome.chip),
      (code: 'V', label: 'Vắng', fg: HrmPageChrome.chipMid),
      (code: 'T', label: 'Đi trễ', fg: HrmPageChrome.chipLight),
      (code: 'S', label: 'Về sớm', fg: HrmPageChrome.chipSoft),
      (code: '!', label: 'Thiếu chấm', fg: HrmPageChrome.chipMuted),
      (code: 'P', label: 'Phép', fg: HrmPageChrome.chip),
      (code: 'C', label: 'Chờ phép', fg: HrmPageChrome.chipSoft),
      (code: 'N', label: 'Nghỉ tuần', fg: HrmPageChrome.chipMuted),
      (code: 'L', label: 'Ngày lễ', fg: HrmPageChrome.chipMid),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: HrmPageChrome.chip.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Chú thích'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: HrmPageChrome.chipDark,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final it in items)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: HrmPageChrome.chip.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          tr(it.code),
                          style: TextStyle(
                            color: it.fg,
                            fontSize: it.code.length > 2 ? 10 : 11,
                            fontWeight: FontWeight.w700,
                            height: 1.1,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          tr(it.label),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: HrmPageChrome.textMuted,
                            height: 1.1,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canExport = Provider.of<PermissionProvider>(context, listen: false)
        .canExport('AttendanceReport');
    final canView = Provider.of<PermissionProvider>(context, listen: false)
        .canView('AttendanceReport');

    if (!canView) {
      return Scaffold(
        body: Center(child: Text(tr('Bạn không có quyền xem báo cáo chấm công'))),
      );
    }

    final calEmps = _filteredEmployees;
    final totalPages =
        (calEmps.length / _calEmpPageSize).ceil().clamp(1, 999999);
    final page = _page.clamp(1, totalPages);
    final start = (page - 1) * _calEmpPageSize;
    final pageRows = calEmps.skip(start).take(_calEmpPageSize).toList();

    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: calEmps.isEmpty ? null : _exportPng,
            pinOnMobile: false,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.file_download_outlined,
            label: 'Xuất Excel',
            onPressed: calEmps.isEmpty ? null : _exportExcel,
          ),
      ],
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
                    filter: ReportFilterSection(
                      embedded: true,
                      from: _from,
                      to: _to,
                      datePreset: _datePreset,
                      // Đổi kỳ phải tải lại ngay: trước chỉ đổi nhãn kỳ + số ngày, ô công vẫn của kỳ cũ
                      // (ngày mới trống) tới khi bấm «Áp dụng».
                      onDateChanged: (f, t, p) {
                        setState(() {
                          _from = f;
                          _to = t;
                          _datePreset = p;
                          _page = 1;
                        });
                        _load();
                      },
                      statusFilter: _employeeDropdown(),
                      statusSummary: _selectedEmployeeId != null
                          ? 'NV đã chọn'
                          : 'Bảng lịch chấm công',
                      showTeamFilters: _teamView,
                      branchFilter: _teamView ? _branchFilter : null,
                      selectedBranchId: _selectedBranchId,
                      // Danh sách NV + ô công tính theo NV của chi nhánh lúc tải → đổi chi nhánh phải tải lại
                      // (trước: từ 1 chi nhánh sang «Tất cả» vẫn chỉ thấy NV chi nhánh cũ).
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
                      empSuggestions: _empSuggestions,
                      onApply: () {
                        setState(() => _page = 1);
                        _load();
                      },
                      onClearFilters: _teamView
                          ? () {
                              final branchChanged =
                                  _selectedBranchId != BranchFilterHelper.viewBranchId;
                              setState(() {
                                _empSearch = '';
                                _selectedBranchId = BranchFilterHelper.viewBranchId;
                                _selectedDepartmentId = null;
                                _selectedEmployeeId = null;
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
                      storageKey: 'attendance_report',
                      subtitle: reportPeriodSubtitle(_from, _to, team: _teamView),
                      kpis: _buildKpis(),
                      charts: _buildCharts(),
                    ),
                  _calendarLegend(),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (pageRows.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(32),
                      child: ReportEmptyState(
                        title: 'Không có dữ liệu',
                        subtitle:
                            'Thử đổi khoảng thời gian hoặc bộ lọc nhân viên',
                      ),
                    )
                  else
                    _buildCalendarTable(pageRows),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!_loading && calEmps.isNotEmpty)
            ReportPaginationBar(
              page: page,
              pageSize: _calEmpPageSize,
              totalCount: calEmps.length,
              onPageChanged: (p) => setState(() => _page = p),
            ),
        ],
      ),
      ),
    );
  }

  Widget _buildCalendarTable(List<Map<String, dynamic>> emps) {
    final days = _daysInRange;
    const nameW = 148.0;
    const dayW = 42.0;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              color: SboxColors.slate50,
              child: Row(
                children: [
                  SizedBox(
                    width: nameW,
                    child: InkWell(
                      onTap: () {
                        setState(() {
                          if (_empSortColumn == 0) {
                            _empSortAscending = !_empSortAscending;
                          } else {
                            _empSortColumn = 0;
                            _empSortAscending = true;
                          }
                          _page = 1;
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(tr('Nhân viên'),
                                  style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12)),
                            ),
                            Icon(
                              _empSortColumn == 0
                                  ? (_empSortAscending
                                      ? Icons.arrow_upward
                                      : Icons.arrow_downward)
                                  : Icons.unfold_more,
                              size: 14,
                              color: _empSortColumn == 0
                                  ? (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0070F4))
                                  : SboxColors.slate400,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ...days.map((d) {
                    final isSun = d.weekday == DateTime.sunday;
                    final isSat = d.weekday == DateTime.saturday;
                    return SizedBox(
                      width: dayW,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          children: [
                            Text(
                              tr(_fmtDay.format(d)),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: isSun
                                    ? SboxColors.danger
                                    : isSat
                                        ? const Color(0xFFEA580C)
                                        : SboxColors.slate700,
                              ),
                            ),
                            Text(
                              tr(_fmtWeekday.format(d)),
                              style: TextStyle(
                                fontSize: 9,
                                color: isSun
                                    ? SboxColors.danger
                                    : SboxColors.slate500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
            const Divider(height: 1),
            ...List.generate(emps.length, (i) {
              final emp = emps[i];
              final id = emp['id']?.toString() ?? '';
              final code = emp['employeeCode']?.toString() ?? '';
              final name = emp['fullName']?.toString() ??
                  '${emp['lastName'] ?? ''} ${emp['firstName'] ?? ''}'.trim();
              final keyId = id.isNotEmpty ? id : code;
              final zebra = i.isOdd;

              return Container(
                color: zebra ? SboxColors.slate50 : Colors.white,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: nameW,
                      child: InkWell(
                        onTap: () => _showEmployeeDays(keyId, name.isEmpty ? code : name),
                        child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr(name.isEmpty ? code : name),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            // Điện thoại: chỉ tên, mã xem khi chạm vào.
                            if (code.isNotEmpty && name.isNotEmpty && MediaQuery.sizeOf(context).width >= 768)
                              Text(tr(code),
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: SboxColors.slate600)),
                          ],
                        ),
                      ),
                      ),
                    ),
                    ...days.map((d) {
                      final cell =
                          _dayCells['$keyId|${_fmtDate.format(d)}'];
                      return SizedBox(
                        width: dayW,
                        height: 36,
                        child: Center(child: _buildDayCell(cell, who: name.isEmpty ? code : name, day: d)),
                      );
                    }),
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  /// Bấm tên nhân viên → danh sách từng ngày công trong kỳ (trạng thái, ca, giờ vào/ra, trễ/sớm).
  Future<void> _showEmployeeDays(String keyId, String name) async {
    final lines = <(DateTime, String)>[];
    for (final d in _daysInRange) {
      final cell = _dayCells['$keyId|${_fmtDate.format(d)}'];
      if (cell == null) continue;
      final st = cell['status']?.toString() ?? '';
      if (st == 'future' || st == 'notEmployed' || st.isEmpty) continue;
      lines.add((d, _buildCellTooltip(cell).replaceAll('\n', ' · ')));
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (_, ctrl) => Column(children: [
          ListTile(
            title: Text(trName(name), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(tr('Chi tiết từng ngày công trong kỳ')),
          ),
          const Divider(height: 1),
          Expanded(
            child: lines.isEmpty
                ? Center(child: Text(tr('Không có dữ liệu chấm công trong kỳ')))
                : ListView.separated(
                    controller: ctrl,
                    itemCount: lines.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) => ListTile(
                      dense: true,
                      leading: Text(trDate('dd/MM\nEEE', lines[i].$1),
                          textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                      title: Text(tr(lines[i].$2), style: const TextStyle(fontSize: 13)),
                    ),
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _buildDayCell(Map<String, dynamic>? cell, {String? who, DateTime? day}) {
    if (cell == null) return const SizedBox.shrink();

    final st = cell['status']?.toString() ?? '';
    final late = (cell['lateMinutes'] as int?) ?? 0;
    final early = (cell['earlyMinutes'] as int?) ?? 0;

    Color fg;
    String label;
    var bordered = true;

    switch (st) {
      case 'present':
        if (late > 0) {
          fg = HrmPageChrome.chipLight;
          label = 'T$late';
        } else if (early > 0) {
          fg = HrmPageChrome.chipSoft;
          label = 'S$early';
        } else {
          fg = HrmPageChrome.chipDark;
          label = 'X';
        }
        break;
      case 'halfDay':
        fg = late > 0 ? HrmPageChrome.chipLight : HrmPageChrome.chip;
        label = 'X/2';
        break;
      case 'missingPunch':
        fg = HrmPageChrome.chipMuted;
        label = '!';
        break;
      case 'unpaidAbsent':
        fg = HrmPageChrome.chipMid;
        label = 'V';
        break;
      case 'approvedLeave':
        fg = HrmPageChrome.chip;
        label = 'P';
        break;
      case 'pendingLeave':
        fg = HrmPageChrome.chipSoft;
        label = 'C';
        break;
      case 'weeklyOff':
        fg = HrmPageChrome.chipMuted;
        label = 'N';
        break;
      case 'holiday':
        fg = HrmPageChrome.chipMid;
        label = 'L';
        break;
      case 'future':
        fg = SboxColors.slate400;
        label = '·';
        bordered = false;
        break;
      case 'notEmployed':
        fg = SboxColors.slate300;
        label = '–';
        bordered = false;
        break;
      default:
        fg = SboxColors.slate500;
        label = '';
        bordered = false;
    }

    final tip = _buildCellTooltip(cell);
    final box = Container(
      width: 34,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bordered ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        border: bordered
            ? Border.all(color: HrmPageChrome.chip.withValues(alpha: 0.45))
            : null,
      ),
      child: Text(
        tr(label),
        style: TextStyle(
          color: fg,
          fontSize: label.length > 3 ? 9 : 11,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
    );

    if (tip.isEmpty) return box;
    // Bấm (điện thoại không có hover) → xem chi tiết ngày công: ca, giờ vào/ra, trễ/sớm, phép.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${who ?? ''}${day == null ? '' : ' · ${DateFormat('dd/MM/yyyy').format(day)}'}'),
          content: SingleChildScrollView(child: Text(tip, style: const TextStyle(height: 1.5))),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng')))],
        ),
      ),
      child: _cellTooltip(tip, box),
    );
  }

  Widget _cellTooltip(String tip, Widget box) {
    return Tooltip(
      message: tip,
      waitDuration: const Duration(milliseconds: 200),
      showDuration: const Duration(seconds: 8),
      preferBelow: false,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      textStyle: const TextStyle(
        fontFamily: kVietnameseFontFamily,
        fontFamilyFallback: kVietnameseFontFallback,
        color: Colors.white,
        fontSize: 12,
        height: 1.35,
      ),
      child: box,
    );
  }

  String _buildCellTooltip(Map<String, dynamic> cell) {
    final st = cell['status']?.toString() ?? '';
    final lines = <String>[];

    final hours = (cell['workHours'] as num?)?.toDouble() ?? 0;
    final std = (cell['stdWorkHours'] as num?)?.toDouble() ?? _stdWorkHours;
    final hoursTxt = hours > 0
        ? ' · ${hours == hours.roundToDouble() ? hours.toInt() : hours.toStringAsFixed(1)}h/${std == std.roundToDouble() ? std.toInt() : std.toStringAsFixed(1)}h'
        : '';
    final statusLine = switch (st) {
      'present' => 'Có đi làm (X)$hoursTxt',
      'halfDay' => 'Nửa công (X/2)$hoursTxt',
      'missingPunch' => 'Thiếu chấm (chưa ghép đủ cặp vào–ra)',
      'unpaidAbsent' => 'Vắng (V)',
      'approvedLeave' => 'Nghỉ phép',
      'pendingLeave' => 'Chờ duyệt phép',
      'weeklyOff' => 'Nghỉ tuần',
      'holiday' => 'Ngày lễ',
      'notEmployed' => 'Ngoài thời gian làm việc (trước ngày vào làm / sau ngày nghỉ việc)',
      'future' => cell['date'] is DateTime && DateUtils.isSameDay(cell['date'] as DateTime, DateTime.now())
          ? 'Hôm nay — chưa có giờ chấm'
          : 'Chưa tới ngày',
      _ => '',
    };
    if (statusLine.isNotEmpty) lines.add(statusLine);
    if (cell['hasIncompletePair'] == true && st != 'missingPunch') {
      lines.add('Lưu ý: còn ca thiếu giờ ra');
    }

    final pairs = (cell['pairs'] as List?) ?? const [];
    if (pairs.isNotEmpty) {
      for (var i = 0; i < pairs.length; i++) {
        final p = pairs[i];
        if (p is! Map) continue;
        final shift = p['shiftName']?.toString().trim() ?? '';
        final cin = p['checkIn'];
        final cout = p['checkOut'];
        final late = (p['lateMinutes'] as int?) ?? 0;
        final early = (p['earlyMinutes'] as int?) ?? 0;
        if (pairs.length > 1) {
          lines.add(shift.isNotEmpty ? '• $shift' : '• Ca ${i + 1}');
        } else if (shift.isNotEmpty) {
          lines.add('Ca: $shift');
        } else {
          lines.add('Ca làm việc');
        }
        lines.add(
            '  Vào: ${cin is DateTime ? _fmtTime.format(cin) : '—'}');
        lines.add(
            '  Ra: ${cout is DateTime ? _fmtTime.format(cout) : '—'}');
        if (late > 0) lines.add('  Trễ: ${late}p');
        if (early > 0) lines.add('  Về sớm: ${early}p');
      }
    } else {
      final shiftNames = (cell['shiftNames'] as List?)
              ?.map((e) => e.toString())
              .where((s) => s.isNotEmpty)
              .toList() ??
          const <String>[];
      final punches = (cell['punchTimes'] as List?) ?? const [];
      if (shiftNames.isNotEmpty) {
        lines.add('Ca: ${shiftNames.join(', ')}');
      }
      if (punches.isNotEmpty) {
        lines.add('Lần chấm:');
        for (final t in punches) {
          if (t is DateTime) {
            lines.add('  ${_fmtTime.format(t)}');
          }
        }
      }
      final late = (cell['lateMinutes'] as int?) ?? 0;
      final early = (cell['earlyMinutes'] as int?) ?? 0;
      if (late > 0) lines.add('Trễ: ${late}p');
      if (early > 0) lines.add('Về sớm: ${early}p');
    }

    final recStatus = cell['recordStatus']?.toString();
    if (recStatus != null &&
        recStatus.isNotEmpty &&
        st != 'weeklyOff' &&
        st != 'holiday' &&
        st != 'unpaidAbsent' &&
        st != 'approvedLeave' &&
        st != 'pendingLeave' &&
        st != 'future') {
      // tránh trùng dòng trạng thái đã ghi
      if (!lines.any((l) => l.contains(recStatus))) {
        // bỏ qua — cặp ca đã đủ chi tiết
      }
    }

    return lines.join('\n');
  }
}
