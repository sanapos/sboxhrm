import '../../widgets/export_file_icon.dart';
import 'dart:async';
import '../../utils/export_permission_guard.dart';

import 'package:flutter/material.dart';
import '../../utils/api_datetime.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/pos_end_of_day_report.dart';
import '../../models/pos_sell_industry.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/pos_end_of_day_print.dart';
import '../../utils/pos_end_of_day_shifts.dart';
import '../../utils/pos_report_export.dart';
import 'pos_customer_debt_report_screen.dart';
import '../../utils/pos_report_open.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../utils/pos_resource_words.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/media_query_safe_padding.dart';
import '../../utils/store_role_helper.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/pos/pos_mobile_widgets.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/pos_list_filters.dart';
import '../../widgets/sbox/sbox_ui.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
const _kiotBlue = PosTheme.kiotBlue;
final _money = NumberFormat('#,##0', 'vi_VN');
final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
final _dtFmt = DateFormat('dd/MM/yyyy HH:mm');

/// Màn hình tổng kết cuối ngày theo nhân viên (bill + A4).
class PosEndOfDayScreen extends StatefulWidget {
  const PosEndOfDayScreen({super.key});

  @override
  State<PosEndOfDayScreen> createState() => _PosEndOfDayScreenState();
}

class _PosEndOfDayScreenState extends State<PosEndOfDayScreen> {
  final _api = ApiService();

