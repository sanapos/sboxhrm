import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../services/api_service.dart';
import '../../services/record_news.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/notification_overlay.dart';
import 'my_requests_sheet.dart';
import 'shift_hub_sheets.dart';
import 'shift_hub_ui.dart';

/// Lịch của tôi theo tuần: ca đã xếp / nghỉ / đăng ký chờ duyệt / đơn nghỉ / đổi ca;
/// thao tác ngay trên từng ngày: đăng ký ca, xin nghỉ, đổi ca, huỷ đăng ký.
class MyScheduleView extends StatefulWidget {
  const MyScheduleView({super.key, this.onChanged, this.startAction, this.focusDate});
  final VoidCallback? onChanged;

  /// Mở ngay sau lần tải đầu: `leave` (xin nghỉ hôm nay), `swap` (đổi ca gần nhất), `requests`.
  /// Menu «Nghỉ phép» / «Đổi ca» và mục tương ứng trong app Nhân Viên mở vào đây.
  final String? startAction;

  /// Ngày trong tin vừa bấm («Lịch mới ngày 02/01»): mở đúng tuần, cuộn tới và tô viền thẻ ngày đó.
  final DateTime? focusDate;

  @override
  State<MyScheduleView> createState() => _MyScheduleViewState();
}

class _MyScheduleViewState extends State<MyScheduleView> with WidgetsBindingObserver {
  final _api = ApiService();
  late DateTime _monday = ShiftUi.monday(widget.focusDate ?? DateTime.now());
  Map<String, dynamic>? _d;
  bool _loading = true;
  String? _error;

  late final RecordNews _news;

  @override
  void initState() {
    super.initState();
    _news = RecordNews(RecordNews.shifts, _load);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  // Mở lại app sau khi để nền: tin duyệt đăng ký ca / đổi ca có thể đã tới lúc app không nghe được → tải lại lịch.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_loading) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _news.cancel();
    super.dispose();
  }

