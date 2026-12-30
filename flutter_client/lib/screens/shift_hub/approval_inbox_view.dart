import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../services/api_service.dart';
import '../../services/record_news.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/api_datetime.dart';
import '../../widgets/notification_overlay.dart';
import 'shift_hub_ui.dart';

/// Một việc chờ duyệt (đã chuẩn hoá từ 4 nguồn).
class _Item {
  _Item({
    required this.kind,
    required this.id,
    required this.name,
    required this.title,
    required this.when,
    this.detail,
    this.createdAt,
    this.sortDate,
    this.step,
    this.shiftId,
    this.dateKey,
  });
  final String kind; // reg | leave | swap | shift
  final String id;
  final String name;
  final String title;
  final String when;
  final String? detail;
  final DateTime? createdAt;
  final DateTime? sortDate;
  /// «Bước 2/3» khi duyệt nhiều cấp (mọi loại có chuỗi duyệt).
  final String? step;
  /// Đăng ký ca: ca + ngày để tính tác động lên định mức.
  final String? shiftId;
  final String? dateKey;
  /// «Duyệt xong: 4/2–4 — đủ người» — tính từ bảng xếp ca.
  String? impact;
  Color? impactColor;
  String get key => '$kind:$id';

  /// Trạng thái hiện tại theo bộ nhãn chung (đổi ca trong hộp này luôn đã qua đồng nghiệp).
  String get status => kind == 'swap' ? 'TargetAccepted' : 'Pending';

  /// Đăng ký / đổi ca của ngày đã qua: không còn ý nghĩa xếp lịch (đổi ca quá hạn không thể duyệt).
  bool get overdue {
    if (kind != 'reg' && kind != 'swap') return false;
    final d = sortDate;
    if (d == null) return false;
    final now = DateTime.now();
    return d.isBefore(DateTime(now.year, now.month, now.day));
  }
}

/// Hộp «Cần duyệt» chung: đăng ký ca, đơn nghỉ, đổi ca (đồng nghiệp đã đồng ý), ca theo giờ.
/// Lọc theo loại, chọn nhiều để duyệt / từ chối hàng loạt. Dùng các endpoint duyệt sẵn có (giữ chuỗi duyệt).
class ApprovalInboxView extends StatefulWidget {
  const ApprovalInboxView({super.key, this.onChanged, this.onOpenLeaves});
  final VoidCallback? onChanged;
  /// Mở «Quản lý nghỉ phép» (tạo hộ, sửa / huỷ đơn, hoàn tác duyệt, phép năm) — trước ở Thiết lập → Nâng cao.
  final VoidCallback? onOpenLeaves;

  @override
  State<ApprovalInboxView> createState() => _ApprovalInboxViewState();
}

class _ApprovalInboxViewState extends State<ApprovalInboxView> {
  final _api = ApiService();
  List<_Item> _items = [];
  bool _loading = true;
  bool _busy = false;
  String _kind = 'all';
  final Set<String> _selected = {};

  static const _kinds = <String, (String, IconData, Color)>{
    'reg': ('Đăng ký ca', Icons.how_to_reg_rounded, SboxColors.brand600),
    'leave': ('Đơn nghỉ', Icons.beach_access_rounded, SboxColors.success),
    'swap': ('Đổi ca', Icons.swap_horiz_rounded, SboxColors.violet),
    'shift': ('Ca theo giờ', Icons.more_time_rounded, SboxColors.warning),
  };

