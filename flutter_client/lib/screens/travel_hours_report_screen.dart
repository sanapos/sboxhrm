import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/mobile_attendance.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/app_error_utils.dart';
import '../utils/attendance_correction_privilege.dart';
import '../utils/report_access_utils.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/responsive_helper.dart';
import '../utils/travel_hours_calculator.dart';
import '../utils/vietnamese_font.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/manual_travel_dialog.dart';
import '../widgets/mobile_attendance_record_detail_sheet.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/reports/hrm_report_widgets.dart';
import '../widgets/reports/report_breakdown_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_report.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../utils/branch_filter_helper.dart';
const _theme = HrmPageChrome.primaryNavy;

class _TravelTripRow {
  _TravelTripRow({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
    required this.start,
    this.arrive,
    this.startRecord,
    this.arriveRecord,
  });

  final String employeeId;
  final String employeeName;
  final String employeeCode;
  final DateTime start;
  final DateTime? arrive;
  final MobileAttendanceRecord? startRecord;
  final MobileAttendanceRecord? arriveRecord;

  bool get isComplete =>
      arrive != null && startRecord != null && arriveRecord != null;
  double get hours {
    if (!isComplete || arrive == null) return 0;
    if (arrive!.isBefore(start)) return 0;
    return arrive!.difference(start).inMinutes / 60.0;
  }

  /// Bảng lương chỉ tính chuyến có CẢ hai lượt chấm đã duyệt (travelHoursByEmployeeDateKey).
  bool get isPayrollApproved {
    bool ok(MobileAttendanceRecord? r) => r != null && (r.status == 'approved' || r.status == 'auto_approved');
    return isComplete && ok(startRecord) && ok(arriveRecord);
  }

  String get statusLabel {
    if (startRecord != null && arriveRecord == null) return 'Thiếu đến điểm';
    if (startRecord == null && arriveRecord != null) return 'Thiếu bắt đầu đi';
    if (!isComplete) return 'Thiếu chấm';
    // Lượt «kém» nhất quyết định (đi đã duyệt + đến chờ duyệt = Chờ duyệt — chưa vào lương).
    final ss = [startRecord?.status ?? '', arriveRecord?.status ?? ''];
    final s = ss.contains('rejected')
        ? 'rejected'
        : (ss.contains('pending') ? 'pending' : (startRecord?.status ?? arriveRecord?.status ?? ''));
    if (s == 'approved' || s == 'auto_approved') return 'Đã duyệt';
    if (s == 'pending') return 'Chờ duyệt';
    if (s == 'rejected') return 'Từ chối';
    return s.isEmpty ? '—' : s;
  }
}

class _EmpTravelAgg {
  _EmpTravelAgg({
    required this.employeeId,
    required this.employeeName,
    required this.employeeCode,
  });

  final String employeeId;
  final String employeeName;
  final String employeeCode;
  double hours = 0;
  int completeTrips = 0;
  int incompleteTrips = 0;
}

/// Báo cáo đi đường chi tiết — cặp Bắt đầu đi → Đến điểm làm + nút bổ sung.
class TravelHoursReportScreen extends StatefulWidget {
  const TravelHoursReportScreen({super.key});

  @override
  State<TravelHoursReportScreen> createState() =>
      _TravelHoursReportScreenState();
}

class _TravelHoursReportScreenState extends State<TravelHoursReportScreen> {
  final ApiService _api = ApiService();
  final _branchFilter = ReportBranchFilter();
  final _timeFmt = DateFormat('HH:mm');
  final _dateFmt = DateFormat('dd/MM/yyyy');
  final _pngKey = GlobalKey();

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  String _statusFilter = 'all'; // all | complete | incomplete
  String _empSearch = '';
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  String? _selectedDepartmentId;
  int _viewTab = 0; // 0 chi tiết, 1 theo NV
  int _page = 1;
  static const _pageSize = 40;

  bool _loading = false;
  bool _showOverviewPanel = true;
  String? _loadError;
  List<_TravelTripRow> _trips = [];
  /// Mã thế hệ tải: đổi kỳ liên tiếp (mỗi lần tự tải) thì chỉ nhận kết quả của lần mới nhất.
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
    final from = _from;
    final to = _to;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _branchFilter.ensureEmployees(
        _api,
        branchId: _teamView ? _selectedBranchId : null,
      );

