import 'payroll_pay/payroll_pay_page.dart';
import 'payslip_excel_export.dart';
import '../utils/app_error_utils.dart';
import '../utils/export_permission_guard.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../services/record_news.dart';
import '../utils/api_datetime.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/reports/hrm_report_widgets.dart' show ReportKpiItem, ReportDashboard, SboxTone;
import '../widgets/reports/report_breakdown_sheet.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../widgets/sbox/sbox_report.dart';
class PayslipScreen extends StatefulWidget {
  const PayslipScreen({super.key});

  @override
  State<PayslipScreen> createState() => _PayslipScreenState();
}

class _PayslipScreenState extends State<PayslipScreen> {
  final ApiService _apiService = ApiService();
  bool _isLoading = false;
  bool _isManager = false;
  /// Lần tải gần nhất lỗi (mạng / API) — khác «chưa có phiếu».
  String? _loadError;
  /// Phiếu đang gửi xác nhận / khiếu nại — chặn bấm lặp.
  final Set<String> _feedbackBusy = {};

  List<Map<String, dynamic>> _payslips = [];
  List<Map<String, dynamic>> _employees = [];

  int? _filterYear;
  int? _filterMonth;
  String? _filterEmployeeUserId;
  String? _filterDepartment;
  DateTime? _filterFromDate;
  DateTime? _filterToDate;
  bool _filtersExpanded = false;
  final Set<String> _expandedPayslipIds = {};
  late final RecordNews _news;

