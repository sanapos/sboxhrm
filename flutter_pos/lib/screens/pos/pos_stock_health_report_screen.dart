import 'package:flutter/material.dart';
import '../../utils/api_datetime.dart';
import 'package:intl/intl.dart';

import '../../services/api_service.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_ui.dart';
/// Cháy hàng / chậm / chết tồn.
class PosStockHealthReportScreen extends StatefulWidget {
  const PosStockHealthReportScreen({super.key});

  @override
  State<PosStockHealthReportScreen> createState() =>
      _PosStockHealthReportScreenState();
}

class _PosStockHealthReportScreenState extends State<PosStockHealthReportScreen> {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy');
  // 30 ngày gần nhất: «Tháng này» vào đầu tháng gần như chưa có bán → mọi hàng thành «chết tồn».
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.last30Days);
  String _mode = 'all';
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  /// Lượt tải mới nhất — đổi kỳ / nhóm khi lượt trước chưa về thì bỏ kết quả cũ.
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
    final res = await _api.getPosStockHealthReport(
      from: _time.from,
      to: _time.to,
      mode: _mode,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      final ok = res['isSuccess'] == true && res['data'] is Map;
      _data = ok ? Map<String, dynamic>.from(res['data'] as Map) : null;
      // Lỗi mạng trước đây hiện «Không có hàng» + số 0 như kho ổn.
      _error = ok ? null : (res['message']?.toString() ?? 'Không tải được báo cáo');
    });
  }

  double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  String _statusVi(String? s) => switch (s) {
        'hot' => 'Cháy / dưới min',
        'slow' => 'Chậm',
        'dead' => 'Chết tồn',
        'new' => 'Mới về',
        _ => 'Ổn định',
      };

  Color _statusColor(String? s) => switch (s) {
        'hot' => Colors.red.shade700,
        'slow' => const Color(0xFFCA8A04),
        'dead' => SboxColors.slate500,
        _ => PosTheme.textSecondary,
      };

  @override
  Widget build(BuildContext context) {
    final items = ((_data?['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final hot = _n(_data?['hotCount']), slow = _n(_data?['slowCount']), dead = _n(_data?['deadCount']);
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Cháy hàng', value: SboxFmt.number(hot), icon: Icons.local_fire_department_outlined, tone: SboxTone.danger, note: 'Bán nhanh, sắp hết'),
        SboxKpi(label: 'Bán chậm', value: SboxFmt.number(slow), icon: Icons.hourglass_bottom_rounded, tone: SboxTone.warning),
        SboxKpi(label: 'Chết tồn', value: SboxFmt.number(dead), icon: Icons.block_outlined, tone: SboxTone.neutral, note: 'Không bán trong kỳ'),
        SboxKpi(
            label: 'Giá trị tồn trong danh sách',
            value: SboxFmt.money(items.fold<double>(0, (a, r) => a + _n(r['stockValue']))),
            icon: Icons.warehouse_outlined,
            tone: SboxTone.violet),
      ],
      charts: [
        SboxChartCard(
          title: 'Vốn nằm trong kho theo tình trạng',
          // Giá trị theo tình trạng của cả kho (máy chủ) — trước đây cộng từ danh sách đang lọc (tối đa 300 dòng)
          // nên đổi nhóm «Cháy» là biểu đồ chỉ còn 1 màu.
          child: SboxDonutChart(slices: [
            SboxSlice('Cháy hàng', _n(_data?['hotValue']), color: SboxColors.danger),
            SboxSlice('Bán chậm', _n(_data?['slowValue']), color: SboxColors.warning),
            SboxSlice('Chết tồn', _n(_data?['deadValue']), color: SboxColors.slate500),
            SboxSlice('Mới về', _n(_data?['newValue']), color: SboxColors.brand500),
          ]),
        ),
        SboxChartCard(
          title: 'Tồn giá trị lớn nhất',
          child: SboxRankList(
            color: SboxColors.violet,
            items: [for (final r in items) SboxSlice(r['name']?.toString() ?? '—', _n(r['stockValue']), caption: 'Tồn ${SboxFmt.qty(_n(r['onHandQty']))}')],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Tồn chậm / cháy hàng',
      exportModule: 'PosReportStock',
      time: _time,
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
                  const SizedBox(height: 120),
                  Center(child: Text(tr(_error!), textAlign: TextAlign.center, style: SboxType.bodyStyle(SboxColors.dangerText))),
                  const SizedBox(height: 8),
                  Center(child: SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh, onPressed: _load)),
                ])
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in [
                      ('all', 'Cần xử lý'),
                      ('hot', 'Cháy ${_data?['hotCount'] ?? 0}'),
                      ('slow', 'Chậm ${_data?['slowCount'] ?? 0}'),
                      ('dead', 'Chết tồn ${_data?['deadCount'] ?? 0}'),
                    ])
                      FilterChip(
                        label: Text(tr(e.$2)),
                        selected: _mode == e.$1,
                        onSelected: (_) {
                          setState(() => _mode = e.$1);
                          _load();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                insight,
                PosReportCard(
                  title: 'Danh sách',
                  child: items.isEmpty
                      ? Text(tr('Không có hàng trong bộ lọc'),
                          style: const TextStyle(color: PosTheme.textSecondary))
                      : Column(
                          children: [
                            for (var i = 0; i < items.length; i++) ...[
                              if (i > 0) const Divider(height: 16),
                              _row(items[i]),
                            ],
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _row(Map<String, dynamic> r) {
    final lastSold = parseApiUtcDateTime(r['lastSoldAt']);
    final lastIn = parseApiUtcDateTime(r['lastInboundAt']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(trLabel(r['name']?.toString() ?? '—'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            Text(
              tr(_statusVi(r['status']?.toString())),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _statusColor(r['status']?.toString())),
            ),
          ],
        ),
        Text(
          tr('${r['productCode'] ?? ''} · Tồn ${SboxFmt.qty(_n(r['onHandQty']))} · GT ${_moneyFmt.format(_n(r['stockValue']))}'),
          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
        ),
        Text(
          tr('Bán kỳ: ${SboxFmt.qty(_n(r['qtySold']))} · DT ${_moneyFmt.format(_n(r['revenue']))} · ${lastSold == null ? 'chưa bán' : 'bán ${_dateFmt.format(lastSold)}'} · ${lastIn == null ? 'chưa nhập' : 'nhập ${_dateFmt.format(lastIn)}'}'),
          style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
        ),
      ],
    );
  }
}
