import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../models/cash_transaction.dart';
import '../utils/app_error_utils.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/report_access_utils.dart';
import '../utils/cash_report_helpers.dart';
import '../providers/auth_provider.dart';
import '../utils/api_datetime.dart';
import '../utils/vietnamese_text_fix.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../widgets/hrm_mini_stat_chip.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/reports/hrm_report_widgets.dart' show ReportKpiItem, ReportDashboard, SboxTone;
import '../widgets/reports/report_breakdown_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_report.dart';
import '../widgets/sbox/sbox_charts.dart';
const _cRowH = 54.0;
const _cHdrH = 44.0;
const _cStickyW = 168.0;
// Đủ mã phiếu «TH-20261027-0016» (trước 108 → «TH-202610…»).
const _cCodeW = 150.0;
const _cTheme = HrmPageChrome.chip;

class CashReportScreen extends StatefulWidget {
  const CashReportScreen({super.key});
  @override
  State<CashReportScreen> createState() => _CashReportScreenState();
}

class _CashReportScreenState extends State<CashReportScreen> {
  final ApiService _api = ApiService();
  final _fmtDate = DateFormat('dd/MM/yyyy');
  final _fmtMoney = NumberFormat('#,##0', 'vi_VN');

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  int? _typeFilter;
  String? _statusFilter;
  String? _categoryFilter;
  int? _amountMinFilter;
  bool _filtersExpanded = false;
  // Mở màn: bộ lọc thu gọn thành một dòng tóm tắt; số liệu vẫn hiện bên dưới.
  bool _showOverviewPanel = false;
  bool _loading = false;
  String? _loadError;
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _categories = [];
  CashReportSummary _summary = const CashReportSummary();
  String _empSearch = '';
  Map<String, double> _runningBalances = {};
  /// Mã thế hệ tải: đổi kỳ liên tiếp (mỗi lần tự tải) thì chỉ nhận kết quả của lần mới nhất.
  int _loadGen = 0;
  final _listSectionKey = GlobalKey();
  final _pngKey = GlobalKey();

  List<Map<String, dynamic>> get _filtered {
    Iterable<Map<String, dynamic>> rows = _items.where(
        (t) => cashReportInDateRange(t, _from, _to));
    if (_typeFilter != null) {
      rows = rows.where((t) => cashReportRowType(t).value == _typeFilter);
    }
    if (_statusFilter != null && _statusFilter!.isNotEmpty) {
      rows = rows.where((t) => cashReportMatchesStatusFilter(t, _statusFilter));
    }
    if (_categoryFilter != null && _categoryFilter!.isNotEmpty) {
      rows = rows.where(
          (t) => cashReportMatchesCategoryFilter(t, _categoryFilter));
    }
    if (_amountMinFilter != null) {
      rows = rows.where(
          (t) => cashReportMatchesAmountFilter(t, _amountMinFilter));
    }
    if (_empSearch.isNotEmpty) {
      final q = _empSearch.toLowerCase();
      rows = rows.where((t) =>
          (t['createdByUserName']?.toString() ?? '')
              .toLowerCase()
              .contains(q) ||
          (t['transactionCode']?.toString() ?? '')
              .toLowerCase()
              .contains(q) ||
          (t['description']?.toString() ?? '').toLowerCase().contains(q));
    }
    return rows.toList();
  }

  int get _clientFilterCount {
    var n = 0;
    if (_statusFilter != null) n++;
    if (_categoryFilter != null) n++;
    if (_amountMinFilter != null) n++;
    if (_empSearch.isNotEmpty) n++;
    return n;
  }

  List<Map<String, dynamic>> get _categoryOptions {
    final seen = <String, String>{};
    for (final c in _categories) {
      final id = c['id']?.toString() ?? '';
      final name = fixVietnameseMojibake(c['name']?.toString() ?? '');
      if (name.isEmpty) continue;
      seen[id.isNotEmpty ? id : name] = name;
    }
    for (final t in _items) {
      final name = fixVietnameseMojibake(t['categoryName']?.toString() ?? '');
      if (name.isEmpty) continue;
      final id = t['categoryId']?.toString() ?? '';
      seen[id.isNotEmpty ? id : name] = name;
    }
    final out = seen.entries
        .map((e) => {'key': e.key, 'name': e.value})
        .toList();
    out.sort((a, b) =>
        (a['name'] as String).compareTo(b['name'] as String));
    return out;
  }

  @override
  void initState() {
    super.initState();
    _loadCategories();
    _load();
  }

  Future<void> _loadCategories() async {
    try {
      final r = await _api.getTransactionCategories();
      if (!mounted) return;
      if (r['isSuccess'] == true && r['data'] is List) {
        final raw = r['data'] as List;
        final flat = <Map<String, dynamic>>[];
        void walk(List list) {
          for (final item in list) {
            if (item is! Map) continue;
            final m = Map<String, dynamic>.from(item);
            flat.add(m);
            final subs = m['subCategories'];
            if (subs is List && subs.isNotEmpty) walk(subs);
          }
        }
        walk(raw);
        setState(() => _categories = flat);
      }
    } catch (_) {}
  }