  bool _startDone = false;
  final _focusKey = GlobalKey();
  int _loadSeq = 0;

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = _d == null);
    final r = await _api.getShiftHubMy(from: _monday, to: _monday.add(const Duration(days: 6)));
    // Bấm sang tuần khác khi lượt trước chưa về: chỉ nhận lượt mới nhất, không thì đầu trang ghi tuần này mà thẻ là tuần kia.
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      if (r['isSuccess'] == true) {
        _d = r['data'] as Map<String, dynamic>?;
        _error = null;
      } else {
        _error = r['message']?.toString() ?? 'Không tải được lịch';
      }
    });
    if (_startDone || _d == null) return;
    _startDone = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.startAction != null) _runStartAction(widget.startAction!);
      if (widget.focusDate != null) _showFocusDay(ShiftUi.key(widget.focusDate!));
    });
  }

  /// Cuộn tới thẻ của ngày trong tin nếu nó còn khuất. Đồng nghiệp đang xin đổi ca đúng ngày đó thì để nguyên đầu trang:
  /// nút «Đồng ý» / «Từ chối» nằm ở đó.
  void _showFocusDay(String day) {
    final card = _focusKey.currentContext?.findRenderObject();
    if (!mounted || card is! RenderBox) return;
    if (_rows(_d?['incomingSwaps']).any((s) => s['theirDate'] == day || s['myDate'] == day)) return;
    card.showOnScreen(rect: (Offset.zero & card.size).inflate(16), duration: const Duration(milliseconds: 300));
  }

  Future<void> _runStartAction(String a) async {
    if (!mounted) return;
    final days = _rows(_d?['days']);
    var changed = false;
    if (a == 'requests') {
      changed = await showMyRequestsSheet(context);
    } else if (a == 'leave') {
      final today = days.where((d) => d['isToday'] == true).firstOrNull;
      final s = today?['schedule'] as Map?;
      changed = await showLeaveRequestSheet(context,
          date: DateTime.now(),
          templates: _templates,
          scheduledShiftId: s != null && s['isDayOff'] != true ? s['shiftId']?.toString() : null,
          employeeId: (_d?['employee'] as Map?)?['id']?.toString());
    } else if (a == 'swap') {
      // Ca sắp tới gần nhất của tôi trong tuần.
      final d = days.where((d) {
        final s = d['schedule'] as Map?;
        return d['isPast'] != true && s != null && s['isDayOff'] != true && s['shiftId'] != null;
      }).firstOrNull;
      if (d == null) {
        NotificationOverlayManager().showInfo(
            title: 'Đổi ca', message: tr('Tuần này bạn chưa có ca nào sắp tới để đổi — chọn tuần khác rồi bấm ⋯ ở ngày có ca'));
        return;
      }
      final s = d['schedule'] as Map;
      final tp = _tpl(s['shiftId']);
      changed = await showSwapRequestSheet(context,
          myDate: ShiftUi.parse(d['date'])!,
          myShiftId: s['shiftId'].toString(),
          myShiftLabel: '${tp?['name'] ?? ''} ${s['start']}–${s['end']}');
    }
    if (changed) _changed();
  }

  void _changed() {
    _load();
    widget.onChanged?.call();
  }

  List<Map<String, dynamic>> _rows(dynamic v) => [
        for (final x in (v as List? ?? const []))
          if (x is Map) Map<String, dynamic>.from(x),
      ];

  List<Map<String, dynamic>> get _templates => _rows(_d?['templates']);

  Map<String, dynamic>? _tpl(dynamic id) =>
      id == null ? null : _templates.where((t) => t['id'].toString() == id.toString()).firstOrNull;

  /// Mọi phiếu đăng ký của ngày. Máy chủ cũ chỉ có `registration` (phiếu mới nhất).
  List<Map<String, dynamic>> _regsOf(Map<String, dynamic> d) {
    final all = _rows(d['registrations']);
    if (all.isNotEmpty) return all;
    final one = d['registration'];
    return one is Map ? [Map<String, dynamic>.from(one)] : const [];
  }

  /// Nhãn ngắn của một phiếu đăng ký: «Đăng ký Ca sáng», «Xin bỏ Ca chiều», «Đổi Ca A → Ca B»…
  String _regLabel(Map<String, dynamic> r) => r['isDayOff'] == true
      ? 'Đăng ký nghỉ'
      : r['replaceShiftId'] != null && r['shiftId'] == null
          ? 'Xin bỏ ${_tpl(r['replaceShiftId'])?['name'] ?? trAs('ca', 'Ca làm')}'
          : r['replaceShiftId'] != null
              ? 'Đổi ${_tpl(r['replaceShiftId'])?['name'] ?? trAs('ca', 'Ca làm')} → ${_tpl(r['shiftId'])?['name'] ?? trAs('ca', 'Ca làm')}'
              : 'Đăng ký ${_tpl(r['shiftId'])?['name'] ?? trAs('ca', 'Ca làm')}';

  @override
  Widget build(BuildContext context) {
    if (_loading && _d == null) return const Center(child: CircularProgressIndicator());
    if (_error != null && _d == null) return Center(child: Text(tr(_error!), style: const TextStyle(color: SboxColors.danger)));
    final sm = _d?['summary'] as Map<String, dynamic>? ?? const {};
    final days = _rows(_d?['days']);
    final leaveDays = days.where((d) => ShiftUi.approvedLeave(d, null) != null).length;
    final incoming = _rows(_d?['incomingSwaps']);
    final today = days.where((d) => d['isToday'] == true).firstOrNull;
    final focus = widget.focusDate == null ? null : ShiftUi.key(widget.focusDate!);
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(builder: (context, c) {
        final pad = c.maxWidth < 600 ? 12.0 : 20.0;
        final cols = c.maxWidth >= 1200 ? 4 : c.maxWidth >= 860 ? 3 : c.maxWidth >= 560 ? 2 : 1;
        final w = (c.maxWidth - pad * 2 - (cols - 1) * 12) / cols;
        // Không dùng ListView: đầu trang dài (nhiều yêu cầu đổi ca) thì thẻ ngày chưa được dựng, không cuộn tới được.
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(pad, pad, pad, 96),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (today != null) _todayHero(today),
            if (today != null) const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8,
              children: [
                ShiftUi.weekNav(
                  monday: _monday,
                  onPrev: () {
                    _monday = _monday.subtract(const Duration(days: 7));
                    _load();
                  },
                  onNext: () {
                    _monday = _monday.add(const Duration(days: 7));
                    _load();
                  },
                  onToday: () {
                    _monday = ShiftUi.monday(DateTime.now());
                    _load();
                  },
                  onPick: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _monday,
                      firstDate: DateTime(2024),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                    );
                    if (d != null) {
                      _monday = ShiftUi.monday(d);
                      _load();
                    }
                  },
                ),
                Text(
                    tr('${ShiftUi.n(sm['shifts'])} ca · ${ShiftUi.n(sm['hours'])} giờ · ${ShiftUi.n(sm['dayOff'])} ngày nghỉ'
                        '${leaveDays > 0 ? ' · $leaveDays ngày phép' : ''}'),
                    style: const TextStyle(color: SboxColors.slate600, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                onPressed: () async {
                  if (await showRegisterWeekSheet(context, days: days, templates: _templates)) _changed();
                },
                icon: const Icon(Icons.edit_calendar_rounded, size: 18),
                label: Text(tr('Đăng ký cả tuần')),
              ),
              OutlinedButton.icon(
                onPressed: () => _runStartAction('leave'),
                icon: const Icon(Icons.beach_access_rounded, size: 18),
                label: Text(tr('Xin nghỉ')),
              ),
              OutlinedButton.icon(
                onPressed: () => _runStartAction('requests'),
                icon: Badge(
                  isLabelVisible: _pendingTotal(sm) > 0,
                  label: Text('${_pendingTotal(sm)}'),
                  child: const Icon(Icons.fact_check_rounded, size: 18),
                ),
                label: Text(tr('Yêu cầu của tôi')),
              ),
            ]),
            const SizedBox(height: 12),
            if (incoming.isNotEmpty) ...[
              ShiftUi.sectionTitle('Đồng nghiệp muốn đổi ca với bạn (${incoming.length})', icon: Icons.swap_horiz_rounded),
              ...incoming.map(_incomingSwap),
              const SizedBox(height: 12),
            ],
            if (ShiftUi.n(sm['pendingRegistrations']) + ShiftUi.n(sm['pendingLeaves']) + ShiftUi.n(sm['pendingSwaps']) > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  if (ShiftUi.n(sm['pendingRegistrations']) > 0)
                    ShiftUi.pill('${ShiftUi.n(sm['pendingRegistrations'])} đăng ký ca chờ duyệt', SboxColors.warning, icon: Icons.hourglass_top_rounded),
                  if (ShiftUi.n(sm['pendingLeaves']) > 0)
                    ShiftUi.pill('${ShiftUi.n(sm['pendingLeaves'])} đơn nghỉ chờ duyệt', SboxColors.warning, icon: Icons.beach_access_rounded),
                  if (ShiftUi.n(sm['pendingSwaps']) > 0)
                    ShiftUi.pill('${ShiftUi.n(sm['pendingSwaps'])} đổi ca đang xử lý', SboxColors.violet, icon: Icons.swap_horiz_rounded),
                ]),
              ),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final d in days)
                SizedBox(
                    key: d['date'] == focus ? _focusKey : null, width: w, child: _dayCard(d, focused: d['date'] == focus)),
            ]),
          ]),
        );
      }),
    );
  }

  int _pendingTotal(Map<String, dynamic> sm) =>
      (ShiftUi.n(sm['pendingRegistrations']) + ShiftUi.n(sm['pendingLeaves']) + ShiftUi.n(sm['pendingSwaps'])).toInt();

  /// Đơn đã duyệt nghỉ trọn ca (nghỉ nửa ca vẫn đi làm).
  Map<String, dynamic>? _fullLeave(Map<String, dynamic> d, dynamic shiftId) {
    final l = ShiftUi.approvedLeave(d, shiftId);
    return l == null || l['halfShift'] == true ? null : l;
  }

  /// Một ca trong ngày: nghỉ trọn ca thì ghi «Nghỉ phép», nghỉ nửa ca thì vẫn ghi giờ ca.
  Widget _shiftLine(Map<String, dynamic> d, Map<dynamic, dynamic> x, {required bool many}) {
    final tp = _tpl(x['shiftId']);
    final name = tp?['name']?.toString() ?? 'Ca làm';
    final leave = ShiftUi.approvedLeave(d, x['shiftId']);
    if (leave != null && leave['halfShift'] != true) {
      final type = ShiftUi.leaveTypes[leave['type']] ?? '';
      return _line(Icons.beach_access_rounded, 'Nghỉ phép', many ? '$name · ${tr(type)}' : type, SboxColors.success);
    }
    final color = tp == null ? SboxColors.slate300 : ShiftUi.shiftColor(ShiftUi.n(tp['colorIndex']).toInt());
    return _line(Icons.schedule_rounded, name, '${x['start']} – ${x['end']}${leave != null ? ' · nghỉ nửa ca' : ''}', color);
  }

  Widget _todayHero(Map<String, dynamic> d) {
    // Ngày nhiều ca mà chỉ nghỉ một ca: nói tới ca còn đi làm, không báo nghỉ cả ngày.
    final work = _rows(d['schedules']).where((x) => x['isDayOff'] != true && x['shiftId'] != null).toList();
    final going = work.where((x) => _fullLeave(d, x['shiftId']) == null).firstOrNull;
    final Map? s = going ?? d['schedule'] as Map?;
    final tp = _tpl(s?['shiftId']);
    final leaveToday = work.isEmpty ? ShiftUi.approvedLeave(d, null) != null : going == null;
    final title = leaveToday
        ? 'Hôm nay bạn nghỉ phép'
        : s == null
            ? 'Hôm nay chưa có ca'
            : s['isDayOff'] == true
                ? 'Hôm nay là ngày nghỉ'
                : 'Hôm nay: ${tp?['name'] ?? 'Ca làm'} ${s['start']} – ${s['end']}';
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [SboxColors.brand700, SboxColors.brand500]),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ShiftUi.dayLong(DateTime.now()),
                style: const TextStyle(color: Colors.white70, fontSize: 13)),
            const SizedBox(height: 4),
            Text(tr(title), style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
            if (s?['note'] != null && s!['note'].toString().isNotEmpty)
              Text('📝 ${s['note']}', style: const TextStyle(color: Colors.white70)),
          ]),
        ),
        Icon(leaveToday ? Icons.beach_access_rounded : Icons.work_history_rounded, color: Colors.white54, size: 40),
      ]),
    );
  }

  Widget _incomingSwap(Map<String, dynamic> s) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: SboxColors.violet.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.violet.withValues(alpha: 0.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('${s['otherName']} muốn đổi ca'), style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(tr('Bạn nhận: ${s['theirShift']} ngày ${_dm(s['theirDate'])}\nBạn nhường: ${s['myShift']} ngày ${_dm(s['myDate'])}'),
              style: const TextStyle(fontSize: 13, color: SboxColors.slate700)),
          if ((s['reason']?.toString() ?? '').isNotEmpty)
            Text(tr('Lý do: ${s['reason']}'), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
          const SizedBox(height: 8),
          Row(children: [
            FilledButton.icon(
              onPressed: () async {
                final r = await _api.respondToShiftSwap(s['id'].toString(), accept: true);
                _result(r, 'Đã đồng ý — chờ quản lý duyệt', fail: 'Không gửi được lời đồng ý đổi ca');
              },
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(tr('Đồng ý')),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () async {
                final reason = await ShiftUi.askText(context, 'Từ chối đổi ca', hint: 'Lý do (không bắt buộc)');
                if (reason == null) return;
                final r = await _api.respondToShiftSwap(s['id'].toString(), accept: false, rejectionReason: reason);
                _result(r, 'Đã từ chối', fail: 'Không từ chối được yêu cầu đổi ca');
              },
              child: Text(tr('Từ chối')),
            ),
          ]),
        ]),
      );

  String _dm(dynamic v) {
    final d = ShiftUi.parse(v);
    return d == null ? '' : ShiftUi.dm(d);
  }

  void _result(Map<String, dynamic> r, String ok, {required String fail}) {
    if (r['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(title: 'Ca làm việc', message: ok);
      _changed();
    } else {
      NotificationOverlayManager().showError(title: fail, message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Widget _dayCard(Map<String, dynamic> d, {bool focused = false}) {
    final date = ShiftUi.parse(d['date'])!;
    final past = d['isPast'] == true;
    final today = d['isToday'] == true;
    final s = d['schedule'] as Map?;
    // Một ngày có thể có nhiều phiếu (thêm ca, xin bỏ ca khác…). Máy chủ cũ chỉ trả `registration`.
    final regs = _regsOf(d);
    // Hiện mọi phiếu đang chờ; phiếu bị từ chối chỉ hiện khi là phiếu mới nhất của ngày (để nhân
    // viên biết lý do), không thì những lần từ chối cũ cứ nằm lại mãi trên lịch.
    final newestReg = regs.firstOrNull;
    final openRegs = [
      ...regs.where((r) => r['status'] == 'Pending'),
      if (newestReg != null && newestReg['status'] == 'Rejected') newestReg,
    ];
    final leaves = _rows(d['leaves']);
    final swaps = _rows(d['swaps']);
    final tp = _tpl(s?['shiftId']);
    final approvedLeave = leaves.where((l) => l['status'] == 'Approved').firstOrNull;
    final work = _rows(d['schedules']).where((x) => x['isDayOff'] != true && x['shiftId'] != null).toList();
    // Ngày đã gửi yêu cầu: nhãn bên dưới đã nói rõ trạng thái — không bảo nhân viên «Bấm nút ⋯ rồi
    // chọn Đăng ký ca» thêm lần nữa (trước đây hiện cả hai, đọc như là chưa gửi gì).
    final hasRequest = openRegs.isNotEmpty || leaves.any((l) => l['status'] != 'Approved') || swaps.isNotEmpty;

    return Opacity(
      opacity: past ? 0.6 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: focused
                  ? SboxColors.warning
                  : today
                      ? SboxColors.brand500
                      : SboxColors.slate200,
              width: focused ? 2 : (today ? 1.6 : 1)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 6, 8),
            child: Row(children: [
              Container(
                width: 42,
                padding: const EdgeInsets.symmetric(vertical: 4),
                decoration: BoxDecoration(
                  color: today ? SboxColors.brand600 : SboxColors.slate100,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(children: [
                  Text(trWeekday(date.weekday),
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: today ? Colors.white70 : SboxColors.slate500)),
                  Text('${date.day}',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: today ? Colors.white : SboxColors.slate900)),
                ]),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: s != null && s['isDayOff'] != true
                    ? _shiftLine(d, s, many: work.length > 1)
                    : approvedLeave != null
                        ? _line(Icons.beach_access_rounded, 'Nghỉ phép', ShiftUi.leaveTypes[approvedLeave['type']] ?? '', SboxColors.success)
                        : s == null
                            ? _line(Icons.event_busy_rounded, 'Chưa có ca',
                                past || hasRequest ? '' : 'Bấm nút ⋯ rồi chọn «Đăng ký ca»', SboxColors.slate400, hint: true)
                            : _line(Icons.weekend_rounded, 'Ngày nghỉ', s['note']?.toString() ?? '', SboxColors.slate500),
              ),
              if (!past) _menu(d, date, s, tp),
            ]),
          ),
          // Ngày có nhiều ca: hiện thêm các ca còn lại.
          for (final x in _rows(d['schedules']).skip(1).where((x) => x['isDayOff'] != true && x['shiftId'] != null))
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: _shiftLine(d, x, many: true),
            ),
          if (openRegs.isNotEmpty || leaves.any((l) => l['status'] != 'Approved') || swaps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                // Cùng một kiểu nhãn «loại · trạng thái» cho đăng ký / đơn nghỉ / đổi ca (ShiftUi.requestStatusLabel).
                // Hiện ĐỦ các phiếu của ngày: trước chỉ hiện phiếu mới nhất nên phiếu kia như biến mất.
                for (final r in openRegs)
                  ShiftUi.pill(
                    '${_regLabel(r)} · ${ShiftUi.requestStatusLabel('reg', r['status']?.toString())}'
                    '${r['status'] == 'Rejected' && (r['rejectionReason']?.toString() ?? '').isNotEmpty ? ': ${r['rejectionReason']}' : ''}',
                    ShiftUi.statusColor(r['status']?.toString()),
                    icon: Icons.how_to_reg_rounded,
                  ),
                for (final l in leaves.where((l) => l['status'] != 'Approved'))
                  ShiftUi.pill('Đơn nghỉ ${ShiftUi.leaveTypes[l['type']] ?? ''} · ${ShiftUi.requestStatusLabel('leave', l['status']?.toString())}',
                      ShiftUi.statusColor(l['status']?.toString()), icon: Icons.beach_access_rounded),
                for (final w in swaps)
                  ShiftUi.pill('Đổi ca với ${w['otherName']} · ${ShiftUi.requestStatusLabel('swap', w['status']?.toString())}',
                      ShiftUi.statusColor(w['status']?.toString()), icon: Icons.swap_horiz_rounded),
              ]),
            ),
        ]),
      ),
    );
  }

  /// [hint]: câu chỉ dẫn — thu nhỏ vừa một dòng cho mọi thẻ trống cao bằng nhau (cho xuống dòng thì cả tuần dài thêm, đẩy khuất thanh chọn tuần).
  Widget _line(IconData icon, String title, String sub, Color color, {bool hint = false}) => Row(children: [
        Container(width: 4, height: 34, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(title), maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.slate900)),
            if (sub.isNotEmpty && hint)
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(tr(sub), maxLines: 1, style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
              )
            else if (sub.isNotEmpty)
              Text(tr(sub), maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
          ]),
        ),
      ]);

  /// Xin bỏ ca [shiftId] ngày [date] (không thay ca khác) — quản lý duyệt thì ca được gỡ khỏi lịch.
  Future<bool> _askDrop(DateTime date, String shiftId) async {
    final name = _tpl(shiftId)?['name'] ?? trAs('ca', 'Ca làm');
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xin bỏ $name?')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(ShiftUi.dayLong(date)),
          const SizedBox(height: 6),
          Text(tr('Quản lý duyệt thì $name được gỡ khỏi lịch, các ca khác giữ nguyên. Nghỉ có lương thì dùng «Xin nghỉ phép».')),
          const SizedBox(height: 12),
          TextField(
            controller: note,
            decoration: InputDecoration(labelText: tr('Lý do (không bắt buộc)'), border: const OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Gửi'))),
        ],
      ),
    );
    final text = note.text.trim();
    note.dispose();
    if (ok != true || !mounted) return false;
    final r = await _api.createScheduleRegistration({
      'date': ShiftUi.key(date),
      'replaceShiftId': shiftId,
      'isDayOff': false,
      if (text.isNotEmpty) 'note': text,
    });
    _result(r, 'Đã gửi xin bỏ $name — chờ quản lý duyệt', fail: 'Không gửi được yêu cầu bỏ ca');
    return r['isSuccess'] == true;
  }

  /// Danh sách thao tác của một ngày: (mã, biểu tượng, nhãn, màu đỏ?).
  List<(String, IconData, String, bool)> _dayActions(
      Map<String, dynamic> d, Map? s, bool hasShift, List<Map<String, dynamic>> extraShifts,
      List<Map<String, dynamic>> pendingRegs) {
    return [
      ('register', Icons.how_to_reg_rounded, hasShift ? 'Đăng ký thêm ca / đổi ca' : 'Đăng ký ca', false),
      ('leave', Icons.beach_access_rounded, 'Xin nghỉ phép', false),
      if (hasShift) ('swap', Icons.swap_horiz_rounded, 'Đổi ca với đồng nghiệp', false),
      for (var i = 0; i < extraShifts.length; i++)
        ('swap:$i', Icons.swap_horiz_rounded, 'Đổi ${_tpl(extraShifts[i]['shiftId'])?['name'] ?? trAs('ca', 'Ca làm')} với đồng nghiệp', false),
      // Bỏ hẳn một ca (không thay bằng ca khác): gửi phiếu chờ quản lý duyệt.
      for (final x in [if (hasShift) s!, ...extraShifts])
        ('drop:${x['shiftId']}', Icons.remove_circle_outline_rounded, 'Xin bỏ ${_tpl(x['shiftId'])?['name'] ?? trAs('ca', 'Ca làm')}', true),
      // Mỗi phiếu chờ duyệt một dòng huỷ riêng — ngày có hai phiếu thì trước đây chỉ huỷ được phiếu mới nhất.
      for (final r in pendingRegs)
        ('cancelReg:${r['id']}', Icons.undo_rounded,
            pendingRegs.length == 1 ? 'Huỷ đăng ký đang chờ' : 'Huỷ «${_regLabel(r)}»', true),
    ];
  }

  Widget _menu(Map<String, dynamic> d, DateTime date, Map? s, Map<String, dynamic>? tp) {
    final hasShift = s != null && s['isDayOff'] != true && s['shiftId'] != null;
    final extraShifts = _rows(d['schedules']).skip(1).where((x) => x['isDayOff'] != true && x['shiftId'] != null).toList();
    final pendingRegs = _regsOf(d).where((r) => r['status'] == 'Pending').toList();
    // Hộp thao tác kiểu bảng trượt từ dưới lên thay cho trình đơn bật ra: ngày nhiều ca / nhiều phiếu
    // có tới 6–7 dòng, trình đơn cũ nằm đè lên thanh điều hướng nên dòng cuối bị cắt mất.
    return IconButton(
      tooltip: tr('Thao tác'),
      icon: const Icon(Icons.more_vert_rounded, color: SboxColors.slate500),
      onPressed: () async {
        final actions = _dayActions(d, s, hasShift, extraShifts, pendingRegs);
        final picked = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          backgroundColor: Colors.white,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
          builder: (ctx) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Row(children: [
                    Expanded(
                      child: Text(ShiftUi.dayLong(date),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: SboxColors.slate900)),
                    ),
                  ]),
                ),
                Flexible(
                  child: ListView(shrinkWrap: true, children: [
                    for (final a in actions)
                      ListTile(
                        leading: Icon(a.$2, color: a.$4 ? SboxColors.danger : SboxColors.slate600),
                        title: Text(tr(a.$3),
                            style: TextStyle(fontWeight: FontWeight.w600, color: a.$4 ? SboxColors.danger : SboxColors.slate900)),
                        onTap: () => Navigator.pop(ctx, a.$1),
                      ),
                  ]),
                ),
              ]),
            ),
          ),
        );
        if (picked != null && mounted) await _runDayAction(picked, d, date, s, tp, hasShift, extraShifts, pendingRegs);
      },
    );
  }

  Future<void> _runDayAction(String v, Map<String, dynamic> d, DateTime date, Map? s, Map<String, dynamic>? tp,
      bool hasShift, List<Map<String, dynamic>> extraShifts, List<Map<String, dynamic>> pendingRegs) async {
    var changed = false;
    if (v.startsWith('cancelReg:')) {
      final r = await _api.deleteScheduleRegistration(v.substring(10));
      _result(r, 'Đã huỷ đăng ký', fail: 'Không hủy được đăng ký');
      return;
    }
    if (v.startsWith('drop:')) {
      changed = await _askDrop(date, v.substring(5));
      if (changed) _changed();
      return;
    }
    if (v.startsWith('swap:')) {
      final x = extraShifts[int.parse(v.substring(5))];
      final xt = _tpl(x['shiftId']);
      changed = await showSwapRequestSheet(context,
          myDate: date,
          myShiftId: x['shiftId'].toString(),
          myShiftLabel: '${xt?['name'] ?? ''} ${x['start']}–${x['end']}');
      if (changed) _changed();
      return;
    }
    switch (v) {
      case 'register':
        changed = await showRegisterShiftSheet(context,
            date: date,
            templates: _templates,
            slots: _rows(d['slots']),
            currentShiftId: s?['shiftId']?.toString(),
            currentShiftIds: [
              for (final x in _rows(d['schedules']))
                if (x['isDayOff'] != true && x['shiftId'] != null) x['shiftId'].toString(),
            ],
            // Ca đã gửi đăng ký, đang chờ duyệt: hộp chọn ca khoá lại thay vì để bấm rồi báo lỗi.
            pendingShiftIds: [
              for (final r in pendingRegs)
                if (r['isDayOff'] != true && r['shiftId'] != null) r['shiftId'].toString(),
            ],
            pendingDayOff: pendingRegs.any((r) => r['isDayOff'] == true),
            hasShiftToday: hasShift,
            isDayOffToday: s?['isDayOff'] == true);
      case 'leave':
        changed = await showLeaveRequestSheet(context,
            date: date,
            templates: _templates,
            scheduledShiftId: hasShift ? s!['shiftId'].toString() : null,
            employeeId: (_d?['employee'] as Map?)?['id']?.toString());
      case 'swap':
        changed = await showSwapRequestSheet(context,
            myDate: date,
            myShiftId: s!['shiftId'].toString(),
            myShiftLabel: '${tp?['name'] ?? ''} ${s['start']}–${s['end']}');
    }
    if (changed) _changed();
  }
}
