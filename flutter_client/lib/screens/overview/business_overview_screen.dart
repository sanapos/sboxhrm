import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../pos_products_screen.dart';
import '../pos_reports_screen.dart';
import '../pos_sale_order_list_screen.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../utils/dashboard_ui_capabilities.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/permission_navigation.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../widgets/reports/no_shift_notice_banner.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../utils/hrm_shell_hooks.dart';

/// Chế độ tổng quan theo gói + quyền người xem.
enum OverviewMode { hrm, pos, combined }


class BusinessOverviewScreen extends StatefulWidget {
  const BusinessOverviewScreen({super.key, required this.mode, this.leading = const [], this.canAccess});

  final OverviewMode mode;
  /// Khối chèn đầu trang (vd «Truy cập nhanh» của app bán hàng).
  final List<Widget> leading;
  /// Ghi đè kiểm tra quyền mở module (mặc định theo gói + vai trò) — dùng cho kiểm thử.
  final bool Function(String moduleCode)? canAccess;

  /// null = không đủ quyền xem số liệu quản lý.
  static OverviewMode? resolveMode(PermissionProvider perm, AuthProvider auth) {
    bool can(String code) => PermissionNavigation.canAccessModule(code,
        allowedModules: auth.user?.allowedModules, perm: perm, role: auth.userRole);
    final pos = can('PosSalesReport');
    final hrm = can('Dashboard') && (can('Attendance') || can('AttendanceSummary') || can('Employee'));
    if (pos && hrm) return OverviewMode.combined;
    if (pos) return OverviewMode.pos;
    if (hrm) return OverviewMode.hrm;
    return null;
  }

  @override
  State<BusinessOverviewScreen> createState() => _BusinessOverviewScreenState();
}

class _BusinessOverviewScreenState extends State<BusinessOverviewScreen> with WidgetsBindingObserver {
  /// Số liệu tự làm mới khi màn đang mở (trước: mở từ sáng tới chiều vẫn là số lúc sáng).
  static const _refreshEvery = Duration(minutes: 2);

  final _api = ApiService();
  SboxPeriod _period = SboxPeriod.today;
  bool _loading = true;
  int _seq = 0;

  Map<String, dynamic>? _sales;
  Map<String, dynamic>? _salesPrev;
  /// Doanh thu theo ngày của biểu đồ (kỳ một ngày → 7 ngày gần nhất).
  List<Map<String, dynamic>> _salesDays = const [];
  /// Kỳ so sánh dừng ở cùng giờ (máy chủ mới) — 9 giờ sáng so với 9 giờ sáng hôm qua.
  bool _sameTime = false;
  /// Ngày bán đang chạy + giờ cắt ngày của cửa hàng: 1 giờ sáng quán khuya vẫn là «hôm nay» của ngày hôm trước.
  DateTime _bizToday = posBusinessToday();
  int _dayStartHour = posBusinessDayStartHour;
  Map<String, dynamic>? _stock;
  List<Map<String, dynamic>> _trends = const [];
  List<Map<String, dynamic>> _todos = const [];
  Map<String, dynamic>? _highlights;
  /// Lỗi tải từng phần — hiện câu báo + «Thử lại», không hiện số 0 như thật.
  String? _salesError, _todoError, _hrmError;
  DateTime? _updatedAt;
  Timer? _timer;
  String? _branch;
  /// Bảng lương máy chủ tính cho riêng hôm nay (null = chưa tải / không có quyền).
  List<Map<String, dynamic>>? _payToday;
  bool _payLoading = false;
  bool _payFailed = false;
  int _paySeq = 0;

  /// Máy chủ từ chối phần chấm công / việc cần làm (thu ngân chỉ xem được báo cáo bán hàng): bỏ hẳn phần đó khỏi trang,
  /// không báo «Không tải được số liệu» và không nói «Đã xử lý hết».
  bool _hrmDenied = false, _todoDenied = false;