  PosKiotTimeFilterState _time = PosKiotTimeFilterState(
    preset: PosKiotTimePreset.today,
    isCustom: false,
  );
  PosEndOfDayPrintFormat _format = PosEndOfDayPrintFormat.bill58;
  /// Khổ bill của máy in đã cài; null = chưa có máy in nên cho chọn tay K58 / K80.
  PosEndOfDayPrintFormat? _printerFormat;
  String _filterBy = 'soldByEmployee';
  /// Mặc định tắt: phiếu cuối ngày chỉ cần các dòng tổng; cần món nào bán bao nhiêu thì tích thêm.
  bool _showProductDetail = false;
  bool _loading = false;
  String? _error;
  PosEndOfDayReport? _report;
  List<PosEndOfDayStaff> _staff = [];
  String? _selectedStaffKey;
  bool _canPickStaff = false;
  PosStoreSellSettingsDto? _sellSettings;
  bool _savingOvernight = false;
  final _pngKey = GlobalKey();
  List<Map<String, dynamic>> _cashierShifts = const [];
  bool _cashierShiftEnabled = false;
  /// Quản lý / admin: phiếu có thêm chi tiết từng ca sau phần tổng (máy chủ chỉ trả ca của mình cho thu ngân).
  bool _isManager = false;
  bool _showShiftDetail = true;
  List<Map<String, dynamic>>? _shiftDetails;
  Future<List<Map<String, dynamic>>>? _shiftDetailsFuture;
  bool _printing = false;
  bool _filtersOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAndLoad());
  }

  Future<void> _initAndLoad() async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    _isManager = StoreRoleHelper.isManagerOrAbove(auth.userRole);
    unawaited(_loadPrinterFormat());
    _canPickStaff = _isManager ||
        perm.canViewAllPosStaffReports();
    // Thiết lập bán hàng và DS nhân viên độc lập → tải song song;
    // báo cáo cần cả hai (giờ chốt ngày + NV đã chọn) nên chạy sau.
    await Future.wait([_loadSellSettings(), _loadStaff()]);
    await _loadReport();
  }

  Future<void> _loadPrinterFormat() async {
    try {
      final f = await resolvePosEndOfDayBillFormat();
      if (!mounted || f == null) return;
      setState(() {
        _printerFormat = f;
        if (_format.isThermalBill) _format = f;
      });
    } catch (e) {
      debugPrint('EOD printer paper: $e');
    }
  }

  Future<void> _loadSellSettings() async {
    final r = await PosSellSettingsHelper(_api).load();
    if (!mounted) return;
    if (r.settings != null) {
      setState(() => _sellSettings = r.settings);
    }
  }

  Future<void> _setOvernight(bool enabled, {int? hour}) async {
    final cur = _sellSettings;
    if (cur == null || _savingOvernight) return;
    setState(() => _savingOvernight = true);
    final next = cur.copyWith(
      reportDayStartHour: enabled ? (hour ?? (cur.reportDayStartHour > 0 ? cur.reportDayStartHour : 6)) : 0,
    );
    final r = await PosSellSettingsHelper(_api).save(next, applyDefaults: false, base: cur);
    if (!mounted) return;
    setState(() => _savingOvernight = false);
    if (r.settings != null) {
      setState(() => _sellSettings = r.settings);
      await _loadStaff();
      await _loadReport();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: tr(r.error ?? 'Thử lại'),
      );
    }
  }

  (DateTime?, DateTime?) get _range => _time.resolvedRange;

  Future<void> _loadStaff() async {
    final from = _range.$1;
    final to = _range.$2;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final res = await _api.getPosEndOfDayStaff(
      from: from,
      to: to,
      filterBy: _filterBy,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is List) {
      final list = (res['data'] as List)
          .whereType<Map>()
          .map((e) => PosEndOfDayStaff.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      setState(() {
        _staff = list;
        if (!_canPickStaff) {
          // Thu ngân: luôn khóa theo tài khoản đang đăng nhập (không bỏ filter).
          _selectedStaffKey = _selfStaffKey(auth, list);
        } else if (_selectedStaffKey != null &&
            list.every((s) => _staffKey(s) != _selectedStaffKey)) {
          _selectedStaffKey = null;
        }
      });
    } else if (!_canPickStaff) {
      setState(() {
        _selectedStaffKey = _selfStaffKey(auth, const []);
      });
    }
  }

  String? _staffKey(PosEndOfDayStaff s) =>
      _filterBy == 'soldByEmployee' ? s.employeeId : s.email;

  /// Key lọc theo user hiện tại; ưu tiên khớp danh sách staff API.
  String? _selfStaffKey(AuthProvider auth, List<PosEndOfDayStaff> list) {
    final user = auth.user;
    if (user == null) return null;
    if (_filterBy == 'soldByEmployee') {
      final eid = (user.employeeId ?? '').trim();
      if (eid.isNotEmpty) {
        final hit = list.where((s) => (s.employeeId ?? '') == eid);
        if (hit.isNotEmpty) return hit.first.employeeId;
        return eid;
      }
      final email = user.email.trim();
      if (email.isNotEmpty) return email;
      return null;
    }
    final email = user.email.trim();
    if (email.isNotEmpty) {
      final hit = list.where(
          (s) => s.email.toLowerCase() == email.toLowerCase());
      if (hit.isNotEmpty) return hit.first.email;
      return email;
    }
    return null;
  }

  String _selfAccountLabel() {
    final user = Provider.of<AuthProvider>(context, listen: false).user;
    final name = (user?.fullName ?? '').trim();
    if (name.isNotEmpty) return name;
    final email = (user?.email ?? '').trim();
    if (email.isNotEmpty) return email;
    return 'tài khoản đang đăng nhập';
  }

  bool get _canShowShifts => _isManager && _cashierShifts.isNotEmpty;
  bool get _tooManyShifts => _cashierShifts.length > kPosEodMaxShiftDetails;
  bool get _shiftDetailOn => _canShowShifts && !_tooManyShifts && _showShiftDetail;

  /// Tải tổng kết từng ca sau khi đã hiện phần tổng — không bắt người dùng chờ.
  void _startShiftDetails() {
    if (!_shiftDetailOn || _shiftDetailsFuture != null) return;
    final future = loadPosEodShiftDetails(
      _cashierShifts,
      _api.getPosCashierShiftSummary,
      displayName: (by) {
        for (final s in _staff) {
          if (s.email.toLowerCase() == by.toLowerCase() && s.displayName.trim().isNotEmpty) {
            return s.displayName.trim();
          }
        }
        return by;
      },
    );
    _shiftDetailsFuture = future;
    unawaited(future.then((v) {
      // Đổi ngày / nhân viên trong lúc tải: bỏ kết quả của kỳ cũ.
      if (mounted && identical(_shiftDetailsFuture, future)) setState(() => _shiftDetails = v);
    }));
  }

  Future<void> _loadReport() async {
    setState(() {
      _loading = true;
      _shiftDetails = null;
      _shiftDetailsFuture = null;
      _error = null;
    });
    final from = _range.$1;
    final to = _range.$2;
    // Luôn gửi staff đã chọn (kể cả thu ngân) — trước đây chỉ gửi khi manager.
    final staffKey = _selectedStaffKey;
    final res = await _api.getPosEndOfDayReport(
      from: from,
      to: to,
      staffEmail: _filterBy != 'soldByEmployee' ? staffKey : null,
      soldByEmployeeId: _filterBy == 'soldByEmployee' ? staffKey : null,
      filterBy: _filterBy,
      includeProductDetail: _showProductDetail,
      includeTransactions: _format == PosEndOfDayPrintFormat.a4,
    );

    // Ca thu ngân trong cùng kỳ — tham chiếu đếm két, không cộng vào doanh thu EOD.
    String? openedBy;
    if (staffKey != null && staffKey.isNotEmpty) {
      if (_filterBy == 'soldByEmployee') {
        final hit = _staff.where((s) => s.employeeId == staffKey);
        openedBy = hit.isNotEmpty ? hit.first.email : null;
      } else {
        openedBy = staffKey;
      }
    }
    // Khi lọc theo employeeId mà không có email → không lọc openedBy (manager xem tất cả).
    final shiftRes = await _api.getPosCashierShifts(
      from: from,
      to: to,
      openedBy: openedBy,
      // Hồ sơ NV có email khác email đăng nhập → máy chủ tìm theo tài khoản gắn hồ sơ.
      openedByEmployeeId: _filterBy == 'soldByEmployee' && staffKey != null && staffKey.isNotEmpty ? staffKey : null,
      dayStartHour: _sellSettings?.reportDayStartHour,
    );

    if (!mounted) return;
    List<Map<String, dynamic>> shifts = const [];
    var shiftEnabled = _sellSettings?.enableCashierShift == true;
    if (shiftRes['isSuccess'] == true && shiftRes['data'] is Map) {
      final d = Map<String, dynamic>.from(shiftRes['data'] as Map);
      shiftEnabled = d['enabled'] == true || shiftEnabled;
      final items = d['items'];
      if (items is List) {
        shifts = items
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    }

    if (res['isSuccess'] == true && res['data'] is Map) {
      setState(() {
        _report = PosEndOfDayReport.fromJson(
            Map<String, dynamic>.from(res['data'] as Map));
        _cashierShifts = shifts;
        _cashierShiftEnabled = shiftEnabled;
        _loading = false;
      });
      _startShiftDetails();
    } else {
      setState(() {
        _error = res['message']?.toString() ?? 'Không tải được báo cáo';
        _cashierShifts = shifts;
        _cashierShiftEnabled = shiftEnabled;
        _loading = false;
      });
    }
  }

  Future<void> _exportExcel() async {
    if (!ensureCanExport(context, 'PosReportEndOfDay')) return;
    final r = _report;
    if (r == null) return;
    final txRows = r.transactions.isEmpty
        ? <List<dynamic>>[
            ['Số HĐ', r.orderCount],
            ['Doanh thu', r.totalSales],
            if (r.lineDiscountTotal > 0) ['CK mặt hàng', r.lineDiscountTotal],
            ['Chiết khấu đơn', r.orderDiscount],
            if (r.voucherDiscount > 0) ['Voucher', r.voucherDiscount],
            if (r.pointsDiscount > 0) ['CK điểm', r.pointsDiscount],
            ['VAT', r.vat],
            if (r.surchargeTotal > 0) ['Phụ thu', r.surchargeTotal],
            if (r.deliveryFeeTotal > 0) ['Phí giao hàng', r.deliveryFeeTotal],
            ['DT thuần', r.netSales],
            ['Hoàn trả', r.refundTotal],
            ['Tiền mặt', r.cashTotal],
            ['Công nợ', r.debtTotal],
            ['Thực thu HĐ', r.actualReceived],
            ['Thu cọc', r.depositCollected],
            ['Hoàn cọc', r.depositRefunded],
            ['Mất cọc', r.depositForfeited],
            ['Cọc đang giữ', r.depositHeld],
            ['Thu nợ khách', r.debtCollected],
            ['Hoàn tiền trả hàng', r.refundPaid],
            ['Tiền mặt két', r.drawerCash],
            ['Quỹ vào hôm nay', r.fundInToday],
            for (final p in r.payments)
              ['PTTT · ${p.paymentMethod}', p.total],
            for (final p in r.products)
              ['SP · ${p.productName}', p.qty],
          ]
        : [
            for (final t in r.transactions)
              [
                t.orderNo,
                _dtFmt.format(t.createdAt.toLocal()),
                t.paymentMethod,
                t.qty,
                t.revenue,
                t.vat,
                t.actualReceived,
                t.closedOffDay ? 'Chốt ngày khác' : (t.note ?? ''),
              ],
          ];
    await PosReportExport.excel(
      context: context,
      title: 'Tổng kết cuối ngày',
      sheetName: r.transactions.isEmpty ? 'Cuoi ngay' : 'Hoa don',
      filePrefix: 'POS_CuoiNgay',
      periodLabel: _time.exportLabel,
      filterLabel: r.staffName,
      headers: r.transactions.isEmpty
          ? const ['Hạng mục', 'Giá trị']
          : const [
              'Mã HĐ',
              'Giờ',
              'PTTT',
              'SL',
              'DT',
              'VAT',
              'Thực thu',
              'Ghi chú',
            ],
      rows: txRows,
      summaryLines: [
        'Số HĐ: ${r.orderCount}',
        'Doanh thu: ${r.totalSales}',
        'Thực thu: ${r.actualReceived}',
        'Công nợ: ${r.debtTotal}',
      ],
    );
  }

  Future<void> _print() async {
    final r = _report;
    if (r == null || _printing) return;
    setState(() => _printing = true);
    try {
      // Bấm In khi chi tiết ca còn đang tải: chờ xong rồi mới in, không ra phiếu thiếu ca.
      final shifts = _shiftDetailOn
          ? await (_shiftDetailsFuture ?? Future.value(const <Map<String, dynamic>>[]))
          : const <Map<String, dynamic>>[];
      if (!mounted) return;
      await printPosEndOfDayReport(
        context,
        r,
        format: _format,
        showProductDetail: _showProductDetail,
        shifts: shifts,
      );
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  /// Khung xem trước: các dòng «từng ca» đúng như trên giấy.
  List<Widget> _shiftPreview(PosEndOfDayReport r, Widget Function(String title) section) {
    if (!_shiftDetailOn) return const [];
    final d = _shiftDetails;
    if (d == null) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(tr('Đang tải chi tiết từng ca…'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: SboxColors.slate600)),
        ),
      ];
    }
    return [
      for (final e in buildPosEodShiftRows(r, d))
        if (e.left.startsWith('>> ')) ...[
          const Divider(height: 16),
          section(e.left.substring(3)),
        ] else
          _summaryLine('', e.left, e.right, indent: true, bold: e.bold),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hideAppBar = HrmPageChrome.hideInPageTitle(context);
    final showBack = PosHubScope.pushedSubPageOf(context) ||
        HrmPageChrome.isPushedOverShell(context);
    return withFallbackTopInset(
      context,
      Scaffold(
      backgroundColor: SboxColors.slate100,
      appBar: hideAppBar
          ? null
          : AppBar(
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(SboxColors.text),
              surfaceTintColor: Colors.white,
              elevation: 0,
              automaticallyImplyLeading: showBack,
              title: Text(tr('Tổng kết cuối ngày')),
            ),
      body: Column(
        children: [
          _buildToolbar(),
          Expanded(child: _buildBody()),
          _buildBottomBar(),
        ],
      ),
    ),
    );
  }

  Widget _buildToolbar() {
    String staffLabel(PosEndOfDayStaff st) => st.displayName;
    final filters = Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PosTimeRangeChip(
              label: 'Kỳ',
              state: _time,
              onChanged: (v) async {
                setState(() => _time = v);
                await _loadStaff();
                await _loadReport();
              },
            ),
            if (_canPickStaff) ...[
              PosPickChip(
                label: 'Nhân viên',
                value: _selectedStaffKey,
                allLabel: 'Tất cả nhân viên',
                options: {
                  for (final st in _staff)
                    if (_staffKey(st) != null) _staffKey(st)!: staffLabel(st),
                },
                onChanged: (v) async {
                  if (_loading) return;
                  setState(() => _selectedStaffKey = v);
                  await _loadReport();
                },
              ),
              SboxFilterChip<String>(
                label: 'Lọc theo',
                value: _filterBy,
                options: const {'soldBy': 'Người bán', 'soldByEmployee': 'NV (hồ sơ)', 'createdBy': 'Người tạo'},
                onChanged: (v) async {
                  if (_loading) return;
                  setState(() {
                    _filterBy = v;
                    _selectedStaffKey = null;
                  });
                  await _loadStaff();
                  await _loadReport();
                },
              ),
            ] else
              PosChipFrame(label: '', value: 'Chỉ ${_selfAccountLabel()}', icon: Icons.person_outline),
            FilterChip(
              label: Text(tr(_sellSettings?.overnightReportEnabled == true
                  ? 'Qua đêm ${_sellSettings!.reportDayStartHour.toString().padLeft(2, '0')}:00'
                  : 'Cắt ngày lúc 0:00')),
              selected: _sellSettings?.overnightReportEnabled == true,
              onSelected: (_loading || _savingOvernight || !_canPickStaff)
                  ? null
                  : (v) => unawaited(_setOvernight(v)),
            ),
            if (_sellSettings?.overnightReportEnabled == true && _canPickStaff)
              SboxFilterChip<int>(
                label: 'Giờ cắt',
                value: (_sellSettings!.reportDayStartHour).clamp(1, 12),
                options: {for (var h = 1; h <= 12; h++) h: '${h.toString().padLeft(2, '0')}:00'},
                onChanged: (v) {
                  if (_loading || _savingOvernight) return;
                  unawaited(_setOvernight(true, hour: v));
                },
              ),
            SboxFilterChip<PosEndOfDayPrintFormat>(
              label: 'Mẫu in',
              value: _format,
              // Giấy ra theo khổ máy in đã cài nên không cho chọn khổ khác — chọn cũng không đổi được giấy.
              options: {
                if (_printerFormat != PosEndOfDayPrintFormat.bill80)
                  PosEndOfDayPrintFormat.bill58: 'Bill K58',
                if (_printerFormat != PosEndOfDayPrintFormat.bill58)
                  PosEndOfDayPrintFormat.bill80: 'Bill K80',
                PosEndOfDayPrintFormat.a4: 'Khổ A4',
              },
              onChanged: (v) async {
                if (_loading) return;
                setState(() => _format = v);
                if (v == PosEndOfDayPrintFormat.a4) await _loadReport();
              },
            ),
            IconButton(
              tooltip: tr('Hóa đơn gốc'),
              onPressed: () => unawaited(PosReportOpen.sales(
                context,
                from: _time.from,
                to: _time.to,
                soldBy: _report?.staffName,
              )),
              icon: const Icon(Icons.receipt_long_outlined, color: SboxColors.slate600),
            ),
            IconButton(
              tooltip: tr('Xuất PNG'),
              onPressed: _report == null
                  ? null
                  : () => PosReportExport.png(context: context, key: _pngKey, filePrefix: 'POS_CuoiNgay'),
              icon: const ExportFileIcon(ExportFileKind.png),
            ),
            IconButton(
              tooltip: tr('Xuất Excel'),
              onPressed: _report == null ? null : _exportExcel,
              icon: const ExportFileIcon(ExportFileKind.excel),
            ),
          ],
    );
    final mobile = posUseMobileList(context);
    return Material(
      color: SboxColors.bar,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: PosTheme.border)),
        ),
        child: mobile
            ? PosFilterCollapse(
                expanded: _filtersOpen,
                onToggle: () => setState(() => _filtersOpen = !_filtersOpen),
                title: 'Bộ lọc',
                subtitle: _eodFilterSummary,
                child: filters,
              )
            : filters,
      ),
    );
  }

  String get _eodFilterSummary {
    var staff = _canPickStaff ? 'Tất cả NV' : 'Tài khoản này';
    if (_canPickStaff && _selectedStaffKey != null) {
      for (final s in _staff) {
        if (_staffKey(s) == _selectedStaffKey) {
          staff = s.displayName;
          break;
        }
      }
    }
    final fmt = switch (_format) {
      PosEndOfDayPrintFormat.bill58 => 'K58',
      PosEndOfDayPrintFormat.bill80 => 'K80',
      _ => 'A4',
    };
    return '${_time.displayLabel} · $staff · $fmt';
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _kiotBlue));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr(_error!), style: const TextStyle(color: Colors.red)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _loadReport, child: Text(tr('Thử lại'))),
          ],
        ),
      );
    }
    final r = _report;
    if (r == null) {
      return Center(child: Text(tr('Không có dữ liệu')));
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: RepaintBoundary(
            key: _pngKey,
            child: ColoredBox(
              color: SboxColors.slate100,
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_cashierShiftEnabled) _buildCashierShiftsCard(),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: PosTheme.border),
                  boxShadow: const [
                    BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 2)),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: _format == PosEndOfDayPrintFormat.a4
                      ? _buildA4Preview(r)
                      : _buildBillPreview(r),
                ),
              ),
            ],
            ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCashierShiftsCard() {
    final timeFmt = DateFormat('HH:mm');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: (SboxColors.posApp ? SboxColors.brand50 : Color(0xFFF0F9FF)),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFBAE6FD)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Ca thu ngân trong kỳ (${_cashierShifts.length})'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr(
                  'Phiếu EOD = doanh thu theo ngày/NV (không nhân đôi khi mở 2 ca). '
                  'Mỗi dòng dưới = một lần mở→đóng ca (đếm két riêng). '
                  '«Tiền mặt két» trên phiếu = tiền mặt HĐ + cọc, không gồm tiền đầu ca.',
                ),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: SboxColors.slate700,
                ),
              ),
              if (_cashierShifts.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  tr('Không có ca nào trong khoảng đã chọn.'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
              ] else ...[
                const SizedBox(height: 8),
                for (final s in _cashierShifts)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      () {
                        final openedAt = parseApiUtcDateTime(s['openedAt']);
                        final closedAt = parseApiUtcDateTime(s['closedAt']);
                        final oLocal = openedAt == null
                            ? null
                            : (openedAt.isUtc ? openedAt.toLocal() : openedAt);
                        final cLocal = closedAt == null
                            ? null
                            : (closedAt.isUtc ? closedAt.toLocal() : closedAt);
                        final status = '${s['status'] ?? ''}';
                        final by = '${s['openedByName'] ?? ''}';
                        final opening = (s['openingCash'] is num)
                            ? (s['openingCash'] as num).toDouble()
                            : 0.0;
                        final counted = s['countedCash'];
                        final diff = s['difference'];
                        // Ca mở từ hôm trước (chưa đóng) mà chỉ ghi «18:05» dễ hiểu là 18:05 hôm nay.
                        final now = DateTime.now();
                        String at(DateTime d) =>
                            d.year == now.year && d.month == now.month && d.day == now.day
                                ? timeFmt.format(d)
                                : '${DateFormat('dd/MM').format(d)} ${timeFmt.format(d)}';
                        final parts = <String>[
                          if (oLocal != null) at(oLocal),
                          if (cLocal != null) '→ ${at(cLocal)}',
                          if (status == 'Open') tr('(đang mở)'),
                          if (by.isNotEmpty) by,
                          tr('đầu ${_money.format(opening)}'),
                          if (counted is num) tr('đếm ${_money.format(counted)}'),
                          if (diff is num) tr('lệch ${_money.format(diff)}'),
                        ];
                        return parts.join(' · ');
                      }(),
                      style: const TextStyle(fontSize: 12, height: 1.35),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBillPreview(PosEndOfDayReport r) {
    final staff = r.staffName ?? r.staffEmail ?? 'Tất cả nhân viên';
    final k58 = _format == PosEndOfDayPrintFormat.bill58;
    final maxW = k58 ? 280.0 : 340.0;

    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: Text(
            tr(title),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: SboxColors.slate700,
            ),
          ),
        );

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFFFFFDF8),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: SboxColors.slate200),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (r.storeName != null && r.storeName!.trim().isNotEmpty)
                  Text(
                    trLabel(r.storeName!.trim()),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                Text(tr('TỔNG KẾT CUỐI NGÀY'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                Text(
                  tr('Bill ${k58 ? 'K58' : 'K80'}'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('NV: $staff\n'
                  '${_dt(r.from)} – ${_dt(r.to)}'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary, height: 1.35),
                ),
                const Divider(height: 20, thickness: 1.2),
                section('BÁN HÀNG'),
                _summaryLine('', 'Số đơn', '${r.orderCount}', onTap: _openSales),
                _summaryLine('', 'Doanh thu', _fmt(r.totalSales), onTap: _openSales),
                if (r.lineDiscountTotal > 0)
                  _summaryLine('', 'CK mặt hàng', _fmt(r.lineDiscountTotal)),
                if (r.orderDiscount != 0)
                  _summaryLine('', 'Chiết khấu đơn', _fmt(r.orderDiscount)),
                if (r.voucherDiscount > 0)
                  _summaryLine('', 'Voucher', _fmt(r.voucherDiscount)),
                if (r.pointsDiscount > 0)
                  _summaryLine('', 'CK điểm', _fmt(r.pointsDiscount)),
                if (r.vat != 0)
                  _summaryLine('', 'VAT', _fmt(r.vat)),
                if (r.surchargeTotal > 0)
                  _summaryLine('', 'Phụ thu', _fmt(r.surchargeTotal)),
                if (r.deliveryFeeTotal > 0)
                  _summaryLine('', 'Phí giao hàng', _fmt(r.deliveryFeeTotal)),
                _summaryLine('', 'DT ròng', _fmt(r.netSales), bold: true),
                if (r.closedOffDayOrders.isNotEmpty) ...[
                  const Divider(height: 16),
                  section('CHỐT NGÀY KHÁC'),
                  _summaryLine('', 'Số HĐ', '${r.closedOffDayCount}'),
                  for (final o in r.closedOffDayOrders)
                    _summaryLine(
                      '',
                      o.orderNo,
                      o.draftDayLabel,
                      indent: true,
                    ),
                ],
                const Divider(height: 16),
                section('TRẢ / HỦY'),
                // Doanh thu / DT ròng đã trừ hàng trả (API) — dòng «Sau trả» cũ bằng đúng DT ròng,
                // đặt dưới «Trả hàng» làm người đọc tưởng phải trừ thêm lần nữa.
                _summaryLine('', 'Trả hàng trong ngày', _fmt(r.refundTotal)),
                _summaryLine('', 'Hủy đơn', '${r.canceledCount}', onTap: _openSales),
                const Divider(height: 16),
                section('THANH TOÁN BÁN HÀNG'),
                _summaryLine('', 'Tiền mặt HĐ', _fmt(r.cashTotal), indent: true, onTap: () => _openSales(paymentMethod: 'Tiền mặt')),
                if (r.debtTotal != 0)
                  _summaryLine('', 'Ghi nợ', _fmt(r.debtTotal), indent: true, onTap: _openDebts),
                for (final p in r.payments)
                  if (!p.paymentMethod.toLowerCase().contains('mặt') &&
                      p.paymentMethod.toLowerCase() != 'cash')
                    _summaryLine('', p.paymentMethod, _fmt(p.total),
                        indent: true, onTap: () => _openSales(paymentMethod: p.paymentMethod)),
                _summaryLine('', 'Thực thu HĐ (gồm cọc trừ)', _fmt(r.actualReceived)),
                // Cùng mẫu với phiếu in: quán không nhận cọc thì bỏ cả mục.
                if (r.depositCollected != 0 ||
                    r.depositRefunded != 0 ||
                    r.depositForfeited != 0 ||
                    r.depositHeld != 0 ||
                    r.depositApplied != 0) ...[
                  const Divider(height: 16),
                  section(posBookingText('CỌC ĐẶT BÀN')),
                  _summaryLine('', 'Thu cọc hôm nay', _fmt(r.depositCollected), indent: true),
                  for (final p in r.depositByPayment)
                    _summaryLine('', p.paymentMethod, _fmt(p.total), indent: true),
                  if (r.depositRefunded != 0)
                    _summaryLine('', 'Hoàn cọc', _fmt(r.depositRefunded), indent: true),
                  if (r.depositForfeited != 0)
                    _summaryLine('', 'Mất cọc (thu nhập)', _fmt(r.depositForfeited), indent: true),
                  _summaryLine('', posStoreText('Đang giữ (chưa nhận bàn)'), _fmt(r.depositHeld), indent: true),
                  if (r.depositApplied != 0)
                    _summaryLine('', 'Đã trừ HĐ hôm nay', _fmt(r.depositApplied), indent: true),
                ],
                if (r.debtCollected > 0 || r.refundPaid > 0) ...[
                  const Divider(height: 16),
                  section('THU NỢ / HOÀN TRẢ'),
                  _summaryLine('', 'Khách trả nợ', _fmt(r.debtCollected), indent: true, onTap: _openDebts),
                  if (r.debtCollectedCash > 0 && r.debtCollectedCash != r.debtCollected)
                    _summaryLine('', '· tiền mặt', _fmt(r.debtCollectedCash), indent: true),
                  _summaryLine('', 'Hoàn tiền trả hàng', '-${_fmt(r.refundPaid)}', indent: true),
                  if (r.refundPaidCash > 0 && r.refundPaidCash != r.refundPaid)
                    _summaryLine('', '· tiền mặt', '-${_fmt(r.refundPaidCash)}', indent: true),
                ],
                if (r.codCollected > 0) ...[
                  const Divider(height: 16),
                  _summaryLine('', 'COD hãng vận chuyển trả (vào tài khoản)', _fmt(r.codCollected)),
                ],
                if (r.otherCashIn > 0 || r.otherCashOut > 0) ...[
                  const Divider(height: 16),
                  section('THU / CHI TIỀN MẶT KHÁC'),
                  for (final c in r.otherCashItems)
                    _summaryLine('', '${c.isIn ? tr('Thu') : tr('Chi')} · ${c.category.isEmpty ? tr('Khác') : trLabel(c.category)}',
                        c.isIn ? _fmt(c.total) : '-${_fmt(c.total)}', indent: true),
                  if (r.otherCashItems.isEmpty) ...[
                    if (r.otherCashIn > 0) _summaryLine('', 'Thu khác', _fmt(r.otherCashIn), indent: true),
                    if (r.otherCashOut > 0) _summaryLine('', 'Chi khác', '-${_fmt(r.otherCashOut)}', indent: true),
                  ],
                ],
                const Divider(height: 18, thickness: 1.4),
                _summaryLine('', 'TIỀN MẶT THU TRONG KỲ', _fmt(r.drawerCash), bold: true),
                _summaryLine('', '(chưa gồm tiền đầu ca)', '', indent: true),
                _summaryLine('', 'QUỸ VÀO HÔM NAY', _fmt(r.fundInToday), bold: true),
                if (r.otherIncome > 0)
                  _summaryLine('', 'Thu nhập khác (mất cọc)', _fmt(r.otherIncome)),
                const Divider(height: 18, thickness: 1.4),
                ..._shiftPreview(r, section),
                if (_showProductDetail && r.products.isNotEmpty) ...[
                  section('HÀNG BÁN'),
                  for (final p in r.products)
                    _summaryLine(
                      '',
                      p.productName,
                      '${_qty(p.qty)} · ${_fmt(p.revenue)}',
                      indent: true,
                      stacked: true,
                      onTap: () => PosReportOpen.productMenu(context,
                          id: p.productId, name: p.productName, from: _time.from, to: _time.to),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildA4Preview(PosEndOfDayReport r) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('BÁO CÁO CUỐI NGÀY VỀ BÁN HÀNG'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        _summaryLine('', 'Số đơn', '${r.orderCount}', onTap: _openSales),
        _summaryLine('', 'Doanh thu', _fmt(r.totalSales), onTap: _openSales),
        if (r.lineDiscountTotal > 0)
          _summaryLine('', 'CK mặt hàng', _fmt(r.lineDiscountTotal)),
        _summaryLine('', 'Chiết khấu đơn', _fmt(r.orderDiscount)),
        if (r.voucherDiscount > 0)
          _summaryLine('', 'Voucher', _fmt(r.voucherDiscount)),
        if (r.pointsDiscount > 0)
          _summaryLine('', 'CK điểm', _fmt(r.pointsDiscount)),
        _summaryLine('', 'VAT', _fmt(r.vat)),
        if (r.surchargeTotal > 0)
          _summaryLine('', 'Phụ thu', _fmt(r.surchargeTotal)),
        if (r.deliveryFeeTotal > 0)
          _summaryLine('', 'Phí giao hàng', _fmt(r.deliveryFeeTotal)),
        _summaryLine('', 'Doanh thu ròng', _fmt(r.netSales), bold: true),
        _summaryLine('', 'Thực thu HĐ', _fmt(r.actualReceived), bold: true),
        _summaryLine('', 'Thu cọc hôm nay', _fmt(r.depositCollected)),
        _summaryLine('', 'Hoàn cọc', _fmt(r.depositRefunded)),
        _summaryLine('', 'Mất cọc', _fmt(r.depositForfeited)),
        _summaryLine('', 'Tiền mặt thu trong kỳ (chưa gồm tiền đầu ca)',
            _fmt(r.drawerCash),
            bold: true),
        _summaryLine('', 'Quỹ vào hôm nay', _fmt(r.fundInToday), bold: true),
        if (r.closedOffDayOrders.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(tr('Hóa đơn chốt ngày khác'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          for (final o in r.closedOffDayOrders)
            _summaryLine('', o.orderNo, o.draftDayLabel, indent: true),
        ],
        if (r.transactions.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(tr('Chi tiết giao dịch'), style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 36,
              dataRowMinHeight: 32,
              columns: [
                DataColumn(label: Text(tr('Mã GD'))),
                DataColumn(label: Text(tr('Thời gian'))),
                DataColumn(label: Text(tr('SL')), numeric: true),
                DataColumn(label: Text(tr('Doanh thu')), numeric: true),
                DataColumn(label: Text(tr('Thực thu')), numeric: true),
              ],
              rows: r.transactions
                  .map((t) => DataRow(cells: [
                        DataCell(Text(tr(t.closedOffDay
                            ? '${t.orderNo} · ${t.note ?? 'Chốt ngày khác'}'
                            : t.orderNo))),
                        DataCell(Text(tr(_dt(t.createdAt)))),
                        DataCell(Text(tr(_qty(t.qty)))),
                        DataCell(Text(tr(_fmt(t.revenue)))),
                        DataCell(Text(tr(_fmt(t.actualReceived)))),
                      ]))
                  .toList(),
            ),
          ),
        ],
        ..._shiftPreview(
            r, (t) => Text(tr(t), style: const TextStyle(fontWeight: FontWeight.w600))),
        if (_showProductDetail && r.products.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(tr('Hàng hóa bán ra'), style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ...r.products.map((p) => _summaryLine(
                '',
                p.productName,
                '${_qty(p.qty)} · ${_fmt(p.revenue)}',
                indent: true,
              )),
        ],
      ],
    );
  }

  Widget _summaryLine(
    String idx,
    String label,
    String value, {
    bool indent = false,
    bool bold = false,
    bool stacked = false,
    VoidCallback? onTap,
  }) {
    // Tên món dài (vd «Trà sữa truyền thống — Size L») trên phiếu hẹp: tên một dòng riêng, «SL · tiền»
    // canh phải dòng dưới. Trước đây tên xuống dòng chen giữa số → đọc thành «Size 1 · 38.000 L».
    if (stacked) {
      final valueStyle = TextStyle(
        fontSize: 13,
        fontWeight: bold ? FontWeight.bold : FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final block = Padding(
        padding: EdgeInsets.only(left: indent ? 14 : 0, top: 4, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr(label),
              style: TextStyle(
                fontSize: 13,
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            Text(tr(value), textAlign: TextAlign.right, style: valueStyle),
          ],
        ),
      );
      return onTap == null ? block : InkWell(onTap: onTap, child: block);
    }
    // Dòng con thụt vào 14 so với dòng chính. Trước đây dòng chính có ô trống 22 còn dòng con
    // chỉ lùi 16 → dòng con lại nằm NGOÀI dòng chính, các mục lệch lề nhau.
    final line = Padding(
      padding: EdgeInsets.only(left: indent ? 14 : 0, top: 4, bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (idx.isNotEmpty)
            SizedBox(width: 22, child: Text(tr(idx), style: const TextStyle(fontSize: 12))),
          Expanded(
            child: Text(
              tr(label),
              style: TextStyle(
                fontSize: 13,
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          Text(
            tr(value),
            style: TextStyle(
              fontSize: 13,
              fontWeight: bold ? FontWeight.bold : FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    // Bấm dòng → xem các hóa đơn / chứng từ tạo nên con số đó.
    return onTap == null ? line : InkWell(onTap: onTap, child: line);
  }

  void _openSales({String? paymentMethod}) => unawaited(PosReportOpen.sales(
        context,
        from: _time.from,
        to: _time.to,
        soldBy: _report?.staffName,
        paymentMethod: paymentMethod,
      ));

  void _openDebts() => unawaited(Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const PosCustomerDebtReportScreen()),
      ));

  Widget _buildBottomBar() {
    return Material(
      color: Colors.white,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: PosTheme.border)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_canShowShifts)
                Row(
                  children: [
                    Checkbox(
                      value: _shiftDetailOn,
                      activeColor: _kiotBlue,
                      onChanged: _loading || _tooManyShifts
                          ? null
                          : (v) {
                              setState(() => _showShiftDetail = v ?? true);
                              _startShiftDetails();
                            },
                    ),
                    Expanded(
                      child: Text(
                        tr(_tooManyShifts
                            ? 'Chi tiết từng ca (chọn kỳ ngắn hơn, tối đa $kPosEodMaxShiftDetails ca)'
                            : 'Chi tiết từng ca (${_cashierShifts.length})'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              Row(
                children: [
                  Checkbox(
                    value: _showProductDetail,
                    activeColor: _kiotBlue,
                    onChanged: _loading
                        ? null
                        : (v) async {
                            setState(() => _showProductDetail = v ?? true);
                            await _loadReport();
                          },
                  ),
                  Expanded(
                    child: Text(tr('Chi tiết hàng bán'), style: TextStyle(fontSize: 12)),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(tr('Thoát')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: _kiotBlue),
                    onPressed: _report == null || _loading || _printing ? null : _print,
                    icon: const Icon(Icons.print, size: 18),
                    label: Text(tr(_printing ? 'Đang in…' : 'In')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmt(num v) => _money.format(v);
  String _qty(num v) => _qtyFmt.format(v);
  String _dt(DateTime d) => _dtFmt.format(d);
}
