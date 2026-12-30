import 'dart:async';
import 'package:flutter/material.dart';
import '../../utils/pos_report_export.dart';
import '../../utils/pos_report_open.dart';
import '../../utils/api_datetime.dart';
import 'package:intl/intl.dart';

import '../../models/pos_sell_industry.dart';
import '../../services/api_service.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../utils/pos_resource_words.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import '../../widgets/reports/report_drill_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_report.dart';
import '../../widgets/sbox/sbox_charts.dart';
import '../../widgets/sbox/sbox_basics.dart' show SboxTone;
/// Đặt chỗ / cọc theo kỳ.
class PosReservationReportScreen extends StatefulWidget {
  const PosReservationReportScreen({super.key, this.title = 'Đặt chỗ / cọc', this.profile});

  /// Tên theo ngành từ trang Báo cáo («Đặt lịch & cọc», «Đặt bàn & cọc»…).
  final String title;

  /// Ngành bán — chữ «bàn» trên báo cáo đổi thành «ghế» / «phòng»; null = «bàn» như cũ.
  final PosSellProfile? profile;

  @override
  State<PosReservationReportScreen> createState() =>
      _PosReservationReportScreenState();
}

class _PosReservationReportScreenState extends State<PosReservationReportScreen> {
  final _pngKey = GlobalKey();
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

