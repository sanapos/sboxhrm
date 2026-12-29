import 'package:flutter/material.dart';
import '../../utils/api_datetime.dart';
import 'package:intl/intl.dart';

import '../../models/pos_sell_industry.dart';
import '../../services/api_service.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../utils/pos_resource_words.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_report.dart';
import '../../widgets/sbox/sbox_charts.dart';
import '../../widgets/sbox/sbox_basics.dart' show SboxTone;
/// Đặt chỗ / cọc theo kỳ.
class PosReservationReportScreen extends StatefulWidget {
  const PosReservationReportScreen({super.key, this.title = 'Đặt chỗ / cọc', this.profile});

  /// Tên theo ngành từ trang Báo cáo («Đặt lịch & cọc», «Đặt phòng & cọc»…).
  final String title;

  /// Ngành bán — chữ «bàn» trên báo cáo đổi thành «ghế» / «phòng»; null = «bàn» như cũ.
  final PosSellProfile? profile;

  @override
  State<PosReservationReportScreen> createState() =>
      _PosReservationReportScreenState();
}

class _PosReservationReportScreenState extends State<PosReservationReportScreen> {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM HH:mm');
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  String? _status;
  String _dateBasis = 'usage';
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  /// Lượt tải: đổi kỳ / mốc ngày khi lượt trước chưa về → bỏ kết quả cũ.
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Luôn tải MỌI trạng thái rồi lọc danh sách tại máy: trước đây gửi trạng thái lên máy chủ → chọn «Đặt» thì chip
  /// «Nhận / Hủy / Không đến» về 0 và ô cọc (đã trừ / hoàn / mất) chỉ còn của lịch «Đặt».
  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosReservationsReport(
      from: _time.from,
      to: _time.to,
      dateBasis: _dateBasis,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      _error = _data == null ? (res['message']?.toString() ?? 'Không tải được báo cáo đặt chỗ') : null;
    });
  }

  double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  /// «bàn» / «ghế» / «phòng»; rỗng với ngành không có chỗ ngồi (gym) → nói theo «khách đến».
  String get _noun {
    final p = widget.profile;
    if (p == null) return 'bàn';
    if (p == PosSellProfile.gym) return '';
    return p.resourceNoun.isEmpty ? 'bàn' : p.resourceNoun;
  }

  String get _nounCap => _noun.isEmpty ? 'Bàn' : '${_noun[0].toUpperCase()}${_noun.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final items = ((_data?['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((r) => _status == null || r['status'] == _status)
        .toList();
    return PosReportMobileScaffold(
      title: widget.title,
      exportModule: 'PosSalesReport',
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
          : _data == null
          ? ListView(children: [
              SizedBox(
                height: 240,
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(tr(_error ?? 'Không tải được báo cáo đặt chỗ'),
                        textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.danger)),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: Text(tr('Thử lại'))),
                  ]),
                ),
              ),
            ])
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilterChip(
                      label: Text(_noun.isEmpty ? tr('Theo ngày đến') : posResourceText('Theo ngày dùng bàn', _noun)),
                      selected: _dateBasis == 'usage',
                      onSelected: (_) {
                        setState(() => _dateBasis = 'usage');
                        _load();
                      },
                    ),
                    FilterChip(
                      label: Text(tr('Theo ngày nhận lịch')),
                      selected: _dateBasis == 'created',
                      onSelected: (_) {
                        setState(() => _dateBasis = 'created');
                        _load();
                      },
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 8),
                  child: Text(
                    tr(_dateBasis == 'created'
                        ? 'Lịch nhân viên nhận trong kỳ. Cọc vẫn vào két ngày thu. Lịch dùng sau kỳ: ${_data?['useLaterCount'] ?? 0}.'
                        : 'Lịch khách đến dùng trong kỳ. Đặt trước từ ngày khác: ${_data?['advanceCount'] ?? 0}.'),
                    style: const TextStyle(
                        fontSize: 12, color: PosTheme.textSecondary),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in [
                      (null, 'Tất cả'),
                      ('Booked', 'Đặt ${_data?['bookedCount'] ?? 0}'),
                      ('Seated', 'Nhận ${_data?['seatedCount'] ?? 0}'),
                      ('Cancelled', 'Hủy ${_data?['cancelledCount'] ?? 0}'),
                      ('NoShow', 'Không đến ${_data?['noShowCount'] ?? 0}'),
                    ])
                      FilterChip(
                        label: Text(tr(e.$2)),
                        selected: _status == e.$1,
                        onSelected: (_) => setState(() => _status = e.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                SboxInsightPanel(
                  kpis: [
                    SboxKpi(label: 'Cọc đang giữ', value: SboxFmt.money(_n(_data?['depositHeld'])), icon: Icons.lock_clock_outlined),
                    SboxKpi(label: 'Đã trừ vào HĐ', value: SboxFmt.money(_n(_data?['depositApplied'])), icon: Icons.receipt_long_outlined, tone: SboxTone.success),
                    SboxKpi(label: 'Hoàn cọc', value: SboxFmt.money(_n(_data?['depositRefunded'])), icon: Icons.undo_rounded, tone: SboxTone.violet),
                    SboxKpi(label: 'Phạt / mất cọc', value: SboxFmt.money(_n(_data?['depositForfeited'])), icon: Icons.money_off_outlined, tone: SboxTone.danger),
                  ],
                  charts: [
                    SboxChartCard(
                      title: 'Tình trạng lịch đặt',
                      child: SboxDonutChart(
                        valueFormat: (v) => '${SboxFmt.number(v)} lịch',
                        slices: [
                          SboxSlice('Đã đặt', _n(_data?['bookedCount']).toDouble()),
                          SboxSlice(_noun.isEmpty ? 'Khách đã đến' : tr('Đã nhận $_noun'), _n(_data?['seatedCount']).toDouble(), color: SboxColors.success),
                          SboxSlice('Hủy', _n(_data?['cancelledCount']).toDouble(), color: SboxColors.slate400),
                          SboxSlice('Không đến', _n(_data?['noShowCount']).toDouble(), color: SboxColors.danger),
                        ],
                      ),
                    ),
                  ],
                ),
                PosReportCard(
                  title: 'Cọc',
                  child: PosReportMetricTiles(
                    moneyFmt: _moneyFmt,
                    tiles: [
                      (label: 'Đang giữ', value: _n(_data?['depositHeld']), color: const Color(0xFF0F766E)),
                      (label: 'Đã trừ HĐ', value: _n(_data?['depositApplied']), color: PosTheme.kiotBlue),
                      (label: 'Hoàn cọc', value: _n(_data?['depositRefunded']), color: SboxColors.violet),
                      (label: 'Phạt / mất', value: _n(_data?['depositForfeited']), color: Colors.red.shade700),
                    ],
                  ),
                ),
                PosReportCard(
                  title: 'Lịch (${items.length})',
                  child: items.isEmpty
                      ? Text(tr('Chưa có đặt chỗ'),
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
    final at = parseApiUtcDateTime(r['reservedAt']);
    final created = parseApiUtcDateTime(r['createdAt']);
    final occ = (r['occasionLabel'] ?? '').toString();
    final req = (r['specialRequest'] ?? '').toString();
    final note = (r['note'] ?? '').toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${r['resourceName'] ?? r['resourceCode'] ?? tr(_nounCap)} · ${trName('${r['customerName'] ?? ''}')}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              tr(r['statusLabel']?.toString() ?? r['status']?.toString() ?? ''),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
            ),
          ],
        ),
        Text(
          tr([
            if (at != null) 'Dùng ${_dateFmt.format(at.toLocal())}',
            if (created != null) 'Đặt ${DateFormat('dd/MM HH:mm').format(created.toLocal())}',
            '${r['guestCount'] ?? 1} khách',
            'cọc ${_moneyFmt.format(_n(r['depositPaid']))}',
            if ((r['depositPaymentMethod'] ?? '').toString().isNotEmpty)
              r['depositPaymentMethod'].toString(),
            r['depositStatusLabel'] ?? r['depositStatus'] ?? '',
          ].join(' · ')),
          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
        ),
        if (occ.isNotEmpty || req.isNotEmpty || note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              tr([
                if (occ.isNotEmpty) occ,
                if (req.isNotEmpty) req,
                if (note.isNotEmpty) note,
              ].join(' · ')),
              style: const TextStyle(fontSize: 12, color: SboxColors.violet),
            ),
          ),
      ],
    );
  }
}
