import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/report_screen_helpers.dart' show ClientExcelExport, ClientPngExport;
import '../../widgets/page_top_actions.dart' show HrmTopBarAction, RegisterPageTopActions;
import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_basics.dart' show SboxTone;
import '../../widgets/sbox/sbox_charts.dart';
import '../../widgets/sbox/sbox_report.dart';
import '../../widgets/sbox/sbox_table.dart';
import '../../widgets/reports/report_breakdown_sheet.dart';
import 'branch_detail_screen.dart';
import 'branch_ops_ui.dart';

/// Báo cáo so sánh các chi nhánh: doanh thu, lãi gộp, chi phí, lương, lãi ròng, tồn kho, nhân sự.
class BranchReportScreen extends StatefulWidget {
  const BranchReportScreen({super.key});

  @override
  State<BranchReportScreen> createState() => _BranchReportScreenState();
}

class _BranchReportScreenState extends State<BranchReportScreen> {
  BranchPeriod _period = BranchPeriod.thisMonth();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = const {};
  /// Lượt tải mới nhất — đổi kỳ khi lượt trước chưa xong thì kết quả cũ về sau không đè số kỳ mới.
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiService().getBranchCompare(_period.from, _period.to);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      if (r['isSuccess'] == true && r['data'] is Map) {
        _data = Map<String, dynamic>.from(r['data'] as Map);
      } else {
        // Bỏ số kỳ trước — giữ lại thì bảng chi tiết / xuất file ra số kỳ cũ dưới nhãn kỳ mới.
        _data = const {};
        _error = r['message']?.toString() ?? 'Không tải được báo cáo';
      }
    });
  }

  List<Map<String, dynamic>> get _rows =>
      [for (final b in (_data['branches'] as List? ?? const [])) Map<String, dynamic>.from(b as Map)];

  Map<String, dynamic> get _totals => Map<String, dynamic>.from((_data['totals'] as Map?) ?? const {});

  // ── Xuất Excel / PNG: bảng «So sánh chi nhánh» (dữ liệu chính của báo cáo) ──

  static const _exportHeaders = [
    'STT',
    'Chi nhánh',
    'Doanh thu (đ)',
    'Đơn',
    'TB / đơn',
    'Lãi gộp',
    '% LG',
    'Chi phí',
    'Lương',
    'Phụ thu + phí GH',
    'Cước hãng',
    'Khấu hao',
    'Cọc khách bỏ',
    'Thu khác',
    'Lãi ròng',
    'Tồn kho',
    'NV',
  ];

  /// Một dòng xuất (chi nhánh hoặc dòng tổng) — cùng thứ tự với [_exportHeaders].
  /// Có cột «Thu khác» để các cột cộng trừ ra đúng «Lãi ròng» (trước đây thiếu → file không tự đối chiếu được).
  static List<dynamic> _exportRow(dynamic stt, String name, Map<String, dynamic> r) => [
        stt,
        name,
        bNum(r['revenue']),
        bNum(r['orders']),
        bNum(r['avgOrder']),
        bNum(r['grossProfit']),
        double.parse(bNum(r['grossMarginPct']).toStringAsFixed(1)),
        bNum(r['expenses']),
        bNum(r['payroll']),
        bNum(r['surchargeIncome']) + bNum(r['deliveryFeeIncome']),
        bNum(r['carrierCost']),
        bNum(r['depreciation']),
        bNum(r['forfeitedDeposits']),
        bNum(r['otherIncome']),
        bNum(r['netProfit']),
        bNum(r['stockValue']),
        bNum(r['employees']),
      ];

  List<List<dynamic>> _exportRows() {
    final rows = _rows;
    return [
      for (var i = 0; i < rows.length; i++)
        _exportRow(i + 1, '${rows[i]['name'] ?? ''}${rows[i]['isHeadquarter'] == true ? ' (Trụ sở)' : ''}', rows[i]),
      // Dòng tổng = số trên các thẻ (máy chủ cộng sẵn, % LG tính lại trên tổng).
      if (rows.length > 1) _exportRow('', 'TỔNG CỘNG', _totals),
    ];
  }

  List<String> _exportSummary() {
    final t = _totals;
    return [
      'Doanh thu: ${bMoney(bNum(t['revenue']))} · ${bQty(t['orders'])} đơn · TB ${bMoney(bNum(t['avgOrder']))}',
      'Lãi gộp: ${bMoney(bNum(t['grossProfit']))} · biên ${bNum(t['grossMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}%',
      'Chi phí: ${bMoney(bNum(t['expenses']))} · lương ${bMoney(bNum(t['payroll']))}'
          ' · cước hãng ${bMoney(bNum(t['carrierCost']))} · khấu hao ${bMoney(bNum(t['depreciation']))}',
      'Lãi ròng: ${bMoney(bNum(t['netProfit']))}',
      'Giá trị tồn kho: ${bMoney(bNum(t['stockValue']))}',
      'Nhân sự: ${bQty(t['employees'])} · ${_rows.length} chi nhánh',
    ];
  }

  Future<void> _export({bool png = false}) async {
    const title = 'Báo cáo chi nhánh';
    const prefix = 'BaoCaoChiNhanh';
    final period = '${_period.label} (${_period.rangeText})';
    final rows = _exportRows();
    if (png) {
      await ClientPngExport.table(
        context: context,
        title: title,
        filePrefix: prefix,
        headers: _exportHeaders,
        rows: rows,
        periodLabel: period,
        summaryLines: _exportSummary(),
      );
      return;
    }
    await ClientExcelExport.export(
      context: context,
      title: title,
      sheetName: 'Chi nhanh',
      filePrefix: prefix,
      headers: _exportHeaders,
      rows: rows,
      periodLabel: period,
      summaryLines: _exportSummary(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canExport = Provider.of<PermissionProvider>(context, listen: false).canExport('PosReportPnl');
    final canRun = !_loading && _error == null && _rows.isNotEmpty;
    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất ảnh PNG',
            onPressed: canRun ? () => _export(png: true) : null,
            pinOnMobile: false,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.table_chart_outlined,
            label: 'Xuất Excel',
            onPressed: canRun ? _export : null,
          ),
      ],
      child: Scaffold(
      backgroundColor: SboxColors.slate50,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
          children: [
            // Điện thoại: thanh trên đã ghi «Báo cáo chi nhánh» — bỏ tiêu đề lặp.
            if (MediaQuery.sizeOf(context).width >= 600) ...[
              Row(children: [
                const Icon(Icons.account_tree_rounded, color: SboxColors.brand600),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(tr('Báo cáo chi nhánh'),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
                ),
              ]),
              const SizedBox(height: 8),
            ],
            BranchPeriodBar(
              value: _period,
              onChanged: (p) {
                setState(() => _period = p);
                _load();
              },
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              BranchBox(
                child: Row(children: [
                  const Icon(Icons.info_outline_rounded, color: SboxColors.warningText),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tr(_error!))),
                ]),
              )
            else ...[
              _kpis(),
              const SizedBox(height: 12),
              _charts(),
              const SizedBox(height: 12),
              _table(),
              const SizedBox(height: 10),
              Text(
                tr('Doanh thu thuần = tổng đơn hoàn tất đã trừ hàng khách trả (chưa VAT), theo giờ cắt ngày như báo cáo Lãi lỗ. '
                    'Lãi gộp = doanh thu thuần − giá vốn thuần. '
                    'Chi phí = phiếu chi không thuộc bán / nhập / trả hàng, không gồm chi lương và chi ứng lương. '
                    'Lương = lương gộp các phiếu lương đã chốt của nhân viên thuộc chi nhánh, chia theo số ngày của tháng nằm trong kỳ. '
                    'Phụ thu, phí giao hàng thu khách trừ cước hãng tính (đơn hoàn vẫn mất cước). '
                    'Khấu hao = tài sản có tỷ lệ khấu hao, theo nhân viên đang giữ (chưa giao tính cho trụ sở); '
                    'phiếu chi danh mục «Mua tài sản» không tính chi phí. Cọc khách bỏ = cọc khách hủy / không đến. '
                    'Lãi ròng = lãi gộp + phụ thu, phí GH − cước hãng − khấu hao + cọc khách bỏ + thu khác − chi phí − lương.'),
                style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500, height: 1.4),
              ),
            ],
          ],
        ),
      ),
    ),
    );
  }

  void _openBranch(Map<String, dynamic> r) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => BranchDetailScreen(
          branchId: r['branchId'].toString(),
          branchName: r['name']?.toString() ?? '',
          initialPeriod: _period,
        ),
      ));

  static double _costOf(Map<String, dynamic> r) =>
      bNum(r['expenses']) + bNum(r['payroll']) + bNum(r['carrierCost']) + bNum(r['depreciation']);

  /// Bấm thẻ số liệu → con số đó chia theo từng chi nhánh (tổng các dòng = số trên thẻ); bấm dòng → chi tiết chi nhánh.
  void _branchSheet(
    String title,
    double Function(Map<String, dynamic> r) valueOf, {
    String Function(Map<String, dynamic> r)? captionOf,
    String Function(num v)? format,
  }) {
    final rows = [
      for (final r in _rows)
        ReportBreakdownRow(
          label: '${r['name'] ?? '—'}${r['isHeadquarter'] == true ? ' (${tr('Trụ sở')})' : ''}',
          value: valueOf(r),
          caption: captionOf?.call(r),
          onTap: () => _openBranch(r),
        ),
    ]..sort((a, b) => b.value.compareTo(a.value));
    showReportBreakdownSheet(
      context,
      title: title,
      subtitle: '${_period.label} (${_period.rangeText})',
      rows: rows,
      valueFormat: format ?? bMoney,
      emptyText: 'Chưa có chi nhánh',
    );
  }

  Widget _kpis() {
    final t = _totals;
    final net = bNum(t['netProfit']);
    String pct(dynamic v) => '${bNum(v).toStringAsFixed(1).replaceAll('.', ',')}%';
    return SboxKpiStrip(maxColumns: 6, items: [
      SboxKpi(
        label: 'Doanh thu',
        value: bMoneyShort(t['revenue']),
        icon: Icons.payments_outlined,
        tone: SboxTone.brand,
        note: '${bQty(t['orders'])} đơn · TB ${bMoneyShort(t['avgOrder'])}',
        onTap: () => _branchSheet('Doanh thu theo chi nhánh', (r) => bNum(r['revenue']),
            captionOf: (r) => '${bQty(r['orders'])} đơn · TB ${bMoney(bNum(r['avgOrder']))}'),
      ),
      SboxKpi(
        label: 'Lãi gộp',
        value: bMoneyShort(t['grossProfit']),
        icon: Icons.trending_up_rounded,
        tone: SboxTone.success,
        note: 'Biên ${pct(t['grossMarginPct'])}',
        onTap: () => _branchSheet('Lãi gộp theo chi nhánh', (r) => bNum(r['grossProfit']),
            captionOf: (r) => 'Biên ${pct(r['grossMarginPct'])} · DT ${bMoney(bNum(r['revenue']))}'),
      ),
      SboxKpi(
        label: 'Chi phí + lương',
        value: bMoneyShort(bNum(t['expenses']) + bNum(t['payroll']) + bNum(t['carrierCost']) + bNum(t['depreciation'])),
        icon: Icons.receipt_long_outlined,
        tone: SboxTone.warning,
        note: [
          'Lương ${bMoneyShort(t['payroll'])}',
          if (bNum(t['carrierCost']) != 0) 'cước ${bMoneyShort(t['carrierCost'])}',
          if (bNum(t['depreciation']) != 0) 'khấu hao ${bMoneyShort(t['depreciation'])}',
        ].join(' · '),
        onTap: () => _branchSheet('Chi phí + lương theo chi nhánh', _costOf,
            captionOf: (r) => [
                  'Chi phí ${bMoney(bNum(r['expenses']))}',
                  'lương ${bMoney(bNum(r['payroll']))}',
                  if (bNum(r['carrierCost']) != 0) 'cước ${bMoney(bNum(r['carrierCost']))}',
                  if (bNum(r['depreciation']) != 0) 'khấu hao ${bMoney(bNum(r['depreciation']))}',
                ].join(' · ')),
      ),
      SboxKpi(
        label: 'Lãi ròng',
        value: bMoneyShort(net),
        icon: Icons.savings_outlined,
        tone: net >= 0 ? SboxTone.success : SboxTone.danger,
        note: net >= 0 ? 'Có lãi' : 'Đang lỗ',
        onTap: () => _branchSheet('Lãi ròng theo chi nhánh', (r) => bNum(r['netProfit']),
            captionOf: (r) => 'Lãi gộp ${bMoney(bNum(r['grossProfit']))} · chi ${bMoney(_costOf(r))}'),
      ),
      SboxKpi(
        label: 'Giá trị tồn kho',
        value: bMoneyShort(t['stockValue']),
        icon: Icons.inventory_2_outlined,
        tone: SboxTone.violet,
        onTap: () => _branchSheet('Giá trị tồn kho theo chi nhánh', (r) => bNum(r['stockValue'])),
      ),
      SboxKpi(
        label: 'Nhân sự',
        value: bQty(t['employees']),
        icon: Icons.groups_outlined,
        tone: SboxTone.neutral,
        note: '${_rows.length} chi nhánh',
        onTap: () => _branchSheet('Nhân sự theo chi nhánh', (r) => bNum(r['employees']),
            format: (v) => '${bQty(v)} NV'),
      ),
    ]);
  }

  static const _palette = [
    SboxColors.brand500,
    SboxColors.success,
    SboxColors.violet,
    SboxColors.warning,
    SboxColors.danger,
    (SboxColors.isBoss ? SboxColors.brand300 : const Color(0xFF0EA5E9)),
    Color(0xFFF97316),
    (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand300 : Color(0xFF14B8A6)),
  ];

  Widget _charts() {
    final rows = _rows;
    if (rows.isEmpty) return const SizedBox.shrink();
    final names = [for (final r in rows) r['name']?.toString() ?? '—'];
    final daily = Map<String, dynamic>.from((_data['daily'] as Map?) ?? const {});
    final labels = [for (final d in (daily['labels'] as List? ?? const [])) sboxDayLabel(d)];
    final series = [
      for (var i = 0; i < (daily['series'] as List? ?? const []).length; i++)
        SboxSeries(
          name: ((daily['series'] as List)[i] as Map)['name']?.toString() ?? '',
          values: [for (final v in (((daily['series'] as List)[i] as Map)['values'] as List? ?? const [])) bNum(v)],
          color: _palette[i % _palette.length],
        ),
    ];
    return SboxInsightPanel(bottomGap: 0, charts: [
      SboxChartCard(
        title: 'Doanh thu và lãi ròng theo chi nhánh',
        child: SboxBarChart(
          valueFormat: (v) => SboxFmt.money(v),
          onTapIndex: (i) => _openBranch(rows[i]),
          labels: names,
          series: [
            SboxSeries(name: 'Doanh thu', values: [for (final r in rows) bNum(r['revenue'])], color: SboxColors.brand500),
            SboxSeries(name: 'Lãi gộp', values: [for (final r in rows) bNum(r['grossProfit'])], color: SboxColors.success),
            SboxSeries(name: 'Lãi ròng', values: [for (final r in rows) bNum(r['netProfit'])], color: SboxColors.violet),
          ],
        ),
      ),
      SboxChartCard(
        title: 'Tỷ trọng doanh thu',
        child: SboxDonutChart(
          valueFormat: (v) => SboxFmt.money(v),
          slices: [
            for (var i = 0; i < rows.length; i++)
              SboxSlice(names[i], bNum(rows[i]['revenue']), color: _palette[i % _palette.length]),
          ],
        ),
      ),
      if (labels.length > 1 && labels.length <= 62)
        SboxChartCard(
          title: 'Doanh thu theo ngày',
          wide: true,
          child: SboxLineChart(
            area: false,
            valueFormat: (v) => SboxFmt.money(v),
            labels: labels,
            series: series,
          ),
        ),
    ]);
  }

  Widget _table() {
    final rows = _rows;
    Widget money(num v, {Color? color}) => Text(bMoney(v),
        textAlign: TextAlign.right,
        style: TextStyle(fontWeight: FontWeight.w600, color: color ?? SboxColors.slate900, fontSize: 13));
    return BranchBox(
      title: 'So sánh chi nhánh',
      trailing: Text(tr('Bấm một dòng để xem chi tiết'), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: SboxDataTable<Map<String, dynamic>>(
        rows: rows,
        pageSize: 50,
        emptyTitle: 'Chưa có chi nhánh',
        onRowTap: _openBranch,
        columns: [
          SboxColumn(
            label: 'Chi nhánh',
            primary: true,
            minWidth: 160,
            cell: (r) => Row(children: [
              Flexible(
                child: Text(r['name']?.toString() ?? '',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              if (r['isHeadquarter'] == true) ...[
                const SizedBox(width: 6),
                Text(tr('Trụ sở'), style: const TextStyle(fontSize: 11, color: SboxColors.brand600, fontWeight: FontWeight.w700)),
              ],
            ]),
            sortValue: (r) => r['name']?.toString(),
          ),
          SboxColumn(label: 'Doanh thu', numeric: true, minWidth: 120, cell: (r) => money(bNum(r['revenue'])), sortValue: (r) => bNum(r['revenue'])),
          SboxColumn(label: 'Đơn', numeric: true, minWidth: 70, text: (r) => bQty(r['orders']), sortValue: (r) => bNum(r['orders']), hideOnMobile: true),
          SboxColumn(label: 'TB / đơn', numeric: true, minWidth: 100, text: (r) => bMoney(bNum(r['avgOrder'])), hideOnMobile: true),
          SboxColumn(
              label: 'Lãi gộp',
              numeric: true,
              minWidth: 120,
              cell: (r) => money(bNum(r['grossProfit']), color: SboxColors.successText),
              sortValue: (r) => bNum(r['grossProfit'])),
          SboxColumn(
              label: '% LG',
              numeric: true,
              minWidth: 64,
              text: (r) => '${bNum(r['grossMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}%',
              hideOnMobile: true),
          SboxColumn(label: 'Chi phí', numeric: true, minWidth: 110, text: (r) => bMoney(bNum(r['expenses'])), hideOnMobile: true),
          SboxColumn(label: 'Lương', numeric: true, minWidth: 110, text: (r) => bMoney(bNum(r['payroll'])), hideOnMobile: true),
          SboxColumn(
              label: 'Phụ thu + phí GH',
              numeric: true,
              minWidth: 120,
              text: (r) => bMoney(bNum(r['surchargeIncome']) + bNum(r['deliveryFeeIncome'])),
              hideOnMobile: true),
          SboxColumn(label: 'Cước hãng', numeric: true, minWidth: 100, text: (r) => bMoney(bNum(r['carrierCost'])), hideOnMobile: true),
          SboxColumn(label: 'Khấu hao', numeric: true, minWidth: 100, text: (r) => bMoney(bNum(r['depreciation'])), hideOnMobile: true),
          SboxColumn(label: 'Cọc khách bỏ', numeric: true, minWidth: 100, text: (r) => bMoney(bNum(r['forfeitedDeposits'])), hideOnMobile: true),
          SboxColumn(label: 'Thu khác', numeric: true, minWidth: 100, text: (r) => bMoney(bNum(r['otherIncome'])), hideOnMobile: true),
          SboxColumn(
              label: 'Lãi ròng',
              numeric: true,
              minWidth: 120,
              cell: (r) {
                final v = bNum(r['netProfit']);
                return money(v, color: v >= 0 ? SboxColors.successText : SboxColors.dangerText);
              },
              sortValue: (r) => bNum(r['netProfit'])),
          SboxColumn(label: 'Tồn kho', numeric: true, minWidth: 110, text: (r) => bMoney(bNum(r['stockValue'])), hideOnMobile: true),
          SboxColumn(label: 'NV', numeric: true, minWidth: 56, text: (r) => bQty(r['employees']), hideOnMobile: true),
        ],
      ),
    );
  }
}