      final fromDay = DateTime(from.year, from.month, from.day);
      final toEnd = DateTime(to.year, to.month, to.day, 23, 59, 59);
      // Tải dư 1 ngày hai đầu để ghép đúng cặp vắt qua nửa đêm (đi 23:40 ngày cuối kỳ → đến 00:20 hôm sau);
      // trước đây lượt «Đến» nằm ngoài kỳ nên chuyến bị tính «Thiếu chấm». Chuyến tính theo giờ bắt đầu.
      final res = await _api.getMobileAttendanceHistory(
        fromDate: fromDay.subtract(const Duration(days: 1)),
        toDate: toEnd.add(const Duration(days: 1)),
        punchTypes: '2,3',
        pageSize: 5000,
      );
      if (!mounted || gen != _loadGen) return;
      if (res['isSuccess'] != true) {
        throw Exception(res['message']?.toString() ?? 'Không tải được dữ liệu');
      }
      final raw = res['data'];
      final dynamic list =
          raw is List ? raw : (raw is Map ? (raw['items'] ?? raw['records']) : null);
      final records = (list is List)
          ? list
              .whereType<Map>()
              .map((e) =>
                  MobileAttendanceRecord.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : <MobileAttendanceRecord>[];

      final codeById = <String, String>{};
      for (final emp in _branchFilter.employees) {
        final id = emp['id']?.toString() ?? '';
        final code = emp['employeeCode']?.toString() ?? '';
        final userId = emp['applicationUserId']?.toString() ?? '';
        if (id.isNotEmpty && code.isNotEmpty) codeById[id] = code;
        if (userId.isNotEmpty && code.isNotEmpty) codeById[userId] = code;
        if (code.isNotEmpty) codeById[code] = code;
      }

      final trips = _buildTrips(records, codeById)
          .where((t) => !t.start.isBefore(fromDay) && !t.start.isAfter(toEnd))
          .toList();
      setState(() {
        _trips = trips;
        _loading = false;
        _page = 1;
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _loadError = 'Không tải được báo cáo giờ công tác. ${AppErrorUtils.userMessage(e)}';
        _trips = [];
      });
    }
  }

  List<_TravelTripRow> _buildTrips(
    List<MobileAttendanceRecord> records,
    Map<String, String> codeById,
  ) {
    final byEmp = <String, List<MobileAttendanceRecord>>{};
    for (final r in records) {
      if (!isTravelPunchType(r.punchType)) continue;
      final key = r.odooEmployeeId.trim();
      if (key.isEmpty) continue;
      byEmp.putIfAbsent(key, () => []).add(r);
    }

    final out = <_TravelTripRow>[];
    for (final entry in byEmp.entries) {
      final list = entry.value
        ..sort((a, b) => a.punchTime.compareTo(b.punchTime));
      MobileAttendanceRecord? pendingStart;
      for (final r in list) {
        if (r.punchType == mobilePunchTravelStart) {
          if (pendingStart != null) {
            out.add(_TravelTripRow(
              employeeId: entry.key,
              employeeName: pendingStart.employeeName,
              employeeCode: codeById[entry.key] ?? '',
              start: pendingStart.punchTime,
              startRecord: pendingStart,
            ));
          }
          pendingStart = r;
        } else if (r.punchType == mobilePunchTravelArrive) {
          if (pendingStart != null) {
            out.add(_TravelTripRow(
              employeeId: entry.key,
              employeeName: pendingStart.employeeName.isNotEmpty
                  ? pendingStart.employeeName
                  : r.employeeName,
              employeeCode: codeById[entry.key] ?? '',
              start: pendingStart.punchTime,
              arrive: r.punchTime,
              startRecord: pendingStart,
              arriveRecord: r,
            ));
            pendingStart = null;
          } else {
            out.add(_TravelTripRow(
              employeeId: entry.key,
              employeeName: r.employeeName,
              employeeCode: codeById[entry.key] ?? '',
              start: r.punchTime,
              arriveRecord: r,
            ));
          }
        }
      }
      if (pendingStart != null) {
        out.add(_TravelTripRow(
          employeeId: entry.key,
          employeeName: pendingStart.employeeName,
          employeeCode: codeById[entry.key] ?? '',
          start: pendingStart.punchTime,
          startRecord: pendingStart,
        ));
      }
    }

    out.sort((a, b) => b.start.compareTo(a.start));
    return out;
  }

  List<_TravelTripRow> get _filtered {
    var result = _trips;
    if (_teamView) {
      result = result.where((t) {
        return _branchFilter.mapRowInScope(
          {
            'employeeId': t.employeeId,
            'employeeCode': t.employeeCode,
          },
          branchId: _selectedBranchId,
          departmentId: _selectedDepartmentId,
        );
      }).toList();
    }
    if (_empSearch.trim().isNotEmpty) {
      final q = _empSearch.trim().toLowerCase();
      result = result
          .where((t) =>
              t.employeeName.toLowerCase().contains(q) ||
              t.employeeCode.toLowerCase().contains(q))
          .toList();
    }
    switch (_statusFilter) {
      case 'complete':
        result = result.where((t) => t.isComplete && t.hours > 0).toList();
        break;
      case 'incomplete':
        result = result.where((t) => !t.isComplete).toList();
        break;
    }
    if (!_teamView) {
      final user = context.read<AuthProvider>().user;
      final myIds = <String>{
        if (user != null) user.id,
        if (user?.employeeId != null && user!.employeeId!.isNotEmpty)
          user.employeeId!,
      };
      if (myIds.isNotEmpty) {
        result = result
            .where((t) =>
                myIds.contains(t.employeeId) ||
                myIds.contains(t.employeeCode))
            .toList();
      }
    }
    return result;
  }

  List<_EmpTravelAgg> get _byEmployee {
    final map = <String, _EmpTravelAgg>{};
    for (final t in _filtered) {
      final agg = map.putIfAbsent(
        t.employeeId,
        () => _EmpTravelAgg(
          employeeId: t.employeeId,
          employeeName: t.employeeName,
          employeeCode: t.employeeCode,
        ),
      );
      if (t.isComplete && t.hours > 0) {
        agg.hours += t.hours;
        agg.completeTrips++;
      } else if (!t.isComplete) {
        agg.incompleteTrips++;
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => b.hours.compareTo(a.hours));
    return list;
  }

  String _fmtHours(double h) {
    if (h <= 0) return '—';
    final hh = h.floor();
    final mm = ((h - hh) * 60).round();
    return trDuration(mm <= 0 ? '${hh}h' : '${hh}h${mm}p');
  }

  /// Biểu đồ dashboard: giờ di chuyển theo ngày, đủ cặp / thiếu chấm, thời lượng chuyến, người đi nhiều nhất.
  List<Widget> _buildCharts(List<_TravelTripRow> filtered) {
    if (filtered.isEmpty) return const [];
    final complete = filtered.where((t) => t.isComplete && t.hours > 0).toList();
    final incomplete = filtered.where((t) => !t.isComplete).length;
    final byDay = <DateTime, double>{};
    final byEmp = <String, double>{};
    final trips = <String, int>{};
    // Thời lượng mỗi chuyến: <30p, 30–60p, 1–2h, >2h.
    const durLabels = ['Dưới 30 phút', '30–60 phút', '1–2 giờ', 'Trên 2 giờ'];
    final dur = List<double>.filled(4, 0);
    int durBucket(double h) => h < 0.5 ? 0 : (h < 1 ? 1 : (h < 2 ? 2 : 3));
    for (final t in complete) {
      final l = t.start.isUtc ? t.start.toLocal() : t.start;
      final d = DateTime(l.year, l.month, l.day);
      byDay[d] = (byDay[d] ?? 0) + t.hours;
      byEmp[t.employeeName] = (byEmp[t.employeeName] ?? 0) + t.hours;
      trips[t.employeeName] = (trips[t.employeeName] ?? 0) + 1;
      dur[durBucket(t.hours)]++;
    }
    final days = byDay.keys.toList()..sort();
    String h(num? v) => '${SboxFmt.decimal(v)} giờ';
    return [
      if (days.isNotEmpty)
        SboxChartCard(
          title: 'Giờ di chuyển theo ngày',
          child: SboxBarChart(
            valueFormat: h,
            axisFormat: (v) => SboxFmt.decimal(v),
            onTapIndex: (i) {
              if (i < 0 || i >= days.length) return;
              final d = days[i];
              _showTripsBreakdown(
                title: 'Ngày ${_dateFmt.format(d)}',
                subtitle: 'Giờ di chuyển trong ngày',
                trips: complete.where((t) {
                  final l = t.start.isUtc ? t.start.toLocal() : t.start;
                  return l.year == d.year && l.month == d.month && l.day == d.day;
                }),
                valueOf: (t) => t.hours,
                captionOf: (n, _) => '$n chuyến',
                valueFormat: (v) => _fmtHours(v.toDouble()),
              );
            },
            labels: [for (final d in days) sboxDayLabel(d)],
            series: [SboxSeries(name: 'Giờ di chuyển', values: [for (final d in days) byDay[d]!])],
          ),
        ),
      SboxChartCard(
        title: 'Tình trạng chấm đi đường',
        subtitle: 'Số lượt',
        child: SboxDonutChart(
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          centerValue: '${filtered.length}',
          centerLabel: 'lượt',
          slices: [
            SboxSlice('Đủ cặp đi – đến', complete.length.toDouble(), color: SboxColors.success),
            if (incomplete > 0) SboxSlice('Thiếu chấm', incomplete.toDouble(), color: SboxColors.warning),
            if (filtered.length - complete.length - incomplete > 0)
              SboxSlice('Không tính giờ', (filtered.length - complete.length - incomplete).toDouble(),
                  color: SboxColors.slate300),
          ],
        ),
      ),
      if (complete.isNotEmpty)
        SboxChartCard(
          title: 'Thời lượng mỗi chuyến',
          child: SboxRankList(
            color: SboxColors.brand500,
            valueFormat: (v) => '${SboxFmt.number(v)} chuyến',
            onTap: (s) {
              final b = durLabels.indexOf(s.label);
              if (b < 0) return;
              _showTripsBreakdown(
                title: 'Chuyến ${s.label.toLowerCase()}',
                trips: complete.where((t) => durBucket(t.hours) == b),
                valueOf: (_) => 1,
                captionOf: _hoursCaption,
                valueFormat: (v) => '${SboxFmt.number(v)} chuyến',
              );
            },
            items: [for (var i = 0; i < 4; i++) SboxSlice(durLabels[i], dur[i])],
          ),
        ),
      if (_teamView && byEmp.isNotEmpty)
        SboxChartCard(
          title: 'Di chuyển nhiều nhất',
          child: SboxRankList(
            valueFormat: h,
            onTap: (s) => _showEmployeeTrips(s.label, complete.where((t) => t.employeeName == s.label)),
            items:[for (final e in byEmp.entries) SboxSlice(e.key, e.value, caption: '${trips[e.key]} chuyến')],
          ),
        ),
    ];
  }

  static bool _isCompleteTrip(_TravelTripRow t) => t.isComplete && t.hours > 0;

  /// Bấm một NV trong «Di chuyển nhiều nhất» → từng chuyến của NV đó.
  void _showEmployeeTrips(String name, Iterable<_TravelTripRow> trips) {
    final list = trips.toList()..sort((a, b) => a.start.compareTo(b.start));
    showReportBreakdownSheet(
      context,
      title: name,
      subtitle: 'Các chuyến đủ cặp đi – đến trong kỳ',
      rows: [
        for (final t in list)
          ReportBreakdownRow(
            label: _dateFmt.format(t.start),
            value: t.hours,
            valueText: _fmtHours(t.hours),
            caption: [
              '${_timeFmt.format(t.start)} → ${t.arrive != null ? _timeFmt.format(t.arrive!) : '—'}',
              t.statusLabel,
            ].join(' · '),
          ),
      ],
      actionLabel: _teamView ? 'Xem danh sách của nhân viên này' : null,
      onAction: _teamView
          ? () => setState(() {
                _viewTab = 0;
                _empSearch = name;
                _page = 1;
              })
          : null,
    );
  }

  /// Nhãn NV cho bảng chi tiết — thêm mã khi 2 người trùng tên.
  String Function(_TravelTripRow) _empLabeler(Iterable<_TravelTripRow> rows) {
    final idsByName = <String, Set<String>>{};
    for (final t in rows) {
      idsByName.putIfAbsent(t.employeeName, () => {}).add(t.employeeId);
    }
    return (t) {
      final n = t.employeeName.trim().isEmpty ? t.employeeCode : t.employeeName;
      return (idsByName[t.employeeName]?.length ?? 0) > 1 && t.employeeCode.isNotEmpty
          ? '$n · ${t.employeeCode}'
          : n;
    };
  }

  /// Gom chuyến theo NV và mở bảng chi tiết; bấm một NV → lọc danh sách theo NV đó.
  void _showTripsBreakdown({
    required String title,
    required Iterable<_TravelTripRow> trips,
    required num Function(_TravelTripRow t) valueOf,
    required String Function(int count, List<_TravelTripRow> g) captionOf,
    required String Function(num v) valueFormat,
    String? subtitle,
    String emptyText = 'Không có chuyến trong kỳ',
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final list = trips.toList();
    final labelOf = _empLabeler(list);
    final nameByLabel = {for (final t in list) labelOf(t): t.employeeName};
    final rows = reportGroupBreakdown(list, keyOf: labelOf, valueOf: valueOf, captionOf: captionOf);
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle ?? reportPeriodSubtitle(_from, _to, team: _teamView),
      rows: !_teamView
          ? rows
          : [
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
                      _empSearch = nameByLabel[r.label] ?? r.label;
                      _page = 1;
                    });
                  },
                ),
            ],
      valueFormat: valueFormat,
      emptyText: emptyText,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  void _applyStatusFilter(String status) => setState(() {
        _statusFilter = status;
        _viewTab = 0;
        _page = 1;
      });

  String _hoursCaption(int n, List<_TravelTripRow> g) {
    final h = g.where(_isCompleteTrip).fold<double>(0, (s, t) => s + t.hours);
    return h > 0 ? '$n chuyến · ${_fmtHours(h)}' : '$n chuyến';
  }

  /// Chi tiết thẻ KPI — cùng tập chuyến và công thức với số trên thẻ.
  void _showKpiBreakdown(String kpi, List<_TravelTripRow> filtered) {
    final complete = filtered.where(_isCompleteTrip);
    switch (kpi) {
      case 'Chuyến đủ cặp':
        _showTripsBreakdown(
          title: kpi,
          trips: complete,
          valueOf: (_) => 1,
          captionOf: _hoursCaption,
          valueFormat: (v) => '${SboxFmt.number(v)} chuyến',
          emptyText: 'Chưa có chuyến đủ cặp đi – đến trong kỳ',
          actionLabel: _statusFilter == 'complete' ? null : 'Lọc danh sách theo mục này',
          onAction: _statusFilter == 'complete' ? null : () => _applyStatusFilter('complete'),
        );
        break;
      case 'Tổng giờ':
        _showTripsBreakdown(
          title: kpi,
          trips: complete,
          valueOf: (t) => t.hours,
          captionOf: (n, g) {
            final total = g.fold<double>(0, (s, t) => s + t.hours);
            final pay = g.where((t) => t.isPayrollApproved).fold<double>(0, (s, t) => s + t.hours);
            return (total - pay).abs() >= 1 / 60
                ? '$n chuyến · tính lương ${pay > 0 ? _fmtHours(pay) : '0h'}'
                : '$n chuyến';
          },
          valueFormat: (v) => _fmtHours(v.toDouble()),
          emptyText: 'Chưa có giờ di chuyển trong kỳ',
        );
        break;
      case 'Thiếu chấm':
        _showTripsBreakdown(
          title: kpi,
          trips: filtered.where((t) => !t.isComplete),
          valueOf: (_) => 1,
          captionOf: (_, g) {
            final byStatus = <String, int>{};
            for (final t in g) {
              byStatus[t.statusLabel] = (byStatus[t.statusLabel] ?? 0) + 1;
            }
            return byStatus.entries.map((e) => '${e.key} ${e.value}').join(' · ');
          },
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          emptyText: 'Không có lượt thiếu chấm',
          actionLabel: _statusFilter == 'incomplete' ? null : 'Lọc danh sách theo mục này',
          onAction: _statusFilter == 'incomplete' ? null : () => _applyStatusFilter('incomplete'),
        );
        break;
      case 'Nhân viên':
        _showTripsBreakdown(
          title: kpi,
          trips: filtered,
          valueOf: (_) => 1,
          captionOf: (_, g) {
            final c = g.where(_isCompleteTrip).length;
            final i = g.where((t) => !t.isComplete).length;
            final h = g.where(_isCompleteTrip).fold<double>(0, (s, t) => s + t.hours);
            return [
              '$c chuyến đủ cặp',
              if (i > 0) '$i thiếu chấm',
              if (h > 0) _fmtHours(h),
            ].join(' · ');
          },
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          actionLabel: _teamView ? 'Xem bảng theo nhân viên' : null,
          onAction: _teamView
              ? () => setState(() {
                    _viewTab = 1;
                    _page = 1;
                  })
              : null,
        );
        break;
      case 'Lượt':
        // Nhân viên tự xem: chia lượt theo trạng thái.
        final rows = reportGroupBreakdown(
          filtered,
          keyOf: (t) => t.statusLabel,
          captionOf: (_, g) {
            final h = g.where(_isCompleteTrip).fold<double>(0, (s, t) => s + t.hours);
            return h > 0 ? _fmtHours(h) : '';
          },
        );
        showReportBreakdownSheet(
          context,
          title: kpi,
          subtitle: reportPeriodSubtitle(_from, _to, team: _teamView),
          rows: rows,
          valueFormat: (v) => '${SboxFmt.number(v)} lượt',
          emptyText: 'Không có lượt chấm đi đường trong kỳ',
        );
        break;
    }
  }

  List<ReportKpiItem> _buildKpis(List<_TravelTripRow> filtered) {
    final complete = filtered.where((t) => t.isComplete && t.hours > 0).toList();
    final hours = complete.fold<double>(0, (s, t) => s + t.hours);
    final payHours = complete.where((t) => t.isPayrollApproved).fold<double>(0, (s, t) => s + t.hours);
    final incomplete = filtered.where((t) => !t.isComplete).length;
    final empCount = filtered.map((t) => t.employeeId).toSet().length;
    final completePct = filtered.isEmpty ? null : (complete.length / filtered.length * 100).round();
    return [
      ReportKpiItem(
        label: 'Chuyến đủ cặp',
        onTap: () => _showKpiBreakdown('Chuyến đủ cặp', filtered),
        value: '${complete.length}',
        note: completePct == null ? null : '$completePct% tổng lượt',
        icon: Icons.directions_car_outlined,
        color: SboxColors.success,
      ),
      ReportKpiItem(
        label: 'Tổng giờ',
        onTap: () => _showKpiBreakdown('Tổng giờ', filtered),
        value: _fmtHours(hours),
        note: complete.isEmpty
            ? null
            : ((hours - payHours).abs() >= 1 / 60
                ? 'Tính lương ${_fmtHours(payHours)} (đã duyệt)'
                : 'TB ${_fmtHours(hours / complete.length)}/chuyến'),
        icon: Icons.schedule,
        color: _theme,
      ),
      ReportKpiItem(
        label: 'Thiếu chấm',
        onTap: () => _showKpiBreakdown('Thiếu chấm', filtered),
        value: '$incomplete',
        note: incomplete > 0 ? 'Cần bổ sung giờ đến' : 'Đầy đủ',
        icon: Icons.warning_amber_outlined,
        color: SboxColors.warning,
        tone: incomplete > 0 ? SboxTone.warning : SboxTone.success,
      ),
      ReportKpiItem(
        label: _teamView ? 'Nhân viên' : 'Lượt',
        onTap: () => _showKpiBreakdown(_teamView ? 'Nhân viên' : 'Lượt', filtered),
        value: _teamView ? '$empCount' : '${filtered.length}',
        note: _teamView && empCount > 0 ? 'TB ${_fmtHours(hours / empCount)}/người' : null,
        icon: Icons.people_outline,
        color: _theme,
      ),
    ];
  }

  /// Giờ đi đường dạng số (2 chữ số thập phân) cho file — chuỗi «1h30p» không cộng được trong Excel.
  static double _hoursNum(double h) => (h * 100).roundToDouble() / 100;

  String? _exportFilterLabel() {
    final parts = <String>[
      if (_teamView)
        if (_branchFilter.filterLabel(
                branchId: _selectedBranchId, departmentId: _selectedDepartmentId)
            case final org?)
          org,
      if (_statusSummary() case final s?) '${tr('Trạng thái')}: ${tr(s)}',
      if (_empSearch.trim().isNotEmpty) '${tr('Nhân viên')}: ${_empSearch.trim()}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _exportExcel({bool png = false}) async {
    final detail = _viewTab == 0 || !_teamView;
    final List<List<dynamic>> rows;
    if (detail) {
      // Toàn bộ chuyến đã lọc (mọi trang), cột giống bảng: lượt thiếu «Bắt đầu đi» để trống ô giờ đi.
      final list = _filtered;
      rows = [
        for (var i = 0; i < list.length; i++)
          <dynamic>[
            i + 1,
            _dateFmt.format(list[i].start),
            if (_teamView) list[i].employeeName,
            if (_teamView) list[i].employeeCode,
            list[i].startRecord != null ? _timeFmt.format(list[i].start) : '',
            list[i].arrive != null
                ? _timeFmt.format(list[i].arrive!)
                : (list[i].arriveRecord != null ? _timeFmt.format(list[i].arriveRecord!.punchTime) : ''),
            _isCompleteTrip(list[i]) ? _hoursNum(list[i].hours) : null,
            list[i].statusLabel,
          ],
      ];
      final total = list.where(_isCompleteTrip).fold<double>(0, (s, t) => s + t.hours);
      if (rows.isNotEmpty) {
        rows.add([
          null,
          tr('Tổng'),
          if (_teamView) null,
          if (_teamView) null,
          null,
          null,
          _hoursNum(total),
          null,
        ]);
      }
    } else {
      final list = _byEmployee;
      rows = [
        for (var i = 0; i < list.length; i++)
          <dynamic>[
            i + 1,
            list[i].employeeName,
            list[i].employeeCode,
            list[i].completeTrips,
            _hoursNum(list[i].hours),
            list[i].incompleteTrips,
          ],
      ];
      if (rows.isNotEmpty) {
        rows.add([
          null,
          tr('Tổng'),
          null,
          list.fold<int>(0, (s, r) => s + r.completeTrips),
          _hoursNum(list.fold<double>(0, (s, r) => s + r.hours)),
          list.fold<int>(0, (s, r) => s + r.incompleteTrips),
        ]);
      }
    }

    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Báo cáo đi đường',
        filePrefix: 'DiDuong',
        headers: detail
            ? [
                'STT',
                'Ngày',
                if (_teamView) 'Nhân viên',
                if (_teamView) 'Mã NV',
                'Bắt đầu đi',
                'Đến điểm làm',
                'Giờ đi đường (giờ)',
                'Trạng thái',
              ]
            : [
                'STT',
                'Nhân viên',
                'Mã NV',
                'Số chuyến',
                'Tổng giờ (giờ)',
                'Thiếu chấm',
              ],
        rows: rows,
        periodLabel: reportPeriodSubtitle(_from, _to, team: _teamView),
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Báo cáo đi đường',
      sheetName: detail ? 'Chi tiet' : 'Theo NV',
      filePrefix: 'DiDuong',
      headers: detail
          ? [
              'STT',
              'Ngày',
              if (_teamView) 'Nhân viên',
              if (_teamView) 'Mã NV',
              'Bắt đầu đi',
              'Đến điểm làm',
              'Giờ đi đường (giờ)',
              'Trạng thái',
            ]
          : [
              'STT',
              'Nhân viên',
              'Mã NV',
              'Số chuyến',
              'Tổng giờ (giờ)',
              'Thiếu chấm',
            ],
      rows: rows,
      periodLabel: reportPeriodSubtitle(_from, _to, team: _teamView),
      filterLabel: _exportFilterLabel(),
    );
  }

  Future<void> _exportPng() => _exportExcel(png: true);

  Future<void> _showSupplementDialog({
    String? employeeId,
    DateTime? day,
    TimeOfDay? start,
    TimeOfDay? arrive,
    String? existingStartRecordId,
    String? existingArriveRecordId,
  }) async {
    await _branchFilter.ensureEmployees(_api, branchId: _selectedBranchId);
    if (!mounted) return;
    final isSupplement = (existingStartRecordId != null &&
            existingStartRecordId.isNotEmpty) ||
        (existingArriveRecordId != null && existingArriveRecordId.isNotEmpty);
    final ok = await showManualTravelDialog(
      context,
      api: _api,
      employees: _branchFilter.employees,
      initialEmployeeId: employeeId,
      initialDay: day ?? DateTime(_to.year, _to.month, _to.day),
      initialStart: start,
      initialArrive: arrive,
      title: isSupplement ? 'Bổ sung cặp đi đường' : 'Thêm đi đường',
      existingStartRecordId: existingStartRecordId,
      existingArriveRecordId: existingArriveRecordId,
    );
    if (ok && mounted) _load();
  }

  Future<void> _editRecordTime(MobileAttendanceRecord record) async {
    final initial = record.punchTime.toLocal();
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (t == null || !mounted) return;
    final newTime = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    final res = await _api.updateMobileAttendanceRecord(
      recordId: record.id,
      punchTime: newTime,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Đã sửa giờ chấm đi đường'))),
      );
      _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr(
              res['message']?.toString() ?? 'Không sửa được giờ')),
        ),
      );
    }
  }

  Future<void> _deleteTrip(_TravelTripRow r) async {
    final ids = <String>[
      if (r.startRecord != null) r.startRecord!.id,
      if (r.arriveRecord != null) r.arriveRecord!.id,
    ];
    if (ids.isEmpty) return;

    final timeLabel = r.arrive != null
        ? '${_timeFmt.format(r.start)} → ${_timeFmt.format(r.arrive!)}'
        : _timeFmt.format(r.start);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa cặp đi đường?')),
        content: Text(tr(
            'Xóa cả Bắt đầu đi và Đến điểm làm của ${r.employeeName} '
            '(${_dateFmt.format(r.start)} · $timeLabel).')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa cả cặp')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    var failed = 0;
    String? lastError;
    for (final id in ids) {
      final res = await _api.deleteMobileAttendanceRecord(id);
      if (res['isSuccess'] != true) {
        failed++;
        lastError = res['message']?.toString();
      }
    }
    if (!mounted) return;
    if (failed == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Đã xóa cặp đi đường'))),
      );
      _load();
    } else if (failed < ids.length) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(tr(
                'Đã xóa một phần; còn lỗi: ${lastError ?? 'không rõ'}'))),
      );
      _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                tr(lastError ?? 'Không xóa được cặp đi đường'))),
      );
    }
  }

  Future<void> _showTripActions(_TravelTripRow r, {required bool canEdit}) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(trName(r.employeeName),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(tr(
                  '${_dateFmt.format(r.start)} · ${_timeFmt.format(r.start)}${r.arrive != null ? ' → ${_timeFmt.format(r.arrive!)}' : ''} · ${r.statusLabel}')),
            ),
            if (canEdit && r.startRecord != null)
              ListTile(
                leading: const Icon(Icons.edit_calendar_outlined),
                title: Text(tr('Sửa giờ bắt đầu đi')),
                onTap: () {
                  Navigator.pop(ctx);
                  _editRecordTime(r.startRecord!);
                },
              ),
            if (canEdit && r.arriveRecord != null)
              ListTile(
                leading: const Icon(Icons.edit_calendar_outlined),
                title: Text(tr('Sửa giờ đến điểm làm')),
                onTap: () {
                  Navigator.pop(ctx);
                  _editRecordTime(r.arriveRecord!);
                },
              ),
            if (canEdit && !r.isComplete)
              ListTile(
                leading: const Icon(Icons.add_road),
                title: Text(tr('Bổ sung cặp đi đường')),
                onTap: () {
                  Navigator.pop(ctx);
                  final hasStart = r.startRecord != null;
                  final hasArrive = r.arriveRecord != null;
                  final base = hasStart
                      ? r.start
                      : (r.arrive ?? r.start);
                  _showSupplementDialog(
                    employeeId: r.employeeId,
                    day: DateTime(base.year, base.month, base.day),
                    start: TimeOfDay.fromDateTime(
                        hasStart ? r.start : base.subtract(const Duration(hours: 1))),
                    arrive: TimeOfDay.fromDateTime(hasArrive
                        ? r.arrive!
                        : DateTime(base.year, base.month, base.day,
                            (base.hour + 1).clamp(0, 23), base.minute)),
                    existingStartRecordId: r.startRecord?.id,
                    existingArriveRecordId: r.arriveRecord?.id,
                  );
                },
              ),
            if (r.startRecord != null)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(tr('Chi tiết bắt đầu đi')),
                onTap: () {
                  Navigator.pop(ctx);
                  showMobileAttendanceRecordDetailSheet(
                    context,
                    record: r.startRecord!,
                    apiService: _api,
                    canManageRecord: canEdit,
                    canEditRecord: canEdit,
                    canDeleteRecord: canEdit,
                    onRecordChanged: _load,
                  );
                },
              ),
            if (r.arriveRecord != null)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(tr('Chi tiết đến điểm làm')),
                onTap: () {
                  Navigator.pop(ctx);
                  showMobileAttendanceRecordDetailSheet(
                    context,
                    record: r.arriveRecord!,
                    apiService: _api,
                    canManageRecord: canEdit,
                    canEditRecord: canEdit,
                    canDeleteRecord: canEdit,
                    onRecordChanged: _load,
                  );
                },
              ),
            if (canEdit &&
                (r.startRecord != null || r.arriveRecord != null))
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: Text(
                  tr(r.isComplete
                      ? 'Xóa cả cặp đi đường'
                      : 'Xóa phiếu đi đường'),
                  style: const TextStyle(color: Colors.red),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteTrip(r);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final canExport = perm.canExport('TravelHoursReport') ||
        perm.canExport('AttendanceByShift') ||
        perm.canExport('MobileAttendance');
    // Nút thêm: quản lý xem báo cáo được phép bổ sung (không chỉ Edit Mobile).
    final canSupplement = _teamView &&
        (canEditMobileAttendanceRecord(perm) ||
            perm.canEdit('AttendanceByShift') ||
            perm.canEdit('TravelHoursReport') ||
            perm.canCreate('MobileAttendance') ||
            perm.canCreate('TravelHoursReport') ||
            perm.canApprove('MobileAttendanceApproval') ||
            perm.canApprove('AttendanceApproval') ||
            isManagerUserRole(auth.userRole));
    final filtered = _filtered;
    final isMobile = Responsive.isMobile(context);
    final useTable = Responsive.preferTableListLayout(context);

    return RegisterPageTopActions(
      actions: [
        if (canSupplement)
          HrmTopBarAction(
            icon: Icons.add_road,
            label: 'Thêm đi đường',
            onPressed: _showSupplementDialog,
            primary: true,
            iconOnly: false,
            showLabel: true,
          ),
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
                          statusFilter: _statusChips(),
                          statusSummary: _statusSummary(),
                          showTeamFilters: _teamView,
                          branchFilter: _teamView ? _branchFilter : null,
                          selectedBranchId: _selectedBranchId,
                          onBranchChanged: (v) async {
                            await _branchFilter.ensureEmployees(_api,
                                branchId: v);
                            if (mounted) {
                              setState(() {
                                _selectedBranchId = v;
                                _page = 1;
                              });
                            }
                          },
                          selectedDepartmentId: _selectedDepartmentId,
                          onDepartmentChanged: (v) {
                            if (mounted) {
                              setState(() {
                                _selectedDepartmentId = v;
                                _page = 1;
                              });
                            }
                          },
                          empSearch: _empSearch,
                          onEmpSearchChanged: (v) => setState(() {
                            _empSearch = v;
                            _page = 1;
                          }),
                          empSuggestions: _trips
                              .map((e) => e.employeeName)
                              .where((n) => n.isNotEmpty)
                              .toSet()
                              .toList()
                            ..sort(),
                          onApply: () {
                            setState(() => _page = 1);
                            _load();
                          },
                          onClearFilters: _teamView
                              ? () => setState(() {
                                    _empSearch = '';
                                    _selectedBranchId = BranchFilterHelper.viewBranchId;
                                    _selectedDepartmentId = null;
                                    _statusFilter = 'all';
                                    _page = 1;
                                  })
                              : null,
                        ),
                      ),
                      reportLoadErrorBanner(_loadError),
                      if (!_loading)
                        ReportDashboard(
                          storageKey: 'travel',
                          subtitle: reportPeriodSubtitle(_from, _to, team: _teamView),
                          kpis: _buildKpis(filtered),
                          charts: _buildCharts(filtered),
                        ),
                      if (_teamView)
                        ReportViewModeTabs(
                          index: _viewTab,
                          tabs: const [
                            (label: 'Chi tiết', icon: Icons.list_alt),
                            (
                              label: 'Theo nhân viên',
                              icon: Icons.people_outline
                            ),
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
                          canSupplement: canSupplement,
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

  String? _statusSummary() {
    switch (_statusFilter) {
      case 'complete':
        return 'Đủ cặp';
      case 'incomplete':
        return 'Thiếu chấm';
      default:
        return null;
    }
  }

  Widget _statusChips() {
    Widget chip(String value, String label) {
      final selected = _statusFilter == value;
      return FilterChip(
        selected: selected,
        label: Text(tr(label), style: const TextStyle(fontSize: 12)),
        onSelected: (_) => setState(() {
          _statusFilter = value;
          _page = 1;
        }),
        selectedColor: _theme.withValues(alpha: 0.15),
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
        chip('all', 'Tất cả'),
        chip('complete', 'Đủ cặp'),
        chip('incomplete', 'Thiếu chấm'),
      ],
    );
  }

  Widget _buildDetailSection(List<_TravelTripRow> filtered,
      {required bool useTable, bool canSupplement = false}) {
    if (filtered.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(
          child: Text(tr('Không có dữ liệu đi đường trong kỳ'),
              style: TextStyle(color: SboxColors.slate600)),
        ),
      );
    }
    final start = (_page - 1) * _pageSize;
    final pageRows = filtered.skip(start).take(_pageSize).toList();

    if (!useTable) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        child: Column(
          children: [
            if (canSupplement)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  tr('Thiếu cặp? Bấm «Thêm đi đường» phía trên để bổ sung Bắt đầu đi + Đến điểm làm.'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
              ),
            ...pageRows.map((r) => _buildTripCard(r, canEdit: canSupplement)),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 40,
            dataRowMinHeight: 40,
            dataRowMaxHeight: 56,
            columns: [
              DataColumn(label: Text(tr('STT'))),
              DataColumn(label: Text(tr('Ngày'))),
              if (_teamView) DataColumn(label: Text(tr('Nhân viên'))),
              DataColumn(label: Text(tr('Bắt đầu'))),
              DataColumn(label: Text(tr('Đến điểm'))),
              DataColumn(label: Text(tr('Giờ'))),
              DataColumn(label: Text(trAs('TT', 'Trạng thái'))),
            ],
            rows: pageRows.asMap().entries.map((e) {
              final i = start + e.key + 1;
              final r = e.value;
              return DataRow(
                onSelectChanged: (_) =>
                    _showTripActions(r, canEdit: canSupplement),
                cells: [
                DataCell(Text('$i')),
                DataCell(Text(_dateFmt.format(r.start))),
                if (_teamView)
                  DataCell(SizedBox(
                    width: 150,
                    child: Text(
                      r.employeeCode.isEmpty || MediaQuery.sizeOf(context).width < 768
                          ? r.employeeName
                          : '${r.employeeName}\n${r.employeeCode}',
                      style: const TextStyle(fontSize: 12, height: 1.25),
                    ),
                  )),
                DataCell(Text(r.startRecord != null
                    ? _timeFmt.format(r.start)
                    : '—')),
                DataCell(Text(r.arrive != null
                    ? _timeFmt.format(r.arrive!)
                    : (r.arriveRecord != null
                        ? _timeFmt.format(r.arriveRecord!.punchTime)
                        : '—'))),
                DataCell(Text(_fmtHours(r.hours))),
                DataCell(Text(tr(r.statusLabel),
                    style: TextStyle(
                      fontSize: 12,
                      color: r.isComplete
                          ? SboxColors.payHover
                          : SboxColors.warning,
                    ))),
              ]);
            }).toList(),
          ),
        ),
      ),
    );
  }

  Widget _buildTripCard(_TravelTripRow r, {bool canEdit = false}) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _showTripActions(r, canEdit: canEdit),
        leading: CircleAvatar(
          backgroundColor: (r.isComplete ? _theme : SboxColors.warning)
              .withValues(alpha: 0.12),
          child: Icon(
            r.isComplete ? Icons.directions_car : Icons.warning_amber,
            color: r.isComplete ? _theme : SboxColors.warning,
            size: 20,
          ),
        ),
        title: Text(trName(_teamView ? r.employeeName : _dateFmt.format(r.start)),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: Text(
          tr([
            if (_teamView) _dateFmt.format(r.start),
            '${_timeFmt.format(r.start)}${r.arrive != null ? ' → ${_timeFmt.format(r.arrive!)}' : ''}',
            r.statusLabel,
            if (canEdit) 'Chạm để sửa / xóa',
          ].join(' · ')),
          style: TextStyle(fontSize: 12, color: SboxColors.slate700),
        ),
        trailing: Text(tr(_fmtHours(r.hours)),
            style: const TextStyle(
                fontWeight: FontWeight.w700, color: _theme, fontSize: 14)),
      ),
    );
  }

  Widget _buildEmployeeSection(bool asCards) {
    final list = _byEmployee;
    if (list.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(
          child: Text(tr('Không có dữ liệu'),
              style: TextStyle(color: SboxColors.slate600)),
        ),
      );
    }
    if (asCards) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        child: Column(
          children: list
              .map((r) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(trName(r.employeeName),
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(tr(
                          'Mã ${r.employeeCode.isEmpty ? '—' : r.employeeCode} · ${r.completeTrips} chuyến · thiếu ${r.incompleteTrips}')),
                      trailing: Text(tr(_fmtHours(r.hours)),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, color: _theme)),
                    ),
                  ))
              .toList(),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      child: Container(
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
              DataColumn(label: Text(tr('STT'))),
              DataColumn(label: Text(tr('Nhân viên'))),
              DataColumn(label: Text(tr('Mã'))),
              DataColumn(label: Text(tr('Chuyến'))),
              DataColumn(label: Text(tr('Giờ'))),
              DataColumn(label: Text(tr('Thiếu'))),
            ],
            rows: list.asMap().entries.map((e) {
              final r = e.value;
              return DataRow(cells: [
                DataCell(Text('${e.key + 1}')),
                DataCell(Text(r.employeeName)),
                DataCell(Text(r.employeeCode)),
                DataCell(Text('${r.completeTrips}')),
                DataCell(Text(_fmtHours(r.hours))),
                DataCell(Text('${r.incompleteTrips}')),
              ]);
            }).toList(),
          ),
        ),
      ),
    );
  }
}