  List<Map<String, dynamic>> _items() => ((_data?['items'] as List?) ?? [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  /// Chip → các lịch trong danh sách đã tải (cùng kỳ, mốc ngày, trạng thái) khớp điều kiện máy chủ.
  /// [money] = cột tiền cọc đã thu (DepositPaid) — tổng khớp số trên chip.
  void _drill(String title, bool Function(Map<String, dynamic> r) where, {bool money = false, String? note}) {
    final rows = _items().where(where).toList();
    final sum = rows.fold<double>(0, (s, r) => s + _n(r['depositPaid']));
    showReportDrillSheet(
      context,
      title: title,
      subtitle: _time.displayLabel,
      note: note,
      total: money ? 'Tổng ${_moneyFmt.format(sum)}' : null,
      emptyText: 'Không có lịch',
      rows: [
        for (final r in rows)
          () {
            final at = parseApiUtcDateTime(r['reservedAt']);
            final orderId = '${r['depositAppliedOrderId'] ?? ''}';
            return ReportDrillRow(
              title: '${r['resourceName'] ?? r['resourceCode'] ?? ''} · ${r['customerName'] ?? ''}'
                  .replaceFirst(RegExp(r'^ · '), ''),
              subtitle: [
                if (at != null) 'Dùng ${_dateFmt.format(at.toLocal())}',
                '${r['guestCount'] ?? 1} khách',
                '${r['statusLabel'] ?? r['status'] ?? ''}',
                '${r['depositStatusLabel'] ?? r['depositStatus'] ?? ''}',
              ].where((e) => e.trim().isNotEmpty).join(' · '),
              trailing: money ? _moneyFmt.format(_n(r['depositPaid'])) : null,
              icon: Icons.event_seat_outlined,
              onTap: orderId.isEmpty || orderId.startsWith('0000')
                  ? null
                  : () => PosReportOpen.sale(context, orderId),
            );
          }(),
      ],
    );
  }

  static DateTime? _vnDate(dynamic v) {
    final d = parseApiUtcDateTime(v);
    if (d == null) return null;
    final x = d.toUtc().add(const Duration(hours: 7));
    return DateTime.utc(x.year, x.month, x.day);
  }

  void _drillBasisNote() {
    if (_dateBasis == 'created') {
      final to = _time.to;
      _drill(
        'Lịch dùng sau kỳ',
        (r) {
          final at = parseApiUtcDateTime(r['reservedAt']);
          return r['status'] == 'Booked' && at != null && to != null && !at.toLocal().isBefore(to);
        },
        note: 'Lịch nhận trong kỳ, còn «Đã đặt», ngày dùng sau ngày cuối kỳ.',
      );
    } else {
      _drill(
        'Đặt trước từ ngày khác',
        (r) {
          final c = _vnDate(r['createdAt']);
          final u = _vnDate(r['reservedAt']);
          return c != null && u != null && c.isBefore(u);
        },
        note: 'Lịch dùng trong kỳ nhưng được nhận từ một ngày trước đó.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items().where((r) => _status == null || r['status'] == _status).toList();
    return PosReportMobileScaffold(
      pngKey: _pngKey,
      onExportExcel: _data == null ? null : () => unawaited(_exportExcel(items)),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_DatCho',
      )),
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
                InkWell(
                  onTap: _drillBasisNote,
                  child: Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 8),
                  child: Text(
                    tr(_dateBasis == 'created'
                        ? 'Lịch nhân viên nhận trong kỳ. Cọc vẫn vào két ngày thu. Lịch dùng sau kỳ: ${_data?['useLaterCount'] ?? 0}.'
                        : 'Lịch khách đến dùng trong kỳ. Đặt trước từ ngày khác: ${_data?['advanceCount'] ?? 0}.'),
                    style: const TextStyle(
                        fontSize: 12, color: PosTheme.textSecondary),
                  ),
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
                    SboxKpi(label: 'Cọc đang giữ', value: SboxFmt.money(_n(_data?['depositHeld'])), icon: Icons.lock_clock_outlined,
                        onTap: () => _drill('Cọc đang giữ', (r) => r['depositStatus'] == 'Held', money: true)),
                    SboxKpi(label: 'Đã trừ vào HĐ', value: SboxFmt.money(_n(_data?['depositApplied'])), icon: Icons.receipt_long_outlined, tone: SboxTone.success,
                        onTap: () => _drill('Cọc đã trừ vào hóa đơn', (r) => r['depositStatus'] == 'Applied', money: true,
                            note: 'Bấm dòng để mở hóa đơn đã trừ cọc.')),
                    SboxKpi(label: 'Hoàn cọc', value: SboxFmt.money(_n(_data?['depositRefunded'])), icon: Icons.undo_rounded, tone: SboxTone.violet,
                        onTap: () => _drill('Hoàn cọc', (r) => r['depositStatus'] == 'Refunded', money: true)),
                    SboxKpi(label: 'Phạt / mất cọc', value: SboxFmt.money(_n(_data?['depositForfeited'])), icon: Icons.money_off_outlined, tone: SboxTone.danger,
                        onTap: () => _drill('Phạt / mất cọc', (r) => r['depositStatus'] == 'Forfeited', money: true)),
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

  static const _statusFilterLabels = {
    'Booked': 'Đã đặt',
    'Seated': 'Đã nhận',
    'Cancelled': 'Hủy',
    'NoShow': 'Không đến',
  };

  /// Xuất đúng danh sách lịch đang hiển thị (theo kỳ, mốc ngày và trạng thái đang lọc).
  Future<void> _exportExcel(List<Map<String, dynamic>> items) async {
    final fmt = DateFormat('dd/MM/yyyy HH:mm');
    String dt(dynamic v) {
      final d = parseApiUtcDateTime(v);
      return d == null ? '' : fmt.format(d.toLocal());
    }

    double depositSum(String status) => items
        .where((r) => r['depositStatus'] == status)
        .fold<double>(0, (s, r) => s + _n(r['depositPaid']));

    final resourceHeader = _noun.isEmpty ? 'Bàn / phòng' : _nounCap;
    await PosReportExport.excel(
      context: context,
      title: widget.title,
      sheetName: 'Đặt chỗ',
      filePrefix: 'POS_DatCho',
      periodLabel: _time.exportLabel,
      filterLabel: [
        _dateBasis == 'created'
            ? 'Theo ngày nhận lịch'
            : (_noun.isEmpty ? 'Theo ngày đến' : 'Theo ngày dùng $_noun'),
        'Trạng thái: ${_status == null ? 'Tất cả' : (_statusFilterLabels[_status] ?? _status)}',
      ].join(' · '),
      headers: [
        'STT', 'Ngày giờ dùng', 'Đến', 'Ngày nhận lịch', 'Khách hàng', 'SĐT', resourceHeader, 'Số khách',
        'Trạng thái', 'Tiền cọc yêu cầu', 'Đã cọc', 'Hình thức cọc', 'Tình trạng cọc', 'Dịp', 'Yêu cầu đặc biệt', 'Ghi chú',
      ],
      rows: [
        for (var i = 0; i < items.length; i++)
          () {
            final r = items[i];
            return <dynamic>[
              i + 1,
              dt(r['reservedAt']),
              dt(r['reservedUntil']),
              dt(r['createdAt']),
              '${r['customerName'] ?? ''}',
              '${r['phone'] ?? ''}',
              '${r['resourceName'] ?? r['resourceCode'] ?? ''}',
              _n(r['guestCount']).toInt(),
              '${r['statusLabel'] ?? r['status'] ?? ''}',
              _n(r['depositAmount']),
              _n(r['depositPaid']),
              '${r['depositPaymentMethod'] ?? ''}',
              '${r['depositStatusLabel'] ?? r['depositStatus'] ?? ''}',
              '${r['occasionLabel'] ?? ''}',
              '${r['specialRequest'] ?? ''}',
              '${r['note'] ?? ''}',
            ];
          }(),
      ],
      // Tổng cọc tính trên đúng các dòng trong file (lọc trạng thái thì tổng theo trạng thái đó).
      summaryLines: [
        'Tổng lịch: ${items.length}',
        'Cọc đang giữ: ${_moneyFmt.format(depositSum('Held'))}',
        'Đã trừ vào HĐ: ${_moneyFmt.format(depositSum('Applied'))}',
        'Hoàn cọc: ${_moneyFmt.format(depositSum('Refunded'))}',
        'Phạt / mất cọc: ${_moneyFmt.format(depositSum('Forfeited'))}',
      ],
    );
  }

  ///Lịch đã trừ cọc vào hóa đơn → bấm mở hóa đơn đó.
  Widget _row(Map<String, dynamic> r) {
    final orderId = '${r['depositAppliedOrderId'] ?? ''}';
    final body = _rowBody(r);
    if (orderId.isEmpty || orderId.startsWith('0000')) return body;
    return InkWell(
      onTap: () => PosReportOpen.sale(context, orderId),
      child: Row(children: [
        Expanded(child: body),
        const Icon(Icons.receipt_long_outlined, size: 18, color: PosTheme.kiotBlue),
      ]),
    );
  }

  Widget _rowBody(Map<String, dynamic> r) {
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