  void _onDateChanged(DateTime f, DateTime t, String p) {
    setState(() {
      _from = f;
      _to = t;
      _datePreset = p;
    });
    _load();
  }

  /// Lọc Thu / Chi phía máy: sổ quỹ (tồn đầu kỳ, số dư lũy kế, thẻ «Số dư quỹ») luôn tính trên
  /// mọi phiếu — trước đây gửi type lên API nên chọn «Thu» thì số dư quỹ = tổng thu từ trước tới nay.
  void _onTypeChanged(int? v) {
    setState(() => _typeFilter = v);
  }

  void _applyStatusFilter(String? filter) {
    setState(() => _statusFilter = filter);
    _scrollToList();
  }

  void _clearClientFilters() {
    setState(() {
      _statusFilter = null;
      _categoryFilter = null;
      _amountMinFilter = null;
      _empSearch = '';
    });
  }

  void _scrollToList() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _listSectionKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOut);
      }
    });
  }

  @override
  void dispose() {
    super.dispose();
  }

  List<String> get _empSuggestions => _items
      .map((t) => t['createdByUserName']?.toString() ?? '')
      .where((n) => n.isNotEmpty)
      .toSet()
      .toList()
    ..sort();

  Future<void> _load() async {
    final gen = ++_loadGen;
    final from = _from;
    final to = _to;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final auth = Provider.of<AuthProvider>(context, listen: false);
      final perm = Provider.of<PermissionProvider>(context, listen: false);
      final useReportApi = shouldUseCashReportApi(
        role: auth.user?.role,
        perm: perm,
      );
      final rangeStart = apiReportRangeStart(from);
      final rangeEnd = apiReportRangeEnd(to);
      final result = await loadCashReportTransactions(
        _api,
        from: rangeStart,
        to: rangeEnd,
        typeFilter: null,
        useReportApi: useReportApi,
      );

      final periodItems = result.items
          .where((t) => cashReportInDateRange(t, from, to))
          .toList();
      final summary = CashReportSummary.fromRows(periodItems, openingBalance: result.openingBalance);

      if (!mounted || gen != _loadGen) return;
      setState(() {
        _items = periodItems;
        _summary = summary;
        _runningBalances = cashReportRunningBalances(periodItems, openingBalance: result.openingBalance);
        _loadError = result.error;
      });
    } catch (e) {
      debugPrint('cash_report _load error: $e');
      if (mounted && gen == _loadGen) {
        setState(() => _loadError = 'Không tải được báo cáo thu chi. ${AppErrorUtils.userMessage(e)}');
      }
    } finally {
      if (mounted && gen == _loadGen) setState(() => _loading = false);
    }
  }

  /// Dòng «Bộ lọc» của file xuất — các lọc phía máy đang áp cho danh sách.
  String? _exportFilterLabel() {
    final parts = <String>[];
    if (_typeFilter == 1) parts.add(tr('Thu'));
    if (_typeFilter == 2) parts.add(tr('Chi'));
    if (_statusFilter != null) parts.add(tr(cashReportStatusFilterLabel(_statusFilter!)));
    if (_categoryFilter != null) {
      for (final c in _categoryOptions) {
        if (c['key'] == _categoryFilter) {
          parts.add('${tr('Danh mục')}: ${c['name']}');
          break;
        }
      }
    }
    if (_amountMinFilter != null) parts.add(tr(cashReportAmountFilterLabel(_amountMinFilter)));
    if (_empSearch.isNotEmpty) parts.add('${tr('Tìm')}: $_empSearch');
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _exportExcel({bool png = false}) async {
    final data = _filtered;
    final rows = <List<dynamic>>[];
    for (int i = 0; i < data.length; i++) {
      final t = data[i];
      final date = cashReportRowDate(t);
      final type = cashReportRowType(t);
      final st = cashReportRowStatus(t);
      final bal = _runningBalances[t['id']?.toString() ?? ''];
      rows.add([
        i + 1,
        t['transactionCode']?.toString() ?? '',
        fixVietnameseMojibake(t['categoryName']?.toString() ?? ''),
        type.label,
        date != null ? _fmtDate.format(date) : '',
        cashReportRowAmount(t),
        st.label,
        bal,
        t['description']?.toString() ?? '',
        _paymentLabel(t['paymentMethod']),
        t['createdByUserName']?.toString() ?? '',
      ]);
    }
    const headers = [
      'STT',
      'Mã GD',
      'Danh mục',
      'Loại',
      'Ngày',
      'Số tiền (đ)',
      'Trạng thái',
      'Số dư quỹ',
      'Mô tả',
      'Phương thức',
      'Người tạo',
    ];
    final summaryLines = [
      'Đã thu: ${_fmtMoney.format(_summary.paidIncome)} đ',
      'Đã chi: ${_fmtMoney.format(_summary.paidExpense)} đ',
      'Tồn đầu kỳ: ${_fmtMoney.format(_summary.openingBalance)} đ',
      'Số dư quỹ: ${_fmtMoney.format(_summary.fundBalance)} đ',
      'Chờ thu: ${_fmtMoney.format(_summary.pendingIncome)} đ',
      'Chờ chi: ${_fmtMoney.format(_summary.pendingExpense)} đ',
    ];
    final periodLabel = '${_fmtDate.format(_from)} – ${_fmtDate.format(_to)}';
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: 'Báo cáo thu chi',
        filePrefix: 'BaoCaoThuChi',
        headers: headers,
        rows: rows,
        periodLabel: periodLabel,
        summaryLines: summaryLines,
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: 'Báo cáo thu chi',
      sheetName: 'Bao cao thu chi',
      filePrefix: 'BaoCaoThuChi',
      headers: const [
        'STT',
        'Mã GD',
        'Danh mục',
        'Loại',
        'Ngày',
        'Số tiền (đ)',
        'Trạng thái',
        'Số dư quỹ',
        'Mô tả',
        'Phương thức',
        'Người tạo',
      ],
      rows: rows,
      periodLabel: '${_fmtDate.format(_from)} – ${_fmtDate.format(_to)}',
      filterLabel: _exportFilterLabel(),
      summaryLines: [
        'Đã thu: ${_fmtMoney.format(_summary.paidIncome)} đ',
        'Đã chi: ${_fmtMoney.format(_summary.paidExpense)} đ',
        'Tồn đầu kỳ: ${_fmtMoney.format(_summary.openingBalance)} đ',
      'Số dư quỹ: ${_fmtMoney.format(_summary.fundBalance)} đ',
        'Chờ thu: ${_fmtMoney.format(_summary.pendingIncome)} đ',
        'Chờ chi: ${_fmtMoney.format(_summary.pendingExpense)} đ',
      ],
    );
  }

  Future<void> _exportPng() => _exportExcel(png: true);

  String _paymentLabel(dynamic v) {
    final val = (v is num) ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 1;
    try {
      return PaymentMethodType.fromValue(val).label;
    } catch (_) {
      return v?.toString() ?? '';
    }
  }

  Color _typeColor(CashTransactionType type) =>
      type == CashTransactionType.income
          ? SboxColors.success
          : SboxColors.danger;

  Color _statusColor(Map<String, dynamic> row) {
    if (cashReportRowIsCancelled(row)) return SboxColors.slate400;
    if (cashReportRowIsPending(row)) return SboxColors.warning;
    return SboxColors.success;
  }

  @override
  Widget build(BuildContext context) {
    final canExport = Provider.of<PermissionProvider>(context, listen: false)
        .canExport('CashReport');

    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất PNG',
            onPressed: _filtered.isEmpty ? null : _exportPng,
            pinOnMobile: false,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.file_download_outlined,
            label: 'Xuất Excel',
            onPressed: _filtered.isEmpty ? null : _exportExcel,
          ),
      ],
      child: Scaffold(
      backgroundColor: HrmPageChrome.background,
      body: Column(children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: RepaintBoundary(
              key: _pngKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildOverviewSection(),
                  reportLoadErrorBanner(_loadError),
                  if (!_loading) _buildSummary(),
                  _buildFilterResultBar(),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else
                    KeyedSubtree(
                      key: _listSectionKey,
                      child: _buildListSection(),
                    ),
                ],
              ),
            ),
          ),
        ),
      ]),
      ),
    );
  }

  /// Biểu đồ dashboard: thu – chi theo ngày, số dư lũy kế, cơ cấu chi / thu (bỏ phiếu đã hủy, chỉ phiếu đã thanh toán).
  List<Widget> _buildCharts() {
    final rows = _filtered
        .where((t) => !cashReportRowIsCancelled(t) && !cashReportRowIsPending(t))
        .toList();
    if (rows.isEmpty) return const [];
    final inc = <DateTime, double>{};
    final exp = <DateTime, double>{};
    final expCat = <String, double>{};
    final incCat = <String, double>{};
    for (final t in rows) {
      final d = cashReportRowDate(t);
      if (d == null) continue;
      final k = DateTime(d.year, d.month, d.day);
      inc.putIfAbsent(k, () => 0);
      exp.putIfAbsent(k, () => 0);
      final amt = cashReportRowAmount(t);
      final c = fixVietnameseMojibake(t['categoryName']?.toString() ?? 'Khác');
      if (cashReportRowType(t) == CashTransactionType.income) {
        inc[k] = inc[k]! + amt;
        incCat[c] = (incCat[c] ?? 0) + amt;
      } else {
        exp[k] = exp[k]! + amt;
        expCat[c] = (expCat[c] ?? 0) + amt;
      }
    }
    final days = inc.keys.toList()..sort();
    // Số dư lũy kế trong kỳ (thu − chi cộng dồn theo ngày).
    var run = 0.0;
    final balance = <double>[];
    for (final d in days) {
      run += inc[d]! - exp[d]!;
      balance.add(run);
    }
    return [
      SboxChartCard(
        title: 'Thu – chi theo ngày',
        child: SboxBarChart(
          valueFormat: (v) => SboxFmt.money(v),
          onTapIndex: (i) {
            if (i < 0 || i >= days.length) return;
            final day = days[i];
            final dayRows = rows.where((t) {
              final d = cashReportRowDate(t);
              return d != null && d.year == day.year && d.month == day.month && d.day == day.day;
            });
            showReportBreakdownSheet(
              context,
              title: 'Thu – chi ngày ${_fmtDate.format(day)}',
              subtitle: 'Thu ${_fmtMoney.format(inc[day])} đ · Chi ${_fmtMoney.format(exp[day])} đ',
              rows: reportGroupBreakdown<Map<String, dynamic>>(
                dayRows,
                keyOf: (t) =>
                    '${cashReportRowType(t) == CashTransactionType.income ? 'Thu' : 'Chi'} · ${fixVietnameseMojibake(t['categoryName']?.toString() ?? 'Khác')}',
                valueOf: cashReportRowAmount,
                captionOf: (n, _) => '$n phiếu',
                valueTextOf: (v, _) => '${_fmtMoney.format(v)} đ',
              ),
            );
          },
          labels: [for (final d in days) sboxDayLabel(d)],
          series: [
            SboxSeries(name: 'Thu', values: [for (final d in days) inc[d]!], color: SboxColors.success),
            SboxSeries(name: 'Chi', values: [for (final d in days) exp[d]!], color: SboxColors.danger),
          ],
        ),
      ),
      if (days.length > 1)
        SboxChartCard(
          title: 'Chênh lệch thu – chi cộng dồn',
          subtitle: 'Trong kỳ đang xem',
          child: SboxLineChart(
            area: true,
            valueFormat: (v) => SboxFmt.money(v),
            labels: [for (final d in days) sboxDayLabel(d)],
            series: [SboxSeries(name: 'Cộng dồn', values: balance, color: SboxColors.brand500)],
          ),
        ),
      if (expCat.isNotEmpty)
        SboxChartCard(
          title: 'Cơ cấu chi theo danh mục',
          child: SboxDonutChart(
            valueFormat: (v) => SboxFmt.money(v),
            centerValue: SboxFmt.compact(expCat.values.fold<double>(0, (a, b) => a + b)),
            centerLabel: 'Tổng chi',
            slices: [for (final e in expCat.entries) SboxSlice(e.key, e.value)],
          ),
        ),
      if (incCat.length > 1)
        SboxChartCard(
          title: 'Cơ cấu thu theo danh mục',
          child: SboxDonutChart(
            valueFormat: (v) => SboxFmt.money(v),
            centerValue: SboxFmt.compact(incCat.values.fold<double>(0, (a, b) => a + b)),
            centerLabel: 'Tổng thu',
            slices: [for (final e in incCat.entries) SboxSlice(e.key, e.value)],
          ),
        ),
    ];
  }

  /// Một dòng tóm tắt bộ lọc đang áp dụng (hiện khi thanh «Bộ lọc» đang thu gọn).
  String get _filterSummary {
    final parts = <String>[
      '${ReportDateRangePresets.presetLabel(_datePreset)} (${_fmtDate.format(_from)} – ${_fmtDate.format(_to)})',
    ];
    if (_typeFilter == 1) parts.add('Thu');
    if (_typeFilter == 2) parts.add('Chi');
    if (_statusFilter != null) parts.add(cashReportStatusFilterLabel(_statusFilter!));
    if (_categoryFilter != null) {
      for (final c in _categoryOptions) {
        if (c['key'] == _categoryFilter) {
          parts.add(c['name'] as String);
          break;
        }
      }
    }
    if (_amountMinFilter != null) parts.add(cashReportAmountFilterLabel(_amountMinFilter));
    if (_empSearch.isNotEmpty) parts.add('Tìm: $_empSearch');
    return parts.join(' · ');
  }

  Widget _buildOverviewSection() {
    return Container(
      color: SboxColors.isBoss ? SboxColors.bar : Colors.white,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: HrmCollapsibleOverview(
        title: 'Bộ lọc',
        subtitle: _filterSummary,
        expanded: _showOverviewPanel,
        onToggle: () =>
            setState(() => _showOverviewPanel = !_showOverviewPanel),
        child: _buildFilters(),
      ),
    );
  }

  Widget _buildFilters() {
    final cats = _categoryOptions;
    return Container(
      color: SboxColors.isBoss ? SboxColors.bar : Colors.white,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReportDateRangeFilterBar(
            from: _from,
            to: _to,
            preset: _datePreset,
            compact: true,
            onChanged: _onDateChanged,
          ),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: _filtersExpanded,
              onExpansionChanged: (v) => setState(() => _filtersExpanded = v),
              tilePadding: const EdgeInsets.symmetric(horizontal: 4),
              childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              title: Row(
                children: [
                  const Icon(Icons.tune, size: 18, color: SboxColors.slate500),
                  const SizedBox(width: 6),
                  Text(tr('Bộ lọc'),
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                  if (_clientFilterCount > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: _cTheme.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(tr('$_clientFilterCount'),
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: _cTheme)),
                    ),
                  ],
                  const Spacer(),
                  Text(tr('${_filtered.length}/${_items.length}'),
                      style: TextStyle(
                          fontSize: 11, color: SboxColors.slate600)),
                ],
              ),
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _filterDrop<int?>(
                      width: 108,
                      label: 'Loại',
                      value: _typeFilter,
                      items: [
                        DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
                        DropdownMenuItem(value: 1, child: Text(tr('Thu'))),
                        DropdownMenuItem(value: 2, child: Text(tr('Chi'))),
                      ],
                      onChanged: _onTypeChanged,
                    ),
                    _filterDrop<String?>(
                      width: 148,
                      label: 'Danh mục',
                      value: _categoryFilter,
                      items: [
                        DropdownMenuItem(
                            value: null, child: Text(tr('Tất cả'))),
                        ...cats.map((c) => DropdownMenuItem(
                              value: c['key'] as String,
                              child: Text(tr(c['name'] as String),
                                  overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: (v) => setState(() => _categoryFilter = v),
                    ),
                    _filterDrop<String?>(
                      width: 148,
                      label: 'Trạng thái',
                      value: _statusFilter,
                      items: [
                        DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
                        DropdownMenuItem(
                            value: 'paid_income', child: Text(tr('Đã thu'))),
                        DropdownMenuItem(
                            value: 'paid_expense', child: Text(tr('Đã chi'))),
                        DropdownMenuItem(
                            value: 'pending_income', child: Text(tr('Chờ thu'))),
                        DropdownMenuItem(
                            value: 'pending_expense', child: Text(tr('Chờ chi'))),
                        DropdownMenuItem(
                            value: 'pending', child: Text(tr('Chờ thanh toán'))),
                        DropdownMenuItem(
                            value: 'completed', child: Text(tr('Đã vào/ra quỹ'))),
                        DropdownMenuItem(
                            value: 'cancelled', child: Text(tr('Đã hủy'))),
                      ],
                      onChanged: (v) => _applyStatusFilter(v),
                    ),
                    _filterDrop<int?>(
                      width: 132,
                      label: 'Giá trị',
                      value: _amountMinFilter,
                      items: [
                        DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
                        DropdownMenuItem(
                            value: CashReportAmountThresholds.oneMillion,
                            child: Text(tr('≥ 1 triệu'))),
                        DropdownMenuItem(
                            value: CashReportAmountThresholds.fiveMillion,
                            child: Text(tr('≥ 5 triệu'))),
                        DropdownMenuItem(
                            value: CashReportAmountThresholds.tenMillion,
                            child: Text(tr('≥ 10 triệu'))),
                        DropdownMenuItem(
                            value: CashReportAmountThresholds.fiftyMillion,
                            child: Text(tr('≥ 50 triệu'))),
                      ],
                      onChanged: (v) => setState(() => _amountMinFilter = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _buildEmpSearch('Người tạo / mã / mô tả...'),
                if (_clientFilterCount > 0)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _clearClientFilters,
                      icon: const Icon(Icons.filter_alt_off, size: 16),
                      label: Text(tr('Xóa bộ lọc'),
                          style: TextStyle(fontSize: 12)),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterDrop<T>({
    required double width,
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return SizedBox(
      width: width,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: tr(label),
          labelStyle: const TextStyle(fontSize: 11),
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            isDense: true,
            style: const TextStyle(fontSize: 12, color: SboxColors.slate900),
            icon: const Icon(Icons.keyboard_arrow_down,
                size: 18, color: SboxColors.slate400),
            items: items,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }

  Widget _buildFilterResultBar() {
    if (_clientFilterCount == 0 && _typeFilter == null) {
      return const SizedBox.shrink();
    }
    final parts = <String>[];
    if (_typeFilter == 1) parts.add('Thu');
    if (_typeFilter == 2) parts.add('Chi');
    if (_statusFilter != null) {
      parts.add(cashReportStatusFilterLabel(_statusFilter!));
    }
    if (_categoryFilter != null) {
      var catLabel = 'Danh mục';
      for (final c in _categoryOptions) {
        if (c['key'] == _categoryFilter) {
          catLabel = c['name'] as String;
          break;
        }
      }
      parts.add(catLabel);
    }
    if (_amountMinFilter != null) {
      parts.add(cashReportAmountFilterLabel(_amountMinFilter));
    }
    if (_empSearch.isNotEmpty) parts.add('Tìm: $_empSearch');

    return Container(
      color: (SboxColors.posApp ? SboxColors.page : Color(0xFFE0F2FE)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              tr('${_filtered.length} phiếu · ${parts.join(' · ')}'),
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E))),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () {
              setState(() => _typeFilter = null);
              _clearClientFilters();
            },
            child: Text(tr('Bỏ lọc'), style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpSearch(String hint) {
    final suggestions = _empSuggestions;
    return Autocomplete<String>(
      optionsBuilder: (textEditingValue) {
        if (suggestions.isEmpty) return const Iterable<String>.empty();
        if (textEditingValue.text.isEmpty) return suggestions;
        final q = textEditingValue.text.toLowerCase();
        return suggestions.where((s) => s.toLowerCase().contains(q));
      },
      onSelected: (selection) => setState(() => _empSearch = selection),
      fieldViewBuilder: (context, fieldCtrl, focusNode, _) {
        return Container(
          height: 40,
          decoration: BoxDecoration(
            border: Border.all(color: SboxColors.slate300),
            borderRadius: BorderRadius.circular(10),
          ),
          child: TextField(
            controller: fieldCtrl,
            focusNode: focusNode,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              hintText: tr(hint),
              hintStyle:
                  const TextStyle(fontSize: 12, color: SboxColors.slate400),
              prefixIcon: const Icon(Icons.person_search_outlined,
                  size: 18, color: SboxColors.slate400),
              suffixIcon: _empSearch.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 16),
                      onPressed: () {
                        fieldCtrl.clear();
                        setState(() => _empSearch = '');
                      })
                  : null,
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 0, horizontal: 4),
              border: InputBorder.none,
              isDense: true,
            ),
            onChanged: (v) => setState(() => _empSearch = v),
          ),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                shrinkWrap: true,
                children: options
                    .map((option) => InkWell(
                          onTap: () => onSelected(option),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 10),
                            child: Row(children: [
                              const Icon(Icons.person_outline,
                                  size: 16, color: SboxColors.slate500),
                              const SizedBox(width: 8),
                              Flexible(
                                  child: Text(tr(option),
                                      style: const TextStyle(
                                          fontSize: 13,
                                          color: SboxColors.slate900))),
                            ]),
                          ),
                        ))
                    .toList(),
              ),
            ),
          ),
        );
      },
    );
  }

  String get _periodText =>
      '${ReportDateRangePresets.presetLabel(_datePreset)} · ${_fmtDate.format(_from)} – ${_fmtDate.format(_to)}';

  /// Bấm thẻ KPI: bảng chi tiết theo danh mục (cùng tập phiếu với con số trên thẻ),
  /// bấm một danh mục → lọc danh sách theo trạng thái + danh mục đó.
  void _showStatusBreakdown(String statusKey, String title) {
    final rows = _items.where((t) => cashReportMatchesStatusFilter(t, statusKey)).toList();
    final countOnly = statusKey == 'cancelled';
    final cats = <String, String>{for (final c in _categoryOptions) c['key'] as String: c['name'] as String};
    String catKey(Map<String, dynamic> t) {
      final id = t['categoryId']?.toString() ?? '';
      if (id.isNotEmpty) return id;
      return fixVietnameseMojibake(t['categoryName']?.toString() ?? '');
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final t in rows) {
      groups.putIfAbsent(catKey(t), () => []).add(t);
    }
    final out = <ReportBreakdownRow>[];
    groups.forEach((key, g) {
      final amount = g.fold<double>(0, (s, t) => s + cashReportRowAmount(t));
      final name = cats[key] ??
          (key.isEmpty ? 'Chưa phân loại' : fixVietnameseMojibake(g.first['categoryName']?.toString() ?? key));
      final canFilter = key.isNotEmpty && cats.containsKey(key);
      out.add(ReportBreakdownRow(
        label: name,
        value: countOnly ? g.length : amount,
        caption: countOnly ? '${_fmtMoney.format(amount)} đ' : '${g.length} phiếu',
        valueText: countOnly ? '${g.length} phiếu' : '${_fmtMoney.format(amount)} đ',
        onTap: canFilter
            ? () {
                Navigator.pop(context);
                setState(() => _categoryFilter = key);
                _applyStatusFilter(statusKey);
              }
            : null,
      ));
    });
    out.sort((a, b) => b.value.compareTo(a.value));
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: '$_periodText · ${rows.length} phiếu',
      rows: out,
      actionLabel: 'Lọc danh sách theo mục này',
      onAction: () {
        setState(() => _categoryFilter = null);
        _applyStatusFilter(statusKey);
      },
    );
  }

  /// Số dư quỹ = tồn đầu kỳ + đã thu − đã chi.
  void _showBalanceBreakdown() {
    final s = _summary;
    String signed(double v, String sign) => '$sign${_fmtMoney.format(v)} đ';
    showReportBreakdownSheet(
      context,
      title: 'Số dư quỹ',
      subtitle: '$_periodText · = ${_fmtMoney.format(s.fundBalance)} đ',
      rows: [
        ReportBreakdownRow(
          label: 'Tồn đầu kỳ',
          value: s.openingBalance.abs(),
          caption: 'Thu − chi các phiếu đã vào quỹ trước kỳ',
          valueText: '${_fmtMoney.format(s.openingBalance)} đ',
        ),
        ReportBreakdownRow(
          label: 'Đã thu trong kỳ',
          value: s.paidIncome,
          caption: '${s.paidIncomeCount} phiếu thu',
          valueText: signed(s.paidIncome, '+'),
          onTap: () {
            Navigator.pop(context);
            _showStatusBreakdown('paid_income', 'Đã thu');
          },
        ),
        ReportBreakdownRow(
          label: 'Đã chi trong kỳ',
          value: s.paidExpense,
          caption: '${s.paidExpenseCount} phiếu chi',
          valueText: signed(s.paidExpense, '−'),
          onTap: () {
            Navigator.pop(context);
            _showStatusBreakdown('paid_expense', 'Đã chi');
          },
        ),
      ],
      actionLabel: 'Lọc danh sách theo mục này',
      onAction: () {
        setState(() => _categoryFilter = null);
        _applyStatusFilter('completed');
      },
    );
  }

  /// Dashboard sổ quỹ: thẻ KPI (bấm xem chi tiết theo danh mục, lọc danh sách) + biểu đồ.
  Widget _buildSummary() {
    final s = _summary;
    final period = ReportDateRangePresets.presetLabel(_datePreset);
    void toggle(String key) {
      const labels = {
        'paid_income': 'Đã thu',
        'paid_expense': 'Đã chi',
        'pending_income': 'Chờ thu',
        'pending_expense': 'Chờ chi',
        'cancelled': 'Đã hủy',
      };
      if (key == 'completed') {
        _showBalanceBreakdown();
      } else {
        _showStatusBreakdown(key, labels[key] ?? cashReportStatusFilterLabel(key));
      }
    }
    final kpis = <ReportKpiItem>[
      ReportKpiItem(
        icon: Icons.arrow_circle_down,
        label: 'Đã thu',
        value: '${_fmtMoney.format(s.paidIncome)} đ',
        note: '${s.paidIncomeCount} phiếu thu',
        color: SboxColors.success,
        onTap: () => toggle('paid_income'),
      ),
      ReportKpiItem(
        icon: Icons.arrow_circle_up,
        label: 'Đã chi',
        value: '${_fmtMoney.format(s.paidExpense)} đ',
        note: '${s.paidExpenseCount} phiếu chi',
        color: SboxColors.danger,
        onTap: () => toggle('paid_expense'),
      ),
      ReportKpiItem(
        icon: Icons.savings_outlined,
        label: 'Số dư quỹ',
        value: '${_fmtMoney.format(s.fundBalance)} đ',
        note: 'Tồn đầu ${_fmtMoney.format(s.openingBalance)} đ + thu − chi',
        color: HrmPageChrome.primaryNavy,
        tone: s.fundBalance < 0 ? SboxTone.danger : SboxTone.brand,
        onTap: () => toggle('completed'),
      ),
      if (s.pendingIncome > 0 || s.pendingIncomeCount > 0)
        ReportKpiItem(
          icon: Icons.hourglass_top,
          label: 'Chờ thu',
          value: '${_fmtMoney.format(s.pendingIncome)} đ',
          note: '${s.pendingIncomeCount} phiếu',
          color: SboxColors.warning,
          onTap: () => toggle('pending_income'),
        ),
      if (s.pendingExpense > 0 || s.pendingExpenseCount > 0)
        ReportKpiItem(
          icon: Icons.payments_outlined,
          label: 'Chờ chi',
          value: '${_fmtMoney.format(s.pendingExpense)} đ',
          note: '${s.pendingExpenseCount} phiếu',
          color: SboxColors.warning,
          onTap: () => toggle('pending_expense'),
        ),
      if (s.cancelledCount > 0)
        ReportKpiItem(
          icon: Icons.block,
          label: 'Đã hủy',
          value: '${s.cancelledCount}',
          note: 'phiếu',
          color: SboxColors.slate500,
          onTap: () => toggle('cancelled'),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReportDashboard(
          storageKey: 'cash',
          title: 'Sổ quỹ',
          subtitle: '$period · ${_filtered.length}/${_items.length} dòng · bấm thẻ để xem chi tiết',
          kpis: kpis,
          charts: _buildCharts(),
        ),
        if (_statusFilter != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: HrmBrandChip(
                label: 'Lọc: ${cashReportStatusFilterLabel(_statusFilter!)}',
                selected: true,
                dense: true,
                onDeleted: () => setState(() => _statusFilter = null),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildListSection() {
    final narrow = MediaQuery.sizeOf(context).width < 720;
    return narrow ? _buildMobileList() : _buildTable();
  }

  Widget _buildMobileList() {
    final rows = _filtered;
    if (rows.isEmpty) return _emptyListState();
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rows.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final t = rows[i];
        final type = cashReportRowType(t);
        final amt = cashReportRowAmount(t);
        final st = cashReportRowStatus(t);
        final date = cashReportRowDate(t);
        final bal = _runningBalances[t['id']?.toString() ?? ''];
        final catName =
            fixVietnameseMojibake(t['categoryName']?.toString() ?? '—');
        return ListTile(
          dense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          title: Text(trLabel(catName),
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
          subtitle: Text(
            tr('${date != null ? _fmtDate.format(date) : '—'} · ${t['transactionCode'] ?? ''}\n${st.label}${bal != null ? ' · SD: ${_fmtMoney.format(bal)} đ' : ''}'),
            style: const TextStyle(fontSize: 11, height: 1.35),
          ),
          trailing: Text(
            tr('${type == CashTransactionType.income ? '+' : '-'}${_fmtMoney.format(amt)} đ'),
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: _typeColor(type)),
          ),
        );
      },
    );
  }

  Widget _emptyListState() {
    final hasFilter = _clientFilterCount > 0 || _typeFilter != null;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.inbox_outlined,
              size: 56, color: SboxColors.slate300),
          const SizedBox(height: 12),
          Text(
            tr(hasFilter ? 'Không có phiếu phù hợp bộ lọc' : 'Không có dữ liệu'),
            style: TextStyle(color: SboxColors.slate600, fontSize: 14),
            textAlign: TextAlign.center,
          ),
          if (hasFilter) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () {
                setState(() => _typeFilter = null);
                _clearClientFilters();
              },
              child: Text(tr('Xóa bộ lọc')),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTable() {
    final rows = _filtered;
    if (rows.isEmpty) return _emptyListState();

    const hdrBg = (SboxColors.posApp ? SboxColors.page : Color(0xFFE0F2FE));
    const evenBg = Colors.white;
    const oddBg = SboxColors.slate50;

    Widget hCell(String t, double w) => Container(
          width: w,
          height: _cHdrH,
          color: hdrBg,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(tr(t),
              style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: SboxColors.slate700)),
        );

    Widget dCell(String t, double w, int i,
            {Color? textColor, bool ellipsis = true, int maxLines = 1}) =>
        Container(
          width: w,
          height: _cRowH,
          color: i.isEven ? evenBg : oddBg,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(tr(t),
              style: TextStyle(
                  fontSize: 12, color: textColor ?? SboxColors.slate700),
              maxLines: maxLines,
              overflow: ellipsis ? TextOverflow.ellipsis : null),
        );

    return Container(
      color: Colors.white,
      margin: const EdgeInsets.only(top: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
            // ═══ STICKY: Danh mục ═══
            Container(
              width: _cStickyW,
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 4,
                      offset: const Offset(2, 0))
                ],
              ),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: _cStickyW,
                      height: _cHdrH,
                      color: hdrBg,
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(tr('Danh mục'),
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                              color: SboxColors.slate700)),
                    ),
                    ...List.generate(rows.length, (i) {
                      final t = rows[i];
                      final type = cashReportRowType(t);
                      final catName = fixVietnameseMojibake(
                          t['categoryName']?.toString() ?? '—');
                      return Container(
                        width: _cStickyW,
                        height: _cRowH,
                        color: i.isEven ? evenBg : oddBg,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(trLabel(catName),
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: SboxColors.slate900),
                                  overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 2),
                              HrmBrandChip(
                                label: type.label,
                                dense: true,
                              ),
                            ]),
                      );
                    }),
                  ]),
            ),
            // ═══ SCROLLABLE COLUMNS ═══
            Expanded(
              child: LayoutBuilder(builder: (context, box) {
                // Mô tả (cột cuối) lấy phần còn trống — trước đây cố định 180 nên «Bán hàng POS — HD2710…» bị cắt.
                // Màn hẹp: Mô tả giữ tối thiểu 240 và cuộn ngang, các cột số liệu vẫn nằm trong màn.
                const fixedW = _cCodeW + 104 + 120 + 112 + 120 + 100;
                final descW = box.maxWidth - fixedW < 240 ? 240.0 : box.maxWidth - fixedW;
                return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        hCell('Mã GD', _cCodeW),
                        hCell('Ngày', 104),
                        hCell('Số tiền', 120),
                        hCell('Trạng thái', 112),
                        hCell('Số dư quỹ', 120),
                        hCell('PTTT', 100),
                        hCell('Mô tả', descW),
                      ]),
                      ...List.generate(rows.length, (i) {
                        final t = rows[i];
                        final date = cashReportRowDate(t);
                        final type = cashReportRowType(t);
                        final amt = cashReportRowAmount(t);
                        final st = cashReportRowStatus(t);
                        final bal =
                            _runningBalances[t['id']?.toString() ?? ''];
                        final balText = bal != null
                            ? '${_fmtMoney.format(bal)} đ'
                            : '—';
                        return Row(children: [
                          dCell(
                              t['transactionCode']?.toString() ?? '—', _cCodeW, i),
                          dCell(date != null ? _fmtDate.format(date) : '—', 104,
                              i),
                          dCell('${_fmtMoney.format(amt)} đ', 120, i,
                              textColor: _typeColor(type)),
                          dCell(st.label, 112, i,
                              textColor: _statusColor(t)),
                          dCell(balText, 120, i,
                              textColor: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7))),
                          dCell(_paymentLabel(t['paymentMethod']), 100, i),
                          dCell(t['description']?.toString() ?? '', descW, i,
                              maxLines: 2),
                        ]);
                      }),
                    ]),
              );
              }),
            ),
          ],
        ),
    );
  }
}