  late final RecordNews _news;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    // Đang gửi lệnh duyệt thì thôi: duyệt xong màn tự tải lại.
    _news = RecordNews(RecordNews.shifts, () {
      if (!_busy) _load(quiet: true);
    });
    _load();
  }

  @override
  void dispose() {
    _news.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> r) {
    if (r['isSuccess'] != true) return [];
    final d = r['data'];
    final raw = d is List ? d : d is Map ? (d['items'] ?? d['Items'] ?? const []) : const [];
    return [
      for (final x in raw as List)
        if (x is Map) Map<String, dynamic>.from(x),
    ];
  }

  DateTime? _minDate(DateTime? a, DateTime? b) => a == null ? b : (b == null ? a : (a.isBefore(b) ? a : b));

  DateTime? _dt(dynamic v) => v == null ? null : DateTime.tryParse(v.toString());
  String _d(dynamic v) {
    final d = _dt(v);
    return d == null ? '' : '${trWeekday(d.weekday)} ${ShiftUi.dmy(d)}';
  }

  /// [quiet]: tải ngầm khi có tin mới, không hiện vòng xoay.
  Future<void> _load({bool quiet = false}) async {
    final seq = ++_loadSeq;
    if (!quiet) setState(() => _loading = true);
    final res = await Future.wait([
      _api.getScheduleRegistrations(status: 0, pageSize: 300),
      _api.getPendingLeaves(pageSize: 300),
      _api.getShiftSwapsPendingApproval(),
      _api.getPendingShifts(),
    ]);
    if (!mounted || seq != _loadSeq) return;
    final items = <_Item>[];
    for (final r in _list(res[0])) {
      if (r['status']?.toString() != 'Pending' && r['status'] != 0) continue;
      items.add(_Item(
        kind: 'reg',
        id: r['id'].toString(),
        name: r['employeeName']?.toString() ?? '',
        title: r['isDayOff'] == true
            ? 'Xin nghỉ ngày này'
            : (r['replaceShiftName']?.toString() ?? '').isNotEmpty && r['shiftId'] == null
                ? 'Xin bỏ ${r['replaceShiftName']}'
                : (r['replaceShiftName']?.toString() ?? '').isNotEmpty
                    ? 'Đổi ${r['replaceShiftName']} → ${r['shiftName'] ?? trAs('ca', 'Ca làm')}'
                    : 'Đăng ký ${r['shiftName'] ?? trAs('ca', 'Ca làm')}',
        when: _d(r['date']),
        detail: r['note']?.toString(),
        createdAt: parseApiUtcDateTime(r['createdAt']),
        sortDate: _dt(r['date']),
        step: _step(r),
        shiftId: r['isDayOff'] == true ? null : r['shiftId']?.toString(),
        dateKey: _dt(r['date']) == null ? null : ShiftUi.key(_dt(r['date'])!),
      ));
    }
    for (final l in _list(res[1])) {
      final from = _dt(l['startDate']), to = _dt(l['endDate']);
      final days = from != null && to != null ? to.difference(from).inDays + 1 : 1;
      items.add(_Item(
        kind: 'leave',
        id: l['id'].toString(),
        name: l['employeeName']?.toString() ?? '',
        title: '${ShiftUi.leaveTypes[l['type']?.toString()] ?? 'Nghỉ phép'}${l['isHalfShift'] == true ? ' (nửa ca)' : ''}',
        when: days <= 1 ? _d(l['startDate']) : '${_d(l['startDate'])} → ${_d(l['endDate'])} ($days ngày)',
        detail: [
          if ((l['reason']?.toString() ?? '').isNotEmpty) 'Lý do: ${l['reason']}',
          if ((l['shiftNames'] as List?)?.isNotEmpty == true) 'Ca: ${(l['shiftNames'] as List).join(', ')}',
          if (l['remainingAnnualLeaveDays'] != null) 'Phép năm còn ${l['remainingAnnualLeaveDays']} ngày',
          if ((l['replacementEmployeeName']?.toString() ?? '').isNotEmpty) 'Người thay: ${l['replacementEmployeeName']}',
        ].join(' · '),
        createdAt: parseApiUtcDateTime(l['createdAt']),
        sortDate: from,
        step: _step(l),
      ));
    }
    for (final s in _list(res[2])) {
      items.add(_Item(
        kind: 'swap',
        id: s['id'].toString(),
        name: '${s['requesterName']} ⇄ ${s['targetName']}',
        title: 'Đổi ca',
        when: '${s['requesterShiftName']} ${_d(s['requesterDate'])} ⇄ ${s['targetShiftName']} ${_d(s['targetDate'])}',
        detail: (s['reason']?.toString() ?? '').isEmpty ? 'Đồng nghiệp đã đồng ý' : 'Lý do: ${s['reason']} · đồng nghiệp đã đồng ý',
        createdAt: parseApiUtcDateTime(s['createdAt']),
        sortDate: _minDate(_dt(s['requesterDate']), _dt(s['targetDate'])),
      ));
    }
    for (final s in _list(res[3])) {
      final st = _dt(s['startTime']), en = _dt(s['endTime']);
      items.add(_Item(
        kind: 'shift',
        id: s['id'].toString(),
        name: s['employeeName']?.toString() ?? '',
        title: 'Ca theo giờ',
        when: st == null ? '' : '${_d(s['startTime'])} ${DateFormat('HH:mm').format(st)}–${en == null ? '' : DateFormat('HH:mm').format(en)}',
        detail: s['description']?.toString(),
        createdAt: parseApiUtcDateTime(s['createdAt']),
        sortDate: st,
      ));
    }
    items.sort((a, b) => (a.sortDate ?? DateTime(2100)).compareTo(b.sortDate ?? DateTime(2100)));
    await _annotateImpact(items);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _items = items;
      _loading = false;
      _selected.removeWhere((k) => !items.any((i) => i.key == k));
    });
  }

  String? _step(Map<String, dynamic> r) => ShiftUi.n(r['totalApprovalLevels']) > 1
      ? 'Bước ${ShiftUi.n(r['currentApprovalStep']) + 1}/${r['totalApprovalLevels']}'
      : null;

  /// Đăng ký ca: duyệt xong ca sẽ đủ / vượt / vẫn thiếu định mức (một lần gọi bảng xếp ca cho cả khoảng ngày).
  Future<void> _annotateImpact(List<_Item> items) async {
    final regs = items.where((i) => i.kind == 'reg' && i.shiftId != null && i.dateKey != null && !i.overdue).toList();
    if (regs.isEmpty) return;
    final dates = regs.map((i) => ShiftUi.parse(i.dateKey)!).toList()..sort();
    final from = dates.first;
    var to = dates.last;
    if (to.difference(from).inDays > 41) to = from.add(const Duration(days: 41));
    final r = await _api.getShiftHubBoard(from: from, to: to, search: '');
    if (r['isSuccess'] != true || r['data'] is! Map) return;
    final cov = [
      for (final c in ((r['data'] as Map)['coverage'] as List? ?? const []))
        if (c is Map) Map<String, dynamic>.from(c),
    ];
    for (final i in regs) {
      final c = cov.where((c) => c['date'] == i.dateKey && c['shiftId']?.toString() == i.shiftId).firstOrNull;
      if (c == null) continue;
      final after = ShiftUi.n(c['effective']).toInt() + 1;
      final min = ShiftUi.n(c['min']).toInt(), max = ShiftUi.n(c['max']).toInt();
      if (c['hasQuota'] != true) {
        i.impact = 'Duyệt xong ca có $after người';
        i.impactColor = SboxColors.slate500;
      } else if (max > 0 && after > max) {
        i.impact = 'Duyệt xong: $after/$max — vượt định mức';
        i.impactColor = SboxColors.violet;
      } else if (after >= min) {
        i.impact = 'Duyệt xong: $after/${min == max ? '$min' : '$min–$max'} — đủ người';
        i.impactColor = SboxColors.success;
      } else {
        i.impact = 'Duyệt xong vẫn thiếu: $after/$min';
        i.impactColor = SboxColors.warning;
      }
    }
  }

  List<_Item> get _shown => _kind == 'all' ? _items : _items.where((i) => i.kind == _kind).toList();

  Future<Map<String, dynamic>> _act(_Item i, bool approve, String? reason, {bool countAsWork = false}) => switch (i.kind) {
        'reg' => _api.approveScheduleRegistration(i.id, {'isApproved': approve, if (!approve) 'rejectionReason': reason}),
        'leave' => approve ? _api.approveLeave(i.id, countAsWork: countAsWork ? true : null) : _api.rejectLeave(i.id, reason),
        'swap' => _api.approveShiftSwap(i.id, approve: approve, rejectionReason: reason),
        _ => approve ? _api.approveShift(i.id) : _api.rejectShift(i.id, reason: reason),
      };

  Future<void> _process(List<_Item> items, bool approve, {bool countAsWork = false}) async {
    if (items.isEmpty) return;
    String? reason;
    if (!approve) {
      reason = await ShiftUi.askText(context, 'Từ chối ${items.length} yêu cầu', hint: 'Lý do từ chối', required: true);
      if (reason == null) return;
    }
    setState(() => _busy = true);
    var ok = 0;
    final errors = <String>[];
    for (final i in items) {
      final r = await _act(i, approve, reason, countAsWork: countAsWork);
      if (r['isSuccess'] == true) {
        ok++;
      } else {
        errors.add('${i.name}: ${r['message'] ?? 'lỗi'}');
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    if (errors.isEmpty) {
      NotificationOverlayManager().showSuccess(title: 'Duyệt', message: '${approve ? 'Đã duyệt' : 'Đã từ chối'} $ok yêu cầu');
    } else {
      NotificationOverlayManager().showWarning(
          title: ok > 0
              ? (approve ? 'Mới duyệt được một phần' : 'Mới từ chối được một phần')
              : (approve ? 'Không duyệt được yêu cầu' : 'Không từ chối được yêu cầu'),
          message: 'Xong $ok, còn ${errors.length} chưa xong: ${errors.take(3).join('; ')}');
    }
    await _load();
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _items.isEmpty) return const Center(child: CircularProgressIndicator());
    final shown = _shown;
    final allSelected = shown.isNotEmpty && shown.every((i) => _selected.contains(i.key));
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            ChoiceChip(
              label: Text(tr('Tất cả (${_items.length})')),
              selected: _kind == 'all',
              onSelected: (_) => setState(() => _kind = 'all'),
            ),
            for (final e in _kinds.entries)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: ChoiceChip(
                  avatar: Icon(e.value.$2, size: 16, color: e.value.$3),
                  label: Text(tr('${e.value.$1} (${_items.where((i) => i.kind == e.key).length})')),
                  selected: _kind == e.key,
                  onSelected: (_) => setState(() => _kind = e.key),
                ),
              ),
            if (widget.onOpenLeaves != null)
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: ActionChip(
                  avatar: const Icon(Icons.beach_access_rounded, size: 16, color: SboxColors.success),
                  label: Text(tr('Quản lý nghỉ phép')),
                  onPressed: widget.onOpenLeaves,
                ),
              ),
          ]),
        ),
      ),
      if (shown.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(children: [
            Checkbox(
              value: allSelected,
              onChanged: (v) => setState(() {
                if (v == true) {
                  _selected.addAll(shown.map((i) => i.key));
                } else {
                  _selected.removeAll(shown.map((i) => i.key));
                }
              }),
            ),
            Text(tr(_selected.isEmpty ? 'Chọn tất cả' : 'Đã chọn ${_selected.length}')),
            const Spacer(),
            if (_selected.isNotEmpty) ...[
              TextButton(
                onPressed: _busy ? null : () => _process(_items.where((i) => _selected.contains(i.key)).toList(), false),
                style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
                child: Text(tr('Từ chối')),
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                onPressed: _busy ? null : () => _process(_items.where((i) => _selected.contains(i.key)).toList(), true),
                icon: const Icon(Icons.done_all_rounded, size: 18),
                label: Text(tr('Duyệt ${_selected.length}')),
              ),
              const SizedBox(width: 8),
            ],
          ]),
        ),
      if (_busy) const LinearProgressIndicator(minHeight: 2),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _load,
          child: shown.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 80),
                  const Icon(Icons.task_alt_rounded, size: 64, color: SboxColors.success),
                  const SizedBox(height: 12),
                  Center(
                    child: Text(tr('Không còn yêu cầu nào chờ duyệt'),
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: SboxColors.slate600)),
                  ),
                ])
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
                  itemCount: shown.length,
                  itemBuilder: (_, i) => _card(shown[i]),
                ),
        ),
      ),
    ]);
  }

  Widget _card(_Item i) {
    final (label, icon, color) = _kinds[i.kind]!;
    final sel = _selected.contains(i.key);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: sel ? color.withValues(alpha: 0.06) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: sel ? color : SboxColors.slate200),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => sel ? _selected.remove(i.key) : _selected.add(i.key)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 10, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Checkbox(value: sel, onChanged: (_) => setState(() => sel ? _selected.remove(i.key) : _selected.add(i.key))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // Đủ nhãn thì tên xuống hàng dưới, không bị ép còn vài chữ trên điện thoại.
                Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  ShiftUi.pill(label, color, icon: icon),
                  ShiftUi.requestStatusPill(i.kind, i.status),
                  if (i.overdue) ShiftUi.pill('Quá hạn', SboxColors.danger, icon: Icons.history_toggle_off_rounded),
                  Text(i.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.slate900)),
                ]),
                const SizedBox(height: 4),
                Text(tr('${i.title} · ${i.when}'), style: const TextStyle(fontWeight: FontWeight.w600, color: SboxColors.slate700)),
                if ((i.detail ?? '').isNotEmpty)
                  Text(tr(i.detail!), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
                if (i.step != null || i.impact != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(spacing: 6, runSpacing: 4, children: [
                      if (i.step != null) ShiftUi.pill(i.step!, SboxColors.violet, icon: Icons.account_tree_rounded),
                      if (i.impact != null) ShiftUi.pill(i.impact!, i.impactColor ?? SboxColors.slate500, icon: Icons.groups_rounded),
                    ]),
                  ),
                if (i.createdAt != null)
                  Text(tr('Gửi lúc ${DateFormat('HH:mm dd/MM').format(i.createdAt!.toLocal())}'),
                      style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
              ]),
            ),
            Column(children: [
              IconButton.filledTonal(
                tooltip: tr('Duyệt'),
                onPressed: _busy || (i.kind == 'swap' && i.overdue) ? null : () => _process([i], true),
                icon: const Icon(Icons.check_rounded, color: SboxColors.success),
              ),
              if (i.kind == 'leave')
                IconButton(
                  tooltip: tr('Duyệt, vẫn tính công (không ghi «Phép», không trừ phép năm)'),
                  onPressed: _busy ? null : () => _process([i], true, countAsWork: true),
                  icon: const Icon(Icons.work_history_rounded, color: SboxColors.brand600),
                ),
              IconButton(
                tooltip: tr('Từ chối'),
                onPressed: _busy ? null : () => _process([i], false),
                icon: const Icon(Icons.close_rounded, color: SboxColors.danger),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
