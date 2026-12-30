import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../widgets/hrm_page_chrome.dart';

import '../../l10n/app_tr.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/report_screen_helpers.dart' show ClientExcelExport, ClientPngExport;
import '../../widgets/page_top_actions.dart' show HrmTopBarAction, RegisterPageTopActions;
import '../../widgets/notification_overlay.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../widgets/pos/pos_party_debt_detail_page.dart';
import '../../widgets/reports/report_breakdown_sheet.dart';

class PosCustomerDebtReportScreen extends StatefulWidget {
  const PosCustomerDebtReportScreen({super.key});

  @override
  State<PosCustomerDebtReportScreen> createState() =>
      _PosCustomerDebtReportScreenState();
}

class _PosCustomerDebtReportScreenState extends State<PosCustomerDebtReportScreen> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  double _sumDebt = 0;
  double _sum0 = 0;
  double _sum31 = 0;
  double _sum61 = 0;
  double _sum90 = 0;
  /// Nợ đầu kỳ / điều chỉnh không gắn đơn — không có tuổi nợ.
  double _sumOther = 0;
  int _totalCustomers = 0;
  bool _includeZero = false;
  List<Map<String, dynamic>> _items = [];
  String? _error;
  /// Gõ tìm / đổi lọc liên tục: chỉ nhận kết quả của lần tải mới nhất.
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() => _loading = true);
    final res = await _api.getPosCustomerDebtReport(
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      includeZeroDebt: _includeZero,
    );
    if (!mounted || seq != _seq) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = Map<String, dynamic>.from(res['data'] as Map);
      setState(() {
        _error = null;
        _sumDebt = _n(data['sumDebt']);
        _sum0 = _n(data['sumDebt0To30']);
        _sum31 = _n(data['sumDebt31To60']);
        _sum61 = _n(data['sumDebt61To90']);
        _sum90 = _n(data['sumDebtOver90']);
        _sumOther = _n(data['sumDebtOther']);
        // «Khách còn nợ» = khách nợ > 0 (bật «Gồm khách nợ 0» trước đây đếm cả khách nợ 0 / trả dư).
        _totalCustomers = _n(data['debtorCount'] ?? data['totalCustomers']).toInt();
        _items = (data['items'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } else {
      // Lỗi: không giữ số của bộ lọc cũ dưới bộ lọc mới.
      setState(() {
        _loading = false;
        _error = res['message']?.toString() ?? 'Không tải được báo cáo';
        _items = [];
        _sumDebt = _sum0 = _sum31 = _sum61 = _sum90 = _sumOther = 0;
        _totalCustomers = 0;
      });
      NotificationOverlayManager().showError(
        title: 'Không tải được báo cáo công nợ',
        message: _error!,
      );
    }
  }

  double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  Timer? _debounce;

  // ── Xuất Excel / PNG: đúng bảng khách hàng đang hiển thị (sau lọc) ──

  static const _exportHeaders = [
    'STT',
    'Mã KH',
    'Khách hàng',
    'Điện thoại',
    'Nợ hiện tại (đ)',
    '0–30 ngày',
    '31–60 ngày',
    '61–90 ngày',
    '> 90 ngày',
    'Đầu kỳ / ĐC',
  ];

  List<List<dynamic>> _exportRows() => [
        for (var i = 0; i < _items.length; i++)
          [
            i + 1,
            '${_items[i]['customerCode'] ?? ''}',
            '${_items[i]['name'] ?? ''}',
            '${_items[i]['phone'] ?? ''}',
            _n(_items[i]['currentDebt']),
            _n(_items[i]['debt0To30']),
            _n(_items[i]['debt31To60']),
            _n(_items[i]['debt61To90']),
            _n(_items[i]['debtOver90']),
            _n(_items[i]['debtOther']),
          ],
      ];

  String get _exportPeriod => 'Đến ngày ${DateFormat('dd/MM/yyyy').format(DateTime.now())}';

  String get _exportFilter => [
        _includeZero ? 'Gồm khách nợ 0' : 'Khách còn nợ',
        if (_searchCtrl.text.trim().isNotEmpty) 'Tìm: ${_searchCtrl.text.trim()}',
      ].join(' · ');

  List<String> _exportSummary() => [
        'Tổng nợ phải thu: ${SboxFmt.money(_sumDebt)}',
        'Khách còn nợ: ${SboxFmt.number(_totalCustomers)}',
        'Nợ 0–30 ngày: ${SboxFmt.money(_sum0)}',
        'Nợ 31–60 ngày: ${SboxFmt.money(_sum31)}',
        'Nợ 61–90 ngày: ${SboxFmt.money(_sum61)}',
        'Quá 90 ngày: ${SboxFmt.money(_sum90)}',
        'Đầu kỳ / ĐC: ${SboxFmt.money(_sumOther)}',
      ];

  Future<void> _export({bool png = false}) async {
    const title = 'Công nợ khách hàng';
    const prefix = 'CongNoKhachHang';
    final rows = _exportRows();
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: title,
        filePrefix: prefix,
        headers: _exportHeaders,
        rows: rows,
        periodLabel: _exportPeriod,
        summaryLines: _exportSummary(),
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: title,
      sheetName: 'Cong no KH',
      filePrefix: prefix,
      headers: _exportHeaders,
      rows: rows,
      periodLabel: _exportPeriod,
      filterLabel: _exportFilter,
      summaryLines: _exportSummary(),
    );
  }

  void _openDetail(Map<String, dynamic> r) => unawaited(showPosPartyDebtDetail(context,
      isCustomer: true,
      id: '${r['id'] ?? ''}',
      name: '${r['name'] ?? ''}',
      phone: r['phone']?.toString(),
      debt: _n(r['currentDebt'])));

  static const _agingKeys = ['debt0To30', 'debt31To60', 'debt61To90', 'debtOver90', 'debtOther'];
  static const _agingLabels = ['0–30 ngày', '31–60 ngày', '61–90 ngày', '> 90 ngày', 'Đầu kỳ / ĐC'];

  /// Bấm thẻ số liệu → từng khách làm nên con số (cùng danh sách máy chủ cộng ra tổng); bấm khách → chi tiết nợ.
  void _debtSheet(String title, String key, {String Function(Map<String, dynamic> r)? captionOf}) {
    final rows = [
      for (final r in _items)
        if (_n(r[key]) != 0)
          ReportBreakdownRow(
            label: '${r['name'] ?? '—'}',
            value: _n(r[key]),
            caption: captionOf?.call(r) ?? (r['phone'] == null ? null : '${r['phone']}'),
            onTap: () => _openDetail(r),
          ),
    ]..sort((a, b) => b.value.compareTo(a.value));
    unawaited(showReportBreakdownSheet(
      context,
      title: title,
      subtitle: _exportFilter,
      rows: rows,
      valueFormat: SboxFmt.money,
      emptyText: 'Không có khách còn nợ',
    ));
  }

  void _agingSheet(int i) => _debtSheet('Nợ ${_agingLabels[i]}', _agingKeys[i],
      captionOf: (r) => 'Tổng nợ ${SboxFmt.money(_n(r['currentDebt']))}');

  List<Widget> _exportActions() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    // Báo cáo công nợ thuộc quyền «PosReportDebt» (giữ quyền bán hàng cũ để không mất nút của ai đang dùng).
    if (!perm.canExport('PosReportDebt') && !perm.canExport('PosSalesReport')) return const [];
    final canRun = !_loading && _error == null && _items.isNotEmpty;
    return [
      HrmTopBarAction(
        icon: Icons.image_outlined,
        label: 'Xuất ảnh PNG',
        onPressed: canRun ? () => _export(png: true) : null,
        pinOnMobile: false,
      ),
      HrmTopBarAction(
        icon: Icons.table_chart_outlined,
        label: 'Xuất Excel',
        onPressed: canRun ? _export : null,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final pushed = HrmPageChrome.isPushedOverShell(context);
    final exportActions = _exportActions();
    // Nợ âm (khách trả dư) vẫn hiện số — trước đây mọi số ≤ 0 thành «—».
    Widget money(double v, {bool strong = false, Color? color}) => Text(
          v != 0 ? SboxFmt.money(v) : '—',
          textAlign: TextAlign.right,
          style: (v <= 0
                  ? SboxType.bodyStyle(SboxColors.textMuted)
                  : (color != null ? SboxType.bodyStyle(color) : SboxType.bodyStyle()))
              .copyWith(fontWeight: strong ? SboxType.semibold : null),
        );
    // Trong khung chính: nút đẩy lên thanh trên qua RegisterPageTopActions.
    // Mở route riêng: nút nằm trong AppBar (shellAwareAppBar tự đẩy lên khung nếu có).
    return RegisterPageTopActions(
      actions: pushed ? const [] : exportActions,
      child: Scaffold(
      backgroundColor: SboxColors.page,
      // Mở từ «Nhiều hơn» / Báo cáo (route riêng): cần tiêu đề + nút quay lại.
      appBar: pushed
          ? shellAwareAppBar(
              context,
              AppBar(
                title: Text(tr('Công nợ khách hàng')),
                backgroundColor: SboxColors.appBarBg(Colors.white),
                foregroundColor: SboxColors.appBarFg(SboxColors.text),
                surfaceTintColor: Colors.white,
                elevation: 0.5,
                actions: exportActions,
              ),
            )
          : null,
      body: SboxReportLayout(
        onRefresh: _load,
        filters: SboxFilterBar(
          searchHint: 'Tìm khách hàng',
          searchController: _searchCtrl,
          onSearch: (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 400), _load);
          },
          filters: [
            SboxFilterChip<bool>(
              label: 'Hiển thị',
              value: _includeZero,
              options: const {false: 'Khách còn nợ', true: 'Gồm khách nợ 0'},
              onChanged: (v) {
                setState(() => _includeZero = v);
                _load();
              },
            ),
          ],
        ),
        kpis: [
          SboxKpi(label: 'Tổng nợ phải thu', value: SboxFmt.money(_sumDebt), icon: Icons.account_balance_wallet_outlined, tone: SboxTone.danger,
              onTap: () => _debtSheet('Tổng nợ phải thu', 'currentDebt')),
          SboxKpi(label: 'Khách còn nợ', value: SboxFmt.number(_totalCustomers), icon: Icons.people_outline, tone: SboxTone.violet,
              onTap: () => _debtSheet('Khách còn nợ', 'currentDebt')),
          SboxKpi(label: 'Nợ 0–30 ngày', value: SboxFmt.money(_sum0), icon: Icons.schedule_outlined, tone: SboxTone.success,
              onTap: () => _agingSheet(0)),
          SboxKpi(label: 'Quá 90 ngày', value: SboxFmt.money(_sum90), icon: Icons.warning_amber_rounded, tone: SboxTone.warning, note: 'Cần thu hồi gấp',
              onTap: () => _agingSheet(3)),
        ],
        charts: [
          SboxChartCard(
            title: 'Tuổi nợ khách hàng',
            child: SboxBarChart(
              labels: [for (final x in _agingLabels) tr(x)],
              onTapIndex: _agingSheet,
              series: [
                SboxSeries(name: 'Khách nợ', color: SboxColors.danger, values: [_sum0, _sum31, _sum61, _sum90, _sumOther]),
              ],
            ),
          ),
          SboxChartCard(
            title: 'Khách nợ nhiều nhất',
            onMore: () => _debtSheet('Khách nợ nhiều nhất', 'currentDebt'),
            child: SboxRankList(
              onTap: (s) {
                final r = _items.where((e) => (e['name']?.toString() ?? '—') == s.label).firstOrNull;
                if (r != null) _openDetail(r);
              },
              color: SboxColors.danger,
              items: [for (final r in _items) SboxSlice(r['name']?.toString() ?? '—', _n(r['currentDebt']))],
            ),
          ),
        ],
        table: SboxCard(
          padding: EdgeInsets.zero,
          child: SboxDataTable<Map<String, dynamic>>(
            loading: _loading,
            rows: _items,
            pageSize: 50,
            onRowTap: _openDetail,
            emptyTitle: _error ?? 'Không có khách còn nợ',
            emptyAction: _error == null ? null : SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh, onPressed: _load),
            columns: [
              SboxColumn(
                label: 'Khách hàng',
                primary: true,
                flex: 3,
                minWidth: 200,
                cell: (r) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text('${r['name'] ?? '—'}', maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: SboxType.bodyStyle().copyWith(fontWeight: SboxType.semibold)),
                  if (r['phone'] != null) Text('${r['phone']}', style: SboxType.smallStyle(SboxColors.textMuted)),
                ]),
              ),
              SboxColumn(label: 'Nợ hiện tại', numeric: true, minWidth: 130,
                  cell: (r) => money(_n(r['currentDebt']), strong: true, color: SboxColors.dangerText), sortValue: (r) => _n(r['currentDebt'])),
              SboxColumn(label: '0–30 ngày', numeric: true, minWidth: 110, hideOnMobile: true, cell: (r) => money(_n(r['debt0To30']))),
              SboxColumn(label: '31–60 ngày', numeric: true, minWidth: 110, hideOnMobile: true, cell: (r) => money(_n(r['debt31To60']))),
              SboxColumn(label: '61–90 ngày', numeric: true, minWidth: 110, hideOnMobile: true, cell: (r) => money(_n(r['debt61To90']))),
              SboxColumn(label: '> 90 ngày', numeric: true, minWidth: 110,
                  cell: (r) => money(_n(r['debtOver90']), color: SboxColors.dangerText), sortValue: (r) => _n(r['debtOver90'])),
              SboxColumn(label: 'Đầu kỳ / ĐC', numeric: true, minWidth: 110, hideOnMobile: true, cell: (r) => money(_n(r['debtOther']))),
            ],
          ),
        ),
      ),
    ),
    );
  }
}
