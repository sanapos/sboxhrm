import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../utils/app_error_utils.dart';
import '../utils/vietnamese_font.dart';
import '../utils/api_datetime.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/business_trip_status.dart';
import '../utils/report_access_utils.dart';
import '../utils/report_screen_helpers.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/reports/hrm_report_widgets.dart';
import '../widgets/reports/report_breakdown_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_report.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../utils/branch_filter_helper.dart';
const _theme = HrmPageChrome.primaryNavy;

class BusinessTripReportScreen extends StatefulWidget {
  const BusinessTripReportScreen({super.key});

  @override
  State<BusinessTripReportScreen> createState() =>
      _BusinessTripReportScreenState();
}

class _BusinessTripReportScreenState extends State<BusinessTripReportScreen> {
  final ApiService _api = ApiService();
  final _branchFilter = ReportBranchFilter();

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  int? _statusFilter;
  String _empSearch = '';
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  String? _selectedDepartmentId;
  String? _selectedCategoryKey; // categoryId or 'uncategorized'
  int _viewTab = 0;

  bool _loading = false;
  bool _showOverviewPanel = true;
  String? _loadError;
  List<Map<String, dynamic>> _cases = [];
  List<Map<String, dynamic>> _byEmployee = [];
  List<Map<String, dynamic>> _byCategory = [];
  int? _summaryTotalCases;
  double _summaryAdvance = 0;
  double _summarySettled = 0;
  double _summaryBalance = 0;
  double _summaryWithInvoice = 0;
  double _summaryWithoutInvoice = 0;
  int _expenseLineCount = 0;
  final _pngKey = GlobalKey();
  /// Mã thế hệ tải: đổi bộ lọc khi lần tải trước chưa xong thì bỏ kết quả cũ.
  int _loadGen = 0;
  /// Kỳ của dữ liệu đang hiện (đã Áp dụng) — nhãn kỳ trên màn và file xuất.
  DateTime _dataFrom = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _dataTo = DateTime.now();

  bool get _teamView {
    final role = Provider.of<AuthProvider>(context, listen: false).userRole;
    return isTeamReportView(role: role);
  }

  /// Hồ sơ không gắn nhân viên (chủ cửa hàng / tài khoản không có hồ sơ NV, mã NV «—») không khớp NV
  /// nào của chi nhánh → trước đây bị loại hết («Tổng hồ sơ 0» trong khi biểu đồ khoản mục vẫn có số).
  /// Tính về trụ sở như dữ liệu chưa gắn chi nhánh (BranchFilterHelper.branchMatches); lọc phòng ban thì loại.
  bool _isUnassignedHqRow(Map<String, dynamic> c) {
    if ((_selectedDepartmentId ?? '').isNotEmpty) return false;
    final branch = _selectedBranchId;
    if (branch == null || branch.isEmpty) return false;
    final empId = (c['employeeId'] ?? c['EmployeeId'])?.toString() ?? '';
    final code = (c['employeeCode'] ?? c['EmployeeCode'])?.toString().trim() ?? '';
    final hasEmployee = (empId.isNotEmpty && empId != 'null') || (code.isNotEmpty && code != '—');
    return !hasEmployee && BranchFilterHelper.branchMatches(null, {branch});
  }

  List<Map<String, dynamic>> get _filtered {
    var result = _cases;
    if (_teamView) {
      result = result
          .where((c) =>
              _branchFilter.mapRowInScope(
                c,
                branchId: _selectedBranchId,
                departmentId: _selectedDepartmentId,
              ) ||
              _isUnassignedHqRow(c))
          .toList();
    }
    if (_teamView && _empSearch.isNotEmpty) {
      final q = _empSearch.toLowerCase();
      result = result
          .where((c) =>
              (c['employeeName']?.toString().toLowerCase().contains(q) ??
                  false) ||
              (c['caseCode']?.toString().toLowerCase().contains(q) ?? false))
          .toList();
    }
    if (_statusFilter != null) {
      result = result
          .where((c) => parseTripStatus(c['status']) == _statusFilter)
          .toList();
    } else {
      result = result
          .where((c) => parseTripStatus(c['status']) != 9)
          .toList();
    }
    if (_selectedCategoryKey != null) {
      result = result.where((c) {
        if (_selectedCategoryKey == 'uncategorized') {
          return c['hasUncategorizedExpense'] == true ||
              c['HasUncategorizedExpense'] == true;
        }
        final ids = c['categoryIds'] ?? c['CategoryIds'];
        if (ids is! List) return false;
        return ids.map((e) => e.toString()).contains(_selectedCategoryKey);
      }).toList();
    }
    return result;
  }