  @override
  void initState() {
    super.initState();
    _news = RecordNews(RecordNews.money, () => _loadData(quiet: true));
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAndLoad());
  }

  @override
  void dispose() {
    _news.cancel();
    super.dispose();
  }

  Future<void> _initAndLoad() async {
    final role = context.read<AuthProvider>().user?.role ?? '';
    _isManager = role == 'Admin' ||
        role == 'Manager' ||
        role == 'SuperAdmin' ||
        role == 'Agent' ||
        role == 'DepartmentHead' ||
        role == 'HR';
    // DS nhân viên (bộ lọc) và phiếu lương độc lập → tải song song
    await Future.wait([
      if (_isManager) _loadEmployees(),
      _loadData(),
    ]);
  }

  Future<void> _loadEmployees() async {
    try {
      final list = await _apiService.getEmployeesForSelect(pageSize: 1000);
      if (!mounted) return;
      setState(() {
        _employees = list
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      });
    } catch (_) {}
  }

  /// [quiet]: tải ngầm khi có tin mới — giữ danh sách đang xem, không hiện vòng xoay, hỏng thì để nguyên.
  Future<void> _loadData({bool quiet = false}) async {
    if (!mounted) return;
    if (!quiet) setState(() => _isLoading = true);
    try {
      Map<String, dynamic> res;
      if (_isManager) {
        res = await _apiService.getStorePayslips(
          year: _filterYear,
          month: _filterMonth,
          employeeUserId: _filterEmployeeUserId,
          department: _filterDepartment,
          periodStartFrom: _filterFromDate,
          periodEndTo: _filterToDate != null
              ? DateTime(
                  _filterToDate!.year,
                  _filterToDate!.month,
                  _filterToDate!.day,
                  23,
                  59,
                  59,
                )
              : null,
        );
      } else {
        res = await _apiService.getMyPayslips();
      }
      if (!mounted) return;
      if (res['isSuccess'] == true) {
        setState(() {
          _payslips = List<Map<String, dynamic>>.from(res['data'] ?? []);
          _loadError = null;
        });
      } else if (!quiet) {
        setState(() => _loadError = res['message']?.toString() ?? 'Không tải được phiếu lương');
      }
    } catch (e) {
      debugPrint('Error loading payslips: $e');
      if (mounted && !quiet) setState(() => _loadError = 'Không tải được phiếu lương');
    } finally {
      if (mounted && !quiet) setState(() => _isLoading = false);
    }
  }

  List<String> get _departments {
    final depts = _employees
        .map((e) => (e['department'] ?? e['departmentName'])?.toString().trim())
        .where((d) => d != null && d.isNotEmpty)
        .cast<String>()
        .toSet()
        .toList();
    depts.sort();
    return depts;
  }

  List<Map<String, dynamic>> get _filteredPayslips {
    return _payslips.where((p) {
      final y = (p['year'] as num?)?.toInt();
      final m = (p['month'] as num?)?.toInt();
      if (_filterYear != null && y != _filterYear) return false;
      if (_filterMonth != null && m != _filterMonth) return false;
      if (_filterEmployeeUserId != null &&
          p['employeeUserId']?.toString() != _filterEmployeeUserId) {
        return false;
      }
      if (_filterDepartment != null &&
          (p['department']?.toString() ?? '') != _filterDepartment) {
        return false;
      }
      if (_filterFromDate != null || _filterToDate != null) {
        final start = parseApiCalendarDate(p['periodStart']);
        final end = parseApiCalendarDate(p['periodEnd']);
        if (_filterFromDate != null &&
            end != null &&
            end.isBefore(_filterFromDate!)) {
          return false;
        }
        if (_filterToDate != null &&
            start != null &&
            start.isAfter(DateTime(
              _filterToDate!.year,
              _filterToDate!.month,
              _filterToDate!.day,
              23,
              59,
              59,
            ))) {
          return false;
        }
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final ay = (a['year'] as num?)?.toInt() ?? 0;
        final by = (b['year'] as num?)?.toInt() ?? 0;
        if (ay != by) return by.compareTo(ay);
        final am = (a['month'] as num?)?.toInt() ?? 0;
        final bm = (b['month'] as num?)?.toInt() ?? 0;
        if (am != bm) return bm.compareTo(am);
        return (a['employeeName']?.toString() ?? '')
            .compareTo(b['employeeName']?.toString() ?? '');
      });
  }

  void _resetFilters() {
    setState(() {
      _filterYear = null;
      _filterMonth = null;
      _filterEmployeeUserId = null;
      _filterDepartment = null;
      _filterFromDate = null;
      _filterToDate = null;
    });
    if (_isManager) _loadData();
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final initial = isFrom
        ? (_filterFromDate ?? DateTime.now())
        : (_filterToDate ?? DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isFrom) {
        _filterFromDate = picked;
      } else {
        _filterToDate = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 768;
    final list = _filteredPayslips;
    final unpaidIds = _isManager
        ? list.where((p) => !_isPaidSlip(p) && p['id'] != null).map((p) => '${p['id']}').toList()
        : const <String>[];
    return RegisterPageTopActions(
      actions: [
        HrmTopBarAction(
          icon: Icons.image_outlined,
          label: 'Xuất ảnh PNG',
          onPressed: _isLoading || list.isEmpty ? null : () => _exportExcel(list, png: true),
        ),
        HrmTopBarAction(
          icon: Icons.table_chart_outlined,
          label: 'Xuất Excel',
          onPressed: _isLoading || list.isEmpty ? null : () => _exportExcel(list),
        ),
        if (unpaidIds.isNotEmpty)
          HrmTopBarAction(
            icon: Icons.payments_outlined,
            label: 'Trả lương (${unpaidIds.length})',
            onPressed: _isLoading ? null : () => _openPay(unpaidIds),
          ),
      ],
      child: Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: Column(
        children: [
          _buildFilterPanel(isMobile),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : list.isEmpty
                    ? RefreshIndicator(
                        onRefresh: _loadData,
                        child: LayoutBuilder(
                          builder: (_, c) => SingleChildScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            child: SizedBox(
                              height: c.maxHeight,
                              child: _loadError != null ? _buildLoadError() : _buildEmptyState(),
                            ),
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadData,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(0, 0, 0, 24),
                          itemCount: list.length + 1,
                          itemBuilder: (_, i) {
                            if (i == 0) {
                              return ReportDashboard(
                                storageKey: 'payslip',
                                subtitle: '${list.length} phiếu lương',
                                kpis: _dashboardKpis(list),
                                charts: _dashboardCharts(list),
                              );
                            }
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                              child: _buildPayslipCard(list[i - 1]),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    ),
    );
  }

  /// Xuất danh sách phiếu đang lọc ra Excel (chọn cột + thứ tự trước khi xuất) hoặc ảnh PNG.
  Future<void> _exportExcel(List<Map<String, dynamic>> list, {bool png = false}) async {
    if (_isManager && !ensureCanExport(context, 'Payslip')) return;
    final parts = <String>[
      if (_filterMonth != null || _filterYear != null)
        'Kỳ ${_filterMonth != null ? 'T${_filterMonth.toString().padLeft(2, '0')}' : 'mọi tháng'}'
            '/${_filterYear ?? 'mọi năm'}',
      if (_filterEmployeeUserId != null)
        'NV: ${list.first['employeeName'] ?? ''}',
      if (_filterDepartment != null) 'Phòng ban: $_filterDepartment',
      if (_filterFromDate != null) 'Từ ${DateFormat('dd/MM/yyyy').format(_filterFromDate!)}',
      if (_filterToDate != null) 'Đến ${DateFormat('dd/MM/yyyy').format(_filterToDate!)}',
    ];
    await (png ? exportPayslipsToPng : exportPayslipsToExcel)(
      context,
      list,
      statusLabel: (p) => _isPaidSlip(p) ? 'Đã thanh toán' : _statusLabel(p['status']?.toString() ?? 'Draft'),
      isPaid: _isPaidSlip,
      filterDescription: parts.join(' · '),
    );
  }

  /// Trả lương (tiền mặt / chuyển khoản / kết hợp, xuất file ngân hàng) rồi tải lại danh sách.
  Future<void> _openPay(List<String> ids) async {
    final changed = await openPayrollPay(context, ids);
    if (changed == true && mounted) _loadData();
  }

  // ── Dashboard ──

  double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  bool _isPaidSlip(Map<String, dynamic> p) =>
      p['isPaid'] == true || p['paymentStatus']?.toString() == 'Đã thanh toán' || p['status'] == 'Paid';

  String _periodKey(Map<String, dynamic> p) {
    final m = (p['month'] as num?)?.toInt() ?? 0;
    final y = (p['year'] as num?)?.toInt() ?? 0;
    return '$y-${m.toString().padLeft(2, '0')}';
  }

  String _periodLabel(String key) {
    final parts = key.split('-');
    return parts.length == 2 ? trAs('T${parts[1]}/${parts[0]}', 'Tháng ${parts[1]}/${parts[0]}') : key;
  }

  String _moneyShort(num v) => '${NumberFormat('#,##0', 'vi_VN').format(v)} đ';

  String _slipStatusText(Map<String, dynamic> p) =>
      _isPaidSlip(p) ? 'Đã thanh toán' : _statusLabel(p['status']?.toString() ?? 'Draft');

  /// Kỳ đang xem cho dòng phụ của bảng chi tiết.
  String _periodSubtitle(List<Map<String, dynamic>> list) {
    final keys = list.map(_periodKey).toSet().toList()..sort();
    if (keys.isEmpty) return _filterSummary();
    if (keys.length == 1) return 'Kỳ ${_periodLabel(keys.first)}';
    return 'Kỳ ${_periodLabel(keys.first)} – ${_periodLabel(keys.last)}';
  }

  /// Nhãn NV (thêm mã khi trùng tên) để gom phiếu không cộng nhầm 2 người.
  String Function(Map<String, dynamic>) _empLabeler(List<Map<String, dynamic>> list) {
    String idOf(Map<String, dynamic> p) =>
        p['employeeUserId']?.toString() ?? p['employeeId']?.toString() ?? p['employeeName']?.toString() ?? '';
    final idsByName = <String, Set<String>>{};
    for (final p in list) {
      idsByName.putIfAbsent(p['employeeName']?.toString() ?? '', () => {}).add(idOf(p));
    }
    return (p) {
      final name = p['employeeName']?.toString() ?? '';
      final code = p['employeeCode']?.toString() ?? '';
      if ((idsByName[name]?.length ?? 0) > 1 && code.isNotEmpty) return '$name · $code';
      return name.isEmpty ? (code.isEmpty ? '—' : code) : name;
    };
  }

  /// Bảng chi tiết phiếu lương gom theo nhân viên (quản lý).
  void _showSlipsByEmployee({
    required String title,
    required List<Map<String, dynamic>> slips,
    required num Function(Map<String, dynamic> p) valueOf,
    required String Function(int n, List<Map<String, dynamic>> g) captionOf,
    String Function(num v)? valueFormat,
    String? subtitle,
    String emptyText = 'Không có phiếu lương',
  }) {
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle ?? _periodSubtitle(slips),
      rows: reportGroupBreakdown(slips, keyOf: _empLabeler(slips), valueOf: valueOf, captionOf: captionOf),
      valueFormat: valueFormat ?? (v) => _moneyShort(v),
      emptyText: emptyText,
    );
  }

  /// Bảng chi tiết theo từng phiếu (nhân viên tự xem): mỗi dòng một kỳ lương.
  void _showSlipsByPeriod({
    required String title,
    required List<Map<String, dynamic>> slips,
    String? subtitle,
    String emptyText = 'Không có phiếu lương',
  }) {
    final rows = [
      for (final p in slips)
        ReportBreakdownRow(
          label: 'Kỳ ${_periodLabel(_periodKey(p))}',
          value: _num(p['netSalary']),
          caption: 'Gộp ${_moneyShort(_num(p['grossSalary']))} · ${_slipStatusText(p)}',
        ),
    ];
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle ?? _periodSubtitle(slips),
      rows: rows,
      valueFormat: (v) => _moneyShort(v),
      emptyText: emptyText,
    );
  }

  /// Mức lương cơ bản để đối chiếu với «Lương theo công».
  String _baseRateNote(Map<String, dynamic> p) => '${tr('Lương cơ bản')} ${_formatCurrency(p['baseSalary'] ?? 0)}';

  /// Cơ cấu một phiếu: thu nhập, khấu trừ, thực lĩnh.
  void _showSlipComposition(Map<String, dynamic> p, {required String title}) {
    final income = <(String, String)>[
      ('Phụ cấp', 'allowances'),
      ('Thưởng', 'bonus'),
      ('Tăng ca', 'overtimePay'),
      ('Lương đi đường', 'travelSalary'),
    ];
    final deduct = <(String, String)>[
      ('BHXH', 'socialInsurance'),
      ('BHYT', 'healthInsurance'),
      ('BHTN', 'unemploymentInsurance'),
      ('Thuế TNCN', 'tax'),
      ('Khấu trừ khác', 'deductions'),
    ];
    final rows = <ReportBreakdownRow>[
      ReportBreakdownRow(label: tr('Lương theo công'), value: payslipWorkPay(p), caption: _baseRateNote(p)),
      for (final it in income)
        if (_num(p[it.$2]) != 0)
          ReportBreakdownRow(label: tr(it.$1), value: _num(p[it.$2]), caption: 'Thu nhập'),
      for (final it in deduct)
        if (_num(p[it.$2]) != 0)
          ReportBreakdownRow(
            label: tr(it.$1),
            value: _num(p[it.$2]),
            valueText: '-${_moneyShort(_num(p[it.$2]))}',
            caption: 'Khấu trừ',
          ),
      ReportBreakdownRow(
        label: tr('Thực lĩnh'),
        value: _num(p['netSalary']),
        caption: 'Gộp ${_moneyShort(_num(p['grossSalary']))} · ${_slipStatusText(p)}',
      ),
    ];
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: 'Kỳ ${_periodLabel(_periodKey(p))}',
      rows: rows,
      valueFormat: (v) => _moneyShort(v),
    );
  }

  List<ReportKpiItem> _dashboardKpis(List<Map<String, dynamic>> list) {
    final net = list.fold<double>(0, (s, p) => s + _num(p['netSalary']));
    final gross = list.fold<double>(0, (s, p) => s + _num(p['grossSalary']));
    final unpaid = list.where((p) => !_isPaidSlip(p)).toList();
    final unpaidAmt = unpaid.fold<double>(0, (s, p) => s + _num(p['netSalary']));
    if (!_isManager) {
      final latest = list.isEmpty ? null : list.first;
      return [
        ReportKpiItem(
          label: 'Thực lĩnh kỳ gần nhất',
          onTap: latest == null ? null : () => _showSlipComposition(latest, title: 'Thực lĩnh kỳ gần nhất'),
          value: latest == null ? '—' : _moneyShort(_num(latest['netSalary'])),
          note: latest == null ? null : 'Kỳ ${_periodLabel(_periodKey(latest))}',
          icon: Icons.account_balance_wallet_outlined,
          color: SboxColors.success,
        ),
        ReportKpiItem(
          label: 'TB thực lĩnh / tháng',
          onTap: () => _showSlipsByPeriod(title: 'Thực lĩnh từng tháng', slips: list),
          value: list.isEmpty ? '—' : _moneyShort(net / list.length),
          note: '${list.length} phiếu',
          icon: Icons.trending_up,
          color: HrmPageChrome.primaryNavy,
        ),
        ReportKpiItem(
          label: 'Chưa thanh toán',
          onTap: () => _showSlipsByPeriod(
            title: 'Chưa thanh toán',
            slips: unpaid,
            emptyText: 'Tất cả phiếu đã thanh toán',
          ),
          value: '${unpaid.length}',
          note: unpaid.isEmpty ? 'Đã nhận đủ' : _moneyShort(unpaidAmt),
          icon: Icons.hourglass_top,
          color: SboxColors.warning,
          tone: unpaid.isEmpty ? SboxTone.success : SboxTone.warning,
        ),
      ];
    }
    final empCount = list.map((p) => p['employeeUserId']?.toString() ?? p['employeeName']?.toString()).toSet().length;
    return [
      ReportKpiItem(
        label: 'Số phiếu lương',
        onTap: () => _showSlipsByEmployee(
          title: 'Số phiếu lương',
          slips: list,
          valueOf: (_) => 1,
          valueFormat: (v) => '${SboxFmt.number(v)} phiếu',
          captionOf: (_, g) => g.map((p) => _periodLabel(_periodKey(p))).toSet().join(', '),
        ),
        value: '${list.length}',
        note: '$empCount nhân viên',
        icon: Icons.receipt_long_outlined,
        color: HrmPageChrome.primaryNavy,
      ),
      ReportKpiItem(
        label: 'Tổng thực lĩnh',
        onTap: () => _showSlipsByEmployee(
          title: 'Tổng thực lĩnh',
          slips: list,
          valueOf: (p) => _num(p['netSalary']),
          captionOf: (n, _) => '$n phiếu',
        ),
        value: _moneyShort(net),
        note: list.isEmpty ? null : 'TB ${_moneyShort(net / list.length)}/phiếu',
        icon: Icons.payments_outlined,
        color: SboxColors.success,
      ),
      ReportKpiItem(
        label: 'Tổng lương gộp',
        onTap: () => _showSlipsByEmployee(
          title: 'Tổng lương gộp',
          slips: list,
          valueOf: (p) => _num(p['grossSalary']),
          captionOf: (n, g) {
            final gr = g.fold<double>(0, (s, p) => s + _num(p['grossSalary']));
            final nt = g.fold<double>(0, (s, p) => s + _num(p['netSalary']));
            return '$n phiếu · khấu trừ ${_moneyShort(gr - nt)}';
          },
        ),
        value: _moneyShort(gross),
        note: gross > 0 ? 'Khấu trừ ${_moneyShort(gross - net)}' : null,
        icon: Icons.calculate_outlined,
        color: SboxColors.brand500,
      ),
      ReportKpiItem(
        label: 'Chưa thanh toán',
        onTap: () => _showSlipsByEmployee(
          title: 'Chưa thanh toán',
          slips: unpaid,
          valueOf: (p) => _num(p['netSalary']),
          captionOf: (n, g) => '$n phiếu · ${g.map((p) => _periodLabel(_periodKey(p))).toSet().join(', ')}',
          emptyText: 'Đã trả hết các phiếu',
        ),
        value: '${unpaid.length}',
        note: unpaid.isEmpty ? 'Đã trả hết' : '${_moneyShort(unpaidAmt)} cần chi',
        icon: Icons.hourglass_top,
        color: SboxColors.warning,
        tone: unpaid.isEmpty ? SboxTone.success : SboxTone.warning,
      ),
    ];
  }

  List<Widget> _dashboardCharts(List<Map<String, dynamic>> list) {
    if (list.isEmpty) return const [];
    final byPeriod = <String, double>{};
    for (final p in list) {
      final k = _periodKey(p);
      byPeriod[k] = (byPeriod[k] ?? 0) + _num(p['netSalary']);
    }
    final periods = byPeriod.keys.toList()..sort();
    final charts = <Widget>[
      if (periods.length > 1)
        SboxChartCard(
          title: _isManager ? 'Tổng thực lĩnh theo kỳ' : 'Thực lĩnh theo tháng',
          child: SboxBarChart(
            valueFormat: (v) => SboxFmt.money(v),
            onTapIndex: (i) {
              if (i < 0 || i >= periods.length) return;
              final slips = list.where((p) => _periodKey(p) == periods[i]).toList();
              final title = 'Thực lĩnh kỳ ${_periodLabel(periods[i])}';
              if (_isManager) {
                _showSlipsByEmployee(
                  title: title,
                  slips: slips,
                  valueOf: (p) => _num(p['netSalary']),
                  captionOf: (n, g) => n > 1 ? '$n phiếu' : _slipStatusText(g.first),
                );
              } else if (slips.length == 1) {
                _showSlipComposition(slips.first, title: title);
              } else {
                _showSlipsByPeriod(title: title, slips: slips);
              }
            },
            labels: [for (final k in periods) _periodLabel(k)],
            series: [SboxSeries(name: 'Thực lĩnh', values: [for (final k in periods) byPeriod[k]!], color: SboxColors.success)],
          ),
        ),
    ];
    if (!_isManager) return charts;
    final byDept = <String, double>{};
    final deptCnt = <String, int>{};
    for (final p in list) {
      final d = (p['department']?.toString() ?? '').trim();
      final k = d.isEmpty ? 'Chưa có phòng ban' : d;
      byDept[k] = (byDept[k] ?? 0) + _num(p['netSalary']);
      deptCnt[k] = (deptCnt[k] ?? 0) + 1;
    }
    final byStatus = <String, double>{};
    for (final p in list) {
      final s = _isPaidSlip(p) ? 'Đã thanh toán' : _statusLabel(p['status']?.toString() ?? 'Draft');
      byStatus[s] = (byStatus[s] ?? 0) + 1;
    }
    return [
      ...charts,
      if (byDept.length > 1)
        SboxChartCard(
          title: 'Quỹ lương theo phòng ban',
          subtitle: 'Thực lĩnh',
          child: SboxRankList(
            valueFormat: (v) => SboxFmt.money(v),
            onTap: (s) => _showSlipsByEmployee(
              title: s.label,
              slips: list.where((p) {
                final d = (p['department']?.toString() ?? '').trim();
                return (d.isEmpty ? 'Chưa có phòng ban' : d) == s.label;
              }).toList(),
              valueOf: (p) => _num(p['netSalary']),
              captionOf: (n, _) => '$n phiếu',
            ),
            items: [for (final e in byDept.entries) SboxSlice(e.key, e.value, caption: '${deptCnt[e.key]} phiếu')],
          ),
        ),
      SboxChartCard(
        title: 'Trạng thái phiếu',
        child: SboxDonutChart(
          valueFormat: (v) => '${SboxFmt.number(v)} phiếu',
          centerValue: '${list.length}',
          centerLabel: 'phiếu',
          slices: [for (final e in byStatus.entries) SboxSlice(e.key, e.value)],
        ),
      ),
    ];
  }

  Widget _buildLoadError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined, size: 64, color: SboxColors.slate300),
            const SizedBox(height: 16),
            Text(tr(_loadError ?? 'Không tải được phiếu lương'),
              textAlign: TextAlign.center,
              style: TextStyle(color: SboxColors.slate600, fontSize: 15),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isLoading ? null : _loadData,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(tr('Thử lại')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.receipt_long, size: 72, color: SboxColors.slate300),
          const SizedBox(height: 16),
          Text(tr('Chưa có phiếu lương'),
            style: TextStyle(color: SboxColors.slate500, fontSize: 16),
          ),
          if (_isManager) ...[
            const SizedBox(height: 8),
            Text(tr('Chốt lương tại Tổng hợp lương để tạo phiếu'),
              style: TextStyle(color: SboxColors.slate400, fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterPanel(bool isMobile) {
    return Material(
      color: Colors.white,
      child: ExpansionTile(
        initiallyExpanded: _filtersExpanded,
        onExpansionChanged: (v) => setState(() => _filtersExpanded = v),
        title: Text(tr('Bộ lọc'),
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        subtitle: Text(
          tr(_filterSummary()),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Chỉ hiện khi đang lọc — trước «Xóa lọc» luôn hiện dù chưa chọn gì.
            if (_filterYear != null ||
                _filterMonth != null ||
                _filterEmployeeUserId != null ||
                _filterDepartment != null ||
                _filterFromDate != null ||
                _filterToDate != null)
              TextButton(onPressed: _resetFilters, child: Text(tr('Xóa lọc'))),
            Icon(
              _filtersExpanded ? Icons.expand_less : Icons.expand_more,
              color: SboxColors.slate600,
            ),
          ],
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: isMobile
                ? Column(
                    children: [
                      _yearMonthRow(),
                      const SizedBox(height: 8),
                      if (_isManager) ...[
                        _employeeDropdown(),
                        const SizedBox(height: 8),
                        _departmentDropdown(),
                        const SizedBox(height: 8),
                      ],
                      _dateRangeRow(),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _isLoading ? null : _loadData,
                          icon: const Icon(Icons.search, size: 18),
                          label: Text(tr('Áp dụng bộ lọc')),
                        ),
                      ),
                    ],
                  )
                : Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _yearMonthRow(),
                      if (_isManager) ...[
                        _employeeDropdown(),
                        _departmentDropdown(),
                      ],
                      _dateRangeRow(),
                      FilledButton.icon(
                        onPressed: _isLoading ? null : _loadData,
                        icon: const Icon(Icons.search, size: 18),
                        label: Text(tr('Áp dụng')),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  String _filterSummary() {
    final parts = <String>[];
    if (_filterYear != null) {
      parts.add('Năm $_filterYear');
    } else {
      parts.add('Tất cả năm');
    }
    if (_filterMonth != null) parts.add(trMonth(_filterMonth!));
    if (_filterEmployeeUserId != null) {
      final hit = _payslips.where((p) => p['employeeUserId']?.toString() == _filterEmployeeUserId);
      final name = hit.isEmpty ? '' : (hit.first['employeeName']?.toString() ?? '');
      parts.add(name.isEmpty ? 'NV đã chọn' : name);
    }
    if (_filterDepartment != null) parts.add(_filterDepartment!);
    if (_filterFromDate != null) {
      parts.add('Từ ${DateFormat('dd/MM/yy').format(_filterFromDate!)}');
    }
    if (_filterToDate != null) {
      parts.add('Đến ${DateFormat('dd/MM/yy').format(_filterToDate!)}');
    }
    return parts.join(' · ');
  }

  Widget _yearMonthRow() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 130,
          child: DropdownButtonFormField<int?>(
            value: _filterYear,
            decoration: _filterDecoration('Năm'),
            items: [
              DropdownMenuItem<int?>(
                value: null,
                child: Text(tr('Tất cả năm')),
              ),
              ...List.generate(6, (i) {
                final y = DateTime.now().year - 3 + i;
                return DropdownMenuItem(value: y, child: Text(tr('$y')));
              }),
            ],
            onChanged: (v) => setState(() => _filterYear = v),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 130,
          child: DropdownButtonFormField<int?>(
            value: _filterMonth,
            decoration: _filterDecoration('Tháng'),
            items: [
              DropdownMenuItem(value: null, child: Text(tr('Tất cả tháng'))),
              ...List.generate(
                12,
                (i) => DropdownMenuItem(
                  value: i + 1,
                  child: Text(tr('Tháng ${i + 1}')),
                ),
              ),
            ],
            onChanged: (v) => setState(() => _filterMonth = v),
          ),
        ),
      ],
    );
  }

  Widget _employeeDropdown() {
    final withUser = _employees
        .where((e) => (e['applicationUserId']?.toString() ?? '').isNotEmpty)
        .toList();
    return SizedBox(
      width: 260,
      child: DropdownButtonFormField<String?>(
        value: _filterEmployeeUserId,
        isExpanded: true,
        decoration: _filterDecoration('Nhân viên'),
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả nhân viên'))),
          ...withUser.map((e) {
            final uid = e['applicationUserId']?.toString() ?? '';
            final name =
                '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim();
            final code = e['employeeCode']?.toString() ?? '';
            final label = name.isNotEmpty ? '$name ($code)' : code;
            return DropdownMenuItem(value: uid, child: Text(tr(label)));
          }),
        ],
        onChanged: (v) => setState(() => _filterEmployeeUserId = v),
      ),
    );
  }

  Widget _departmentDropdown() {
    return SizedBox(
      width: 200,
      child: DropdownButtonFormField<String?>(
        value: _departments.contains(_filterDepartment)
            ? _filterDepartment
            : null,
        isExpanded: true,
        decoration: _filterDecoration('Phòng ban'),
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả phòng ban'))),
          ..._departments.map(
            (d) => DropdownMenuItem(value: d, child: Text(tr(d))),
          ),
        ],
        onChanged: (v) => setState(() => _filterDepartment = v),
      ),
    );
  }

  Widget _dateRangeRow() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _dateChip('Từ ngày', _filterFromDate, () => _pickDate(isFrom: true)),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 6),
          child: Text(tr('—')),
        ),
        _dateChip('Đến ngày', _filterToDate, () => _pickDate(isFrom: false)),
      ],
    );
  }

  Widget _dateChip(String label, DateTime? date, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: SboxColors.slate200),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_today, size: 14, color: SboxColors.slate600),
            const SizedBox(width: 6),
            Text(
              tr(date != null
                  ? DateFormat('dd/MM/yyyy').format(date)
                  : label),
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _filterDecoration(String label) {
    return InputDecoration(
      labelText: tr(label),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
    );
  }

  String _payslipCardId(Map<String, dynamic> p) {
    return p['id']?.toString() ??
        '${p['employeeId']}_${p['year']}_${p['month']}';
  }

  Widget _buildPayslipCard(Map<String, dynamic> p) {
    final id = _payslipCardId(p);
    final expanded = _expandedPayslipIds.contains(id);
    final month = p['month'];
    final year = p['year'];
    final monthDisplay = month != null && year != null
        ? trAs('T${month.toString().padLeft(2, '0')}/$year', 'Tháng $month/$year')
        : '';
    final empName = p['employeeName']?.toString() ?? '';
    final dept = p['department']?.toString() ?? '';
    final code = p['employeeCode']?.toString() ?? '';
    final status = p['status']?.toString() ?? 'Draft';
    // Kỳ lương là ngày lịch: cuối kỳ lưu 23:59:59, đổi múi giờ là nhảy sang ngày đầu tháng sau.
    final periodStart = formatApiCalendarDate(p['periodStart'], empty: '');
    final periodEnd = formatApiCalendarDate(p['periodEnd'], empty: '');
    final paymentStatus = p['paymentStatus']?.toString() ??
        ((p['isPaid'] == true) ? 'Đã thanh toán' : 'Chưa thanh toán');
    final isPaid = p['isPaid'] == true || paymentStatus == 'Đã thanh toán';
    final remaining = _num(p['remainingAmount']);
    final partial = !isPaid && _num(p['paidAmount']) > 0;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() {
                if (expanded) {
                  _expandedPayslipIds.remove(id);
                } else {
                  _expandedPayslipIds.add(id);
                }
              }),
              child: Ink(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [SboxColors.success, HrmPageChrome.primaryNavy],
                  ),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              trName(empName.isNotEmpty ? empName : 'Nhân viên'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            if (code.isNotEmpty || dept.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                tr([
                                  if (code.isNotEmpty) code,
                                  if (dept.isNotEmpty) dept,
                                ].join(' · ')),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                            if (monthDisplay.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(tr('Kỳ $monthDisplay'),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                            if (periodStart.isNotEmpty &&
                                periodEnd.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                tr('$periodStart — $periodEnd'),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                _buildStatusChip(
                                  _statusLabel(status),
                                  Colors.white.withValues(alpha: 0.2),
                                ),
                                _buildStatusChip(
                                  paymentStatus,
                                  isPaid
                                      ? SboxColors.success
                                      : SboxColors.warning,
                                ),
                                // Nhân viên đã xác nhận đúng / khiếu nại (quản lý thấy ngay trong danh sách).
                                if (_feedback(p) == 'confirmed')
                                  _buildStatusChip('NV đã xác nhận', SboxColors.success),
                                if (_feedback(p) == 'disputed')
                                  _buildStatusChip('Có khiếu nại', SboxColors.danger),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            tr(_formatCurrency(p['netSalary'] ?? 0)),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (partial)
                            Text(
                              tr('Còn ${_formatCurrency(remaining)}'),
                              style: const TextStyle(color: Colors.white70, fontSize: 12),
                            ),
                          if (_isManager && !isPaid && p['id'] != null) ...[
                            const SizedBox(height: 6),
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                backgroundColor: Colors.white,
                                foregroundColor: SboxColors.brand700,
                              ),
                              onPressed: () => _openPay(['${p['id']}']),
                              icon: const Icon(Icons.payments_outlined, size: 16),
                              label: Text(tr('Trả lương')),
                            ),
                          ],
                          const SizedBox(height: 4),
                          Icon(
                            expanded
                                ? Icons.keyboard_arrow_up
                                : Icons.keyboard_arrow_down,
                            color: Colors.white70,
                            size: 22,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 1, color: SboxColors.slate200),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _buildInlineSection(
                    'Thu nhập',
                    Icons.add_circle,
                    HrmPageChrome.primaryNavy,
                    [
                      _detailRow('Lương theo công', payslipWorkPay(p), note: _baseRateNote(p)),
                      _detailRow('Phụ cấp', p['allowances']),
                      _detailRow('Thưởng', p['bonus']),
                      _detailRow('Tăng ca', p['overtimePay']),
                      if (_payslipShowsTravel(p))
                        _detailRow(
                          'Lương đi đường (${_payslipTravelHours(p).toStringAsFixed(1)}h)',
                          p['travelSalary'],
                        ),
                      _detailRow('Tổng thu nhập (Gross)', p['grossSalary']),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildInlineSection(
                    'Khấu trừ',
                    Icons.remove_circle,
                    SboxColors.danger,
                    [
                      _detailRow('BHXH', p['socialInsurance']),
                      _detailRow('BHYT', p['healthInsurance']),
                      _detailRow('BHTN', p['unemploymentInsurance']),
                      _detailRow('Thuế TNCN', p['tax']),
                      _detailRow('Khấu trừ khác', p['deductions']),
                    ],
                  ),
                  if (p['cashTransactionCode']?.toString().isNotEmpty == true) ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(tr('Phiếu chi: ${p['cashTransactionCode']}'),
                        style:
                            TextStyle(fontSize: 12, color: SboxColors.slate600),
                      ),
                    ),
                  ],
                  if ((p['notes']?.toString() ?? '').isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        trLabel(p['notes'].toString()),
                        style:
                            TextStyle(fontSize: 12, color: SboxColors.slate600),
                      ),
                    ),
                  ],
                  _buildFeedbackSection(p),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => _showAttendanceSnapshot(p),
                    icon: const Icon(Icons.fact_check_outlined, size: 18),
                    label: Text(tr('Xem bảng chấm công kỳ lương')),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: HrmPageChrome.primaryNavy,
                      side: BorderSide(
                          color: HrmPageChrome.primaryNavy.withValues(alpha: 0.4)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Phản hồi của nhân viên: `none` / `confirmed` / `disputed` (máy chủ cũ không có → none).
  static String _feedback(Map<String, dynamic> p) {
    final s = p['employeeFeedback']?.toString();
    if (s != null && s.isNotEmpty) return s;
    return switch ((p['employeeFeedbackStatus'] as num?)?.toInt()) { 1 => 'confirmed', 2 => 'disputed', _ => 'none' };
  }

  /// Phiếu của chính người đang đăng nhập (quản lý mở danh sách cả cửa hàng vẫn phản hồi được phiếu của mình).
  bool _isMine(Map<String, dynamic> p) {
    final me = context.read<AuthProvider>().user?.id ?? '';
    return me.isNotEmpty && '${p['employeeUserId'] ?? ''}'.toLowerCase() == me.toLowerCase();
  }

  /// Phiếu đã chốt (chờ duyệt / đã duyệt / đã trả) mới xác nhận / khiếu nại được.
  static bool _feedbackOpen(Map<String, dynamic> p) {
    final s = '${p['statusName'] ?? p['status'] ?? ''}'.toLowerCase();
    return s == 'approved' || s == 'paid' || s == 'pendingapproval' || s == '1' || s == '2' || s == '3';
  }

  void _applyFeedback(String id, Map<String, dynamic> r) {
    final d = r['data'];
    if (d is! Map) return;
    setState(() {
      _payslips = [
        for (final x in _payslips)
          '${x['id']}' == id
              ? {
                  ...x,
                  'employeeFeedbackStatus': d['employeeFeedbackStatus'],
                  'employeeFeedback': d['employeeFeedback'],
                  'employeeFeedbackNote': d['employeeFeedbackNote'],
                  'employeeFeedbackAt': d['employeeFeedbackAt'],
                }
              : x,
      ];
    });
  }

  void _snack(String msg) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr(msg))));

  Future<void> _confirmPayslip(Map<String, dynamic> p) async {
    final id = '${p['id']}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xác nhận phiếu lương')),
        content: Text(tr('Bạn đã xem và đồng ý các khoản trên phiếu lương này?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xác nhận đã đúng'))),
        ],
      ),
    );
    if (ok != true || !mounted || _feedbackBusy.contains(id)) return;
    setState(() => _feedbackBusy.add(id));
    Map<String, dynamic> r;
    try {
      r = await _apiService.confirmMyPayslip(id);
    } finally {
      if (mounted) setState(() => _feedbackBusy.remove(id));
    }
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      _applyFeedback(id, r);
      _snack('Đã xác nhận phiếu lương');
    } else {
      _snack(r['message']?.toString() ?? 'Không gửi được xác nhận');
    }
  }

  Future<void> _disputePayslip(Map<String, dynamic> p) async {
    final id = '${p['id']}';
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(tr('Khiếu nại phiếu lương')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Ghi rõ khoản nào chưa đúng (ngày công, tăng ca, phụ cấp…). Người phụ trách bảng lương sẽ nhận thông báo.'),
                style: const TextStyle(fontSize: 13, color: SboxColors.slate600)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 4,
              maxLength: 1000,
              onChanged: (_) => setLocal(() {}),
              decoration: InputDecoration(
                hintText: tr('Ví dụ: thiếu 2 ngày công tuần thứ 3'),
                border: const OutlineInputBorder(),
              ),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: ctrl.text.trim().length < 5 ? null : () => Navigator.pop(ctx, ctrl.text.trim()),
              child: Text(tr('Gửi khiếu nại')),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (reason == null || !mounted || _feedbackBusy.contains(id)) return;
    setState(() => _feedbackBusy.add(id));
    Map<String, dynamic> r;
    try {
      r = await _apiService.disputeMyPayslip(id, reason);
    } finally {
      if (mounted) setState(() => _feedbackBusy.remove(id));
    }
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      _applyFeedback(id, r);
      _snack('Đã gửi khiếu nại tới người phụ trách bảng lương');
    } else {
      _snack(r['message']?.toString() ?? 'Không gửi được khiếu nại');
    }
  }

  /// Khối phản hồi trong phiếu mở rộng: nội dung khiếu nại (ai xem cũng thấy) + nút cho chính nhân viên.
  Widget _buildFeedbackSection(Map<String, dynamic> p) {
    final fb = _feedback(p);
    final note = (p['employeeFeedbackNote'] ?? '').toString().trim();
    final at = formatApiDateTime(p['employeeFeedbackAt'], pattern: 'dd/MM/yyyy HH:mm');
    final mine = _isMine(p) && _feedbackOpen(p);
    final busy = _feedbackBusy.contains('${p['id']}');
    if (fb == 'none' && !mine) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (fb == 'confirmed')
          Text(
            tr('${mine ? 'Bạn' : 'Nhân viên'} đã xác nhận phiếu lương đúng${at.isEmpty ? '' : ' lúc $at'}'),
            style: const TextStyle(fontSize: 12, color: SboxColors.successText),
          ),
        if (fb == 'disputed')
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: SboxColors.danger.withValues(alpha: 0.08),
              borderRadius: SboxRadius.mdAll,
              border: Border.all(color: SboxColors.danger.withValues(alpha: 0.3)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Khiếu nại${at.isEmpty ? '' : ' · $at'}'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.dangerText)),
              if (note.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(note, style: const TextStyle(fontSize: 13)),
              ],
              if (mine) ...[
                const SizedBox(height: 4),
                Text(tr('Đang chờ quản lý xem lại. Chốt lại phiếu với số mới thì bạn xác nhận lại.'),
                    style: const TextStyle(fontSize: 11, color: SboxColors.slate600)),
              ],
            ]),
          ),
        if (mine && fb != 'disputed') ...[
          const SizedBox(height: 8),
          Row(children: [
            if (fb != 'confirmed') ...[
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : () => _confirmPayslip(p),
                  icon: const Icon(Icons.check_circle_outline, size: 18),
                  label: Text(tr('Xác nhận đã đúng')),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: OutlinedButton.icon(
                onPressed: busy ? null : () => _disputePayslip(p),
                icon: const Icon(Icons.report_problem_outlined, size: 18),
                label: Text(tr('Khiếu nại')),
              ),
            ),
          ]),
        ],
      ]),
    );
  }

  Widget _buildStatusChip(String label, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        tr(label),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildInlineSection(
    String title,
    IconData icon,
    Color color,
    List<Widget> rows,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              children: [
                Icon(icon, color: color, size: 18),
                const SizedBox(width: 6),
                Text(
                  tr(title),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: color,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          ...rows,
        ],
      ),
    );
  }

  double _payslipTravelHours(Map<String, dynamic> p) {
    final v = p['travelHours'];
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  bool _payslipShowsTravel(Map<String, dynamic> p) {
    if (_payslipTravelHours(p) <= 0) return false;
    final pay = p['travelSalary'];
    if (pay is num) return pay > 0;
    return (double.tryParse(pay?.toString() ?? '') ?? 0) > 0;
  }

  Widget _detailRow(String label, dynamic value, {String? note}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          if (note == null)
            Text(tr(label), style: TextStyle(color: SboxColors.slate700, fontSize: 13))
          else
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(label), style: TextStyle(color: SboxColors.slate700, fontSize: 13)),
                  Text(note, style: TextStyle(color: SboxColors.slate500, fontSize: 12)),
                ],
              ),
            ),
          Text(
            tr(_formatCurrency(value ?? 0)),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Future<void> _showAttendanceSnapshot(Map<String, dynamic> payslip) async {
    final id = payslip['id']?.toString();
    if (id == null || id.isEmpty) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        content: Row(
          children: [
            SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 16),
            Expanded(child: Text(tr('Đang tải bảng chấm công...'))),
          ],
        ),
      ),
    );

    Map<String, dynamic>? snapshotData;
    String? errorMessage;
    try {
      final res = await _apiService.getPayslipAttendanceSnapshot(id);
      if (res['isSuccess'] == true && res['data'] != null) {
        final payload = Map<String, dynamic>.from(res['data'] as Map);
        final inner = payload['data'];
        snapshotData = inner is Map
            ? Map<String, dynamic>.from(inner)
            : payload;
      } else {
        errorMessage =
            res['message']?.toString() ?? 'Chưa có bản chấm công đính kèm';
      }
    } catch (e) {
      errorMessage = 'Không tải được bảng chấm công. ${AppErrorUtils.userMessage(e)}';
    }

    if (!mounted) return;
    Navigator.of(context).pop(); // close loading

    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 720,
            maxHeight: MediaQuery.of(ctx).size.height * 0.85,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
                child: Row(
                  children: [
                    const Icon(Icons.calendar_month,
                        color: HrmPageChrome.primaryNavy),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(tr('Chấm công kỳ lương ${payslip['month']}/${payslip['year']}'),
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: snapshotData == null
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                            tr(errorMessage ??
                                'Phiếu lương này chưa có bản chấm công (chốt trước khi cập nhật tính năng).'),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: SboxColors.slate700),
                          ),
                        ),
                      )
                    : _buildAttendanceSnapshotBody(snapshotData),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _snapshotTravelHours(Map<String, dynamic> summary) {
    final v = summary['travelHours'];
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  Widget _buildAttendanceSnapshotBody(Map<String, dynamic> data) {
    final summary = data['summary'] is Map
        ? Map<String, dynamic>.from(data['summary'] as Map)
        : <String, dynamic>{};
    final daily = (data['dailyRecords'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        [];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (summary.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF0F9FF),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFBAE6FD)),
            ),
            child: Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _snapChip('Tổng công', '${summary['workDays'] ?? '-'}'),
                _snapChip('Tăng ca',
                    '${(summary['otTotalHours'] as num?)?.toStringAsFixed(1) ?? '-'}h'),
                _snapChip('Đi trễ',
                    '${summary['lateCount'] ?? 0} lần (${summary['lateMinutes'] ?? 0}p)'),
                _snapChip('Vắng', '${summary['absentDays'] ?? 0} ngày'),
                if (_snapshotTravelHours(summary) > 0)
                  _snapChip(
                    'Đi đường',
                    '${_snapshotTravelHours(summary).toStringAsFixed(1)}h',
                  ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Text(tr('Chi tiết theo ngày (${daily.length})'),
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        const SizedBox(height: 8),
        if (daily.isEmpty)
          Text(tr('Không có dòng chấm công'),
              style: TextStyle(color: SboxColors.slate600, fontSize: 13))
        else
          ...daily.map((d) => _dailySnapshotTile(d)),
        if (data['attendanceLogs'] is List &&
            (data['attendanceLogs'] as List).isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(tr('Log chấm công gốc (${(data['attendanceLogs'] as List).length})'),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 8),
          ...(data['attendanceLogs'] as List).whereType<Map>().map((raw) {
            final log = Map<String, dynamic>.from(raw);
            final time = parseApiUtcDateTime(log['time']);
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                (log['state'] as num?)?.toInt() == 1
                    ? Icons.logout
                    : Icons.login,
                size: 18,
                color: HrmPageChrome.primaryNavy,
              ),
              title: Text(
                tr(time != null
                    ? DateFormat('dd/MM/yyyy HH:mm').format(time.toLocal())
                    : log['time']?.toString() ?? ''),
                style: const TextStyle(fontSize: 13),
              ),
              subtitle: Text(
                '${tr('${log['stateLabel'] ?? ''}')} • ${log['deviceName'] ?? ''}',
                style: const TextStyle(fontSize: 11),
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget _snapChip(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(tr(label), style: TextStyle(fontSize: 11, color: SboxColors.slate600)),
        Text(tr(value),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
      ],
    );
  }

  Widget _dailySnapshotTile(Map<String, dynamic> d) {
    final shifts = (d['shiftNames'] as List?)?.join(', ') ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(DateFormat('dd/MM/yyyy').format(
                    DateTime.tryParse(d['date']?.toString() ?? '') ??
                        DateTime.now(),
                  )),
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13),
                ),
                if (shifts.isNotEmpty)
                  Text(tr(shifts),
                      style:
                          TextStyle(fontSize: 11, color: SboxColors.slate600)),
              ],
            ),
          ),
          Expanded(
            child: Text(
              tr('${d['checkIn'] ?? '--'} → ${d['checkOut'] ?? '--'}'),
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              tr('${(d['workHours'] as num?)?.toStringAsFixed(1) ?? '0'}h • ${d['status'] ?? ''}'),
              style: const TextStyle(fontSize: 11),
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'Approved':
        return 'Đã chốt';
      case 'Paid':
        return 'Đã thanh toán';
      case 'PendingApproval':
        return 'Chờ duyệt';
      case 'Draft':
        return 'Nháp';
      case 'Cancelled':
        return 'Đã hủy';
      default:
        return status;
    }
  }

  String _formatCurrency(dynamic amount) {
    try {
      final n = amount is num ? amount : num.tryParse(amount.toString()) ?? 0;
      return '${NumberFormat('#,###', 'vi_VN').format(n)} đ';
    } catch (_) {
      return '0 đ';
    }
  }
}
