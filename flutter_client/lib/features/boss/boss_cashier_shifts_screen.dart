import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/api_datetime.dart';
import '../../widgets/branch_switcher.dart';
import '../../widgets/pos/pos_shift_summary_sheet.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/sbox_charts.dart';
import 'boss_load_error.dart';

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

String _hm(DateTime? t) => t == null
    ? '--:--'
    : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String _dm(DateTime t) => '${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')}';

/// SBOX BOSS — «Ca thu ngân» theo ngày + chi nhánh đang xem: ai mở ca, đầu ca, tiền máy tính (kỳ vọng), tiền đếm,
/// lệch. CHỈ ĐỌC — dùng API ca sẵn có (`GET api/pos/cashier-shifts`); chạm một ca xem phiếu «Tổng kết ca».
/// Mở từ khối «Cần xử lý» (ca lệch / quên đóng) và Quản lý › Tiền & công nợ.
class BossCashierShiftsScreen extends StatefulWidget {
  const BossCashierShiftsScreen({super.key, this.initialDate, this.onlyIssues = false});

  final DateTime? initialDate;

  /// Mở từ «Cần xử lý»: chỉ ca lệch quỹ / đang mở (có nút xem tất cả).
  final bool onlyIssues;

  @override
  State<BossCashierShiftsScreen> createState() => _BossCashierShiftsScreenState();
}