  List<String> get _empSuggestions => _cases
      .map((c) => c['employeeName']?.toString() ?? '')
      .where((n) => n.isNotEmpty)
      .toSet()
      .toList()
    ..sort();

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_teamView) {
        _branchFilter.loadOrgFilters(_api).then((_) async {
          await _branchFilter.ensureEmployees(_api,
              branchId: _selectedBranchId);
          if (mounted) setState(() {});
        });
      }
    });
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    final from = _from;
    final to = _to;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final res = await _api.getBusinessTripReport(
        from: from,
        to: to,
        status: _statusFilter,
      );
      if (!mounted || gen != _loadGen) return;
      _dataFrom = from;
      _dataTo = to;
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = Map<String, dynamic>.from(res['data'] as Map);
        final rawItems = data['items'] ?? data['Items'];
        final rawByEmp = data['byEmployee'] ?? data['ByEmployee'];
        final rawByCat = data['byCategory'] ?? data['ByCategory'];
        final total = data['totalCases'] ?? data['TotalCases'];
        setState(() {
          _summaryTotalCases = total is int ? total : int.tryParse('$total');
          _summaryAdvance = reportSafeDouble(
              data['totalAdvanceAmount'] ?? data['TotalAdvanceAmount']);
          _summarySettled = reportSafeDouble(
              data['totalSettledAmount'] ?? data['TotalSettledAmount']);
          _summaryBalance = reportSafeDouble(
              data['totalBalanceAmount'] ?? data['TotalBalanceAmount']);
          _summaryWithInvoice = reportSafeDouble(
              data['totalWithInvoice'] ?? data['TotalWithInvoice']);
          _summaryWithoutInvoice = reportSafeDouble(
              data['totalWithoutInvoice'] ?? data['TotalWithoutInvoice']);
          final lines = data['expenseLineCount'] ?? data['ExpenseLineCount'];
          _expenseLineCount =
              lines is int ? lines : int.tryParse('$lines') ?? 0;
          _cases = rawItems is List
              ? rawItems
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : [];
          _byEmployee = rawByEmp is List
              ? rawByEmp
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : [];
          _byCategory = rawByCat is List
              ? rawByCat
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : [];
        });
      } else {
        setState(() {
          _loadError = res['message']?.toString() ?? 'Không tải được báo cáo';
          _cases = [];
          _byEmployee = [];
          _byCategory = [];
        });
      }
    } catch (e) {
      if (mounted && gen == _loadGen) {
        setState(() => _loadError = 'Không tải được báo cáo công tác phí. ${AppErrorUtils.userMessage(e)}');
      }
    } finally {
      if (mounted && gen == _loadGen) setState(() => _loading = false);
    }
  }

  /// Ngày tạo hồ sơ: API trả UTC (không «Z») → đổi sang giờ máy; DateTime.parse cũ coi là giờ VN
  /// nên hồ sơ tạo 0h–7h sáng hiện lùi một ngày, chuỗi lạ thì văng lỗi khi xuất Excel.
  static DateTime? _createdOf(Map<String, dynamic> c) =>
      parseApiUtcDateTime(c['createdAt'] ?? c['CreatedAt']);

  String? _exportFilterLabel() {
    final parts = <String>[
      if (_teamView)
        if (_branchFilter.filterLabel(
                branchId: _selectedBranchId, departmentId: _selectedDepartmentId)
            case final org?)
          org,
      if (_statusFilter != null) '${tr('Trạng thái')}: ${tr(tripStatusLabel(_statusFilter))}',
      if (_selectedCategoryKey != null) '${tr('Loại CP')}: ${tr(_categoryLabel(_selectedCategoryKey!))}',
      if (_teamView && _empSearch.isNotEmpty) '${tr('Nhân viên')}: $_empSearch',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// Có lọc phía máy (trạng thái / chi nhánh / NV / loại CP) → tổng số phải tính lại từ danh sách,
  /// tổng của máy chủ là cả kỳ chưa lọc.
  bool get _useClientTotals =>
      _statusFilter != null ||
      _selectedBranchId != null ||
      _selectedDepartmentId != null ||
      _empSearch.isNotEmpty ||
      _selectedCategoryKey != null;

  static String _money(num v) => '${reportMoneyFmt.format(v)} đ';

  static String _signedMoney(num v) =>
      v > 0 ? '+${_money(v)}' : (v < 0 ? '−${_money(v.abs())}' : _money(0));

  static double _sumOf(Iterable<Map<String, dynamic>> rows, String key) =>
      rows.fold(0.0, (s, c) => s + reportSafeDouble(c[key]));

  static String _empOf(Map<String, dynamic> c) => c['employeeName']?.toString() ?? '—';

  /// Từng hồ sơ: «Mã HS · Tiêu đề», dòng phụ trạng thái · điểm đến.
  List<ReportBreakdownRow> _caseRows(
    List<Map<String, dynamic>> rows, {
    required double Function(Map<String, dynamic> c) amountOf,
    bool signed = false,
  }) {
    return [
      for (final c in rows)
        ReportBreakdownRow(
          label: [
            c['caseCode']?.toString() ?? '',
            c['title']?.toString() ?? '',
          ].where((s) => s.isNotEmpty).join(' · '),
          value: signed ? amountOf(c).abs() : amountOf(c),
          valueText: signed ? _signedMoney(amountOf(c)) : null,
          caption: [
            c['statusLabel']?.toString() ?? tripStatusLabel(parseTripStatus(c['status'])),
            c['destination']?.toString() ?? '',
          ].where((s) => s.isNotEmpty).join(' · '),
        ),
    ]..sort((a, b) => b.value.compareTo(a.value));
  }

  /// Bảng chi tiết của một thẻ số liệu: xem cả nhóm → gom theo nhân viên; xem của tôi → từng hồ sơ.
  /// [amountOf] null = đếm hồ sơ. [signed] = số có dấu (chênh lệch), thanh xếp theo trị tuyệt đối.
  void _showTripBreakdown(
    String title,
    List<Map<String, dynamic>> rows, {
    double Function(Map<String, dynamic> c)? amountOf,
    bool signed = false,
    String? Function(List<Map<String, dynamic>> group)? extraOf,
    String? subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    List<ReportBreakdownRow> items;
    if (_teamView) {
      items = reportGroupBreakdown<Map<String, dynamic>>(
        rows,
        keyOf: _empOf,
        valueOf: amountOf,
        valueTextOf: amountOf == null ? (v, n) => '$n hồ sơ' : (signed ? (v, n) => _signedMoney(v) : null),
        captionOf: (n, g) {
          final extra = extraOf?.call(g);
          final head = amountOf == null ? _money(_sumOf(g, 'settledAmount')) : '$n hồ sơ';
          return extra == null || extra.isEmpty ? head : '$head · $extra';
        },
      );
      if (signed) {
        items = [
          for (final r in items)
            ReportBreakdownRow(label: r.label, value: r.value.abs(), valueText: r.valueText, caption: r.caption),
        ]..sort((a, b) => b.value.compareTo(a.value));
      }
    } else {
      items = _caseRows(rows, amountOf: amountOf ?? (c) => reportSafeDouble(c['settledAmount']), signed: signed);
    }
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle ?? reportPeriodSubtitle(_dataFrom, _dataTo, team: _teamView),
      rows: items,
      valueFormat: _money,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  /// Biểu đồ dashboard: khoản mục chi phí, tạm ứng / quyết toán theo NV, hóa đơn, trạng thái hồ sơ.
  List<Widget> _buildCharts() {
    final f = _filtered.where((c) => parseTripStatus(c['status']) != 9).toList();
    if (f.isEmpty && _byCategory.isEmpty) return const [];
    final adv = <String, double>{};
    final set = <String, double>{};
    for (final c in f) {
      final n = c['employeeName']?.toString() ?? '—';
      adv[n] = (adv[n] ?? 0) + reportSafeDouble(c['advanceAmount']);
      set[n] = (set[n] ?? 0) + reportSafeDouble(c['settledAmount']);
    }
    final names = adv.keys.toList()..sort((a, b) => (set[b]! + adv[b]!).compareTo(set[a]! + adv[a]!));
    final top = names.take(10).toList();
    final byStatus = <String, double>{};
    final statusRows = <String, List<Map<String, dynamic>>>{};
    for (final c in _filtered) {
      final label = c['statusLabel']?.toString() ?? tripStatusLabel(parseTripStatus(c['status']));
      byStatus[label] = (byStatus[label] ?? 0) + 1;
      statusRows.putIfAbsent(label, () => []).add(c);
    }
    // Có lọc phía máy thì cộng lại từ hồ sơ đang hiện (như thẻ KPI), không lấy tổng cả kỳ của máy chủ.
    final withInv = _useClientTotals ? _sumOf(f, 'totalWithInvoice') : _summaryWithInvoice;
    final withoutInv = _useClientTotals ? _sumOf(f, 'totalWithoutInvoice') : _summaryWithoutInvoice;
    void showInvoice(String title, String key) => _showTripBreakdown(
          title,
          f.where((c) => reportSafeDouble(c[key]) != 0).toList(),
          amountOf: (c) => reportSafeDouble(c[key]),
        );
    return [
      if (_byCategory.isNotEmpty)
        SboxChartCard(
          title: 'Chi phí theo khoản mục',
          child: SboxDonutChart(
            valueFormat: (v) => SboxFmt.money(v),
            slices: [
              for (final e in _byCategory)
                SboxSlice('${e['categoryName'] ?? e['CategoryName'] ?? 'Khác'}', reportSafeDouble(e['totalAmount'])),
            ],
          ),
        ),
      if (withInv + withoutInv > 0)
        SboxChartCard(
          title: 'Chứng từ chi phí',
          subtitle: 'Có / không có hóa đơn',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SboxRatioBar(parts: [
              SboxSlice('Có hóa đơn', withInv, color: SboxColors.success),
              SboxSlice('Không hóa đơn', withoutInv, color: SboxColors.warning),
            ]),
            const SizedBox(height: 6),
            InkWell(
              onTap: () => showInvoice('Có hóa đơn', 'totalWithInvoice'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text('${tr('Có hóa đơn')}: ${reportMoneyFmt.format(withInv)} đ',
                    style: const TextStyle(fontSize: 12.5, color: SboxColors.successText)),
              ),
            ),
            InkWell(
              onTap: () => showInvoice('Không hóa đơn', 'totalWithoutInvoice'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text('${tr('Không hóa đơn')}: ${reportMoneyFmt.format(withoutInv)} đ',
                    style: const TextStyle(fontSize: 12.5, color: SboxColors.warningText)),
              ),
            ),
          ]),
        ),
      if (top.isNotEmpty)
        SboxChartCard(
          title: _teamView ? 'Tạm ứng và quyết toán theo nhân viên' : 'Tạm ứng và quyết toán',
          wide: true,
          child: SboxBarChart(
            onTapIndex: (i) {
              if (i < 0 || i >= top.length) return;
              final name = top[i];
              final rows = f.where((c) => _empOf(c) == name).toList();
              showReportBreakdownSheet(
                context,
                title: _teamView ? name : 'Tạm ứng và quyết toán',
                subtitle: '${_money(adv[name]!)} tạm ứng · ${_money(set[name]!)} chi phí',
                valueFormat: _money,
                rows: _caseRows(rows, amountOf: (c) => reportSafeDouble(c['settledAmount'])),
                actionLabel: _teamView && name != '—' ? 'Lọc danh sách theo mục này' : null,
                onAction: _teamView && name != '—'
                    ? () => setState(() {
                          _viewTab = 0;
                          _empSearch = name;
                        })
                    : null,
              );
            },
            valueFormat: (v) => SboxFmt.money(v),
            labels: top,
            series: [
              SboxSeries(name: 'Tạm ứng', values: [for (final n in top) adv[n]!], color: SboxColors.warning),
              SboxSeries(name: 'Quyết toán', values: [for (final n in top) set[n]!], color: SboxColors.success),
            ],
          ),
        ),
      if (byStatus.length > 1)
        SboxChartCard(
          title: 'Trạng thái hồ sơ',
          child: SboxRankList(
            color: SboxColors.brand500,
            onTap: (item) {
              final rows = statusRows[item.label] ?? const <Map<String, dynamic>>[];
              final code = rows.isEmpty ? null : parseTripStatus(rows.first['status']);
              _showTripBreakdown(
                item.label,
                rows,
                actionLabel: code == null || code == _statusFilter ? null : 'Lọc danh sách theo mục này',
                onAction: code == null
                    ? null
                    : () {
                        setState(() => _statusFilter = code);
                        _load();
                      },
              );
            },
            valueFormat: (v) => '${SboxFmt.number(v)} hồ sơ',
            items: [for (final e in byStatus.entries) SboxSlice(e.key, e.value)],
          ),
        ),
    ];
  }

  List<ReportKpiItem> _buildKpis() {
    final f = _filtered.where((c) => parseTripStatus(c['status']) != 9).toList();
    final useClientTotals = _useClientTotals;
    final totalAdv = useClientTotals
        ? f.fold(0.0, (s, c) => s + reportSafeDouble(c['advanceAmount']))
        : _summaryAdvance;
    final totalSet = useClientTotals
        ? f.fold(0.0, (s, c) => s + reportSafeDouble(c['settledAmount']))
        : _summarySettled;
    final totalBal = useClientTotals
        ? f.fold(0.0, (s, c) => s + reportSafeDouble(c['balanceAmount']))
        : _summaryBalance;
    final caseCount = useClientTotals
        ? f.length
        : (_summaryTotalCases ?? f.length);

    final empCount = f.map((c) => c['employeeName']?.toString() ?? '').where((n) => n.isNotEmpty).toSet().length;
    // Tạm ứng của hồ sơ ghi nhận ngay khi NV xin — tách phần đã chi thật (phiếu chi) và phần chờ duyệt / chờ chi.
    final paidAdv = f
        .where((c) => c['advanceIsPaid'] == true)
        .fold(0.0, (s, c) => s + reportSafeDouble(c['advanceAmount']));
    final waitingAdv = totalAdv - paidAdv;
    // Chênh lệch = chi phí − tạm ứng: dương → công ty trả thêm cho NV; âm → NV hoàn lại.
    final balNote = totalBal > 0
        ? 'Công ty cần trả thêm cho NV'
        : (totalBal < 0 ? 'NV cần hoàn lại công ty' : 'Đã cân bằng');
    return [
      ReportKpiItem(
          label: _teamView ? 'Tổng hồ sơ' : 'Hồ sơ',
          value: '$caseCount',
          note: _teamView && empCount > 0 ? '$empCount nhân viên' : null,
          icon: Icons.flight_takeoff,
          color: _theme,
          onTap: () => _showTripBreakdown(_teamView ? 'Tổng hồ sơ' : 'Hồ sơ', f)),
      ReportKpiItem(
          label: 'Tổng tạm ứng',
          value: '${reportMoneyFmt.format(totalAdv)} đ',
          note: waitingAdv > 0.5
              ? 'Đã chi ${reportMoneyFmt.format(paidAdv)} đ · Chờ chi ${reportMoneyFmt.format(waitingAdv)} đ'
              : (totalAdv > 0 ? 'Đã chi đủ' : null),
          icon: Icons.payments_outlined,
          color: SboxColors.warning,
          onTap: () => _showTripBreakdown(
                'Tổng tạm ứng',
                f.where((c) => reportSafeDouble(c['advanceAmount']) != 0).toList(),
                amountOf: (c) => reportSafeDouble(c['advanceAmount']),
                extraOf: (g) {
                  final waiting = _sumOf(g.where((c) => c['advanceIsPaid'] != true), 'advanceAmount');
                  return waiting > 0.5 ? 'Chờ chi ${_money(waiting)}' : null;
                },
              )),
      ReportKpiItem(
          label: 'Tổng chi phí',
          value: '${reportMoneyFmt.format(totalSet)} đ',
          note: _expenseLineCount > 0 ? '$_expenseLineCount khoản chi' : null,
          icon: Icons.receipt_long,
          color: SboxColors.success,
          onTap: () => _showTripBreakdown(
                'Tổng chi phí',
                f.where((c) => reportSafeDouble(c['settledAmount']) != 0).toList(),
                amountOf: (c) => reportSafeDouble(c['settledAmount']),
                extraOf: (g) {
                  final lines = g.fold<int>(0, (s, c) {
                    final n = c['expenseLineCount'] ?? c['ExpenseLineCount'];
                    return s + (n is num ? n.toInt() : 0);
                  });
                  return lines > 0 ? '$lines khoản chi' : null;
                },
              )),
      ReportKpiItem(
          label: 'Chênh lệch',
          value: '${reportMoneyFmt.format(totalBal.abs())} đ',
          note: balNote,
          icon: Icons.balance_outlined,
          color: _theme,
          tone: totalBal == 0 ? SboxTone.success : (totalBal > 0 ? SboxTone.warning : SboxTone.danger),
          onTap: () => _showTripBreakdown(
                'Chênh lệch',
                f.where((c) => reportSafeDouble(c['balanceAmount']) != 0).toList(),
                subtitle:
                    '${reportPeriodSubtitle(_dataFrom, _dataTo, team: _teamView)} · + công ty trả thêm, − NV hoàn lại',
                amountOf: (c) => reportSafeDouble(c['balanceAmount']),
                signed: true,
              )),
    ];
  }

  Future<void> _exportExcel({bool png = false}) async {
    // Tab «Theo loại» có cả ở màn nhân viên tự xem (trước đây chỉ quản lý mới xuất đúng tab này).
    if (_viewTab == 1) {
      await _exportCategoryExcel(png: png);
      return;
    }
    if (_teamView && _viewTab == 2) {
      await _exportEmployeeExcel(png: png);
      return;
    }
    final data = _filtered;
    final rows = <List<dynamic>>[];
    // Tổng cộng lại từ đúng các dòng xuất (bỏ hồ sơ hủy như thẻ KPI) — không lấy tổng cả kỳ của máy chủ
    // khi đang lọc NV / trạng thái / loại CP.
    var sumAdv = 0.0, sumSet = 0.0, sumBal = 0.0, sumInv = 0.0, sumNoInv = 0.0;
    var sumLines = 0;
    for (int i = 0; i < data.length; i++) {
      final c = data[i];
      final created = _createdOf(c);
      final adv = reportSafeDouble(c['advanceAmount']);
      final settled = reportSafeDouble(c['settledAmount']);
      final bal = reportSafeDouble(c['balanceAmount']);
      final inv = reportSafeDouble(c['totalWithInvoice'] ?? c['TotalWithInvoice']);
      final noInv = reportSafeDouble(c['totalWithoutInvoice'] ?? c['TotalWithoutInvoice']);
      final linesRaw = c['expenseLineCount'] ?? c['ExpenseLineCount'];
      final lines = linesRaw is num ? linesRaw.toInt() : int.tryParse('${linesRaw ?? ''}') ?? 0;
      if (parseTripStatus(c['status']) != 9) {
        sumAdv += adv;
        sumSet += settled;
        sumBal += bal;
        sumInv += inv;
        sumNoInv += noInv;
        sumLines += lines;
      }
      rows.add([
        i + 1,
        c['caseCode']?.toString() ?? '',
        if (_teamView) c['employeeName']?.toString() ?? '',
        if (_teamView) c['employeeCode']?.toString() ?? '',
        c['title']?.toString() ?? '',
        c['destination']?.toString() ?? '',
        c['statusLabel']?.toString() ?? tripStatusLabel(parseTripStatus(c['status'])),
        adv,
        settled,
        bal,
        lines,
        inv,
        noInv,
        created != null ? reportDateFmt.format(created) : '',
      ]);
    }
    if (rows.isNotEmpty) {
      rows.add([
        null,
        tr('Tổng'),
        if (_teamView) null,
        if (_teamView) null,
        null,
        null,
        null,
        sumAdv,
        sumSet,
        sumBal,
        sumLines,
        sumInv,
        sumNoInv,
        null,
      ]);
    }
    final title = _teamView ? 'Báo cáo công tác phí' : 'Lịch sử công tác phí';
    final headers = [
      'STT',
      'Mã HS',
      if (_teamView) 'Nhân viên',
      if (_teamView) 'Mã NV',
      'Tiêu đề',
      'Điểm đến',
      'Trạng thái',
      'Đã ứng (đ)',
      'Tổng chi phí (đ)',
      'Chênh lệch (đ)',
      'Số dòng CP',
      'Có HĐ (đ)',
      'Không HĐ (đ)',
      'Ngày tạo',
    ];
    final periodLabel = reportPeriodSubtitle(_dataFrom, _dataTo, team: _teamView);
    final summaryLines = [
      'Tổng chi phí: ${reportMoneyFmt.format(sumSet)} đ',
      'Có hóa đơn: ${reportMoneyFmt.format(sumInv)} đ · Không HĐ: ${reportMoneyFmt.format(sumNoInv)} đ',
      if (sumLines > 0) 'Số dòng chi: $sumLines',
    ];
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: title,
        filePrefix: 'BaoCaoCongTacPhi',
        headers: headers,
        rows: rows,
        periodLabel: periodLabel,
        summaryLines: summaryLines,
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: title,
      sheetName: 'Chi tiet',
      filePrefix: 'BaoCaoCongTacPhi',
      headers: headers,
      rows: rows,
      periodLabel: periodLabel,
      filterLabel: _exportFilterLabel(),
      summaryLines: summaryLines,
    );
  }

  Future<void> _exportCategoryExcel({bool png = false}) async {
    final rows = <List<dynamic>>[];
    for (int i = 0; i < _byCategory.length; i++) {
      final e = _byCategory[i];
      rows.add([
        i + 1,
        e['categoryName'] ?? e['CategoryName'] ?? '—',
        e['categoryCode'] ?? e['CategoryCode'] ?? '',
        e['lineCount'] ?? e['LineCount'] ?? 0,
        e['caseCount'] ?? e['CaseCount'] ?? 0,
        reportSafeDouble(e['totalAmount'] ?? e['TotalAmount']),
        reportSafeDouble(e['withInvoiceAmount'] ?? e['WithInvoiceAmount']),
        reportSafeDouble(e['withoutInvoiceAmount'] ?? e['WithoutInvoiceAmount']),
        reportSafeDouble(e['percentage'] ?? e['Percentage']),
      ]);
    }
    final headers = [
      'STT',
      'Loại chi phí',
      'Mã',
      'Số dòng',
      'Số HS',
      'Tổng tiền (đ)',
      'Có HĐ (đ)',
      'Không HĐ (đ)',
      'Tỷ lệ (%)',
    ];
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Công tác phí — theo loại chi phí',
        filePrefix: 'CongTacPhi_TheoLoai',
        headers: headers,
        rows: rows,
        periodLabel: reportPeriodSubtitle(_dataFrom, _dataTo, team: true),
        summaryLines: [
          'Tổng chi phí: ${reportMoneyFmt.format(_summarySettled)} đ',
        ],
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Công tác phí — theo loại chi phí',
      sheetName: 'Theo loai CP',
      filePrefix: 'CongTacPhi_TheoLoai',
      headers: [
        'STT',
        'Loại chi phí',
        'Mã',
        'Số dòng',
        'Số HS',
        'Tổng tiền (đ)',
        'Có HĐ (đ)',
        'Không HĐ (đ)',
        'Tỷ lệ (%)',
      ],
      rows: rows,
      periodLabel: reportPeriodSubtitle(_dataFrom, _dataTo, team: true),
      summaryLines: [
        'Tổng chi phí: ${reportMoneyFmt.format(_summarySettled)} đ',
      ],
    );
  }

  Future<void> _exportEmployeeExcel({bool png = false}) async {
    final rows = <List<dynamic>>[];
    for (int i = 0; i < _byEmployee.length; i++) {
      final e = _byEmployee[i];
      rows.add([
        i + 1,
        e['employeeName'] ?? e['EmployeeName'] ?? '—',
        e['employeeCode'] ?? e['EmployeeCode'] ?? '',
        e['department'] ?? e['Department'] ?? '',
        e['totalCases'] ?? e['TotalCases'] ?? 0,
        reportSafeDouble(e['totalAdvance'] ?? e['TotalAdvance']),
        reportSafeDouble(e['totalSettled'] ?? e['TotalSettled']),
        reportSafeDouble(e['totalBalance'] ?? e['TotalBalance']),
      ]);
    }
    final headers = [
      'STT',
      'Nhân viên',
      'Mã NV',
      'Phòng ban',
      'Số HS',
      'Tổng ứng (đ)',
      'Tổng chi phí (đ)',
      'Chênh lệch (đ)',
    ];
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Công tác phí — theo nhân viên',
        filePrefix: 'CongTacPhi_TheoNV',
        headers: headers,
        rows: rows,
        periodLabel: reportPeriodSubtitle(_dataFrom, _dataTo, team: true),
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Công tác phí — theo nhân viên',
      sheetName: 'Theo NV',
      filePrefix: 'CongTacPhi_TheoNV',
      headers: [
        'STT',
        'Nhân viên',
        'Mã NV',
        'Phòng ban',
        'Số HS',
        'Tổng ứng (đ)',
        'Tổng chi phí (đ)',
        'Chênh lệch (đ)',
      ],
      rows: rows,
      periodLabel: reportPeriodSubtitle(_dataFrom, _dataTo, team: true),
    );
  }

  Future<void> _exportPng() {
    if (_teamView && _viewTab == 1) return _exportCategoryExcel(png: true);
    if (_teamView && _viewTab == 2) return _exportEmployeeExcel(png: true);
    return _exportExcel(png: true);
  }

  bool get _pngExportEmpty {
    if (_viewTab == 1) return _byCategory.isEmpty;
    if (_teamView && _viewTab == 2) return _byEmployee.isEmpty;
    return _filtered.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final canExport = Provider.of<PermissionProvider>(context, listen: false)
        .canExport('BusinessTripReport');

    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: _pngExportEmpty ? null : _exportPng,
            pinOnMobile: false,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.file_download_outlined,
            label: 'Xuất Excel',
            onPressed: _pngExportEmpty ? null : _exportExcel,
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
                      onDateChanged: (f, t, p) => setState(() {
                        _from = f;
                        _to = t;
                        _datePreset = p;
                      }),
                      statusFilter: _statusDrop(),
                      statusSummary: _statusFilter != null
                          ? tripStatusLabel(_statusFilter)
                          : null,
                      showTeamFilters: _teamView,
                      branchFilter: _teamView ? _branchFilter : null,
                      selectedBranchId: _selectedBranchId,
                      onBranchChanged: (v) async {
                        await _branchFilter.ensureEmployees(_api, branchId: v);
                        if (mounted) setState(() => _selectedBranchId = v);
                      },
                      selectedDepartmentId: _selectedDepartmentId,
                      onDepartmentChanged: (v) {
                        if (mounted) setState(() => _selectedDepartmentId = v);
                      },
                      empSearch: _empSearch,
                      onEmpSearchChanged: (v) => setState(() => _empSearch = v),
                      empSuggestions: _empSuggestions,
                      onApply: _load,
                      onClearFilters: _teamView
                          ? () => setState(() {
                                _empSearch = '';
                                _selectedBranchId = BranchFilterHelper.viewBranchId;
                                _selectedDepartmentId = null;
                                _statusFilter = null;
                                _selectedCategoryKey = null;
                              })
                          : () => setState(() {
                                _statusFilter = null;
                                _selectedCategoryKey = null;
                              }),
                    ),
                  ),
                  if (_selectedCategoryKey != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          label: Text(tr('Loại CP: ${_categoryLabel(_selectedCategoryKey!)}'),
                            style: const TextStyle(fontSize: 12),
                          ),
                          onDeleted: () =>
                              setState(() => _selectedCategoryKey = null),
                        ),
                      ),
                    ),
                  reportLoadErrorBanner(_loadError),
                  if (!_loading)
                    ReportDashboard(
                      storageKey: 'business_trip',
                      subtitle: reportPeriodSubtitle(_dataFrom, _dataTo, team: _teamView),
                      kpis: _buildKpis(),
                      charts: _buildCharts(),
                    ),
                  if (_teamView)
                    ReportViewModeTabs(
                      index: _viewTab,
                      onChanged: (i) => setState(() => _viewTab = i),
                      tabs: const [
                        (label: 'Chi tiết', icon: Icons.list_alt),
                        (label: 'Theo loại', icon: Icons.category_outlined),
                        (label: 'Theo NV', icon: Icons.people_outline),
                      ],
                    )
                  else
                    ReportViewModeTabs(
                      index: _viewTab.clamp(0, 1),
                      onChanged: (i) => setState(() => _viewTab = i),
                      tabs: const [
                        (label: 'Chi tiết', icon: Icons.list_alt),
                        (label: 'Theo loại', icon: Icons.category_outlined),
                      ],
                    ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_viewTab == 1)
                    _buildByCategory()
                  else if (_teamView && _viewTab == 2)
                    _buildByEmployee()
                  else
                    _buildBody(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  String _categoryLabel(String key) {
    if (key == 'uncategorized') return 'Không phân loại';
    for (final e in _byCategory) {
      final id = (e['categoryId'] ?? e['CategoryId'])?.toString();
      if (id == key) {
        return (e['categoryName'] ?? e['CategoryName'] ?? key).toString();
      }
    }
    return key;
  }

  String? _categoryKeyOf(Map<String, dynamic> e) {
    final id = e['categoryId'] ?? e['CategoryId'];
    if (id == null) return 'uncategorized';
    final s = id.toString();
    if (s.isEmpty || s == 'null') return 'uncategorized';
    return s;
  }

  Widget _statusDrop() {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border.all(color: SboxColors.slate300),
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int?>(
          value: _statusFilter,
          isExpanded: true,
          hint: Text(tr('Trạng thái'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate500)),
          // Ô chọn không kế thừa font theme → phải ghi rõ, thiếu là web vẽ ô vuông / máy cũ lỗi dấu.
          style: const TextStyle(fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback, fontSize: 12, color: SboxColors.slate900),
          items: [
            DropdownMenuItem(value: null, child: Text(tr('Mọi trạng thái'))),
            for (int i = 0; i <= 9; i++)
              if (i != 9)
                DropdownMenuItem(
                    value: i, child: Text(tr(tripStatusLabel(i)))),
          ],
          onChanged: (v) => setState(() => _statusFilter = v),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final rows = _filtered;
    if (rows.isEmpty) {
      return ReportEmptyState(
        title: _teamView ? 'Không có hồ sơ công tác' : 'Bạn chưa có hồ sơ',
        subtitle: 'Thử đổi khoảng thời gian hoặc bộ lọc',
      );
    }
    return Column(
      children: rows.map((c) => _caseCard(c)).toList(),
    );
  }

  Widget _caseCard(Map<String, dynamic> c) {
    final status = parseTripStatus(c['status']);
    final createdDt = _createdOf(c);
    final lineCount = c['expenseLineCount'] ?? c['ExpenseLineCount'] ?? 0;
    return ReportTimelineCard(
      title: _teamView
          ? '${c['caseCode']} · ${c['employeeName'] ?? '—'}'
          : (c['title']?.toString() ?? c['caseCode']?.toString() ?? '—'),
      trailing: createdDt != null ? reportDateFmt.format(createdDt) : '',
      amount:
          '${reportMoneyFmt.format(reportSafeDouble(c['settledAmount']))} đ',
      subtitle: [
        if (!_teamView) c['caseCode'],
        c['title'],
        c['destination'],
        'Ứng: ${reportMoneyFmt.format(reportSafeDouble(c['advanceAmount']))} đ',
        if (reportSafeDouble(c['balanceAmount']) != 0)
          'CL: ${reportMoneyFmt.format(reportSafeDouble(c['balanceAmount']))} đ',
        if (lineCount is num && lineCount > 0) '$lineCount dòng CP',
      ].where((s) => s != null && s.toString().isNotEmpty).join(' · '),
      accentColor: _theme,
      statusLabel: c['statusLabel']?.toString() ?? tripStatusLabel(status),
      statusColor: tripStatusColor(status),
      icon: Icons.flight_takeoff_outlined,
    );
  }

  Widget _buildByCategory() {
    if (_byCategory.isEmpty) {
      return const ReportEmptyState(
        title: 'Chưa có chi phí theo loại',
        subtitle: 'Chưa có dòng hạch toán trong kỳ hoặc chưa gắn hạng mục',
      );
    }
    return Column(
      children: _byCategory.map((e) {
        final name =
            (e['categoryName'] ?? e['CategoryName'] ?? '—').toString();
        final lines = e['lineCount'] ?? e['LineCount'] ?? 0;
        final cases = e['caseCount'] ?? e['CaseCount'] ?? 0;
        final total =
            reportSafeDouble(e['totalAmount'] ?? e['TotalAmount']);
        final pct = reportSafeDouble(e['percentage'] ?? e['Percentage']);
        final withInv = reportSafeDouble(
            e['withInvoiceAmount'] ?? e['WithInvoiceAmount']);
        final key = _categoryKeyOf(e);
        final selected = key == _selectedCategoryKey;
        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          elevation: 0,
          color: selected ? const Color(0xFFEFF8FF) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected ? _theme : SboxColors.slate200,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() {
              _selectedCategoryKey =
                  selected ? null : key;
              _viewTab = 0;
            }),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          trLabel(name),
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      Text(tr('${reportMoneyFmt.format(total)} đ'),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: SboxColors.success,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    tr('$lines dòng · $cases HS · $pct%'
                    '${withInv > 0 ? ' · HĐ ${reportMoneyFmt.format(withInv)} đ' : ''}'),
                    style: const TextStyle(
                        fontSize: 12, color: SboxColors.slate500),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (pct / 100).clamp(0.0, 1.0),
                      minHeight: 6,
                      backgroundColor: SboxColors.slate200,
                      color: _theme,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildByEmployee() {
    final rows = _branchFilter.filterEmployeeRows(
      _byEmployee,
      branchId: _teamView ? _selectedBranchId : null,
      departmentId: _teamView ? _selectedDepartmentId : null,
    );
    if (rows.isEmpty) {
      return const ReportEmptyState(
        title: 'Chưa có dữ liệu tổng hợp',
        subtitle: 'Thử đổi khoảng thời gian',
      );
    }
    return Column(
      children: rows.map((e) {
        final name = e['employeeName']?.toString() ??
            e['EmployeeName']?.toString() ??
            '—';
        final dept = e['department']?.toString() ??
            e['Department']?.toString() ??
            '';
        final count = e['totalCases'] ?? e['TotalCases'] ?? 0;
        final settled = reportSafeDouble(
            e['totalSettled'] ?? e['TotalSettled'] ?? 0);
        final advance = reportSafeDouble(
            e['totalAdvance'] ?? e['TotalAdvance'] ?? 0);
        return ReportEmployeeSummaryCard(
          name: name,
          meta: dept.isNotEmpty ? dept : null,
          primaryValue: '${reportMoneyFmt.format(settled)} đ chi phí',
          secondaryValue: '$count HS · ứng ${reportMoneyFmt.format(advance)} đ',
          accentColor: _theme,
          onTap: () => setState(() {
            _viewTab = 0;
            _empSearch = name == '—' ? '' : name;
          }),
        );
      }).toList(),
    );
  }
}
