import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/file_saver.dart' as file_saver;
import '../utils/pos_kiot_time_range.dart';
import '../utils/media_query_safe_padding.dart';
import '../utils/pos_report_export.dart';
import '../utils/excel_column_chooser.dart';
import '../utils/pos_report_excel_columns.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_hub_scope.dart';
import '../widgets/pos/pos_kiot_time_filter.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_module_toolbar.dart';
import '../widgets/pos/pos_theme.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_table.dart';
import '../widgets/sbox/sbox_charts.dart';
import '../widgets/sbox/sbox_basics.dart';
import '../widgets/sbox/sbox_report.dart';
const _kiotBlue = PosTheme.kiotBlue;

/// Báo cáo POS: doanh thu + tồn kho + lô/HSD (API `/api/pos/reports/*`).
class PosReportsScreen extends StatefulWidget {
  const PosReportsScreen({
    super.key,
    this.initialTab = 0,
    this.lockTab = false,
  });

  final int initialTab;
  final bool lockTab;

  @override
  State<PosReportsScreen> createState() => _PosReportsScreenState();
}

class _PosReportsScreenState extends State<PosReportsScreen>
    with SingleTickerProviderStateMixin {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  /// Số lượng giữ phần lẻ (97,5 kg) — SboxFmt.number làm tròn thành số nguyên.
  static final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  static String _fq(num v) => _qtyFmt.format(v);
  final _stockSearchCtrl = TextEditingController();
  // Ô tìm riêng cho tab lô — trước đây dùng chung ô tìm của Tồn kho (gõ ở tab này lọc luôn tab kia).
  final _lotSearchCtrl = TextEditingController();
  final _salesPngKey = GlobalKey();
  final _stockPngKey = GlobalKey();
  final _lotPngKey = GlobalKey();

  late final TabController _tabs;
  PosKiotTimeFilterState _salesTime = PosKiotTimeFilterState.thisMonth();
  bool _loadingSales = false;
  bool _loadingStock = false;
  // Cờ tải riêng của tab lô — trước đây dùng chung _loadingStock: tải lô làm tab Tồn kho quay vòng và ngược lại.
  bool _loadingLots = false;
  bool _exporting = false;
  Map<String, dynamic>? _salesSummary;
  Map<String, dynamic>? _stockSummary;
  Map<String, dynamic>? _lotSummary;
  List<Map<String, dynamic>> _stockProducts = [];
  List<Map<String, dynamic>> _lotItems = [];
  int _stockTotal = 0;
  int _lotTotal = 0;
  int _stockPage = 1;
  int _lotPage = 1;
  String? _lotFilter;
  String? _stockFilter;
  bool _salesFilterOpen = false;
  String? _salesError;
  String? _stockError;
  String? _lotError;
  /// Lượt tải mới nhất của từng tab — kết quả về muộn của lượt cũ (đổi kỳ / gõ tìm / đổi lọc khi đang tải) bị bỏ.
  int _salesSeq = 0;
  int _stockSeq = 0;
  int _lotSeq = 0;
  static const _stockPageSize = 30;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 2),
    );
    _tabs.addListener(_onTabChanged);
    _loadTabData(_tabs.index);
  }

  void _onTabChanged() {
    if (_tabs.indexIsChanging) return;
    _loadTabData(_tabs.index);
  }

  void _loadTabData(int index) {
    switch (index) {
      case 0:
        if (_salesSummary == null && !_loadingSales) unawaited(_loadSales());
        break;
      case 1:
        if (_stockSummary == null && !_loadingStock) unawaited(_loadStock());
        break;
      case 2:
        if (_lotSummary == null && !_loadingLots) unawaited(_loadLots());
        break;
    }
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    _stockDebounce?.cancel();
    _stockSearchCtrl.dispose();
    _lotSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSales() async {
    final seq = ++_salesSeq;
    setState(() => _loadingSales = true);
    final res = await _api.getPosSalesReportSummary(
      from: _salesTime.from,
      to: _salesTime.to,
    );
    if (!mounted || seq != _salesSeq) return;
    setState(() {
      _loadingSales = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _salesSummary = Map<String, dynamic>.from(res['data'] as Map);
        _salesError = null;
      } else {
        // Tải lỗi: bỏ số của kỳ trước — trước đây số cũ vẫn hiện dưới nhãn kỳ vừa chọn.
        _salesSummary = null;
        _salesError = res['message']?.toString() ?? 'Không tải được báo cáo doanh thu';
      }
    });
  }

  List<Map<String, dynamic>> _mapsOf(dynamic v) =>
      ((v as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

  String? _search(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _loadStock({int page = 1}) async {
    final seq = ++_stockSeq;
    setState(() => _loadingStock = true);
    // Tổng hợp và danh sách gọi song song (trước đây nối tiếp).
    final sumF = _api.getPosStockReportSummary();
    final listF = _api.getPosStockReportProducts(
      search: _search(_stockSearchCtrl),
      filter: _stockFilter,
      page: page,
      pageSize: _stockPageSize,
    );
    final sumRes = await sumF;
    final listRes = await listF;
    if (!mounted || seq != _stockSeq) return;
    setState(() {
      _loadingStock = false;
      _stockPage = page;
      if (sumRes['isSuccess'] == true && sumRes['data'] is Map) {
        _stockSummary = Map<String, dynamic>.from(sumRes['data'] as Map);
      }
      if (listRes['isSuccess'] == true && listRes['data'] is Map) {
        final data = listRes['data'] as Map;
        _stockError = null;
        _stockTotal = (data['total'] as num?)?.toInt() ?? 0;
        _stockProducts = _mapsOf(data['items']);
      } else {
        // Bỏ dòng của bộ lọc cũ và báo lỗi — trước đây giữ nguyên bảng cũ, không báo gì.
        _stockError = listRes['message']?.toString() ?? 'Không tải được tồn kho';
        _stockProducts = [];
        _stockTotal = 0;
      }
    });
  }

  Future<void> _loadLots({int page = 1}) async {
    final seq = ++_lotSeq;
    setState(() => _loadingLots = true);
    final sumF = _api.getPosStockLotReportSummary();
    final listF = _api.getPosStockLotReport(
      search: _search(_lotSearchCtrl),
      filter: _lotFilter,
      page: page,
      pageSize: _stockPageSize,
    );
    final sumRes = await sumF;
    final listRes = await listF;
    if (!mounted || seq != _lotSeq) return;
    setState(() {
      _loadingLots = false;
      _lotPage = page;
      if (sumRes['isSuccess'] == true && sumRes['data'] is Map) {
        _lotSummary = Map<String, dynamic>.from(sumRes['data'] as Map);
      }
      if (listRes['isSuccess'] == true && listRes['data'] is Map) {
        final data = listRes['data'] as Map;
        _lotError = null;
        _lotTotal = (data['total'] as num?)?.toInt() ?? 0;
        _lotItems = _mapsOf(data['items']);
      } else {
        _lotError = listRes['message']?.toString() ?? 'Không tải được danh sách lô';
        _lotItems = [];
        _lotTotal = 0;
      }
    });
  }

  Future<void> _exportSales() async {
    final columns = await ExcelColumnChooser.chooseKeys(
      context,
      prefKey: 'bao_cao_doanh_thu_pos_server',
      defs: posSalesExcelColumns,
    );
    if (columns == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      final res = await _api.exportPosSalesReportExcel(
        from: _salesTime.from,
        to: _salesTime.to,
        columns: columns,
      );
      if (res['isSuccess'] == true) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          'bao_cao_doanh_thu_pos_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        NotificationOverlayManager()
            .showSuccess(title: 'Xuất file', message: tr('Đã xuất Excel doanh thu'));
      } else {
        NotificationOverlayManager().showError(
            title: 'Xuất file', message: tr(res['message']?.toString() ?? 'Không xuất được Excel'));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportStock() async {
    final columns = await ExcelColumnChooser.chooseKeys(
      context,
      prefKey: 'bao_cao_ton_kho_pos_server',
      defs: posStockExcelColumns,
    );
    if (columns == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      // Cùng bộ lọc với màn hình (trước đây Excel bỏ qua «Tình trạng»).
      final res = await _api.exportPosStockReportExcelFiltered(
        search: _search(_stockSearchCtrl),
        filter: _stockFilter,
        columns: columns,
      );
      if (res['isSuccess'] == true) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          'bao_cao_ton_kho_pos_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        NotificationOverlayManager()
            .showSuccess(title: 'Xuất file', message: tr('Đã xuất Excel tồn kho'));
      } else {
        NotificationOverlayManager().showError(
            title: 'Xuất file', message: tr(res['message']?.toString() ?? 'Không xuất được Excel'));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  static const _lotFilterOptions = {
    'all': 'Tất cả',
    'attention': 'Cần xử lý',
    'expiring': 'Sắp hết HSD',
    'expired': 'Đã hết HSD',
    'ok': 'Còn hạn',
    'noexpiry': 'Không ghi HSD',
  };

  static String _lotStatusLabel(String? status) => switch (status) {
        'expired' => 'Hết HSD',
        'expiring' => 'Sắp hết',
        'noexpiry' => 'Không HSD',
        _ => 'Còn hạn',
      };

  /// Xuất đủ mọi lô theo bộ lọc + ô tìm. Trước đây chỉ xuất 30 lô của trang đang xem, HSD dạng chuỗi ISO,
  /// trạng thái dạng mã («expiring»), bộ lọc ghi mã.
  Future<void> _exportLots() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final all = <Map<String, dynamic>>[];
    var total = 0;
    String? error;
    try {
      for (var page = 1; page <= 40; page++) {
        final res = await _api.getPosStockLotReport(
          search: _search(_lotSearchCtrl),
          filter: _lotFilter,
          page: page,
          pageSize: 500,
        );
        if (res['isSuccess'] != true || res['data'] is! Map) {
          error = res['message']?.toString() ?? 'Không tải được danh sách lô';
          break;
        }
        final data = res['data'] as Map;
        final items = _mapsOf(data['items']);
        total = (data['total'] as num?)?.toInt() ?? 0;
        all.addAll(items);
        if (items.length < 500 || all.length >= total) break;
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
    if (!mounted) return;
    if (error != null) {
      NotificationOverlayManager().showError(title: 'Xuất file', message: tr(error));
      return;
    }
    final dateFmt = DateFormat('dd/MM/yyyy');
    String d(dynamic raw) {
      final v = raw == null ? null : DateTime.tryParse('$raw');
      return v == null ? '' : dateFmt.format(v);
    }

    final search = _search(_lotSearchCtrl);
    await PosReportExport.excel(
      context: context,
      title: 'Báo cáo lô / HSD',
      sheetName: 'Lo HSD',
      filePrefix: 'POS_LoHSD',
      filterLabel: [
        _lotFilterOptions[_lotFilter ?? 'all'] ?? '',
        if (search != null) 'Tìm: $search',
      ].where((x) => x.isNotEmpty).join(' · '),
      summaryLines: [
        '${all.length} lô · giá trị ${SboxFmt.money(all.fold<double>(0, (a, l) => a + _num(l['stockValue'])))}',
        if (total > all.length) 'Chỉ xuất ${all.length}/$total lô — thu hẹp bộ lọc để xuất đủ',
      ],
      headers: const ['Mã hàng', 'Hàng hóa', 'ĐVT', 'Lô', 'NSX', 'HSD', 'Còn (ngày)', 'SL', 'Giá vốn', 'Giá trị', 'Trạng thái'],
      rows: [
        for (final l in all)
          [
            l['productCode'] ?? '',
            l['productName'] ?? '',
            l['unitName'] ?? '',
            l['lotNo'] ?? '',
            d(l['manufactureDate']),
            d(l['expiryDate']),
            l['daysUntilExpiry'] ?? '',
            _num(l['qtyOnHand']),
            _num(l['unitCost']),
            _num(l['stockValue']),
            _lotStatusLabel('${l['status']}'),
          ],
      ],
    );
  }

  double _num(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    // Như bản web: người chỉ có quyền báo cáo tồn kho / hạn dùng cũng mở được tab của mình.
    final canView = perm.canView('PosSalesReport') ||
        perm.canView('PosProducts') ||
        perm.canView('PosReportStock') ||
        perm.canView('PosReportExpiry');
    if (!canView) {
      return Scaffold(
        appBar: AppBar(title: Text(tr('Báo cáo POS'))),
        body: Center(child: Text(tr('Không có quyền xem báo cáo POS'))),
      );
    }
    final canExport = perm.canExport('PosSalesReport') || perm.canExport('PosProducts');
    // Máy chủ xuất tồn kho theo quyền PosReportStock — trước đây nút theo quyền báo cáo bán hàng.
    final canExportStock = perm.canExport('PosReportStock') || perm.canExport('PosProducts');
    final mobile = posUseMobileList(context);

    final pushed = PosHubScope.pushedSubPageOf(context);
    final showHeader = widget.lockTab ||
        pushed ||
        HrmPageChrome.isPushedOverShell(context);

    return Scaffold(
      backgroundColor: SboxColors.slate100,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.lockTab && widget.initialTab != 0)
            _reportHeader(canExportStock)
          else if (showHeader)
            PosMobileKiotHeader(
              title: switch (widget.initialTab) {
                1 => 'Tồn kho',
                2 => 'Hàng sắp hết hạn',
                _ => widget.lockTab ? 'Doanh thu' : 'Báo cáo',
              },
            )
          else
            const PosModuleToolbar(activeModule: 'PosSalesReport'),
          if (!widget.lockTab)
            Material(
              color: Colors.white,
              child: TabBar(
                controller: _tabs,
                labelColor: _kiotBlue,
                indicatorColor: _kiotBlue,
                isScrollable: mobile,
                tabAlignment: mobile ? TabAlignment.start : TabAlignment.fill,
                tabs: [
                  Tab(text: tr(mobile ? 'Doanh thu' : 'Doanh thu bán hàng')),
                  Tab(text: tr('Tồn kho')),
                  Tab(text: tr(mobile ? 'Lô/HSD' : 'Lô / HSD')),
                ],
              ),
            ),
          Expanded(
            child: widget.lockTab
                ? switch (widget.initialTab) {
                    1 => _buildStockTab(canExportStock),
                    2 => _buildLotsTab(),
                    _ => _buildSalesTab(canExport),
                  }
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _buildSalesTab(canExport),
                      _buildStockTab(canExportStock),
                      _buildLotsTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSalesTab(bool canExport) {
    final mobile = posUseMobileList(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: mobile
              ? PosFilterCollapse(
                  expanded: _salesFilterOpen,
                  onToggle: () =>
                      setState(() => _salesFilterOpen = !_salesFilterOpen),
                  title: 'Kỳ báo cáo',
                  subtitle: _salesTime.displayLabel,
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PosKiotTimeFilter(
                      state: _salesTime,
                      onChanged: (s) {
                        setState(() => _salesTime = s);
                        _loadSales();
                      },
                    ),
                    if (canExport) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                  backgroundColor: _kiotBlue),
                              onPressed: _exporting ? null : _exportSales,
                              icon: const Icon(Icons.download, size: 18),
                              label: Text(tr('Xuất Excel')),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () => PosReportExport.png(
                              context: context,
                              key: _salesPngKey,
                              filePrefix: 'POS_DoanhThu',
                            ),
                            icon: const Icon(Icons.image_outlined, size: 18),
                            label: Text(tr('PNG')),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 420,
                        child: PosKiotTimeFilter(
                          state: _salesTime,
                          onChanged: (s) {
                            setState(() => _salesTime = s);
                            _loadSales();
                          },
                        ),
                      ),
                      if (canExport) ...[
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                              backgroundColor: _kiotBlue),
                          onPressed: _exporting ? null : _exportSales,
                          icon: const Icon(Icons.download, size: 18),
                          label: Text(tr('Excel')),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => PosReportExport.png(
                            context: context,
                            key: _salesPngKey,
                            filePrefix: 'POS_DoanhThu',
                          ),
                          icon: const Icon(Icons.image_outlined, size: 18),
                          label: Text(tr('PNG')),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
        Expanded(
          child: _loadingSales
              ? const Center(child: CircularProgressIndicator(color: _kiotBlue))
              : _salesSummary == null
                  ? Center(
                      child: _salesError == null
                          ? Text(tr('Không có dữ liệu'))
                          : _errorBox(_salesError!, _loadSales),
                    )
                  : RepaintBoundary(
                      key: _salesPngKey,
                      child: _buildSalesBody(_salesSummary!),
                    ),
        ),
      ],
    );
  }

  Widget _buildSalesBody(Map<String, dynamic> s) {
    final topProducts = (s['topProducts'] as List?) ?? [];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _card('Tổng quan', [
          _row('Số đơn', '${s['orderCount'] ?? 0}'),
          _row('Doanh thu (chưa VAT)', _moneyFmt.format(_num(s['totalRevenue']))),
          _row('VAT', _moneyFmt.format(_num(s['totalVat']))),
          _row('Doanh thu gồm VAT', _moneyFmt.format(_num(s['totalRevenueInclVat']))),
          _row('Hoàn trả trong kỳ', _moneyFmt.format(_num(s['totalRefund']))),
          _row('Đã thu', _moneyFmt.format(_num(s['totalPaid']))),
          _row('Giảm giá', _moneyFmt.format(_num(s['totalDiscount']))),
          _row('Giá vốn', _moneyFmt.format(_num(s['totalCogs']))),
          _row('Lợi nhuận', _moneyFmt.format(_num(s['totalProfit']))),
          _row('Biên LN', '${_num(s['profitMarginPct']).toStringAsFixed(1)}%'),
        ]),
        const SizedBox(height: 12),
        if (((s['byPayment'] as List?) ?? []).isNotEmpty)
          _card('Theo thanh toán', [
            for (final p in (s['byPayment'] as List))
              if (p is Map)
                _row(
                  p['paymentMethod']?.toString() ?? 'Khác',
                  '${_moneyFmt.format(_num(p['total']))} (${p['count'] ?? 0})',
                ),
          ]),
        if (((s['byPayment'] as List?) ?? []).isNotEmpty) const SizedBox(height: 12),
        if (((s['byDay'] as List?) ?? []).isNotEmpty)
          _card('Theo ngày', [
            // Ngày gần nhất lên đầu, tối đa 31 ngày — trước đây lấy 14 ngày ĐẦU kỳ (tháng này chỉ thấy 1–14).
            if ((s['byDay'] as List).length > 31) _row('Hiện 31 ngày gần nhất', ''),
            for (final d in (s['byDay'] as List).reversed.take(31))
              if (d is Map)
                _row(
                  _fmtDay(d['date']),
                  '${_moneyFmt.format(_num(d['total']))} (${d['count'] ?? 0} đơn)',
                ),
          ]),
        if (((s['byDay'] as List?) ?? []).isNotEmpty) const SizedBox(height: 12),
        if (((s['topEmployees'] as List?) ?? []).isNotEmpty)
          _card('Top nhân viên', [
            for (final e in (s['topEmployees'] as List).take(10))
              if (e is Map)
                _row(
                  ((e['displayName'] ?? e['soldBy'])?.toString().trim().isNotEmpty == true)
                      ? (e['displayName'] ?? e['soldBy']).toString()
                      : '—',
                  '${_moneyFmt.format(_num(e['revenue']))} (${e['orderCount'] ?? 0})',
                ),
          ]),
        if (((s['topEmployees'] as List?) ?? []).isNotEmpty) const SizedBox(height: 12),
        if (topProducts.isNotEmpty)
          _card('Top hàng bán', [
            for (final p in topProducts)
              if (p is Map)
                _row(
                  p['productName']?.toString() ?? '',
                  '${_moneyFmt.format(_num(p['revenue']))} (${p['qty']})',
                ),
          ]),
      ],
    );
  }



  Timer? _stockDebounce;

  void _onStockSearch(String _, VoidCallback reload) {
    _stockDebounce?.cancel();
    _stockDebounce = Timer(const Duration(milliseconds: 400), reload);
  }

  /// Tồn kho / Lô HSD mở riêng: nút xuất nằm trên thanh tiêu đề, không lặp ở hàng lọc.
  bool get _exportInHeader => widget.lockTab && widget.initialTab != 0;

  Widget _reportHeader(bool canExport) {
    final stock = widget.initialTab == 1;
    Widget action(String tip, IconData icon, VoidCallback? onTap) => IconButton(
          tooltip: tr(tip),
          icon: Icon(icon, color: SboxColors.slate600, size: 22),
          onPressed: onTap,
        );
    final bar = Material(
      color: Colors.white,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: 56,
          child: Row(children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, color: Color(0xFF2B3437)),
              onPressed: () => Navigator.maybePop(context),
            ),
            Expanded(
              child: Text(
                tr(stock ? 'Tồn kho' : 'Hàng sắp hết hạn'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2B3437),
                  letterSpacing: -0.3,
                ),
              ),
            ),
            if (canExport || !stock) ...[
              action('Xuất PNG', Icons.image_outlined, () => PosReportExport.png(
                    context: context,
                    key: stock ? _stockPngKey : _lotPngKey,
                    filePrefix: stock ? 'POS_TonKho' : 'POS_LoHSD',
                  )),
              action('Xuất Excel', Icons.file_download_outlined,
                  _exporting ? null : (stock ? _exportStock : _exportLots)),
            ],
            const SizedBox(width: 8),
          ]),
        ),
        const Divider(height: 1, color: SboxColors.slate200),
      ]),
    );
    return posNeedsTopSafeArea(context)
        ? withFallbackTopInset(context, SafeArea(bottom: false, child: bar))
        : withFallbackTopInset(context, bar);
  }

  Widget _exportButtons({required VoidCallback? onExcel, required VoidCallback onPng}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SboxButton.secondary(label: 'Excel', icon: Icons.download_outlined, onPressed: onExcel),
          const SizedBox(width: SboxSpace.sm),
          SboxButton.secondary(label: 'PNG', icon: Icons.image_outlined, onPressed: onPng),
        ],
      );

  Widget _reportPager({required int page, required int pages, required int total, required String label, required ValueChanged<int> onPage}) {
    if (pages <= 1) return const SizedBox.shrink();
    if (posUseMobileList(context)) {
      return PosMobilePager(total: total, page: page, pageSize: _stockPageSize, label: label, onPageChanged: onPage);
    }
    return SboxPager(page: page, pageSize: _stockPageSize, total: total, onPage: onPage);
  }

  /// Tồn kho: một hàng lọc kiểu HRM (tìm · tình trạng · Excel/PNG), số liệu + bảng — không còn nút «Lọc» và hàng chip tổng lặp số liệu.
  Widget _buildStockTab(bool canExport) {
    final totalPages = (_stockTotal / _stockPageSize).ceil().clamp(1, 9999);
    final mobile = posUseMobileList(context);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(mobile ? 12 : 16, 12, mobile ? 12 : 16, 4),
          child: SboxFilterBar(
            searchHint: 'Tìm hàng hóa',
            searchController: _stockSearchCtrl,
            onSearch: (v) => _onStockSearch(v, () => _loadStock()),
            filters: [
              SboxFilterChip<String>(
                label: 'Tình trạng',
                value: _stockFilter ?? 'all',
                options: const {'all': 'Tất cả', 'BelowMin': 'Dưới tối thiểu', 'OutOfStock': 'Hết hàng', 'AboveMax': 'Vượt tối đa'},
                onChanged: (v) {
                  setState(() => _stockFilter = v == 'all' ? null : v);
                  _loadStock();
                },
              ),
            ],
            actions: [
              if (canExport && !_exportInHeader)
                _exportButtons(
                  onExcel: _exporting ? null : _exportStock,
                  onPng: () => PosReportExport.png(context: context, key: _stockPngKey, filePrefix: 'POS_TonKho'),
                ),
            ],
          ),
        ),
        Expanded(
          child: _loadingStock && _stockSummary == null && _stockProducts.isEmpty
              ? const Center(child: CircularProgressIndicator(color: _kiotBlue))
              : _stockError != null && _stockSummary == null
                  ? Center(child: _errorBox(_stockError!, () => _loadStock(page: _stockPage)))
              : RepaintBoundary(
                  key: _stockPngKey,
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(mobile ? 8 : 12, 8, mobile ? 8 : 12, 16),
                    children: [
                      // Đang tải lại (gõ tìm / đổi lọc / đổi trang): giữ bảng cũ + thanh tiến trình mảnh.
                      SizedBox(height: 2, child: _loadingStock ? const LinearProgressIndicator(color: _kiotBlue, minHeight: 2) : null),
                      _stockInsight(),
                      SboxCard(
                        padding: EdgeInsets.zero,
                        child: SboxDataTable<Map<String, dynamic>>(
                          rows: _stockProducts.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
                          paginate: false,
                          emptyTitle: _stockError ?? 'Không có hàng trong bộ lọc',
                          columns: [
                            SboxColumn(
                              label: 'Hàng hóa',
                              primary: true,
                              flex: 3,
                              minWidth: 220,
                              cell: (p) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                                Text('${p['name'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: SboxType.bodyStyle().copyWith(fontWeight: SboxType.semibold)),
                                Text('${p['productCode'] ?? ''}', style: SboxType.smallStyle(SboxColors.textMuted)),
                              ]),
                            ),
                            SboxColumn(
                              label: 'Tồn',
                              numeric: true,
                              minWidth: 90,
                              cell: (p) {
                                final q = _num(p['onHandQty']);
                                return Text(_fq(q),
                                    textAlign: TextAlign.right,
                                    style: q <= 0 ? SboxType.bodyStyle(SboxColors.dangerText) : SboxType.bodyStyle());
                              },
                              sortValue: (p) => _num(p['onHandQty']),
                            ),
                            SboxColumn(label: 'Giá trị tồn', numeric: true, minWidth: 130,
                                text: (p) => SboxFmt.money(_num(p['stockValue'])), sortValue: (p) => _num(p['stockValue'])),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        _reportPager(page: _stockPage, pages: totalPages, total: _stockTotal, label: 'SKU', onPage: (p) => _loadStock(page: p)),
      ],
    );
  }

  Widget _stockInsight() {
    final sm = _stockSummary ?? const <String, dynamic>{};
    final skus = _num(sm['totalSkus']);
    final out = _num(sm['outOfStock']);
    final below = _num(sm['belowMin']);
    final above = _num(sm['aboveMax']);
    final ok = sm.containsKey('okCount')
        ? _num(sm['okCount'])
        : (skus - out - below - above).clamp(0, double.infinity).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      child: SboxInsightPanel(
        kpis: [
          SboxKpi(label: 'Giá trị tồn kho', value: SboxFmt.money(_num(sm['inventoryValue'])), icon: Icons.warehouse_outlined),
          SboxKpi(label: 'Mặt hàng (SKU)', value: SboxFmt.number(skus), icon: Icons.category_outlined, tone: SboxTone.violet,
              note: 'Tổng tồn ${_fq(_num(sm['totalQty']))}'),
          SboxKpi(label: 'Hết hàng', value: SboxFmt.number(out), icon: Icons.remove_shopping_cart_outlined, tone: SboxTone.danger),
          SboxKpi(label: 'Dưới tồn tối thiểu', value: SboxFmt.number(below), icon: Icons.inventory_outlined, tone: SboxTone.warning, note: 'Cần nhập thêm'),
        ],
        charts: [
          SboxChartCard(
            title: 'Tình trạng tồn kho',
            child: SboxDonutChart(
              valueFormat: (v) => '${SboxFmt.number(v)} mã',
              centerValue: SboxFmt.number(skus),
              centerLabel: 'mặt hàng',
              slices: [
                // «Vượt tối đa» tách riêng — trước đây gộp vào «Đủ hàng».
                SboxSlice('Đủ hàng', ok, color: SboxColors.success),
                SboxSlice('Dưới tối thiểu', below, color: SboxColors.warning),
                SboxSlice('Hết hàng', out, color: SboxColors.danger),
                SboxSlice('Vượt tối đa', above, color: SboxColors.violet),
              ],
            ),
          ),
          SboxChartCard(
            title: 'Giá trị tồn lớn nhất',
            subtitle: 'Trong trang đang xem',
            child: SboxRankList(
              color: SboxColors.violet,
              items: [
                for (final p in _stockProducts)
                  SboxSlice(p['name']?.toString() ?? '—', _num(p['stockValue']), caption: 'Tồn ${_fq(_num(p['onHandQty']))}'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lotInsight() {
    final sm = _lotSummary ?? const <String, dynamic>{};
    final active = _num(sm['activeLotCount']);
    final soon = _num(sm['expiringSoonLotCount']);
    final expired = _num(sm['expiredLotCount']);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      child: SboxInsightPanel(
        kpis: [
          SboxKpi(label: 'Giá trị hàng theo lô', value: SboxFmt.money(_num(sm['lotInventoryValue'])), icon: Icons.inventory_2_outlined),
          SboxKpi(label: 'Lô đang còn hàng', value: SboxFmt.number(active), icon: Icons.layers_outlined, tone: SboxTone.violet,
              note: 'SL ${SboxFmt.number(_num(sm['totalLotQty']))}'),
          SboxKpi(label: 'Sắp hết hạn', value: SboxFmt.number(soon), icon: Icons.event_busy_outlined, tone: SboxTone.warning, note: 'Ưu tiên bán trước'),
          SboxKpi(label: 'Đã hết hạn', value: SboxFmt.number(expired), icon: Icons.dangerous_outlined, tone: SboxTone.danger, note: 'Cần hủy / xử lý'),
        ],
        charts: [
          SboxChartCard(
            title: 'Tình trạng hạn dùng',
            child: SboxDonutChart(
              valueFormat: (v) => '${SboxFmt.number(v)} lô',
              centerValue: SboxFmt.number(active),
              centerLabel: 'lô',
              slices: [
                SboxSlice('Còn hạn', (active - soon - expired - _num(sm['noExpiryLotCount'])).clamp(0, double.infinity).toDouble(),
                    color: SboxColors.success),
                SboxSlice('Sắp hết hạn', soon, color: SboxColors.warning),
                SboxSlice('Đã hết hạn', expired, color: SboxColors.danger),
                SboxSlice('Không ghi HSD', _num(sm['noExpiryLotCount']), color: SboxColors.slate400),
              ],
            ),
          ),
          SboxChartCard(
            title: 'Lô rủi ro giá trị lớn',
            subtitle: 'Sắp hết / đã hết hạn trong trang',
            child: SboxRankList(
              color: SboxColors.danger,
              items: [
                for (final l in _lotItems)
                  if ('${l['status']}' == 'expired' || '${l['status']}' == 'expiring')
                    SboxSlice('${l['productName'] ?? ''}${(l['lotNo'] ?? '').toString().isEmpty ? '' : ' · ${l['lotNo']}'}',
                        _num(l['stockValue'] ?? l['StockValue']),
                        caption: '${l['daysUntilExpiry'] ?? ''} ngày'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Hạn dùng theo lô: cùng khuôn với Tồn kho.
  Widget _buildLotsTab() {
    final totalPages = (_lotTotal / _stockPageSize).ceil().clamp(1, 9999);
    final mobile = posUseMobileList(context);
    final dateFmt = DateFormat('dd/MM/yyyy', 'vi_VN');

    SboxTone statusTone(String? status) => switch (status) {
          'expired' => SboxTone.danger,
          'expiring' => SboxTone.warning,
          'noexpiry' => SboxTone.neutral,
          _ => SboxTone.success,
        };

    // Lô không ghi HSD trước đây hiện «Còn hạn».
    String statusLabel(String? status) => _lotStatusLabel(status);

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(mobile ? 12 : 16, 12, mobile ? 12 : 16, 4),
          child: SboxFilterBar(
            searchHint: 'Tìm hàng / mã lô',
            searchController: _lotSearchCtrl,
            onSearch: (v) => _onStockSearch(v, () => _loadLots()),
            filters: [
              SboxFilterChip<String>(
                label: 'Hạn dùng',
                value: _lotFilter ?? 'all',
                options: _lotFilterOptions,
                onChanged: (v) {
                  setState(() => _lotFilter = v == 'all' ? null : v);
                  _loadLots();
                },
              ),
            ],
            actions: [
              if (!_exportInHeader)
              _exportButtons(
                onExcel: _exporting ? null : _exportLots,
                onPng: () => PosReportExport.png(context: context, key: _lotPngKey, filePrefix: 'POS_LoHSD'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingLots && _lotSummary == null && _lotItems.isEmpty
              ? const Center(child: CircularProgressIndicator(color: _kiotBlue))
              : _lotError != null && _lotSummary == null
                  ? Center(child: _errorBox(_lotError!, () => _loadLots(page: _lotPage)))
              : RepaintBoundary(
                  key: _lotPngKey,
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(mobile ? 8 : 12, 8, mobile ? 8 : 12, 16),
                    children: [
                      // Đang tải lại (gõ tìm / đổi lọc / đổi trang): giữ bảng cũ + thanh tiến trình mảnh.
                      SizedBox(height: 2, child: _loadingLots ? const LinearProgressIndicator(color: _kiotBlue, minHeight: 2) : null),
                      _lotInsight(),
                      SboxCard(
                        padding: EdgeInsets.zero,
                        child: SboxDataTable<Map<String, dynamic>>(
                          rows: _lotItems.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
                          paginate: false,
                          emptyTitle: _lotError ?? 'Chưa có lô hàng theo dõi hạn dùng',
                          columns: [
                            SboxColumn(
                              label: 'Hàng / lô',
                              primary: true,
                              flex: 3,
                              minWidth: 220,
                              cell: (l) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                                Text('${l['productName'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: SboxType.bodyStyle().copyWith(fontWeight: SboxType.semibold)),
                                if ('${l['lotNo'] ?? ''}'.isNotEmpty)
                                  Text(tr('Lô ${l['lotNo']}'), style: SboxType.smallStyle(SboxColors.textMuted)),
                              ]),
                            ),
                            SboxColumn(
                              label: 'HSD',
                              minWidth: 110,
                              text: (l) {
                                final raw = l['expiryDate'] ?? l['ExpiryDate'];
                                final d = raw == null ? null : DateTime.tryParse('$raw')?.toLocal();
                                return d == null ? '—' : dateFmt.format(d);
                              },
                            ),
                            SboxColumn(label: 'Còn (ngày)', numeric: true, minWidth: 90, hideOnMobile: true,
                                text: (l) => '${l['daysUntilExpiry'] ?? l['DaysUntilExpiry'] ?? '—'}'),
                            SboxColumn(label: 'SL', numeric: true, minWidth: 80,
                                text: (l) => _fq(_num(l['qtyOnHand'] ?? l['QtyOnHand']))),
                            SboxColumn(label: 'Giá trị', numeric: true, minWidth: 120,
                                text: (l) => SboxFmt.money(_num(l['stockValue'] ?? l['StockValue']))),
                            SboxColumn(
                              label: 'Trạng thái',
                              minWidth: 110,
                              cell: (l) => Align(
                                alignment: Alignment.centerLeft,
                                child: SboxStatusChip(label: statusLabel('${l['status']}'), tone: statusTone('${l['status']}')),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        _reportPager(page: _lotPage, pages: totalPages, total: _lotTotal, label: 'Lô', onPage: (p) => _loadLots(page: p)),
      ],
    );
  }

  /// Lỗi tải: thông báo + «Thử lại» thay vì màn trống như «không có dữ liệu».
  Widget _errorBox(String message, VoidCallback onRetry) => Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(tr(message), textAlign: TextAlign.center, style: SboxType.bodyStyle(SboxColors.dangerText)),
        ),
        const SizedBox(height: SboxSpace.sm),
        SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh, onPressed: onRetry),
      ]);

  String _fmtDay(dynamic v) {
    final d = v is DateTime ? v : DateTime.tryParse('$v');
    if (d == null) return '$v';
    return DateFormat('dd/MM').format(d);
  }

  Widget _card(String title, List<Widget> children) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(child: Text(tr(label))),
            Text(tr(value), style: const TextStyle(fontWeight: FontWeight.w500)),
          ],
        ),
      );

}
