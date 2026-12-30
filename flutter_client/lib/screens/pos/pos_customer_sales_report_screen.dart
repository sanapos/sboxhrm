import 'dart:async';

import 'package:flutter/material.dart';
import '../../utils/api_datetime.dart';
import 'package:intl/intl.dart';

import '../../services/api_service.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../utils/pos_report_export.dart';
import '../../utils/pos_report_open.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import '../../widgets/reports/report_drill_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../widgets/sbox/sbox_ui.dart';
/// Doanh thu / lần mua / khách mới theo kỳ.
class PosCustomerSalesReportScreen extends StatefulWidget {
  const PosCustomerSalesReportScreen({super.key});

  @override
  State<PosCustomerSalesReportScreen> createState() =>
      _PosCustomerSalesReportScreenState();
}

class _PosCustomerSalesReportScreenState extends State<PosCustomerSalesReportScreen> {
  final _pngKey = GlobalKey();
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM');
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  /// Đổi kỳ / tìm liên tục: chỉ nhận kết quả của lần tải mới nhất (trước đây lần tải cũ về sau đè số kỳ mới).
  int _seq = 0;
  /// Danh sách trên màn chỉ vẽ tối đa ngần này khách (Excel xuất đủ).
  static const _maxRows = 200;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    // Lấy đủ danh sách khách (tối đa 5000) để Excel / biểu đồ không bị cắt ở 100 khách đầu.
    final res = await _api.getReportJson('/api/pos/reports/customers/sales', query: {
      if (_time.from != null) 'from': _time.from!.toIso8601String(),
      if (_time.to != null) 'to': _time.to!.toIso8601String(),
      if (_searchCtrl.text.trim().isNotEmpty) 'search': _searchCtrl.text.trim(),
      'limit': '5000',
    });
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _data = Map<String, dynamic>.from(res['data'] as Map);
      } else {
        // Lỗi mạng: không giữ số của kỳ cũ dưới nhãn kỳ mới.
        _data = null;
        _error = res['message']?.toString() ?? 'Không tải được báo cáo';
      }
    });
  }

  double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  void _openCustomer(Map<String, dynamic> r) {
    final cid = '${r['customerId'] ?? r['id'] ?? ''}';
    unawaited(PosReportOpen.sales(
      context,
      from: _time.from,
      to: _time.to,
      customerId: cid.isEmpty ? null : cid,
      customerName: r['name']?.toString(),
    ));
  }

  /// Chip → các dòng khách (đã có trên màn) cộng lại ra số chip. [field] = revenue / profit / null (đếm).
  void _drill(
    String title,
    List<Map<String, dynamic>> items, {
    String? field,
    String? note,
    String? chipTotal,
  }) {
    final list = [...items]..sort((a, b) => _n(b[field ?? 'revenue']).compareTo(_n(a[field ?? 'revenue'])));
    final sum = field == null ? 0.0 : list.fold<double>(0, (s, r) => s + _n(r[field]));
    showReportDrillSheet(
      context,
      title: title,
      subtitle: _time.displayLabel,
      note: note,
      total: chipTotal ?? (field == null ? null : 'Tổng ${_moneyFmt.format(sum)}'),
      emptyText: 'Không có khách',
      rows: [
        for (final r in list)
          ReportDrillRow(
            title: r['name']?.toString() ?? '—',
            subtitle: [
              if ('${r['phone'] ?? r['customerCode'] ?? ''}'.trim().isNotEmpty) '${r['phone'] ?? r['customerCode']}',
              '${r['orderCount'] ?? 0} đơn',
              if (field != 'revenue') 'DT ${_moneyFmt.format(_n(r['revenue']))}',
              if (r['isNew'] == true) 'Khách mới',
            ].join(' · '),
            trailing: _moneyFmt.format(_n(r[field ?? 'revenue'])),
            trailingColor: field == null ? SboxColors.slate600 : null,
            onTap: () => _openCustomer(r),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = ((_data?['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final rev = _n(_data?['totalRevenue']);
    final newCount = items.where((r) => r['isNew'] == true).length;
    final newRev = items.where((r) => r['isNew'] == true).fold<double>(0, (a, r) => a + _n(r['revenue']));
    final custCount = _n(_data?['customerCount'] ?? items.length);
    // Khách lẻ (đơn không gắn khách) tách riêng — không tính là «khách cũ», không chia vào DT TB / khách.
    final walkInRev = _n(_data?['walkInRevenue']);
    final namedRev = rev - walkInRev;
    final oldRev = items.where((r) => r['customerId'] != null && r['isNew'] != true).fold<double>(0, (a, r) => a + _n(r['revenue']));
    // Doanh thu khách mới / cũ do máy chủ tính trên toàn bộ khách (danh sách có thể bị cắt).
    final newRevAll = _data?['newCustomerRevenue'] == null ? newRev : _n(_data?['newCustomerRevenue']);
    final oldRevAll = _data?['returningCustomerRevenue'] == null ? oldRev : _n(_data?['returningCustomerRevenue']);
    final newCountAll = _data?['newCustomerCount'] == null ? newCount : _n(_data?['newCustomerCount']).toInt();
    final shown = items.length > _maxRows ? items.sublist(0, _maxRows) : items;
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Doanh thu từ khách', value: SboxFmt.money(rev), icon: Icons.payments_outlined, note: _time.displayLabel,
            onTap: () => _drill('Doanh thu từ khách', items, field: 'revenue',
                note: walkInRev > 0 ? 'Gồm khách lẻ (đơn không gắn khách) ${_moneyFmt.format(walkInRev)}.' : null)),
        SboxKpi(label: 'Lợi nhuận', value: SboxFmt.money(_n(_data?['totalProfit'])), icon: Icons.trending_up_rounded, tone: SboxTone.success,
            onTap: () => _drill('Lợi nhuận theo khách', items, field: 'profit')),
        SboxKpi(label: 'Khách mua', value: SboxFmt.number(custCount), icon: Icons.people_outline, tone: SboxTone.violet,
            note: '${SboxFmt.number(_n(_data?['newCustomerCount']))} khách mới',
            onTap: () => _drill('Khách mua', [for (final r in items) if ('${r['customerId'] ?? ''}'.isNotEmpty) r],
                note: 'Khách có gắn mã trên đơn; khách lẻ không tính. Số tiền bên phải là doanh thu.')),
        SboxKpi(
            label: 'DT TB / khách',
            value: SboxFmt.money(custCount > 0 ? namedRev / custCount : 0),
            icon: Icons.person_outline,
            tone: SboxTone.neutral,
            note: walkInRev > 0 ? 'Khách lẻ ${SboxFmt.money(walkInRev)}' : null,
            onTap: () => _drill('DT TB / khách', [for (final r in items) if ('${r['customerId'] ?? ''}'.isNotEmpty) r],
                field: 'revenue',
                note: 'DT TB / khách = (Doanh thu − khách lẻ) ÷ số khách = (${_moneyFmt.format(rev)} − '
                    '${_moneyFmt.format(walkInRev)}) ÷ ${SboxFmt.number(custCount)} = '
                    '${_moneyFmt.format(custCount > 0 ? namedRev / custCount : 0)}.')),
      ],
      charts: [
        SboxChartCard(
          title: 'Khách mua nhiều nhất',
          child: SboxRankList(items: [
            for (final r in items) SboxSlice(r['name']?.toString() ?? '—', _n(r['revenue']), caption: '${r['orderCount'] ?? 0} HĐ'),
          ]),
        ),
        SboxChartCard(
          title: 'Khách mới, khách cũ, khách lẻ',
          subtitle: 'Theo doanh thu',
          child: SboxDonutChart(slices: [
            SboxSlice('Khách cũ', oldRevAll),
            SboxSlice(tr('Khách mới ($newCountAll)'), newRevAll, color: SboxColors.success),
            if (walkInRev > 0) SboxSlice('Khách lẻ', walkInRev, color: SboxColors.slate400),
          ]),
        ),
      ],
    );
    return PosReportMobileScaffold(
      pngKey: _pngKey,
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_BanTheoKhach',
      )),
      title: 'Bán theo khách',
      exportModule: 'PosSalesReport',
      time: _time,
      onExportExcel: () => unawaited(PosReportExport.excel(
        context: context,
        title: 'Bán theo khách',
        sheetName: 'Khach hang',
        filePrefix: 'POS_BanTheoKhach',
        periodLabel: _time.exportLabel,
        filterLabel: _searchCtrl.text.trim().isEmpty ? null : 'Tìm: ${_searchCtrl.text.trim()}',
        summaryLines: [
          'Doanh thu: ${_moneyFmt.format(rev)} · Lợi nhuận: ${_moneyFmt.format(_n(_data?['totalProfit']))}',
          'Khách mua: ${SboxFmt.number(custCount)} · khách mới: $newCountAll'
              '${walkInRev > 0 ? ' · khách lẻ: ${_moneyFmt.format(walkInRev)}' : ''}',
        ],
        // Mã KH và SĐT tách cột (trước đây cột SĐT lẫn mã khách khi khách không có số).
        headers: const ['Mã KH', 'Khách', 'SĐT', 'Số HĐ', 'Doanh thu', 'Lợi nhuận', 'Mua cuối', 'Khách mới', 'Nợ hiện tại'],
        rows: [
          for (final r in items)
            [
              '${r['customerCode'] ?? ''}',
              '${r['name'] ?? ''}',
              '${r['phone'] ?? ''}',
              _n(r['orderCount']),
              _n(r['revenue']),
              _n(r['profit']),
              () {
                final d = parseApiUtcDateTime(r['lastPurchaseAt']);
                return d == null ? '' : DateFormat('dd/MM/yyyy').format(d);
              }(),
              r['isNew'] == true ? 'Có' : '',
              _n(r['currentDebt']),
            ],
        ],
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? ListView(children: const [
              SizedBox(height: 240, child: Center(child: CircularProgressIndicator(color: PosTheme.kiotBlue))),
            ])
          : _error != null
              ? ListView(children: [
                  SizedBox(
                    height: 240,
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(tr(_error!), textAlign: TextAlign.center, style: SboxType.bodyStyle(SboxColors.dangerText)),
                        const SizedBox(height: 8),
                        SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh, onPressed: _load),
                      ]),
                    ),
                  ),
                ])
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                TextField(
                  controller: _searchCtrl,
                  decoration: PosTheme.inputDecoration(label: 'Tìm khách'),
                  onSubmitted: (_) => _load(),
                ),
                const SizedBox(height: 10),
                insight,
                PosReportCard(
                  title: 'Tổng kỳ',
                  child: PosReportMetricTiles(
                    moneyFmt: _moneyFmt,
                    onTileTap: (i) => switch (i) {
                      0 => _drill('Doanh thu', items, field: 'revenue'),
                      1 => _drill('Lợi nhuận', items, field: 'profit'),
                      _ => _drill('Khách mới', [for (final r in items) if (r['isNew'] == true) r],
                          note: 'Khách mua lần đầu trong kỳ. Số tiền bên phải là doanh thu.'),
                    },
                    tiles: [
                      (
                        label: 'DT',
                        value: _n(_data?['totalRevenue']),
                        color: PosTheme.kiotBlue,
                      ),
                      (
                        label: 'LN',
                        value: _n(_data?['totalProfit']),
                        color: SboxColors.successText,
                      ),
                      (
                        label: 'KH mới',
                        value: (_data?['newCustomerCount'] as num?)?.toDouble() ?? 0,
                        color: SboxColors.violet,
                      ),
                    ],
                  ),
                ),
                PosReportCard(
                  // Dòng «Bán cho người tiêu dùng» (không mã khách) không tính vào số khách.
                  title: items.any((r) => '${r['customerId'] ?? ''}'.isEmpty)
                      ? '${_data?['customerCount'] ?? items.length} khách + khách lẻ'
                      : '${_data?['customerCount'] ?? items.length} khách',
                  child: items.isEmpty
                      ? const PosReportEmpty()
                      : Column(
                          children: [
                            for (var i = 0; i < shown.length; i++) ...[
                              if (i > 0) const Divider(height: 16),
                              _row(shown[i]),
                            ],
                            if (items.length > shown.length)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Text(
                                  tr('Đang hiện ${shown.length}/${items.length} khách doanh thu cao nhất — xuất Excel để xem đủ.'),
                                  style: SboxType.smallStyle(SboxColors.textMuted),
                                ),
                              ),
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _row(Map<String, dynamic> r) {
    final last = parseApiUtcDateTime(r['lastPurchaseAt']);
    final isNew = r['isNew'] == true;
    return InkWell(
      onTap: () => _openCustomer(r),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(trName(r['name']?.toString() ?? '—'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (isNew)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: SboxColors.violet.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(tr('Mới'),
                    style: const TextStyle(fontSize: 11, color: SboxColors.violet)),
              ),
          ],
        ),
        Text(
          tr([
            if ('${r['phone'] ?? r['customerCode'] ?? ''}'.trim().isNotEmpty) '${r['phone'] ?? r['customerCode']}',
            '${r['orderCount'] ?? 0} đơn',
            'DT ${_moneyFmt.format(_n(r['revenue']))}',
            'LN ${_moneyFmt.format(_n(r['profit']))}',
          ].join(' · ')),
          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
        ),
        Text(
          tr('Mua cuối: ${last == null ? '—' : _dateFmt.format(last)} · Nợ ${_moneyFmt.format(_n(r['currentDebt']))}'),
          style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
        ),
      ],
      ),
    );
  }
}