  OverviewMode get _mode => widget.mode == OverviewMode.combined && _hrmDenied ? OverviewMode.pos : widget.mode;
  bool get _hasPos => _mode != OverviewMode.hrm;
  bool get _hasHrm => _mode != OverviewMode.pos;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _branch = BranchSession.instance.currentId;
    BranchSession.instance.addListener(_onBranchChanged);
    _load();
    _timer = Timer.periodic(_refreshEvery, (_) => _refreshIfVisible());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    BranchSession.instance.removeListener(_onBranchChanged);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final at = _updatedAt;
    if (at == null || DateTime.now().difference(at) > const Duration(seconds: 30)) _refreshIfVisible();
  }

  /// Chỉ hỏi máy chủ khi app đang mở và màn này đang ở trên cùng.
  void _refreshIfVisible() {
    if (!mounted || _loading) return;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return;
    if (!TickerMode.getNotifier(context).value || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _load(silent: true);
  }

  void _onBranchChanged() {
    final id = BranchSession.instance.currentId;
    if (id == _branch) return;
    _branch = id;
    setState(() {
      _clearSales();
      _trends = const [];
      _todos = const [];
      _hrmError = _todoError = null;
      _hrmDenied = _todoDenied = false;
    });
    _load();
  }

  /// Đổi kỳ / chi nhánh: bỏ số cũ để nhãn mới không đứng cạnh số của kỳ trước trong lúc tải.
  void _clearSales() {
    _sales = _salesPrev = null;
    _salesDays = const [];
    _salesError = null;
  }

  @override
  void didUpdateWidget(covariant BusinessOverviewScreen old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode) _load();
  }

  static Map<String, dynamic>? _data(Map<String, dynamic> r) =>
      r['isSuccess'] == true && r['data'] is Map ? Map<String, dynamic>.from(r['data'] as Map) : null;

  // Không trả `const []`: nơi gọi sắp xếp tại chỗ, danh sách hằng làm màn Tổng quan văng.
  static List<Map<String, dynamic>> _list(dynamic v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];

  static double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  static String _iso(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Kỳ ngắn (hôm nay / hôm qua) → biểu đồ xu hướng lấy 7 ngày gần nhất cho có hình.
  bool get _shortPeriod => _period == SboxPeriod.today || _period == SboxPeriod.yesterday;

  static String _errorOf(Map<String, dynamic> r) =>
      '${r['message'] ?? ''}'.trim().isEmpty ? 'Không tải được số liệu' : '${r['message']}';

  /// Số bán hàng một kỳ. Máy chủ cũ chưa có API gọn (404) → ghép từ báo cáo bán hàng, so với trọn kỳ trước.
  Future<Map<String, dynamic>> _fetchSales(SboxPeriod period) async {
    final r = await _api.getPosSalesOverview(period.name);
    if (r['statusCode'] != 404) return r;
    final now = posBusinessToday();
    final (f, t) = period.range(now);
    final (pf, pt) = period.previousRange(now);
    final (tf, tt) = SboxPeriod.last7.range(now);
    final oneDay = period == SboxPeriod.today || period == SboxPeriod.yesterday;
    final parts = await Future.wait([
      _api.getPosSalesReportSummary(from: f, to: t),
      _api.getPosSalesReportSummary(from: pf, to: pt),
      if (oneDay) _api.getPosSalesReportSummary(from: tf, to: tt),
    ]);
    final cur = _data(parts[0]);
    if (cur == null) return parts[0];
    final trend = oneDay ? _data(parts[2]) : cur;
    return {
      'isSuccess': true,
      'data': {
        'businessDate': _iso(now),
        'dayStartHour': posBusinessDayStartHour,
        'sameTime': false,
        'current': cur,
        'previous': _data(parts[1]),
        'days': _fillDays(_list(trend?['profitByDay']), oneDay ? tf : f, oneDay ? tt : t),
      },
    };
  }

  /// Tải từng phần song song, phần nào về trước hiện trước. [silent] = tự làm mới: giữ số đang hiện, bỏ phần nặng.
  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent) setState(() => _loading = true);
    Future<void> part(Future<Map<String, dynamic>> f, void Function(Map<String, dynamic> r) apply) async {
      final r = await f;
      if (mounted && seq == _seq) setState(() => apply(r));
    }

    if (_hasHrm && !silent && _can('Payroll')) unawaited(_loadPayToday());
    await Future.wait([
      if (_hasPos) part(_fetchSales(_period), _applySales),
      if (_hasHrm) part(_api.getOverviewAttendance(days: _trendFetchDays), _applyTrends),
      part(_api.getOverviewTodos(), _applyTodos),
      if (!silent) part(_api.getOverviewHighlights(), (r) => _highlights = _data(r)),
    ]);
    if (!mounted || seq != _seq) return;
    // Vai trò không xem được việc cần làm (thu ngân): lấy riêng số hàng hết.
    if (_hasPos && _todos.isEmpty && !silent) {
      final s = _data(await _api.getPosStockReportSummary());
      if (!mounted || seq != _seq) return;
      _stock = s;
    }
    setState(() {
      _loading = false;
      if ((_salesError ?? _hrmError) == null) _updatedAt = DateTime.now();
    });
  }

  void _applySales(Map<String, dynamic> r) {
    final d = _data(r);
    if (d == null || d['current'] is! Map) {
      _salesError = _errorOf(r);
      return;
    }
    _salesError = null;
    _sales = Map<String, dynamic>.from(d['current'] as Map);
    _salesPrev = d['previous'] is Map ? Map<String, dynamic>.from(d['previous'] as Map) : null;
    _salesDays = _list(d['days']);
    _sameTime = d['sameTime'] == true;
    _bizToday = DateTime.tryParse('${d['businessDate'] ?? ''}'.split('T').first) ?? _bizToday;
    _dayStartHour = _n(d['dayStartHour']).round();
  }

  void _applyTrends(Map<String, dynamic> r) {
    if (_hrmDenied = widget.mode == OverviewMode.combined && r['statusCode'] == 403) {
      _hrmError = null;
      return;
    }
    final rows = _list(r['data']);
    if (r['isSuccess'] != true || rows.isEmpty) {
      _hrmError = _errorOf(r);
      return;
    }
    _hrmError = null;
    _trends = rows;
  }

  void _applyTodos(Map<String, dynamic> r) {
    _todoDenied = r['statusCode'] == 403;
    _todoError = r['isSuccess'] == true || _todoDenied ? null : _errorOf(r);
    if (r['isSuccess'] == true) _todos = _list(r['data']);
  }

  /// Lương hôm nay: bộ tính lương máy chủ chạy cho riêng ngày hôm nay (chậm hơn các số khác → tải riêng).
  Future<void> _loadPayToday() async {
    // Số thứ tự riêng: lượt tự làm mới (không tính lại lương) không được bỏ mất kết quả lương đang tính.
    final seq = ++_paySeq;
    setState(() => _payLoading = true);
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final r = await _api.getPayrollSummaryServer(day, day);
    if (!mounted || seq != _paySeq) return;
    final d = r['isSuccess'] == true && r['data'] is Map ? (r['data'] as Map)['rows'] : null;
    setState(() {
      _payLoading = false;
      _payFailed = r['isSuccess'] != true;
      if (d is List) _payToday = _list(d);
    });
  }

  void _setPeriod(SboxPeriod p) {
    if (p == _period) return;
    setState(() {
      _period = p;
      _clearSales();
    });
    _load();
  }

  void _go(String module, {VoidCallback? before}) {
    before?.call();
    NavigationNotifier.navigateToModule.value = null;
    NavigationNotifier.navigateToModule.value = module;
  }

  /// Danh sách đơn đúng kỳ đang xem (lọc người bán khi có) — thay cho chỉ chuyển module không kèm ngày.
  void _openOrders({String? soldBy, String? soldByLabel}) {
    if (!_can('PosSaleOrders')) {
      if (_can('PosSalesReport')) _go('PosSalesReport');
      return;
    }
    final (f, t) = _period.range(_bizToday);
    _push(PosSaleOrderListScreen(
      initialFrom: f,
      initialTo: t,
      initialSoldBy: soldBy,
      initialSoldByLabel: soldByLabel,
    ));
  }

  void _push(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: screen)));

  /// Nhân viên theo trạng thái của MỘT ngày (dòng chuyên cần có danh sách nhân viên).
  void _showPeople(String title, Map<String, dynamic>? day, Set<String> statuses, {String? subtitle}) {
    final rows = _list(day?['employees']).where((e) => statuses.contains('${e['status']}')).toList()
      ..sort((a, b) => '${a['fullName'] ?? ''}'.compareTo('${b['fullName'] ?? ''}'));
    if (day == null || day['employees'] is! List) {
      if (_can('AttendanceSummary')) _go('AttendanceSummary');
      return;
    }
    // Bảng chi tiết là của bản HRM; bản bán hàng không gắn hook nên nhóm mã đó không vào gói iOS.
    hrmOverviewPeopleSheet?.call(
      context,
      title: title,
      subtitle: subtitle,
      rows: rows,
      onTapRow: _can('AttendanceSummary') ? () => _go('AttendanceSummary') : null,
    );
  }

  /// «Đi trễ hôm nay»: danh sách người trễ kèm phiếu phạt — duyệt từng phiếu hoặc duyệt nhanh tất cả.
  void _openLateToday() {
    final day = _todayTrend;
    if (day == null || day['employees'] is! List) {
      _showPeople('Đi trễ hôm nay', day, {'Late'});
      return;
    }
    final canSee = _can('PenaltyTickets') || _can('PenaltyReport');
    if (!canSee) {
      _showPeople('Đi trễ hôm nay', day, {'Late'});
      return;
    }
    final sheet = hrmLatePenaltySheet;
    if (sheet == null) {
      _showPeople('Đi trễ hôm nay', day, {'Late'});
      return;
    }
    sheet(
      context,
      lateRows: _list(day['employees']).where((e) => '${e['status']}' == 'Late').toList(),
      canApprove: _can('PenaltyTickets'),
      api: _api,
      onOpenPenalties: _can('PenaltyTickets') ? () => _go('PenaltyTickets') : null,
    ).then((_) {
      if (mounted) _load();
    });
  }

  bool _can(String code) {
    if (widget.canAccess != null) return widget.canAccess!(code);
    final perm = context.read<PermissionProvider>();
    final auth = context.read<AuthProvider>();
    return PermissionNavigation.canAccessModule(code, allowedModules: auth.user?.allowedModules, perm: perm, role: auth.userRole);
  }

  String get _title => switch (_mode) {
        OverviewMode.hrm => 'Tổng quan nhân sự',
        OverviewMode.pos => 'Tổng quan bán hàng',
        OverviewMode.combined => 'Tổng quan kinh doanh & nhân sự',
      };

  // ─── Số liệu ────────────────────────────────────────────────────

  /// Nhân viên không phải đi làm hôm nay (nghỉ theo lịch / chưa xếp ca / nghỉ tuần) và tổng nhân viên.
  ({int off, int headcount}) get _todayOff {
    final t = _todayTrend;
    return (off: _n(t?['offDuty']).round(), headcount: _n(t?['headcount']).round());
  }

  /// Chuyên cần hôm nay = dòng cuối của biểu đồ chuyên cần (mọi nhân viên theo chấm công thực tế, theo chi nhánh và
  /// phạm vi người xem) — ô số và biểu đồ luôn khớp nhau. checkedIn = đã chấm công vào, gồm cả người đi trễ.
  ({int total, int checkedIn, int late, int absent, int leave, int notYet}) get _today {
    int v(String k) => _n(_todayTrend?[k]).round();
    return (
      total: v('total'),
      checkedIn: v('present'),
      late: v('late'),
      absent: v('absent'),
      leave: v('onLeave'),
      notYet: v('notYet'),
    );
  }

  String _dayLabel(dynamic iso) {
    final d = DateTime.tryParse('${iso ?? ''}');
    if (d == null) return '';
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
  }

  /// Người xem không có quyền «Xem giá vốn & lợi nhuận»: máy chủ bỏ trường lãi.
  bool get _profitHidden => _sales != null && !_sales!.containsKey('totalProfit');

  /// Tiền đã trả lại khách trong kỳ (phiếu chi trả hàng / hủy đơn).
  double get _refundPaid => _n(_sales?['refundPaid']);

  /// Khách còn nợ của các đơn trong kỳ — máy chủ cộng từng đơn (gồm VAT, phụ thu, phí giao; đơn trả hàng không bù
  /// cho đơn nợ). Máy chủ cũ: ước tính doanh thu − đã thu.
  double get _unpaid {
    if (_sales?.containsKey('unpaid') == true) return _n(_sales!['unpaid']);
    final rev = _n(_sales?['totalRevenueInclVat'] ?? _sales?['totalRevenue']);
    final paid = _n(_sales?['totalPaid']);
    return rev > paid ? rev - paid : 0;
  }

  String get _compareLabel =>
      _sameTime && _period == SboxPeriod.today ? 'cùng giờ hôm qua' : _period.compareLabel;

  /// Chưa có số (đang tải / lỗi) → «…», không phải 0 đ.
  String _money(num v) => _sales == null ? '…' : SboxFmt.money(v);

  List<SboxKpi> _posKpis() {
    final cmp = _compareLabel;
    final rev = _n(_sales?['totalRevenue']);
    final profit = _n(_sales?['totalProfit']);
    final orders = _n(_sales?['orderCount']);
    final aov = orders > 0 ? rev / orders : 0.0;
    final pRev = _n(_salesPrev?['totalRevenue']);
    final pProfit = _n(_salesPrev?['totalProfit']);
    final pOrders = _n(_salesPrev?['orderCount']);
    final pAov = pOrders > 0 ? pRev / pOrders : 0.0;
    void report() => _can('PosSalesReport') ? _go('PosSalesReport') : null;
    return [
      SboxKpi(
          label: 'Doanh thu',
          value: _money(rev),
          icon: Icons.payments_outlined,
          current: rev,
          previous: _salesPrev == null ? null : pRev,
          compareLabel: cmp,
          onTap: report),
      if (_profitHidden)
        SboxKpi(
            label: 'Đã thu',
            value: _money(_n(_sales?['totalPaid'])),
            icon: Icons.account_balance_wallet_outlined,
            tone: SboxTone.success,
            current: _n(_sales?['totalPaid']),
            // Có trả hàng: «Đã thu» là tiền thu khi bán (chưa trừ hoàn) — ghi rõ đã hoàn bao nhiêu
            // thay cho so sánh kỳ trước (demopos: Doanh thu 222k mà Đã thu 287k, không biết vì sao).
            previous: _salesPrev == null || _refundPaid > 0 ? null : _n(_salesPrev?['totalPaid']),
            note: _refundPaid > 0 ? 'Đã hoàn khách ${SboxFmt.money(_refundPaid)}' : null,
            compareLabel: cmp,
            onTap: report)
      else
        SboxKpi(
            // «Lợi nhuận gộp» bị hiểu là lãi thật — ghi rõ chưa trừ chi phí (lãi ròng ở báo cáo Lãi lỗ).
            label: 'Lãi gộp (chưa trừ chi phí)',
            value: _money(profit),
            icon: Icons.trending_up_rounded,
            tone: SboxTone.success,
            current: profit,
            previous: _salesPrev == null ? null : pProfit,
            compareLabel: cmp,
            onTap: report),
      SboxKpi(
          label: 'Số đơn',
          value: _sales == null ? '…' : SboxFmt.number(orders),
          icon: Icons.receipt_long_outlined,
          tone: SboxTone.violet,
          current: orders,
          previous: _salesPrev == null ? null : pOrders,
          compareLabel: cmp,
          onTap: () => _openOrders()),
      SboxKpi(
          label: 'Giá trị TB/đơn',
          value: _money(aov),
          icon: Icons.shopping_basket_outlined,
          tone: SboxTone.neutral,
          current: aov,
          previous: _salesPrev == null ? null : pAov,
          compareLabel: cmp,
          onTap: report),
    ];
  }

  /// «Đã thu» + «Chưa thu» (khi ô lãi gộp chiếm chỗ «Đã thu») — đủ cặp, chủ quán thấy ngay tiền đã về / còn nợ.
  List<SboxKpi> _moneyKpis() => [
        if (!_profitHidden)
          SboxKpi(
            label: 'Đã thu',
            value: _money(_n(_sales?['totalPaid'])),
            icon: Icons.account_balance_wallet_outlined,
            tone: SboxTone.success,
            current: _n(_sales?['totalPaid']),
            // Có trả hàng: «Đã thu» là tiền thu khi bán (chưa trừ hoàn) — ghi rõ đã hoàn bao nhiêu
            // thay cho so sánh kỳ trước (demopos: Doanh thu 222k mà Đã thu 287k, không biết vì sao).
            previous: _salesPrev == null || _refundPaid > 0 ? null : _n(_salesPrev?['totalPaid']),
            note: _refundPaid > 0 ? 'Đã hoàn khách ${SboxFmt.money(_refundPaid)}' : null,
            compareLabel: _compareLabel,
            onTap: () => _can('CashTransaction') ? _go('CashTransaction') : (_can('PosSalesReport') ? _go('PosSalesReport') : null),
          ),
        _unpaidKpi(),
      ];

  /// «Chưa thu»: phần khách còn nợ trong kỳ — số chủ quán cần hơn «Doanh thu / NV có mặt». Bấm ra đơn của kỳ.
  SboxKpi _unpaidKpi() {
    final n = _n(_sales?['unpaidCount']).round();
    return SboxKpi(
      label: 'Chưa thu (khách nợ)',
      value: _money(_unpaid),
      icon: Icons.request_quote_outlined,
      tone: _unpaid > 0 ? SboxTone.danger : SboxTone.neutral,
      note: _sales == null || _n(_sales?['orderCount']) == 0
          ? null
          : _unpaid <= 0
              ? 'Khách đã trả đủ'
              : n > 0
                  ? '$n đơn chưa trả đủ'
                  : 'Đã thu ${SboxFmt.money(_n(_sales?['totalPaid']))}',
      onTap: () => _openOrders(),
    );
  }

  List<SboxKpi> _hrmKpis() {
    final t = _today;
    // Tỷ lệ đi làm chỉ tính người đã tới giờ vào ca.
    final due = t.total - t.notYet;
    final rate = due > 0 ? (t.checkedIn * 100 / due).clamp(0, 100).toDouble() : 0.0;
    final punctual = t.checkedIn > 0 ? (t.checkedIn - t.late) * 100 / t.checkedIn : 100.0;
    final off = _todayOff;
    final holiday = _todayTrend?['isHoliday'] == true;
    final supportsNotYet = _todayTrend?.containsKey('notYet') == true;
    String num(int v) => _trends.isEmpty ? '…' : '$v';
    return [
      SboxKpi(
          label: 'Có mặt hôm nay',
          value: t.total > 0 ? '${t.checkedIn}/${t.total}' : num(t.checkedIn),
          icon: Icons.how_to_reg_outlined,
          tone: SboxTone.success,
          // «8/9» tính trên số NV phải đi làm hôm nay — ghi kèm tổng NV để không bị hiểu là thiếu người.
          note: _trends.isEmpty
              ? null
              : t.total == 0
                  ? (holiday ? 'Hôm nay nghỉ lễ' : off.headcount > 0 ? 'Hôm nay không ai có ca' : 'Chưa có nhân viên')
                  : due <= 0
                      ? 'Chưa tới giờ vào ca'
                      : 'Tỷ lệ ${SboxFmt.pct(rate)}${off.headcount > 0 ? ' · tổng ${off.headcount} NV' : ''}',
          onTap: () => _showPeople('Có mặt hôm nay', _todayTrend, {'Present', 'Late'})),
      SboxKpi(
          label: 'Đi trễ hôm nay',
          value: num(t.late),
          icon: Icons.schedule_outlined,
          tone: SboxTone.warning,
          // Chưa gán ca → không tính trễ: ghi rõ để số 0 không bị hiểu là «ai cũng đúng giờ».
          note: _lateNoShiftNote ??
              (_trends.isEmpty ? null : t.checkedIn > 0 ? 'Đúng giờ ${SboxFmt.pct(punctual)}' : 'Chưa ai chấm công'),
          onTap: _openLateToday),
      SboxKpi(
          label: 'Vắng hôm nay',
          value: num(t.absent),
          icon: Icons.person_off_outlined,
          tone: SboxTone.danger,
          note: supportsNotYet ? 'Quá giờ vào ca, chưa chấm công' : 'Phải đi làm, chưa chấm công',
          onTap: () => _showPeople('Vắng hôm nay', _todayTrend, {'Absent'}, subtitle: 'Có ca hôm nay mà chưa chấm công')),
      if (supportsNotYet)
        SboxKpi(
            label: 'Chưa tới giờ vào ca',
            value: num(t.notYet),
            icon: Icons.hourglass_empty_rounded,
            note: 'Có ca hôm nay, chưa tính vắng',
            onTap: () => _showPeople('Chưa tới giờ vào ca', _todayTrend, {'Not Yet'})),
      SboxKpi(
          label: 'Nghỉ phép hôm nay',
          value: num(t.leave),
          icon: Icons.beach_access_outlined,
          tone: SboxTone.violet,
          note: 'Đơn đã duyệt',
          onTap: () => _showPeople('Nghỉ phép hôm nay', _todayTrend, {'On Leave'})),
      if (_todayTrend?.containsKey('offDuty') == true)
        SboxKpi(
            label: 'Không có ca hôm nay',
            value: '${off.off}',
            icon: Icons.event_busy_outlined,
            tone: SboxTone.neutral,
            note: holiday ? 'Hôm nay nghỉ lễ' : 'Nghỉ theo lịch / chưa xếp ca',
            onTap: () => _showPeople('Không có ca hôm nay', _todayTrend, {'Off'},
                subtitle: 'Không phải đi làm hôm nay và chưa chấm công')),
    ];
  }

  /// NV chưa gán ca trong Thiết lập lương (dòng hôm nay của chuyên cần) — không tính trễ / sớm.
  NoShiftNotice? get _todayNoShift => NoShiftNotice.fromJson(_todayTrend);

  String? get _lateNoShiftNote {
    final n = _todayNoShift;
    if (n == null || !n.hasIssue) return null;
    return n.storeHasShifts
        ? tr('{n} NV chưa gán ca — không tính trễ').replaceAll('{n}', '${n.count}')
        : tr('Chưa thiết lập ca — chưa tính trễ');
  }

  /// Nhóm «Nhân sự · hôm nay» + băng thông báo khi có NV chưa gán ca (trễ / sớm không tính cho họ).
  Widget _hrmKpiGroup() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _kpiGroup('Nhân sự · hôm nay', _hrmKpis()),
          NoShiftNoticeBanner(
            notice: _todayNoShift,
            dense: true,
            margin: const EdgeInsets.only(top: SboxSpace.sm),
          ),
        ],
      );

  /// Hàng số liệu có tiêu đề — tách «Bán hàng · kỳ đã chọn» khỏi «Nhân sự · hôm nay» (trước nằm lẫn một lưới,
  /// chọn «Tháng này» thì doanh thu cả tháng đứng cạnh «Vắng hôm nay»).
  Widget _kpiGroup(String title, List<SboxKpi> items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: SboxSpace.sm),
            child: Text(tr(title), style: SboxType.captionStyle(SboxColors.textMuted).copyWith(fontWeight: FontWeight.w700)),
          ),
          SboxKpiStrip(items: items),
        ],
      );

  // ─── Biểu đồ ────────────────────────────────────────────────────

  /// Máy chủ cũ chỉ trả ngày có bán → điền đủ mọi ngày với 0 để trục ngày liên tục, khớp «7 ngày gần nhất».
  static List<Map<String, dynamic>> _fillDays(List<Map<String, dynamic>> rows, DateTime from, DateTime to) {
    final byDay = {for (final r in rows) '${r['date'] ?? ''}'.split('T').first: r};
    final out = <Map<String, dynamic>>[];
    for (var d = DateTime(from.year, from.month, from.day);
        !d.isAfter(to) && out.length < 92;
        d = DateTime(d.year, d.month, d.day + 1)) {
      out.add(byDay[_iso(d)] ?? {'date': _iso(d), 'revenue': 0, 'profit': 0});
    }
    return out;
  }

  /// Phần chờ số liệu: đang tải → vòng quay; lỗi → câu báo ngắn (nút «Thử lại» ở thanh trên).
  Widget _needSales(Widget Function() child) => _need(_sales != null, _salesError, child);

  Widget _needHrm(Widget Function() child) => _need(_trends.isNotEmpty, _hrmError, child);

  Widget _need(bool ready, String? error, Widget Function() child) => ready
      ? child()
      : SizedBox(
          height: 160,
          child: error == null
              ? const SboxLoading()
              : Center(child: Text(tr('Không tải được số liệu'), style: SboxType.captionStyle(SboxColors.textMuted))),
        );

  Widget _revenueChart({bool wide = false}) {
    final days = _salesDays;
    return SboxChartCard(
      title: _profitHidden ? 'Doanh thu' : 'Doanh thu & lợi nhuận',
      subtitle: _shortPeriod ? '7 ngày gần nhất' : _period.label,
      wide: wide,
      onMore: _can('PosSalesReport') ? () => _go('PosSalesReport') : null,
      child: _needSales(() => SboxBarChart(
        onTapIndex: _can('PosSalesReport') ? (_) => _go('PosSalesReport') : null,
        labels: [for (final d in days) _dayLabel(d['date'])],
        series: [
          SboxSeries(name: 'Doanh thu', values: [for (final d in days) _n(d['revenue'])]),
          if (!_profitHidden)
            SboxSeries(name: 'Lợi nhuận', values: [for (final d in days) _n(d['profit'])], color: SboxColors.success),
        ],
      )),
    );
  }

  /// Bốn loại của đồ thị chuyên cần — mỗi loại bật / tắt riêng (giữ trong phiên làm việc).
  static const _attKindDefs = [
    (key: 'present', label: 'Đi làm', color: SboxColors.primary),
    (key: 'onTime', label: 'Đúng giờ', color: SboxColors.success),
    (key: 'late', label: 'Đi trễ', color: SboxColors.warning),
    (key: 'absent', label: 'Vắng', color: SboxColors.danger),
  ];
  static final Set<String> _attKinds = {'present', 'onTime', 'late', 'absent'};

  void _toggleAttKind(String k) {
    setState(() {
      if (!_attKinds.contains(k)) {
        _attKinds.add(k);
      } else if (_attKinds.length > 1) {
        _attKinds.remove(k); // luôn còn ít nhất một loại
      }
    });
  }

  Widget _attKindChips() {
    return Wrap(spacing: SboxSpace.sm, runSpacing: SboxSpace.xs, children: [
      for (final k in _attKindDefs)
        Semantics(
          button: true,
          toggled: _attKinds.contains(k.key),
          child: InkWell(
            key: ValueKey('att-kind-${k.key}'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => _toggleAttKind(k.key),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: _attKinds.contains(k.key) ? k.color.withValues(alpha: 0.12) : Colors.transparent,
                border: Border.all(color: _attKinds.contains(k.key) ? k.color : SboxColors.border),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  _attKinds.contains(k.key) ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 14,
                  color: _attKinds.contains(k.key) ? k.color : SboxColors.slate400,
                ),
                const SizedBox(width: 6),
                Text(tr(k.label),
                    style: SboxType.smallStyle(_attKinds.contains(k.key) ? SboxColors.text : SboxColors.textMuted)
                        .copyWith(fontWeight: _attKinds.contains(k.key) ? SboxType.semibold : null)),
              ]),
            ),
          ),
        ),
    ]);
  }

  /// Số ngày xin API chuyên cần (luôn tính tới hôm nay — ô «hôm nay» đọc dòng cuối).
  /// Tháng này: từ ngày 1; tháng trước: từ ngày 1 tháng trước (biểu đồ lọc lại [_trendRows]).
  int get _trendFetchDays {
    final now = DateTime.now();
    final d0 = DateTime(now.year, now.month, now.day);
    return switch (_period) {
      SboxPeriod.thisMonth => now.day,
      SboxPeriod.lastMonth => d0.difference(DateTime(now.year, now.month - 1, 1)).inDays + 1,
      _ => _period.trendDays,
    };
  }

  /// Dòng chuyên cần vẽ trên biểu đồ — cùng kỳ với số bán hàng (trước: «Tháng này» vẫn vẽ 30 ngày gần nhất).
  List<Map<String, dynamic>> get _trendRows {
    if (_period != SboxPeriod.lastMonth) return _trends;
    final (f, t) = _period.range();
    return [
      for (final d in _trends)
        if (DateTime.tryParse('${d['date']}') case final x? when !x.isBefore(f) && !x.isAfter(t)) d,
    ];
  }

  String get _trendSubtitle => switch (_period) {
        SboxPeriod.thisMonth || SboxPeriod.lastMonth => _period.label,
        _ => '${_period.trendDays} ngày gần nhất',
      };

  Widget _attendanceChart({bool wide = false}) {
    final rows = _trendRows;
    final labels = [for (final d in rows) _dayLabel(d['date'])];
    final series = [
      for (final k in _attKindDefs)
        if (_attKinds.contains(k.key))
          SboxSeries(name: k.label, values: [for (final d in rows) _n(d[k.key])], color: k.color),
    ];
    void onTap(int i) {
      if (i < 0 || i >= rows.length) return;
      final d = rows[i];
      _showPeople('Ngày ${_dayLabel(d['date'])}: trễ / vắng / nghỉ', d, {'Late', 'Absent', 'On Leave'},
          subtitle: 'Đi làm ${_n(d['present']).round()} · đúng giờ ${_n(d['onTime']).round()} · '
              'trễ ${_n(d['late']).round()} · vắng ${_n(d['absent']).round()}');
    }

    String fmt(num? v) => '${SboxFmt.number(v ?? 0)} người';
    // Ít ngày: cột nhóm cạnh nhau (không chồng — «Đi làm» đã gồm đúng giờ + trễ). Nhiều ngày: đường cho dễ đọc.
    final chart = labels.length <= 10
        ? SboxBarChart(
            showLegend: false,
            onTapIndex: onTap,
            valueFormat: fmt,
            axisFormat: (v) => SboxFmt.number(v),
            labels: labels,
            series: series,
          )
        : SboxLineChart(
            showLegend: false,
            area: series.length == 1,
            onTapIndex: onTap,
            valueFormat: fmt,
            axisFormat: (v) => SboxFmt.number(v),
            labels: labels,
            series: series,
          );
    return SboxChartCard(
      title: 'Chuyên cần theo ngày',
      subtitle: '$_trendSubtitle · chạm ngày xem ai trễ / vắng',
      wide: wide,
      onMore: _can('AttendanceSummary') ? () => _go('AttendanceSummary') : null,
      child: _needHrm(() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _attKindChips(),
        const SizedBox(height: SboxSpace.md),
        chart,
      ])),
    );
  }

  Widget _todayAttendanceCard() {
    return SboxChartCard(
      title: 'Hôm nay',
      subtitle: 'Tình trạng đi làm',
      onMore: _can('AttendanceSummary') ? () => _go('AttendanceSummary') : null,
      child: _needHrm(() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SboxRatioBar(parts: [
          SboxSlice('Đúng giờ', (_today.checkedIn - _today.late).clamp(0, 1 << 30).toDouble(), color: SboxColors.success),
          SboxSlice('Trễ', _today.late.toDouble(), color: SboxColors.warning),
          SboxSlice('Vắng', _today.absent.toDouble(), color: SboxColors.danger),
          SboxSlice('Nghỉ phép', _today.leave.toDouble(), color: SboxColors.violet),
          if (_today.notYet > 0) SboxSlice('Chưa tới giờ vào ca', _today.notYet.toDouble(), color: SboxColors.slate400),
        ]),
        const SizedBox(height: SboxSpace.lg),
        Text(tr('Đi trễ nhiều nhất'), style: SboxType.captionStyle()),
        const SizedBox(height: SboxSpace.xs),
        if (_today.late == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SboxSpace.sm),
            child: Text(tr('Hôm nay chưa ai đi trễ'), style: SboxType.smallStyle(SboxColors.textMuted)),
          )
        else SboxRankList(
          emptyHeight: 60,
          color: SboxColors.warning,
          onTap: (_) => _openLateToday(),
          valueFormat: (v) => '${SboxFmt.number(v)} phút',
          items: [
            for (final e in _list(_todayTrend?['employees']).where((e) => e['status'] == 'Late').toList()
              ..sort((a, b) => _n(b['lateMinutes']).compareTo(_n(a['lateMinutes']))))
              SboxSlice('${e['fullName'] ?? ''}', _n(e['lateMinutes']), caption: '${e['department'] ?? ''}'),
          ],
        ),
      ])),
    );
  }

  Widget _paymentDonut() {
    final pays = _list(_sales?['byPayment']);
    return SboxChartCard(
      title: 'Cơ cấu thanh toán',
      subtitle: _period.label,
      onMore: _can('CashTransaction') ? () => _go('CashTransaction') : (_can('PosSalesReport') ? () => _go('PosSalesReport') : null),
      child: _needSales(() => SboxDonutChart(
        centerValue: SboxFmt.compact(_n(_sales?['totalPaid'])),
        centerLabel: 'Đã thu',
        slices: [for (final p in pays) SboxSlice('${p['paymentMethod'] ?? 'Khác'}', _n(p['total']))],
      )),
    );
  }

  Widget _topProducts() {
    return SboxChartCard(
      title: 'Top hàng bán chạy',
      subtitle: 'Theo doanh thu · ${_period.label}',
      onMore: _can('PosSalesReport') ? () => _go('PosSalesReport') : null,
      child: _needSales(() => SboxRankList(items: [
        for (final p in _list(_sales?['topProducts']))
          SboxSlice('${p['productName'] ?? ''}', _n(p['revenue']), caption: 'SL ${SboxFmt.number(_n(p['qty']))}'),
      ])),
    );
  }

  Widget _todoCard() {
    final allowHrm = _hasHrm, allowPos = _hasPos;
    IconData icon(String key) => switch (key) {
          'leave' => Icons.beach_access_outlined,
          'mobileAttendance' => Icons.phone_android_outlined,
          'correction' => Icons.edit_calendar_outlined,
          'shiftSwap' => Icons.swap_horiz_rounded,
          'scheduleReg' => Icons.how_to_reg_rounded,
          'advance' => Icons.request_quote_outlined,
          'outOfStock' => Icons.remove_shopping_cart_outlined,
          'lowStock' => Icons.inventory_outlined,
          'nearExpiry' => Icons.event_busy_outlined,
          'expiredLots' => Icons.dangerous_outlined,
          'onlinePending' => Icons.delivery_dining_outlined,
          'shippingIssue' => Icons.local_shipping_outlined,
          'codPending' => Icons.account_balance_wallet_outlined,
          _ => Icons.pending_actions_rounded,
        };
    SboxTone tone(String s) => switch (s) {
          'danger' => SboxTone.danger,
          'info' => SboxTone.brand,
          _ => SboxTone.warning,
        };
    (String, VoidCallback?)? target(String key) => switch (key) {
          'leave' => ('Leave', () => NavigationNotifier.leaveInitialTab.value = 1),
          'mobileAttendance' => ('AttendanceApproval', () => NavigationNotifier.attendanceApprovalTab.value = 1),
          'correction' => ('AttendanceApproval', () => NavigationNotifier.attendanceApprovalTab.value = 0),
          // «Duyệt lịch làm việc» giờ mở Ca làm việc → Cần duyệt (màn cũ chỉ khi thiếu quyền Ca làm việc).
          'shiftSwap' => ('ScheduleApproval', () => NavigationNotifier.scheduleApprovalTab.value = 3),
          'scheduleReg' => ('ScheduleApproval', () => NavigationNotifier.scheduleApprovalTab.value = 0),
          'advance' => ('AdvanceRequests', () => NavigationNotifier.advanceRequestsStatusFilter.value = 0),
          'outOfStock' || 'lowStock' => ('PosProducts', null),
          // Báo cáo hạn dùng (trước mở nhầm báo cáo bán hàng).
          'nearExpiry' || 'expiredLots' => (_can('PosReportExpiry') ? 'PosReportExpiry' : 'PosSalesReport', null),
          'onlinePending' => ('PosQrOrder', null),
          'shippingIssue' || 'codPending' => ('PosSaleOrders', null),
          _ => null,
        };
    final items = <SboxTodoItem>[];
    for (final t in _todos) {
      final g = '${t['group']}';
      if (g == 'hrm' && !allowHrm || g == 'pos' && !allowPos) continue;
      final key = '${t['key']}';
      final tg = target(key);
      final can = tg != null && _can(tg.$1);
      if (tg != null && !can && g == 'hrm') continue;
      items.add(SboxTodoItem(
        label: '${t['label'] ?? key}',
        count: _n(t['count']).round(),
        tone: tone('${t['severity']}'),
        icon: icon(key),
        // Hàng hết / dưới tối thiểu / lô hạn dùng: mở đúng danh sách đã lọc sẵn, không phải cả danh mục.
        onTap: !can
            ? null
            : switch (key) {
                'outOfStock' => () => _push(const PosProductsScreen(initialStockFilter: PosStockFilter.outOfStock)),
                'lowStock' => () => _push(const PosProductsScreen(initialStockFilter: PosStockFilter.belowMin)),
                'nearExpiry' || 'expiredLots' => () => _push(const PosReportsScreen(initialTab: 2, lockTab: true)),
                _ => () => _go(tg.$1, before: tg.$2),
              },
      ));
    }
    // Kho: dùng số liệu tồn kho khi API việc cần làm chưa có (máy chủ cũ).
    if (_hasPos && !_todos.any((t) => t['key'] == 'outOfStock') && _stock != null) {
      items.add(SboxTodoItem(
          label: 'Hàng đã hết',
          count: _n(_stock!['outOfStockCount']).round(),
          tone: SboxTone.danger,
          icon: Icons.remove_shopping_cart_outlined,
          onTap: _can('PosProducts')
              ? () => _push(const PosProductsScreen(initialStockFilter: PosStockFilter.outOfStock))
              : null));
    }
    final total = items.fold<int>(0, (s, e) => s + e.count);
    return SboxChartCard(
      title: 'Việc cần xử lý',
      subtitle: _todoError != null && _todos.isEmpty
          ? 'Không tải được số liệu'
          : total == 0
              ? (_loading ? 'Đang tải số liệu…' : 'Đã xử lý hết')
              : '$total việc đang chờ',
      child: _todoError != null && _todos.isEmpty
          ? Align(
              alignment: Alignment.centerLeft,
              child: SboxButton.secondary(
                  label: 'Thử lại', icon: Icons.refresh_rounded, size: SboxButtonSize.sm, onPressed: _load),
            )
          : SboxTodoList(items: items),
    );
  }

  Widget _staffTable() {
    if (_sales == null) return SboxCard(child: _needSales(() => const SizedBox.shrink()));
    final rows = _list(_sales?['topEmployees']);
    // Tỷ trọng trên doanh thu cả kỳ (bảng chỉ có 200 người bán nhiều nhất).
    final listed = rows.fold<double>(0, (s, r) => s + _n(r['revenue']));
    final all = _n(_sales?['totalRevenue']);
    final total = all > listed ? all : listed;
    return SboxDataTable<Map<String, dynamic>>(
      rows: rows,
      pageSize: 10,
      emptyTitle: 'Chưa có đơn bán trong kỳ',
      // Bấm một nhân viên → các đơn người đó bán trong kỳ.
      onRowTap: (r) => _openOrders(
        soldBy: '${r['soldBy'] ?? ''}'.isEmpty ? null : '${r['soldBy']}',
        soldByLabel: '${r['displayName'] ?? r['soldBy'] ?? ''}',
      ),
      columns: [
        SboxColumn(label: 'Nhân viên', primary: true, flex: 3, text: (r) => '${r['displayName'] ?? r['soldBy'] ?? '—'}', sortValue: (r) => '${r['displayName'] ?? r['soldBy'] ?? ''}'),
        // Doanh thu đứng trước: thẻ điện thoại đưa cột số đầu tiên lên góc phải không kèm nhãn —
        // trước là «8» (số đơn) trơ trọi.
        SboxColumn(label: 'Doanh thu', numeric: true, flex: 2, text: (r) => SboxFmt.money(_n(r['revenue'])), sortValue: (r) => _n(r['revenue'])),
        SboxColumn(label: 'Số đơn', numeric: true, flex: 1, text: (r) => SboxFmt.number(_n(r['orderCount'])), sortValue: (r) => _n(r['orderCount'])),
        SboxColumn(
            label: 'TB/đơn',
            numeric: true,
            flex: 2,
            hideOnMobile: true,
            text: (r) => SboxFmt.money(_n(r['orderCount']) > 0 ? _n(r['revenue']) / _n(r['orderCount']) : 0),
            sortValue: (r) => _n(r['orderCount']) > 0 ? _n(r['revenue']) / _n(r['orderCount']) : 0),
        SboxColumn(label: 'Tỷ trọng', numeric: true, flex: 1, text: (r) => SboxFmt.pct(total > 0 ? _n(r['revenue']) / total * 100 : 0), sortValue: (r) => _n(r['revenue'])),
      ],
    );
  }

  /// Dòng hôm nay của chuyên cần: máy chủ luôn trả tới hôm nay (giờ Việt Nam), không so với đồng hồ của máy đang xem.
  Map<String, dynamic>? get _todayTrend => _trends.lastOrNull;

  // ─── Lương hôm nay ───────────────────────────────────────────────

  /// Lương phát sinh hôm nay của từng NV (tạm tính theo công đã chấm): lương công + tăng ca + phụ cấp ngày / ca.
  Widget _payTodayCard() {
    final rows = <({String name, double work, double ot, double allow})>[];
    for (final r in _payToday ?? const <Map<String, dynamic>>[]) {
      final work = _n(r['workSalary']), ot = _n(r['otSalary']);
      final allow = _n(r['allowanceDailyEarned']) + _n(r['allowanceShift']);
      if (work + ot + allow <= 0) continue;
      rows.add((name: '${r['name'] ?? ''}', work: work, ot: ot, allow: allow));
    }
    rows.sort((a, b) => (b.work + b.ot + b.allow).compareTo(a.work + a.ot + a.allow));
    final total = rows.fold<double>(0, (s, r) => s + r.work + r.ot + r.allow);
    final top = rows.take(10).toList();
    // Nhãn trục: nhiều cột trên điện thoại chỉ đủ chỗ cho tên gọi («Bình»), ít cột giữ 2 chữ cuối.
    String short(String n) {
      final parts = n.trim().split(RegExp(r'\s+'));
      if (top.length > 5) return parts.last;
      return parts.length <= 2 ? n : parts.sublist(parts.length - 2).join(' ');
    }

    final waiting = _payLoading && _payToday == null;
    return SboxChartCard(
      title: 'Lương hôm nay (tạm tính)',
      subtitle: waiting
          ? 'Đang tính…'
          : _payFailed && _payToday == null
              ? 'Không tải được số liệu'
              : rows.isEmpty
              ? 'Chưa có công hôm nay'
              : 'Tổng ${SboxFmt.money(total)} · ${rows.length} nhân viên có công',
      onMore: () => _go('Payroll'),
      child: waiting
          ? const SizedBox(height: 120, child: SboxLoading())
          : _payFailed && _payToday == null
          ? _need(false, 'Không tải được số liệu', () => const SizedBox.shrink())
          // Chưa ai đủ công: một dòng nói khi nào có số, không để khung biểu đồ trống chiếm nửa màn hình điện thoại.
          : rows.isEmpty
          ? Text(tr('Có số liệu khi nhân viên đã chấm đủ giờ vào và giờ ra'), style: SboxType.smallStyle(SboxColors.textMuted))
          : SboxBarChart(
              stacked: true,
              onTapIndex: (_) => _go('Payroll'),
              labels: [for (final r in top) short(r.name)],
              series: [
                SboxSeries(name: 'Lương công', values: [for (final r in top) r.work]),
                SboxSeries(name: 'Tăng ca', values: [for (final r in top) r.ot], color: SboxColors.warning),
                SboxSeries(name: 'Phụ cấp', values: [for (final r in top) r.allow], color: SboxColors.success),
              ],
            ),
    );
  }

  // ─── Tin mới: truyền thông, công việc, KPI, phản ánh, sản lượng ─────

  Map<String, dynamic> _hl(String key) =>
      _highlights?[key] is Map ? Map<String, dynamic>.from(_highlights![key] as Map) : const {};

  String _when(dynamic iso) {
    final d = DateTime.tryParse('${iso ?? ''}');
    if (d == null) return '';
    final l = d.isUtc ? d.toLocal() : d;
    final now = DateTime.now();
    if (l.year == now.year && l.month == now.month && l.day == now.day) {
      return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
    }
    return '${l.day.toString().padLeft(2, '0')}/${l.month.toString().padLeft(2, '0')}';
  }

  Widget _newsCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required String module,
    List<(String, SboxTone)> chips = const [],
    required List<Map<String, dynamic>> items,
    bool showWhen = true,
  }) {
    return SboxChartCard(
      title: title,
      subtitle: subtitle,
      onMore: () => _go(module),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (chips.isNotEmpty)
          Wrap(spacing: SboxSpace.sm, runSpacing: SboxSpace.xs, children: [
            for (final c in chips) SboxStatusChip(label: c.$1, tone: c.$2),
          ]),
        if (chips.isNotEmpty && items.isNotEmpty) const SizedBox(height: SboxSpace.sm),
        for (final it in items)
          InkWell(
            onTap: () => _go(module),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Icon(icon, size: 18, color: SboxColors.textMuted),
                const SizedBox(width: SboxSpace.sm),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${it['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    if ('${it['detail'] ?? ''}'.isNotEmpty)
                      Text('${it['detail']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SboxType.captionStyle(SboxColors.textMuted)),
                  ]),
                ),
                if (showWhen && _when(it['when']).isNotEmpty)
                  Text(_when(it['when']), style: SboxType.captionStyle(SboxColors.textMuted)),
              ]),
            ),
          ),
      ]),
    );
  }

  /// Chỉ khối có tin mới và người xem mở được module.
  List<Widget> _newsCards() {
    if (_highlights == null) return const [];
    final out = <Widget>[];
    final comm = _hl('communication');
    if (comm['hasNews'] == true && _can('Communication')) {
      out.add(_newsCard(
        title: 'Truyền thông nội bộ',
        subtitle: '${_n(comm['count']).round()} bài mới trong 3 ngày',
        icon: Icons.campaign_outlined,
        module: 'Communication',
        items: _list(comm['items']),
      ));
    }
    final task = _hl('tasks');
    if (task['hasNews'] == true && _can('Task')) {
      out.add(_newsCard(
        title: 'Công việc',
        subtitle: 'Hôm nay',
        icon: Icons.task_alt_outlined,
        module: 'Task',
        chips: [
          if (_n(task['overdue']) > 0) ('Quá hạn ${_n(task['overdue']).round()}', SboxTone.danger),
          if (_n(task['dueToday']) > 0) ('Hạn hôm nay ${_n(task['dueToday']).round()}', SboxTone.warning),
          if (_n(task['newToday']) > 0) ('Mới giao ${_n(task['newToday']).round()}', SboxTone.brand),
          if (_n(task['doneToday']) > 0) ('Xong ${_n(task['doneToday']).round()}', SboxTone.success),
        ],
        items: _list(task['items']),
      ));
    }
    final kpi = _hl('kpi');
    if (kpi['hasNews'] == true && _can('KPI')) {
      out.add(_newsCard(
        title: 'KPI',
        subtitle: [
          '${_n(kpi['updated']).round()} kết quả mới cập nhật',
          if ('${kpi['periodName'] ?? ''}'.isNotEmpty) '${kpi['periodName']}',
        ].join(' · '),
        icon: Icons.insights_outlined,
        module: 'KPI',
        chips: [
          if (kpi['avgCompletion'] != null) ('Hoàn thành TB ${SboxFmt.pct(_n(kpi['avgCompletion']))}', SboxTone.brand),
        ],
        items: _list(kpi['items']),
        showWhen: false,
      ));
    }
    final fb = _hl('feedback');
    if (fb['hasNews'] == true && _can('Feedback')) {
      out.add(_newsCard(
        title: 'Phản ánh / ý kiến',
        subtitle: '${_n(fb['pending']).round()} chưa xử lý · ${_n(fb['newCount']).round()} mới trong 3 ngày',
        icon: Icons.forum_outlined,
        module: 'Feedback',
        items: _list(fb['items']),
      ));
    }
    final prod = _hl('production');
    if (prod['hasNews'] == true && _can('Production')) {
      out.add(_newsCard(
        title: 'Sản lượng hôm nay',
        subtitle: '${_n(prod['entries']).round()} lượt nhập · ${_n(prod['employees']).round()} nhân viên',
        icon: Icons.precision_manufacturing_outlined,
        module: 'Production',
        chips: [
          ('SL ${SboxFmt.number(_n(prod['quantity']))}', SboxTone.brand),
          if (_n(prod['amount']) > 0) (SboxFmt.money(_n(prod['amount'])), SboxTone.success),
        ],
        items: _list(prod['items']),
        showWhen: false,
      ));
    }
    return out;
  }

  // ─── Bố cục ─────────────────────────────────────────────────────

  static String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String get _subtitle => [
        tr(_mode == OverviewMode.hrm
            ? 'Chấm công, nghỉ phép và việc chờ duyệt'
            : 'Số liệu ${_period.label.toLowerCase()} so với $_compareLabel'),
        // Quán bán qua nửa đêm: nói rõ «hôm nay» bắt đầu từ mấy giờ.
        if (_hasPos && _shortPeriod && _dayStartHour > 0) tr('ngày bán tính từ $_dayStartHour giờ'),
        if (_updatedAt != null) tr('cập nhật ${_hm(_updatedAt!)}'),
      ].join(' · ');

  /// Báo phần nào chưa tải được + «Thử lại»; đang có số cũ thì ghi rõ là số lúc mấy giờ.
  Widget? _errorBar() {
    final msg = _salesError ?? _hrmError;
    if (msg == null) return null;
    final hasOld = (_salesError == null || _sales != null) && (_hrmError == null || _trends.isNotEmpty);
    final at = _updatedAt;
    return Container(
      padding: const EdgeInsets.fromLTRB(SboxSpace.md, SboxSpace.xs, SboxSpace.xs, SboxSpace.xs),
      decoration: BoxDecoration(color: SboxTone.warning.bg, borderRadius: SboxRadius.mdAll),
      child: Row(children: [
        Icon(Icons.cloud_off_rounded, size: 18, color: SboxTone.warning.solid),
        const SizedBox(width: SboxSpace.sm),
        Expanded(
          child: Text(
            hasOld && at != null
                ? tr('Chưa làm mới được — đang hiện số liệu lúc ${_hm(at)}')
                : [tr('Không tải được số liệu'), if (msg != 'Không tải được số liệu') tr(msg)].join(': '),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: SboxType.smallStyle(SboxColors.text),
          ),
        ),
        SboxButton.ghost(label: 'Thử lại', size: SboxButtonSize.sm, onPressed: _loading ? null : _load),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final header = SboxPageHeader(
      title: _title,
      subtitle: _subtitle,
      actions: [
        // Điện thoại kéo xuống để làm mới; máy tính cần nút.
        if (!SboxBreakpoints.isMobile(context))
          SboxIconButton(icon: Icons.refresh_rounded, tooltip: tr('Tải lại số liệu'), onPressed: _loading ? null : _load),
      ],
    );
    final filters = _mode == OverviewMode.hrm
        ? null
        : SboxPeriodBar(
            value: _period,
            onChanged: _setPeriod,
            options: const [SboxPeriod.today, SboxPeriod.yesterday, SboxPeriod.last7, SboxPeriod.thisMonth, SboxPeriod.lastMonth],
          );

    if (_loading && _sales == null && _trends.isEmpty && _todos.isEmpty && _salesError == null && _hrmError == null) {
      return SboxReportLayout(header: header, filters: filters, children: const [SizedBox(height: 240, child: SboxLoading(message: 'Đang tải số liệu…'))]);
    }

    final List<SboxKpi> kpis;
    final List<Widget> charts;
    Widget? table;
    String? tableTitle;
    final kpiGroups = <Widget>[];
    // Không có quyền xem việc cần làm thì chỉ còn hàng hết (nếu xem được tồn kho).
    final todo = _todoDenied && _stock == null ? null : _todoCard();
    switch (_mode) {
      case OverviewMode.hrm:
        kpis = const [];
        kpiGroups.add(_hrmKpiGroup());
        charts = [
          _attendanceChart(),
          if (todo != null) todo,
          _todayAttendanceCard(),
          if (_can('Payroll')) _payTodayCard(),
          ..._newsCards(),
        ];
      case OverviewMode.pos:
        kpis = const [];
        kpiGroups.add(_kpiGroup('Bán hàng · ${_period.label}', [..._posKpis(), ..._moneyKpis()]));
        charts = [_revenueChart(), if (todo != null) todo, ..._newsCards(), _topProducts(), _paymentDonut()];
        table = _staffTable();
        tableTitle = 'Doanh thu theo nhân viên bán';
      case OverviewMode.combined:
        kpis = const [];
        kpiGroups
          ..add(_kpiGroup('Bán hàng · ${_period.label}', [..._posKpis(), ..._moneyKpis()]))
          ..add(_hrmKpiGroup());
        charts = [
          _revenueChart(),
          _attendanceChart(),
          if (todo != null) todo,
          _todayAttendanceCard(),
          if (_can('Payroll')) _payTodayCard(),
          ..._newsCards(),
          _topProducts(),
          _paymentDonut(),
        ];
        table = _staffTable();
        tableTitle = 'Doanh thu theo nhân viên bán';
    }
    return Stack(children: [
      SboxReportLayout(
        header: widget.leading.isEmpty ? header : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, const SizedBox(height: SboxSpace.md), ...widget.leading]),
        filters: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (filters != null) ...[filters, const SizedBox(height: SboxSpace.md)],
          if (_errorBar() case final bar?) ...[bar, const SizedBox(height: SboxSpace.md)],
          for (var i = 0; i < kpiGroups.length; i++) ...[
            if (i > 0) const SizedBox(height: SboxSpace.lg),
            kpiGroups[i],
          ],
        ]),
        kpis: kpis,
        charts: charts,
        table: table,
        tableTitle: tableTitle,
        onRefresh: _load,
      ),
      if (_loading) const Positioned(left: 0, right: 0, top: 0, child: LinearProgressIndicator(minHeight: 2)),
    ]);
  }
}