class _BossCashierShiftsScreenState extends State<BossCashierShiftsScreen> {
  late DateTime _day;
  late bool _onlyIssues;
  List<Map<String, dynamic>> _items = const [];
  bool _enabled = true;
  bool _loading = true;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _day = widget.initialDate ?? DateTime(now.year, now.month, now.day);
    _onlyIssues = widget.onlyIssues;
    BranchSession.instance.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    BranchSession.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiService().getPosCashierShifts(from: _day, to: _day);
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      final d = r['data'];
      if (r['isSuccess'] == true && d is Map) {
        _enabled = d['enabled'] != false;
        _items = [
          for (final s in (d['items'] as List? ?? const []))
            if (s is Map) Map<String, dynamic>.from(s),
        ]..sort((a, b) => '${b['openedAt']}'.compareTo('${a['openedAt']}'));
      } else {
        _error = r['message']?.toString() ?? 'Không tải được ca thu ngân';
      }
    });
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year, now.month, now.day),
    );
    if (picked == null || !mounted) return;
    _day = DateTime(picked.year, picked.month, picked.day);
    _load();
  }

  void _shiftDay(int days) {
    final today = DateTime.now();
    final next = _day.add(Duration(days: days));
    if (next.isAfter(DateTime(today.year, today.month, today.day))) return;
    _day = next;
    _load();
  }

  static bool _isOpen(Map<String, dynamic> s) => '${s['status']}'.toLowerCase() == 'open' || s['closedAt'] == null;

  static bool _hasIssue(Map<String, dynamic> s) => _isOpen(s) || _n(s['difference']).abs() >= 1;

  String get _dayLabel {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_day == today) return tr('Hôm nay');
    if (_day == today.subtract(const Duration(days: 1))) return tr('Hôm qua');
    return '${_dm(_day)}/${_day.year}';
  }

  @override
  Widget build(BuildContext context) {
    final shown = _onlyIssues ? _items.where(_hasIssue).toList() : _items;
    final open = _items.where(_isOpen).length;
    final diffTotal = _items.where((s) => !_isOpen(s)).fold<double>(0, (t, s) => t + _n(s['difference']));
    return Scaffold(
      backgroundColor: SboxColors.page,
      appBar: AppBar(
        backgroundColor: SboxColors.bar,
        foregroundColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.white,
        title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(tr('Ca thu ngân'))),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: SboxSpace.sm),
            // Thanh BOSS nền sáng (SboxColors.bar) → chữ tối; app khác thanh nền màu → chữ trắng.
            child: Center(child: BranchSwitcher(compact: true, onDark: !SboxColors.isBoss)),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(SboxSpace.lg, SboxSpace.md, SboxSpace.lg, SboxSpace.xl),
          children: [
            SboxCard(
              padding: const EdgeInsets.symmetric(horizontal: SboxSpace.xs, vertical: SboxSpace.xs),
              child: Row(children: [
                IconButton(
                  tooltip: tr('Ngày trước'),
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: () => _shiftDay(-1),
                ),
                Expanded(
                  child: InkWell(
                    borderRadius: SboxRadius.mdAll,
                    onTap: _pickDay,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: SboxSpace.sm),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        const Icon(Icons.calendar_today_rounded, size: 16, color: SboxColors.brand600),
                        const SizedBox(width: SboxSpace.xs),
                        Text(_dayLabel, style: SboxType.bodyStrong()),
                      ]),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: tr('Ngày sau'),
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: () => _shiftDay(1),
                ),
              ]),
            ),
            // Đổi ngày / chi nhánh khi đang hiện số ngày cũ: báo đang tải.
            SizedBox(
              height: SboxSpace.md,
              child: _loading && _items.isNotEmpty
                  ? const Align(alignment: Alignment.center, child: LinearProgressIndicator(minHeight: 2))
                  : null,
            ),
            if (_error != null)
              BossLoadError(title: 'Không tải được ca thu ngân', message: _error, onRetry: _load)
            else if (_loading && _items.isEmpty)
              const Padding(padding: EdgeInsets.only(top: SboxSpace.xl), child: SboxLoading())
            else ...[
              Row(children: [
                Expanded(
                  child: SboxMetricCard(
                    label: 'Số ca',
                    value: SboxFmt.number(_items.length),
                    delta: open > 0 ? '${tr('Đang mở')} $open' : tr('Đã đóng hết'),
                    tone: SboxTone.neutral,
                  ),
                ),
                const SizedBox(width: SboxSpace.md),
                Expanded(
                  child: SboxMetricCard(
                    label: 'Tổng lệch (ca đã đóng)',
                    value: SboxFmt.money(diffTotal),
                    tone: diffTotal.abs() >= 1 ? SboxTone.danger : SboxTone.success,
                  ),
                ),
              ]),
              const SizedBox(height: SboxSpace.md),
              if (!_enabled && _items.isEmpty)
                const SboxEmptyState(
                  icon: Icons.point_of_sale_rounded,
                  title: 'Cửa hàng chưa bật ca thu ngân',
                  message: 'Bật ở Thiết lập SBOX › Ca thu ngân & ngày bán để thu ngân mở / đóng ca và đếm két.',
                )
              else if (shown.isEmpty)
                SboxEmptyState(
                  icon: Icons.verified_rounded,
                  title: _onlyIssues ? 'Không có ca lệch quỹ / đang mở' : 'Không có ca nào trong ngày',
                  action: _onlyIssues && _items.isNotEmpty
                      ? SboxButton.secondary(
                          label: 'Xem tất cả ca',
                          onPressed: () => setState(() => _onlyIssues = false),
                        )
                      : null,
                )
              else ...[
                if (_onlyIssues)
                  Padding(
                    padding: const EdgeInsets.only(bottom: SboxSpace.sm),
                    child: Row(children: [
                      Expanded(
                        child: Text(tr('Đang lọc: ca lệch quỹ / đang mở'), style: SboxType.captionStyle()),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _onlyIssues = false),
                        child: Text(tr('Xem tất cả (${_items.length})')),
                      ),
                    ]),
                  ),
                for (final s in shown) ...[
                  _ShiftCard(shift: s, open: _isOpen(s)),
                  const SizedBox(height: SboxSpace.sm),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _ShiftCard extends StatelessWidget {
  const _ShiftCard({required this.shift, required this.open});

  final Map<String, dynamic> shift;
  final bool open;

  @override
  Widget build(BuildContext context) {
    final s = shift;
    final opened = parseApiUtcDateTime(s['openedAt'])?.toLocal();
    final closed = parseApiUtcDateTime(s['closedAt'])?.toLocal();
    final diff = _n(s['difference']);
    final who = '${s['openedByName'] ?? ''}'.trim();
    final closer = '${s['closedByName'] ?? ''}'.trim();
    final branch = '${s['branchName'] ?? ''}'.trim();
    final note = '${s['note'] ?? ''}'.trim();
    final id = '${s['id'] ?? ''}';
    final now = DateTime.now();
    String time(DateTime? t) => t == null
        ? '--:--'
        : (t.year == now.year && t.month == now.month && t.day == now.day ? _hm(t) : '${_hm(t)} ${_dm(t)}');
    Widget cell(String label, String value, {Color? color}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(label), style: SboxType.captionStyle()),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: SboxType.moneyStyle(size: SboxType.body, c: color ?? SboxColors.text)),
            ),
          ]),
        );
    return SboxCard(
      padding: const EdgeInsets.all(SboxSpace.md),
      onTap: id.isEmpty ? null : () => showPosShiftSummarySheet(context, id),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(who.isEmpty ? tr('Không rõ người mở') : who,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: SboxType.bodyStrong()),
              Text(
                [
                  '${time(opened)} – ${open ? tr('đang mở') : time(closed)}',
                  if (branch.isNotEmpty) branch,
                  if (!open && closer.isNotEmpty && closer != who) '${tr('đóng bởi')} $closer',
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SboxType.captionStyle(),
              ),
            ]),
          ),
          SboxStatusChip(
            label: open
                ? 'Đang mở'
                : diff.abs() < 1
                    ? 'Khớp'
                    : (diff < 0 ? 'Thiếu' : 'Thừa'),
            tone: open
                ? SboxTone.warning
                : diff.abs() < 1
                    ? SboxTone.success
                    : SboxTone.danger,
          ),
        ]),
        const SizedBox(height: SboxSpace.sm),
        Row(children: [
          cell('Đầu ca', SboxFmt.compact(_n(s['openingCash']))),
          cell('Máy tính', SboxFmt.compact(_n(s['expectedCash']))),
          cell('Đếm', open || s['countedCash'] == null ? '—' : SboxFmt.compact(_n(s['countedCash']))),
          cell(
            'Lệch',
            open || s['difference'] == null ? '—' : '${diff > 0 ? '+' : ''}${SboxFmt.compact(diff)}',
            color: open || diff.abs() < 1 ? null : (diff < 0 ? SboxColors.dangerText : SboxColors.warningText),
          ),
        ]),
        if (note.isNotEmpty) ...[
          const SizedBox(height: SboxSpace.xs),
          Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: SboxType.smallStyle()),
        ],
      ]),
    );
  }
}
