import 'dart:async';

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/l10n/app_ui_locale.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';

import '../utils/app_error_utils.dart';
import '../utils/vietnamese_font.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/branch_filter_helper.dart';
import '../utils/file_saver.dart' as file_saver;
import '../utils/report_screen_helpers.dart';
import '../utils/responsive_helper.dart';
import '../widgets/api_action.dart';
import '../widgets/app_scroll_safe.dart';
import '../widgets/employee_search_picker.dart';
import '../widgets/hrm_fab_clearance.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/page_top_actions.dart';
import 'production/production_report_view.dart';

import '../theme/sbox_tokens.dart';
/// Parse Excel trên isolate — tránh đơ UI khi bấm Import file lớn.
Map<String, dynamic> _parseProductionExcelIsolate(List<int> bytes) {
  final excel = xl.Excel.decodeBytes(bytes);
  if (excel.tables.isEmpty) {
    return {'rows': <Map<String, dynamic>>[], 'hasDateColumn': false};
  }
  final sheet = excel.tables.values.first;
  final rows = <Map<String, dynamic>>[];
  var detectedDateCol = false;

  if (sheet.maxRows > 0) {
    final header = sheet.row(0);
    final headerA = header.isNotEmpty
        ? header[0]?.value?.toString().trim().toLowerCase() ?? ''
        : '';
    detectedDateCol = headerA.contains('ngày') ||
        headerA.contains('date') ||
        headerA.contains('ngay');
  }

  for (var i = 1; i < sheet.maxRows; i++) {
    final row = sheet.row(i);
    if (row.isEmpty) continue;

    if (detectedDateCol) {
      final dateStr =
          row.isNotEmpty ? row[0]?.value?.toString().trim() ?? '' : '';
      final empCode =
          row.length > 1 ? row[1]?.value?.toString().trim() ?? '' : '';
      final prodCode =
          row.length > 2 ? row[2]?.value?.toString().trim() ?? '' : '';
      final qty = row.length > 3
          ? double.tryParse(row[3]?.value?.toString() ?? '') ?? 0.0
          : 0.0;
      final note =
          row.length > 4 ? row[4]?.value?.toString().trim() ?? '' : '';
      if (empCode.isNotEmpty && prodCode.isNotEmpty && qty > 0) {
        rows.add({
          'workDate': dateStr,
          'employeeCode': empCode,
          'productCode': prodCode,
          'quantity': qty,
          'note': note,
        });
      }
    } else {
      final empCode =
          row.isNotEmpty ? row[0]?.value?.toString().trim() ?? '' : '';
      final prodCode =
          row.length > 1 ? row[1]?.value?.toString().trim() ?? '' : '';
      final qty = row.length > 2
          ? double.tryParse(row[2]?.value?.toString() ?? '') ?? 0.0
          : 0.0;
      final note =
          row.length > 3 ? row[3]?.value?.toString().trim() ?? '' : '';
      if (empCode.isNotEmpty && prodCode.isNotEmpty && qty > 0) {
        rows.add({
          'employeeCode': empCode,
          'productCode': prodCode,
          'quantity': qty,
          'note': note,
        });
      }
    }
  }
  return {'rows': rows, 'hasDateColumn': detectedDateCol};
}

class ProductionOutputScreen extends StatefulWidget {
  const ProductionOutputScreen({super.key});
  @override
  State<ProductionOutputScreen> createState() => _ProductionOutputScreenState();
}

class _ProductionOutputScreenState extends State<ProductionOutputScreen>
    with SingleTickerProviderStateMixin {
  static const _accent = HrmPageChrome.primaryNavy;
  final ApiService _apiService = ApiService();
  final _currencyFormat = NumberFormat('#,###', 'vi_VN');
  static final _qtyFormat = NumberFormat('#,##0.##', 'vi_VN');

  /// «1.200» thay vì «1200.0» (API trả số lượng dạng double).
  String _fmtQty(dynamic v) => _qtyFormat.format(_toDouble(v));

  static double _toDouble(dynamic v, [double fallback = 0]) {
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    if (v is String) {
      return double.tryParse(v.replaceAll(',', '').trim()) ?? fallback;
    }
    return fallback;
  }

  static List<Map<String, dynamic>> _parseMapList(dynamic raw) {
    if (raw is! List) return [];
    final out = <Map<String, dynamic>>[];
    for (final e in raw) {
      if (e is Map) out.add(Map<String, dynamic>.from(e));
    }
    return out;
  }

  static String _avatarLetter(dynamic name) {
    final s = (name ?? '').toString().trim();
    return s.isEmpty ? '?' : s[0].toUpperCase();
  }

  late TabController _tabCtl;

  // Data
  List<Map<String, dynamic>> _entries = [];
  List<Map<String, dynamic>> _summaries = [];
  List<Map<String, dynamic>> _employees = [];
  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _items = [];
  int _total = 0;
  bool _isLoading = true;

  // Filters
  DateTime _fromDate = DateTime.now().copyWith(day: 1);
  DateTime _toDate = DateTime.now();
  String _datePreset = 'this_month';
  String? _filterEmployeeId;
  String? _filterGroupId;
  String? _filterItemId;
  String? _filterBranchId = BranchFilterHelper.viewBranchId;
  List<Map<String, dynamic>> _branches = [];
  int _page = 1;
  final int _pageSize = 50;
  bool _isExporting = false;
  /// Mã thế hệ tải (chi tiết / tổng hợp) — đổi kỳ / bộ lọc khi lần trước chưa xong: bỏ kết quả cũ.
  int _entriesSeq = 0;
  int _summarySeq = 0;

  // Mobile UI state
  @override
  void initState() {
    super.initState();
    _tabCtl = TabController(length: 3, vsync: this);
    _tabCtl.addListener(() {
      if (!_tabCtl.indexIsChanging) {
        if (_tabCtl.index == 1) _loadSummary();
      }
    });
    _loadMasterData();
  }

  @override
  void dispose() {
    _tabCtl.dispose();
    super.dispose();
  }

  Future<void> _loadMasterData() async {
    // Load employees separately so failure doesn't block product loading
    try {
      final empRes = await _apiService.getEmployeesForSelect(pageSize: 9999);
      _employees = (empRes as List?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [];
    } catch (e) {
      debugPrint('Load employees error: $e');
    }
    try {
      final br = await _apiService.getBranchesForSelect();
      final bd = br['data'];
      if (bd is List && mounted) {
        setState(() => _branches =
            bd.map((b) => Map<String, dynamic>.from(b as Map)).toList());
      }
    } catch (_) {}

    // Load product groups and items
    try {
      final results = await Future.wait([
        _apiService.getProductGroups(),
        _apiService.getProductItems(),
      ]);
      if (results[0]['isSuccess'] == true) {
        _groups = _parseMapList(results[0]['data']);
      }
      if (results[1]['isSuccess'] == true) {
        _items = _parseMapList(results[1]['data']);
      }
      debugPrint('Loaded ${_groups.length} groups, ${_items.length} items');
    } catch (e) {
      debugPrint('Load product data error: $e');
      if (mounted) {
        NotificationOverlayManager()
            .showError(title: 'Không tải được danh sách sản phẩm', message: 'Kiểm tra kết nối rồi thử lại.');
      }
    }
    _loadEntries();
  }

  Future<void> _loadEntries() async {
    final seq = ++_entriesSeq;
    setState(() => _isLoading = true);
    try {
      final res = await _apiService.getProductionEntries(
        fromDate: _fromDate,
        toDate: _toDate,
        employeeId: _filterEmployeeId,
        productGroupId: _filterGroupId,
        productItemId: _filterItemId,
        page: _page,
        pageSize: _pageSize,
      );
      if (!mounted || seq != _entriesSeq) return;
      if (res['isSuccess'] == true) {
        final data = res['data'];
        if (data is Map) {
          _entries = _parseMapList(data['items']);
          _total = (data['total'] as num?)?.toInt() ?? _entries.length;
        }
      } else {
        // Không giữ dòng của bộ lọc cũ khi lần tải mới lỗi.
        _entries = [];
        _total = 0;
        NotificationOverlayManager().showError(
            title: 'Không tải được sản lượng',
            message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      debugPrint('Load entries error: $e');
      if (mounted && seq == _entriesSeq) {
        NotificationOverlayManager().showError(
            title: 'Không tải được sản lượng', message: 'Kiểm tra kết nối rồi thử lại.');
      }
    }
    if (!mounted || seq != _entriesSeq) return;
    setState(() => _isLoading = false);
  }

  Future<void> _loadSummary() async {
    final seq = ++_summarySeq;
    setState(() => _isLoading = true);
    try {
      final res = await _apiService.getProductionSummary(
        fromDate: _fromDate,
        toDate: _toDate,
        employeeId: _filterEmployeeId,
        productGroupId: _filterGroupId,
      );
      if (!mounted || seq != _summarySeq) return;
      if (res['isSuccess'] == true) {
        // Máy chủ chưa lọc chi nhánh / sản phẩm → lọc tại máy (tính lại tổng từng NV khi lọc sản phẩm);
        // xếp theo thành tiền giảm dần.
        final itemName = _filterItemId == null ? null : _itemLabel(_filterItemId!).trim();
        final list = <Map<String, dynamic>>[];
        for (final r in _parseMapList(res['data'])) {
          if (!_employeeInBranch(employeeId: r['employeeId']?.toString())) continue;
          if (itemName != null) {
            final items = _parseMapList(r['items'])
                .where((i) => (i['productName'] ?? '').toString().trim() == itemName)
                .toList();
            if (items.isEmpty) continue;
            r['items'] = items;
            r['totalQuantity'] = items.fold<double>(0, (a, i) => a + _toDouble(i['quantity']));
            r['totalAmount'] = items.fold<double>(0, (a, i) => a + _toDouble(i['amount']));
          }
          list.add(r);
        }
        _summaries = list
          ..sort((a, b) => _toDouble(b['totalAmount']).compareTo(_toDouble(a['totalAmount'])));
      } else {
        _summaries = [];
        NotificationOverlayManager().showError(
            title: 'Không tải được tổng hợp sản lượng',
            message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      debugPrint('Load summary error: $e');
      if (mounted && seq == _summarySeq) {
        NotificationOverlayManager().showError(
            title: 'Không tải được tổng hợp sản lượng', message: 'Kiểm tra kết nối rồi thử lại.');
      }
    }
    if (!mounted || seq != _summarySeq) return;
    setState(() => _isLoading = false);
  }

  /// Nhân viên thuộc chi nhánh đang lọc (API sản lượng chưa nhận tham số chi nhánh).
  /// NV không có trong danh sách (đã nghỉ / chưa tải được) → giữ, không giấu số liệu.
  bool _employeeInBranch({String? employeeId, String? employeeCode}) {
    final branchId = _filterBranchId;
    if (branchId == null || branchId.isEmpty) return true;
    Map<String, dynamic>? emp;
    for (final e in _employees) {
      if ((employeeId != null && e['id']?.toString() == employeeId) ||
          (employeeCode != null &&
              employeeCode.isNotEmpty &&
              e['employeeCode']?.toString() == employeeCode)) {
        emp = e;
        break;
      }
    }
    if (emp == null) return true;
    return BranchFilterHelper.inBranch(emp['branchId']?.toString(), branchId);
  }

  String? _branchLabel(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final b in _branches) {
      if (b['id']?.toString() == id) return b['name']?.toString();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    final fabVisible = isMobile && _buildTopActions().isNotEmpty;
    return RegisterPageTopActions(
      actions: _buildTopActions(),
      child: Scaffold(
        backgroundColor: HrmPageChrome.background,
        body: Column(
          children: [
            _buildToolbarRow(),
            Expanded(
              child: HrmFabClearance(
                fabVisible: fabVisible,
                child: Column(
                  children: [
                    Container(
                      color: Colors.white,
                      child: TabBar(
                        controller: _tabCtl,
                        labelColor: _accent,
                        unselectedLabelColor: SboxColors.slate500,
                        indicatorColor: _accent,
                        tabs: [
                          Tab(text: tr('Chi tiết')),
                          Tab(text: tr('Tổng hợp')),
                          Tab(text: tr('Báo cáo')),
                        ],
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabCtl,
                        children: [
                          _buildEntriesTab(),
                          _buildSummaryTab(),
                          ProductionReportView(
                            fromDate: _fromDate,
                            toDate: _toDate,
                            employeeId: _filterEmployeeId,
                            productGroupId: _filterGroupId,
                            canEdit: Provider.of<PermissionProvider>(context, listen: false)
                                .canEdit('Production'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool get _hasActiveFilters =>
      _filterEmployeeId != null ||
      _filterGroupId != null ||
      _filterItemId != null ||
      _filterBranchId != BranchFilterHelper.viewBranchId;

  int get _activeFilterCount {
    var n = 0;
    if (_filterEmployeeId != null) n++;
    if (_filterGroupId != null) n++;
    if (_filterItemId != null) n++;
    if (_filterBranchId != BranchFilterHelper.viewBranchId) n++;
    return n;
  }

  String _employeeLabel(String id) {
    final e = _employees.firstWhere(
      (x) => x['id']?.toString() == id,
      orElse: () => <String, dynamic>{},
    );
    if (e.isEmpty) return id;
    return '${e['lastName'] ?? ''} ${e['firstName'] ?? ''}'.trim();
  }

  String _groupLabel(String id) =>
      _groups
          .firstWhere(
            (g) => g['id']?.toString() == id,
            orElse: () => <String, dynamic>{'name': id},
          )['name']
          ?.toString() ??
      id;

  String _itemLabel(String id) =>
      _items
          .firstWhere(
            (i) => i['id']?.toString() == id,
            orElse: () => <String, dynamic>{'name': id},
          )['name']
          ?.toString() ??
      id;

  List<EmployeePickerItem> _pickerEmployees(
          [List<Map<String, dynamic>>? src]) =>
      EmployeePickerItem.fromMaps(src ?? _employees);

  void _openAddEntry() {
    if (_items.isEmpty) {
      // Sản lượng dùng danh mục sản phẩm riêng (không phải hàng POS) — mở luôn hộp thêm sản phẩm
      // thay vì báo lỗi đỏ (nút «Thêm sản phẩm» nằm khuất trong «Thao tác khác» trên điện thoại).
      NotificationOverlayManager().showInfo(
        title: 'Chưa có sản phẩm',
        message: tr('Vui lòng thêm sản phẩm trước khi nhập sản lượng'),
      );
      _showAddProductDialog();
      return;
    }
    _showAddEntryDialog();
  }

  List<Widget> _buildTopActions() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canCreate = perm.canCreate('Production');
    final canExport = perm.canExport('Production');
    return [
      if (canExport)
        HrmTopBarAction(
          icon: Icons.file_download_outlined,
          label: 'Xuất Excel',
          onPressed: _isExporting ? null : _exportExcel,
        ),
      if (canCreate)
        HrmTopBarAction(
          icon: Icons.upload_file_outlined,
          label: 'Nhập dữ liệu',
          onPressed: _pickImportSource,
        ),
      if (canCreate)
        HrmTopBarAction(
          icon: Icons.inventory_2_outlined,
          label: 'Thêm sản phẩm',
          onPressed: _showAddProductDialog,
        ),
      if (canCreate)
        HrmTopBarAction(
          icon: Icons.add,
          label: 'Nhập sản lượng',
          primary: true,
          showLabel: true,
          onPressed: _openAddEntry,
        ),
    ];
  }

  /// 1 nút «Nhập dữ liệu»: chọn Excel hoặc Google Sheet (thay 2 nút riêng trên thanh chức năng).
  Future<void> _pickImportSource() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.table_chart_outlined, color: SboxColors.success),
            title: Text(tr('Từ file Excel')),
            subtitle: Text(tr('Tải file mẫu, điền sản lượng rồi nhập')),
            onTap: () => Navigator.pop(ctx, 'excel'),
          ),
          ListTile(
            leading: const Icon(Icons.cloud_download_outlined, color: SboxColors.brand600),
            title: Text(tr('Từ Google Sheet')),
            subtitle: Text(tr('Lấy sản lượng từ các tab ngày trong Sheet')),
            onTap: () => Navigator.pop(ctx, 'gsheet'),
          ),
        ]),
      ),
    );
    if (!mounted || v == null) return;
    if (v == 'excel') {
      _showExcelImportDialog();
    } else {
      _showGSheetSyncDialog();
    }
  }

  void _clearFilters() {
    setState(() {
      _filterEmployeeId = null;
      _filterGroupId = null;
      _filterItemId = null;
      _filterBranchId = BranchFilterHelper.viewBranchId;
    });
    _reloadCurrentTab();
  }

  static const _presetLabels = <String, String>{
    'today': 'Hôm nay',
    'yesterday': 'Hôm qua',
    'this_week': 'Tuần này',
    'last_week': 'Tuần trước',
    'this_month': 'Tháng này',
    'last_month': 'Tháng trước',
    'custom': 'Tùy chọn',
  };

  Future<void> _applyPreset(String v) async {
    if (v == 'custom') {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: DateTime.now().add(const Duration(days: 365)),
        initialDateRange: DateTimeRange(start: _fromDate, end: _toDate),
        locale: appUiLocale(),
      );
      if (picked == null) return;
      setState(() {
        _fromDate = picked.start;
        _toDate = picked.end;
        _datePreset = 'custom';
      });
    } else {
      final r = ReportDateRangePresets.resolve(v);
      setState(() {
        _fromDate = r.from;
        _toDate = r.to;
        _datePreset = v;
      });
    }
    _reloadCurrentTab();
  }

  /// Điện thoại: 1 nút «Tháng này · 01/10 – 03/10» mở danh sách kỳ — thay ô Kỳ + ô ngày (tràn hàng).
  Widget _mobilePeriodButton() {
    final fmt = DateFormat('dd/MM');
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: SboxColors.slate900,
        backgroundColor: Colors.white,
        side: const BorderSide(color: SboxColors.slate200),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      onPressed: () async {
        final v = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
            child: ListView(shrinkWrap: true, children: [
              for (final e in _presetLabels.entries)
                ListTile(
                  leading: Icon(e.key == _datePreset ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                      color: e.key == _datePreset ? _accent : SboxColors.slate400),
                  title: Text(tr(e.value)),
                  onTap: () => Navigator.pop(ctx, e.key),
                ),
            ]),
          ),
        );
        if (v != null) await _applyPreset(v);
      },
      child: Row(children: [
        const Icon(Icons.date_range_rounded, size: 16, color: SboxColors.slate500),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${tr(_presetLabels[_datePreset] ?? 'Tùy chọn')} · ${fmt.format(_fromDate)} – ${fmt.format(_toDate)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
        const Icon(Icons.expand_more_rounded, size: 18, color: SboxColors.slate500),
      ]),
    );
  }

  Widget _buildToolbarRow() {
    final isMobile = Responsive.isMobile(context);
    final filterBtn = OutlinedButton.icon(
      onPressed: _showFilterSheet,
      icon: Badge(
        isLabelVisible: _activeFilterCount > 0,
        label: Text(tr('$_activeFilterCount'), style: const TextStyle(fontSize: 10)),
        child: const Icon(Icons.tune, size: 16),
      ),
      label: Text(tr('Lọc'), style: const TextStyle(fontSize: 12)),
      style: OutlinedButton.styleFrom(
        foregroundColor: _accent,
        backgroundColor: Colors.white,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
    if (isMobile) {
      return Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: SboxColors.slate200)),
        ),
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        child: Row(children: [
          Expanded(child: _mobilePeriodButton()),
          const SizedBox(width: 8),
          filterBtn,
          if (_hasActiveFilters)
            IconButton(
              tooltip: tr('Xóa bộ lọc'),
              onPressed: _clearFilters,
              icon: const Icon(Icons.filter_alt_off, size: 18),
              visualDensity: VisualDensity.compact,
            ),
        ]),
      );
    }
    final toolbarContent = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(width: isMobile ? 120 : 130, child: _buildPeriodDropdown()),
        const SizedBox(width: 8),
        _buildCompactDateRange(),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: _showFilterSheet,
          icon: Badge(
            isLabelVisible: _activeFilterCount > 0,
            label: Text(tr('$_activeFilterCount'),
                style: const TextStyle(fontSize: 10)),
            child: const Icon(Icons.tune, size: 16),
          ),
          label: Text(
            tr(_activeFilterCount > 0 ? 'Lọc ($_activeFilterCount)' : 'Lọc'),
            style: const TextStyle(fontSize: 12),
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: _accent,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          ),
        ),
        if (_hasActiveFilters)
          IconButton(
            tooltip: tr('Xóa bộ lọc'),
            onPressed: _clearFilters,
            icon: const Icon(Icons.filter_alt_off, size: 18),
            visualDensity: VisualDensity.compact,
          ),
      ],
    );

    return Theme(
      data: Theme.of(context).copyWith(
        canvasColor: Colors.white,
        inputDecorationTheme: const InputDecorationTheme(
          fillColor: Colors.white,
          filled: true,
        ),
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: SboxColors.slate200)),
        ),
        padding: EdgeInsets.symmetric(
            horizontal: isMobile ? 10 : 16, vertical: isMobile ? 6 : 8),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: toolbarContent,
        ),
      ),
    );
  }

  // Ô chọn kỳ dùng style riêng → không kế thừa font theme, phải tự đặt (thiếu là ô vuông trên web).
  static const _toolbarFieldText = TextStyle(
    fontFamily: kVietnameseFontFamily,
    fontFamilyFallback: kVietnameseFontFallback,
    fontSize: 12,
    color: SboxColors.slate900,
  );

  InputDecoration _toolbarFieldDecoration(String label) {
    return InputDecoration(
      labelText: tr(label),
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      labelStyle: const TextStyle(fontSize: 12, color: SboxColors.slate500),
      floatingLabelStyle:
          const TextStyle(fontSize: 12, color: HrmPageChrome.primaryNavy),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: SboxColors.slate200),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: SboxColors.slate200),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: HrmPageChrome.primaryNavy),
      ),
    );
  }

  Widget _buildPeriodDropdown() {
    return DropdownButtonFormField<String>(
      key: ValueKey('period-$_datePreset'),
      initialValue: _datePreset,
      isExpanded: true,
      dropdownColor: Colors.white,
      icon: const Icon(Icons.arrow_drop_down, color: SboxColors.slate500),
      decoration: _toolbarFieldDecoration('Kỳ'),
      style: _toolbarFieldText,
      items: [
        DropdownMenuItem(
            value: 'today',
            child: Text(tr('Hôm nay'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'yesterday',
            child: Text(tr('Hôm qua'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'this_week',
            child: Text(tr('Tuần này'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'last_week',
            child: Text(tr('Tuần trước'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'this_month',
            child: Text(tr('Tháng này'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'last_month',
            child: Text(tr('Tháng trước'), style: _toolbarFieldText)),
        DropdownMenuItem(
            value: 'custom',
            child: Text(tr('Tùy chọn'), style: _toolbarFieldText)),
      ],
      onChanged: (v) async {
        if (v == null) return;
        if (v == 'custom') {
          final picked = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2020),
            lastDate: DateTime.now().add(const Duration(days: 365)),
            initialDateRange: DateTimeRange(start: _fromDate, end: _toDate),
            locale: appUiLocale(),
          );
          if (picked != null) {
            setState(() {
              _fromDate = picked.start;
              _toDate = picked.end;
              _datePreset = 'custom';
            });
            _reloadCurrentTab();
          }
        } else {
          final r = ReportDateRangePresets.resolve(v);
          setState(() {
            _fromDate = r.from;
            _toDate = r.to;
            _datePreset = v;
          });
          _reloadCurrentTab();
        }
      },
    );
  }

  Widget _buildCompactDateRange() {
    final fmt = DateFormat('dd/MM/yy');
    return InkWell(
      onTap: () async {
        final picked = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: DateTime.now().add(const Duration(days: 365)),
          initialDateRange: DateTimeRange(start: _fromDate, end: _toDate),
          locale: appUiLocale(),
        );
        if (picked != null) {
          setState(() {
            _fromDate = picked.start;
            _toDate = picked.end;
            _datePreset = 'custom';
          });
          _reloadCurrentTab();
        }
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          border: Border.all(color: SboxColors.slate200),
          borderRadius: BorderRadius.circular(10),
          color: SboxColors.slate50,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.calendar_today_outlined,
                size: 14, color: SboxColors.slate500),
            const SizedBox(width: 6),
            Text(
              tr('${fmt.format(_fromDate)} – ${fmt.format(_toDate)}'),
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: SboxColors.slate900),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportExcel() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final res = await _apiService.getProductionExport(
        fromDate: _fromDate,
        toDate: _toDate,
        employeeId: _filterEmployeeId,
        productGroupId: _filterGroupId,
      );
      if (res['isSuccess'] != true) {
        NotificationOverlayManager().showError(
          title: 'Không xuất được Excel',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
        return;
      }
      final raw = res['data'];
      if (raw is! List || raw.isEmpty) {
        NotificationOverlayManager().showWarning(
            title: 'Chưa có dữ liệu để xuất', message: 'Chọn khoảng ngày khác hoặc bỏ bớt bộ lọc.');
        return;
      }
      final fmt = DateFormat('dd/MM/yyyy');
      // API xuất chưa nhận sản phẩm / chi nhánh → lọc tại máy cho khớp bộ lọc ghi trong file.
      final itemName = _filterItemId == null ? null : _itemLabel(_filterItemId!).trim();
      final list = <Map<String, dynamic>>[
        for (final x in raw)
          if (x is Map) Map<String, dynamic>.from(x),
      ].where((e) {
        if (itemName != null &&
            (e['productName'] ?? e['productItemName'] ?? '').toString().trim() != itemName) {
          return false;
        }
        return _employeeInBranch(employeeCode: e['employeeCode']?.toString());
      }).toList();
      if (list.isEmpty) {
        NotificationOverlayManager().showWarning(
            title: 'Chưa có dữ liệu để xuất', message: 'Chọn khoảng ngày khác hoặc bỏ bớt bộ lọc.');
        return;
      }
      final rows = <List<dynamic>>[];
      double totalQty = 0, totalAmount = 0;
      for (int i = 0; i < list.length; i++) {
        final e = list[i];
        final workDate = DateTime.tryParse(e['workDate']?.toString() ?? '');
        totalQty += _toDouble(e['quantity']);
        totalAmount += _toDouble(e['amount']);
        rows.add([
          i + 1,
          workDate != null ? fmt.format(workDate) : '',
          e['employeeName'] ?? '',
          e['employeeCode'] ?? '',
          e['groupName'] ?? e['productGroupName'] ?? '',
          e['productName'] ?? e['productItemName'] ?? '',
          _toDouble(e['quantity']),
          _toDouble(e['unitPrice']),
          _toDouble(e['amount']),
          e['note'] ?? '',
        ]);
      }
      // Dòng tổng (đơn giá để trống — không cộng đơn giá).
      rows.add([null, 'TỔNG', null, null, null, null, totalQty, null, totalAmount, null]);
      final filterParts = <String>[];
      if (_filterEmployeeId != null) {
        filterParts.add('NV: ${_employeeLabel(_filterEmployeeId!)}');
      }
      if (_filterGroupId != null) {
        filterParts.add('Nhóm: ${_groupLabel(_filterGroupId!)}');
      }
      if (_filterItemId != null) {
        filterParts.add('SP: ${_itemLabel(_filterItemId!)}');
      }
      final branchName = _branchLabel(_filterBranchId);
      if (branchName != null) filterParts.add('Chi nhánh: $branchName');
      await ClientExcelExport.export(
        context: context,
        title: 'Báo cáo sản lượng',
        sheetName: 'San luong',
        filePrefix: 'SanLuong',
        headers: const [
          'STT',
          'Ngày',
          'Nhân viên',
          'Mã NV',
          'Nhóm SP',
          'Sản phẩm',
          'Số lượng',
          'Đơn giá',
          'Thành tiền',
          'Ghi chú',
        ],
        rows: rows,
        periodLabel:
            '${fmt.format(_fromDate)} – ${fmt.format(_toDate)}',
        filterLabel:
            filterParts.isEmpty ? null : filterParts.join(' · '),
      );
    } catch (e) {
      NotificationOverlayManager().showError(
          title: 'Không xuất được Excel', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  void _showFilterSheet() {
    var employeeId = _filterEmployeeId;
    var groupId = _filterGroupId;
    var itemId = _filterItemId;
    var branchId = _filterBranchId;

    showAppSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final sheetEmployees = branchId == null
              ? _employees
              : _employees
                  .where((e) => BranchFilterHelper.inBranch(e['branchId']?.toString(), branchId))
                  .toList();
          final sheetItems = groupId == null
              ? _items
              : _items
                  .where((i) => i['productGroupId']?.toString() == groupId)
                  .toList();

          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              16,
              16 + MediaQuery.of(ctx).padding.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(tr('Bộ lọc'),
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    if (employeeId != null ||
                        groupId != null ||
                        itemId != null ||
                        branchId != null)
                      TextButton(
                        onPressed: () => setSheet(() {
                          employeeId = null;
                          groupId = null;
                          itemId = null;
                          branchId = null;
                        }),
                        child: Text(tr('Xóa tất cả'),
                            style: TextStyle(color: SboxColors.danger)),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (BranchFilterHelper.showBranchFilter(_branches)) ...[
                  DropdownButtonFormField<String?>(
                    key: ValueKey('sheet-branch-$branchId'),
                    initialValue: branchId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: tr('Chi nhánh'),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                          value: null, child: Text(tr('Tất cả chi nhánh'))),
                      ..._branches.map((b) => DropdownMenuItem<String?>(
                            value: b['id']?.toString(),
                            child: Text(trLabel(b['name']?.toString() ?? '')),
                          )),
                    ],
                    onChanged: (v) => setSheet(() {
                      branchId = v;
                      if (v != null) employeeId = null;
                    }),
                  ),
                  const SizedBox(height: 10),
                ],
                EmployeePickerFormField(
                  key: ValueKey('sheet-emp-$employeeId'),
                  candidates: _pickerEmployees(sheetEmployees),
                  selectedId: employeeId,
                  allowClear: true,
                  labelText: tr('Nhân viên'),
                  hintText: tr('Tất cả nhân viên'),
                  pickerTitle: 'Lọc nhân viên',
                  presentation: EmployeePickerPresentation.bottomSheet,
                  onChanged: (picked) =>
                      setSheet(() => employeeId = picked?.id),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  key: ValueKey('sheet-group-$groupId'),
                  initialValue: groupId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr('Nhóm sản phẩm'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                        value: null, child: Text(tr('Tất cả nhóm'))),
                    ..._groups.map((g) => DropdownMenuItem<String?>(
                          value: g['id']?.toString(),
                          child: Text(trLabel(g['name']?.toString() ?? '')),
                        )),
                  ],
                  onChanged: (v) => setSheet(() {
                    groupId = v;
                    if (itemId != null) {
                      final valid = v == null
                          ? _items
                          : _items.where(
                              (i) => i['productGroupId']?.toString() == v);
                      if (!valid.any((i) => i['id']?.toString() == itemId)) {
                        itemId = null;
                      }
                    }
                  }),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  key: ValueKey('sheet-item-$itemId'),
                  initialValue: itemId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr('Sản phẩm'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                        value: null, child: Text(tr('Tất cả sản phẩm'))),
                    ...sheetItems.map((i) => DropdownMenuItem<String?>(
                          value: i['id']?.toString(),
                          child: Text(trLabel(i['name']?.toString() ?? '')),
                        )),
                  ],
                  onChanged: (v) => setSheet(() => itemId = v),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () {
                    setState(() {
                      _filterEmployeeId = employeeId;
                      _filterGroupId = groupId;
                      _filterItemId = itemId;
                      _filterBranchId = branchId;
                    });
                    Navigator.pop(ctx);
                    _reloadCurrentTab();
                  },
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(tr('Áp dụng')),
                  style: FilledButton.styleFrom(
                    backgroundColor: HrmPageChrome.primaryNavy,
                    minimumSize: const Size(double.infinity, 44),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _reloadProductCatalog() async {
    try {
      final results = await Future.wait([
        _apiService.getProductGroups(),
        _apiService.getProductItems(),
      ]);
      if (results[0]['isSuccess'] == true) {
        _groups = _parseMapList(results[0]['data']);
      }
      if (results[1]['isSuccess'] == true) {
        _items = _parseMapList(results[1]['data']);
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Reload product catalog error: $e');
    }
  }

  void _showAddProductDialog() {
    if (_groups.isEmpty) {
      _showQuickAddGroupDialog(andThenAddProduct: true);
      return;
    }

    final codeCtl = TextEditingController();
    final nameCtl = TextEditingController();
    final unitCtl = TextEditingController(text: tr('cái'));
    final priceCtl = TextEditingController(text: '0');
    String? selectedGroupId = _filterGroupId ?? _groups.first['id']?.toString();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => ScrollableAlertDialog(
          title: Row(
            children: [
              Icon(Icons.inventory_2_outlined,
                  size: 22, color: HrmPageChrome.primaryNavy),
              SizedBox(width: 8),
              Text(tr('Thêm sản phẩm')),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  key: ValueKey('add-prod-group-$selectedGroupId'),
                  initialValue: selectedGroupId,
                  decoration: InputDecoration(
                    labelText: tr('Nhóm sản phẩm *'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _groups
                      .map((g) => DropdownMenuItem(
                            value: g['id']?.toString(),
                            child: Text(trLabel(g['name']?.toString() ?? '')),
                          ))
                      .toList(),
                  onChanged: (v) => setDlg(() => selectedGroupId = v),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    // flex 2 : 3 — flex 1 : 2 làm nhãn «Mã SP *» bị cắt thành «Mã …» trên điện thoại.
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: codeCtl,
                        decoration: InputDecoration(
                          labelText: tr('Mã SP *'),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: nameCtl,
                        decoration: InputDecoration(
                          labelText: tr('Tên sản phẩm *'),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: unitCtl,
                        decoration: InputDecoration(
                          labelText: tr('Đơn vị'),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: priceCtl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: tr('Đơn giá'),
                          border: OutlineInputBorder(),
                          isDense: true,
                          suffixText: tr('đ'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => _showQuickAddGroupDialog(),
              child: Text(tr('Thêm nhóm mới')),
            ),
            // Không đặt Spacer trong actions (OverflowBar): trên V2s hộp thoại treo «không phản hồi».
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: () async {
                if (codeCtl.text.trim().isEmpty ||
                    nameCtl.text.trim().isEmpty ||
                    selectedGroupId == null) {
                  NotificationOverlayManager().showWarning(
                    title: 'Sản phẩm chưa đủ thông tin',
                    message: 'Nhập mã, tên và chọn nhóm sản phẩm.',
                  );
                  return;
                }
                Navigator.pop(ctx);
                final res = await _apiService.createProductItem({
                  'code': codeCtl.text.trim(),
                  'name': nameCtl.text.trim(),
                  'unit': unitCtl.text.trim(),
                  'productGroupId': selectedGroupId,
                  'priceTiers': [
                    {
                      'tierLevel': 1,
                      'minQuantity': 0,
                      'maxQuantity': null,
                      'unitPrice':
                          double.tryParse(priceCtl.text.replaceAll(',', '')) ??
                              0,
                    },
                  ],
                });
                if (res['isSuccess'] == true) {
                  NotificationOverlayManager().showSuccess(
                    title: 'Thành công',
                    message: tr('Đã thêm sản phẩm "${nameCtl.text.trim()}"'),
                  );
                  await _reloadProductCatalog();
                } else {
                  NotificationOverlayManager().showError(
                    title: 'Không thêm được sản phẩm',
                    message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
                  );
                }
              },
              style: FilledButton.styleFrom(
                  backgroundColor: HrmPageChrome.primaryNavy),
              child: Text(tr('Thêm')),
            ),
          ],
        ),
      ),
    );
  }

  void _showQuickAddGroupDialog({bool andThenAddProduct = false}) {
    final nameCtl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Thêm nhóm sản phẩm')),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: nameCtl,
            decoration: InputDecoration(
              labelText: tr('Tên nhóm *'),
              border: OutlineInputBorder(),
            ),
            autofocus: true,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () async {
              if (nameCtl.text.trim().isEmpty) return;
              Navigator.pop(ctx);
              final res = await _apiService.createProductGroup({
                'name': nameCtl.text.trim(),
                'sortOrder': _groups.length,
              });
              if (res['isSuccess'] == true) {
                NotificationOverlayManager().showSuccess(
                  title: 'Thành công',
                  message: tr('Đã thêm nhóm "${nameCtl.text.trim()}"'),
                );
                await _reloadProductCatalog();
                if (andThenAddProduct && mounted) _showAddProductDialog();
              } else {
                NotificationOverlayManager().showError(
                  title: 'Không thêm được nhóm sản phẩm',
                  message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
                );
              }
            },
            style:
                FilledButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy),
            child: Text(tr('Thêm')),
          ),
        ],
      ),
    );
  }

  void _reloadCurrentTab() {
    if (_tabCtl.index == 0) {
      _page = 1;
      _loadEntries();
    } else if (_tabCtl.index == 1) {
      _loadSummary();
    } else {
      setState(() {}); // Báo cáo tự tải lại khi đổi kỳ / bộ lọc
    }
  }

  // ═══════════ ENTRIES TAB ═══════════
  Widget _buildEntriesTab() {
    final isMobile = Responsive.isMobile(context);
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_entries.isEmpty) {
      return RefreshIndicator(
        onRefresh: () async => _reloadCurrentTab(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.35,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.inbox_outlined,
                        size: 64, color: SboxColors.slate300),
                    const SizedBox(height: 16),
                    Text(tr('Chưa có dữ liệu sản lượng'),
                        style: TextStyle(color: SboxColors.slate500)),
                    // Điện thoại đã có nút nổi «Nhập sản lượng» — không lặp nút ở giữa màn trống.
                    if (!Responsive.isMobile(context) &&
                        Provider.of<PermissionProvider>(context, listen: false)
                            .canCreate('Production')) ...[
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _openAddEntry,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr('Nhập sản lượng')),
                        style: FilledButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (isMobile) {
      return Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async => _reloadCurrentTab(),
              child: ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(12),
                itemCount: _entries.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (ctx, i) => _buildEntryCard(_entries[i], i),
              ),
            ),
          ),
          if (_total > _pageSize) _buildPagination(),
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: AppTableScroll(
            minWidth: 1120,
            child: DataTable(
                headingRowColor:
                    WidgetStateProperty.all(SboxColors.slate50),
                columnSpacing: 20,
                columns: [
                  DataColumn(
                      label: Text(tr('STT'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Ngày'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Nhân viên'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Mã NV'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Nhóm SP'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Sản phẩm'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text(tr('Số lượng'),
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      numeric: true),
                  DataColumn(
                      label: Text(tr('Đơn giá'),
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      numeric: true),
                  DataColumn(
                      label: Text(tr('Thành tiền'),
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      numeric: true),
                  DataColumn(
                      label: Text(tr('Ghi chú'),
                          style: TextStyle(fontWeight: FontWeight.w600))),
                  DataColumn(
                      label: Text('',
                          style: TextStyle(fontWeight: FontWeight.w600))),
                ],
                rows: _entries.asMap().entries.map((e) {
                  final i = e.key;
                  final entry = e.value;
                  final workDate = DateTime.tryParse(entry['workDate'] ?? '');
                  return DataRow(cells: [
                    DataCell(Text(tr('${(_page - 1) * _pageSize + i + 1}'))),
                    DataCell(Text(tr(workDate != null
                        ? DateFormat('dd/MM/yyyy').format(workDate)
                        : ''))),
                    DataCell(Text(trName(entry['employeeName'] ?? ''))),
                    DataCell(Text(tr(entry['employeeCode'] ?? ''))),
                    DataCell(Text(trLabel(entry['productGroupName'] ?? ''))),
                    DataCell(Text(trLabel(entry['productItemName'] ?? ''))),
                    DataCell(Text(tr(_fmtQty(entry['quantity'])))),
                    DataCell(Text(tr(_currencyFormat
                        .format(_toDouble(entry['unitPrice']))))),
                    DataCell(Text(tr(_currencyFormat
                        .format(_toDouble(entry['amount']))))),
                    DataCell(Text(trLabel(entry['note'] ?? ''),
                        overflow: TextOverflow.ellipsis)),
                    DataCell(Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (Provider.of<PermissionProvider>(context,
                                listen: false)
                            .canEdit('Production'))
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 16),
                              color: SboxColors.slate500,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: () => _showEditEntryDialog(entry),
                            ),
                          ),
                        const SizedBox(width: 4),
                        if (Provider.of<PermissionProvider>(context,
                                listen: false)
                            .canDelete('Production'))
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              icon: const Icon(Icons.delete_outline, size: 16),
                              color: SboxColors.danger,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: () => _confirmDeleteEntry(entry),
                            ),
                          ),
                      ],
                    )),
                  ]);
                }).toList(),
              ),
          ),
        ),
        if (_total > _pageSize) _buildPagination(),
      ],
    );
  }

  Widget _buildEntryCard(Map<String, dynamic> entry, int index) {
    final workDate = DateTime.tryParse(entry['workDate'] ?? '');
    final amount = _toDouble(entry['amount']);
    const primary = HrmPageChrome.primaryNavy;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showEditEntryDialog(entry),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: primary.withValues(alpha: 0.1),
                    child: Text(
                      tr(_avatarLetter(entry['employeeName'])),
                      style: const TextStyle(
                          color: primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          trName(entry['employeeName'] ?? ''),
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 14),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tr('${entry['employeeCode'] ?? ''} · ${workDate != null ? DateFormat('dd/MM/yyyy').format(workDate) : ''}'),
                          style: const TextStyle(
                              color: SboxColors.slate500, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(tr('${_currencyFormat.format(amount)} đ'),
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: primary),
                      ),
                      Text(
                        tr('SL: ${_fmtQty(entry['quantity'])}'),
                        style: const TextStyle(
                            fontSize: 12, color: SboxColors.slate500),
                      ),
                    ],
                  ),
                ],
              ),
              const Divider(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          trLabel(entry['productItemName'] ?? ''),
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w500),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (entry['productGroupName'] != null)
                          Text(
                            trLabel(entry['productGroupName']),
                            style: const TextStyle(
                                fontSize: 11, color: SboxColors.slate400),
                          ),
                      ],
                    ),
                  ),
                  Text(tr('ĐG: ${_currencyFormat.format(_toDouble(entry['unitPrice']))}'),
                    style:
                        const TextStyle(fontSize: 12, color: SboxColors.slate500),
                  ),
                ],
              ),
              if (entry['note'] != null &&
                  entry['note'].toString().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  trLabel(entry['note']),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              // Action buttons row
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (Provider.of<PermissionProvider>(context, listen: false)
                      .canEdit('Production'))
                    _miniBtn(Icons.edit_outlined, SboxColors.brand500,
                        'Sửa', () => _showEditEntryDialog(entry)),
                  const SizedBox(width: 8),
                  if (Provider.of<PermissionProvider>(context, listen: false)
                      .canDelete('Production'))
                    _miniBtn(Icons.delete_outline, SboxColors.danger,
                        'Xóa', () => _confirmDeleteEntry(entry)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniBtn(
      IconData icon, Color color, String tooltip, VoidCallback onPressed) {
    return Tooltip(
      message: tr(tooltip),
      child: Material(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(icon, size: 16, color: color),
          ),
        ),
      ),
    );
  }

  Widget _buildPagination() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      color: Colors.white,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: _page > 1
                ? () {
                    _page--;
                    _loadEntries();
                  }
                : null,
          ),
          Text(tr('Trang $_page / ${(_total / _pageSize).ceil()}'),
              style: const TextStyle(fontSize: 13)),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: _page < (_total / _pageSize).ceil()
                ? () {
                    _page++;
                    _loadEntries();
                  }
                : null,
          ),
        ],
      ),
    );
  }

  // ═══════════ SUMMARY TAB ═══════════
  Widget _buildSummaryTab() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_summaries.isEmpty) {
      return RefreshIndicator(
        onRefresh: () async => _loadSummary(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.35,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.analytics_outlined,
                        size: 64, color: SboxColors.slate300),
                    const SizedBox(height: 16),
                    Text(tr('Chưa có dữ liệu tổng hợp'),
                        style: TextStyle(color: SboxColors.slate500)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }
    final grandQty = _summaries.fold<double>(0, (a, r) => a + _toDouble(r['totalQuantity']));
    final grandAmount = _summaries.fold<double>(0, (a, r) => a + _toDouble(r['totalAmount']));
    return RefreshIndicator(
      onRefresh: () async => _loadSummary(),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Tổng cả kỳ = cộng các thẻ nhân viên bên dưới.
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: HrmPageChrome.primaryNavy.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Wrap(
                spacing: 24,
                runSpacing: 8,
                children: [
                  Text('${tr('Nhân viên')}: ${_summaries.length}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${tr('Tổng SL: ')}${_fmtQty(grandQty)}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${tr('Tổng tiền')}: ${_currencyFormat.format(grandAmount)} đ',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, color: HrmPageChrome.primaryNavy)),
                ],
              ),
            ),
            ..._summaries.asMap().entries.map((e) {
          final summary = e.value;
          final items = _parseMapList(summary['items']);
          return Card(
            margin: const EdgeInsets.only(bottom: 12),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: SboxColors.slate200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor:
                            SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
                        child: Text(
                          tr('${e.key + 1}'),
                          style: const TextStyle(
                              color: SboxColors.isBoss ? SboxColors.gold : HrmPageChrome.primaryNavy,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(trName(summary['employeeName'] ?? ''),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600, fontSize: 16)),
                            Text(tr('Mã: ${summary['employeeCode'] ?? ''}'),
                              style: const TextStyle(
                                  fontSize: 12, color: SboxColors.slate500),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            tr('${_currencyFormat.format(_toDouble(summary['totalAmount']))} đ'),
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: HrmPageChrome.primaryNavy),
                          ),
                          Text(tr('Tổng SL: ${_fmtQty(summary['totalQuantity'])}'),
                            style: const TextStyle(
                                fontSize: 12, color: SboxColors.slate500),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (items.isNotEmpty) ...[
                    const Divider(height: 24),
                    ...items.map((item) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            children: [
                              Expanded(
                                  child: Text(
                                      '${item['groupName'] ?? ''} > ${item['productName'] ?? ''}',
                                      style: const TextStyle(fontSize: 13))),
                              Text(tr('SL: ${_fmtQty(item['quantity'])}'),
                                  style: const TextStyle(
                                      fontSize: 13, color: SboxColors.slate500)),
                              const SizedBox(width: 16),
                              Text(
                                tr('${_currencyFormat.format(_toDouble(item['amount']))} đ'),
                                style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: HrmPageChrome.primaryNavy),
                              ),
                            ],
                          ),
                        )),
                  ],
                ],
              ),
            ),
          );
          }),
          ],
        ),
      ),
    );
  }

  // ═══════════ ADD / EDIT / DELETE ═══════════

  void _showAddEntryDialog() {
    final isMobile = Responsive.isMobile(context);
    String? selEmployeeId;
    DateTime workDate = DateTime.now();

    // Each line: productItemId, quantity controller, note controller
    final lines = <_BatchLine>[_BatchLine()];

    Widget buildFormContent(StateSetter setDlgState) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EmployeePickerFormField(
            candidates: _pickerEmployees(),
            selectedId: selEmployeeId,
            labelText: tr('Nhân viên *'),
            pickerTitle: 'Chọn nhân viên',
            presentation: isMobile
                ? EmployeePickerPresentation.bottomSheet
                : EmployeePickerPresentation.fullScreen,
            onChanged: (picked) =>
                setDlgState(() => selEmployeeId = picked?.id),
          ),
          const SizedBox(height: 12),
          InkWell(
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: workDate,
                firstDate: DateTime(2020),
                lastDate: DateTime(2030),
              );
              if (picked != null) setDlgState(() => workDate = picked);
            },
            child: InputDecorator(
              decoration: InputDecoration(
                  labelText: tr('Ngày *'),
                  border: OutlineInputBorder(),
                  isDense: true),
              child: Text(tr(DateFormat('dd/MM/yyyy').format(workDate)),
                  style: const TextStyle(fontSize: 14)),
            ),
          ),
          const SizedBox(height: 16),
          // Header
          Row(
            children: [
              Text(tr('Danh sách sản phẩm'),
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  setDlgState(() => lines.add(_BatchLine()));
                },
                icon: const Icon(Icons.add, size: 16),
                label: Text(tr('Thêm dòng')),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Product lines
          ...lines.asMap().entries.map((entry) {
            final idx = entry.key;
            final line = entry.value;
            if (isMobile) {
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: SboxColors.slate50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SboxColors.slate200),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _CatalogPickerField(
                            items: _items,
                            selectedId: line.productItemId,
                            hint: 'Chọn sản phẩm',
                            onChanged: (v) =>
                                setDlgState(() => line.productItemId = v),
                          ),
                        ),
                        if (lines.length > 1)
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 18, color: Colors.red),
                            padding: const EdgeInsets.only(left: 4),
                            constraints: const BoxConstraints(),
                            onPressed: () =>
                                setDlgState(() => lines.removeAt(idx)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: line.qtyCtl,
                            decoration: InputDecoration(
                                hintText: tr('Số lượng'),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10)),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: line.noteCtl,
                            decoration: InputDecoration(
                                hintText: tr('Ghi chú'),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10)),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 4,
                    child: _CatalogPickerField(
                      items: _items,
                      selectedId: line.productItemId,
                      hint: 'Chọn SP',
                      onChanged: (v) =>
                          setDlgState(() => line.productItemId = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: line.qtyCtl,
                      decoration: InputDecoration(
                          hintText: tr('SL'),
                          border: OutlineInputBorder(),
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10)),
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: line.noteCtl,
                      decoration: InputDecoration(
                          hintText: tr('Ghi chú'),
                          border: OutlineInputBorder(),
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10)),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: lines.length > 1
                        ? IconButton(
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 18, color: Colors.red),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: () =>
                                setDlgState(() => lines.removeAt(idx)),
                          )
                        : const SizedBox(),
                  ),
                ],
              ),
            );
          }),
        ],
      );
    }

    Future<void> onSubmit() async {
      if (selEmployeeId == null) {
        appNotification.showWarning(title: 'Chưa chọn nhân viên', message: 'Chọn nhân viên làm ra sản lượng này.');
        return;
      }
      final validLines = lines.where(
          (l) => l.productItemId != null && l.qtyCtl.text.trim().isNotEmpty);
      if (validLines.isEmpty) {
        appNotification.showWarning(title: 'Chưa nhập sản lượng', message: tr('Chọn sản phẩm và nhập số lượng'));
        return;
      }
      // Kiểm tra trước khi đóng form để không mất dữ liệu đã nhập.
      if (validLines.any((l) => (double.tryParse(l.qtyCtl.text.trim()) ?? 0) <= 0)) {
        appNotification.showWarning(title: 'Số lượng chưa đúng', message: 'Nhập số lượng lớn hơn 0.');
        return;
      }
      Navigator.pop(context);

      if (validLines.length == 1) {
        final line = validLines.first;
        final res = await _apiService.createProductionEntry({
          'employeeId': selEmployeeId,
          'productItemId': line.productItemId,
          'workDate': workDate.toIso8601String(),
          'quantity': double.tryParse(line.qtyCtl.text.trim()) ?? 0,
          'note': line.noteCtl.text.trim(),
        });
        if (res['isSuccess'] == true) {
          appNotification.showSuccess(
              title: 'Thành công', message: tr('Đã thêm sản lượng'));
          _reloadCurrentTab();
        } else {
          appNotification.showError(
              title: 'Không thêm được sản lượng', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      } else {
        final entries = validLines
            .map((l) => {
                  'employeeId': selEmployeeId,
                  'productItemId': l.productItemId,
                  'workDate': workDate.toIso8601String(),
                  'quantity': double.tryParse(l.qtyCtl.text.trim()) ?? 0,
                  'note': l.noteCtl.text.trim(),
                })
            .toList();
        final res = await _apiService.createProductionEntryBatch(entries);
        if (res['isSuccess'] == true) {
          appNotification.showSuccess(
              title: 'Thành công',
              message: tr('Đã thêm ${entries.length} sản phẩm'));
          _reloadCurrentTab();
        } else {
          appNotification.showError(
              title: 'Không thêm được sản lượng', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (isMobile) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr('Nhập sản lượng')),
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                  backgroundColor: SboxColors.isBoss ? SboxColors.bar : HrmPageChrome.primaryNavy,
                  foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                  actions: sboxBarActions([
                    TextButton(
                      onPressed: onSubmit,
                      style:
                          TextButton.styleFrom(foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white),
                      child: Text(tr('Lưu')),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: buildFormContent(setDlgState),
                ),
              ),
            );
          }
          return ScrollableAlertDialog(
            title: Text(tr('Nhập sản lượng')),
            content: SizedBox(
              width: 600,
              child: SingleChildScrollView(
                child: buildFormContent(setDlgState),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy'))),
              FilledButton(
                onPressed: onSubmit,
                child: Text(tr('Lưu')),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showEditEntryDialog(Map<String, dynamic> entry) {
    final isMobile = Responsive.isMobile(context);
    String? selEmployeeId = entry['employeeId']?.toString();
    String? selItemId = entry['productItemId']?.toString();
    DateTime workDate =
        DateTime.tryParse(entry['workDate'] ?? '') ?? DateTime.now();
    final q = entry['quantity'];
    final qtyCtl = TextEditingController(
        text: q is num ? (q == q.roundToDouble() ? q.toInt().toString() : q.toString()) : '${q ?? ''}');
    final noteCtl = TextEditingController(text: entry['note'] ?? '');

    if (selEmployeeId != null &&
        !_employees.any((e) => e['id']?.toString() == selEmployeeId)) {
      selEmployeeId = null;
    }
    if (selItemId != null &&
        !_items.any((item) => item['id']?.toString() == selItemId)) {
      selItemId = null;
    }

    Widget buildForm(StateSetter setDlgState) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          EmployeePickerFormField(
            candidates: _pickerEmployees(),
            selectedId: selEmployeeId,
            labelText: tr('Nhân viên *'),
            pickerTitle: 'Chọn nhân viên',
            presentation: isMobile
                ? EmployeePickerPresentation.bottomSheet
                : EmployeePickerPresentation.fullScreen,
            onChanged: (picked) =>
                setDlgState(() => selEmployeeId = picked?.id),
          ),
          const SizedBox(height: 12),
          _CatalogPickerField(
            items: _items,
            selectedId: selItemId,
            label: 'Sản phẩm *',
            onChanged: (v) => setDlgState(() => selItemId = v),
          ),
          const SizedBox(height: 12),
          InkWell(
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: workDate,
                firstDate: DateTime(2020),
                lastDate: DateTime(2030),
              );
              if (picked != null) setDlgState(() => workDate = picked);
            },
            child: InputDecorator(
              decoration: InputDecoration(
                  labelText: tr('Ngày làm việc *'), border: OutlineInputBorder()),
              child: Text(tr(DateFormat('dd/MM/yyyy').format(workDate))),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: qtyCtl,
            decoration: InputDecoration(
                labelText: tr('Số lượng *'), border: OutlineInputBorder()),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: noteCtl,
            decoration: InputDecoration(
                labelText: tr('Ghi chú'), border: OutlineInputBorder()),
          ),
        ],
      );
    }

    Future<void> onSubmit() async {
      if (selEmployeeId == null ||
          selItemId == null ||
          qtyCtl.text.trim().isEmpty) {
        return;
      }
      Navigator.pop(context);
      final res =
          await _apiService.updateProductionEntry(entry['id'].toString(), {
        'employeeId': selEmployeeId,
        'productItemId': selItemId,
        'workDate': workDate.toIso8601String(),
        'quantity': double.tryParse(qtyCtl.text.trim()) ?? 0,
        'note': noteCtl.text.trim(),
      });
      if (res['isSuccess'] == true) {
        appNotification.showSuccess(
            title: 'Thành công', message: tr('Đã cập nhật'));
        _reloadCurrentTab();
      } else {
        appNotification.showError(
            title: 'Không lưu được sản lượng', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (isMobile) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr('Sửa sản lượng')),
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                  backgroundColor: SboxColors.isBoss ? SboxColors.bar : HrmPageChrome.primaryNavy,
                  foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                  actions: sboxBarActions([
                    TextButton(
                      onPressed: onSubmit,
                      style:
                          TextButton.styleFrom(foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white),
                      child: Text(tr('Lưu')),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: buildForm(setDlgState),
                ),
              ),
            );
          }
          return ScrollableAlertDialog(
            title: Text(tr('Sửa sản lượng')),
            content: SizedBox(
              width: 450,
              child: buildForm(setDlgState),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy'))),
              FilledButton(
                onPressed: onSubmit,
                child: Text(tr('Lưu')),
              ),
            ],
          );
        },
      ),
    );
  }

  // ═══════════ EXCEL IMPORT ═══════════

  void _downloadSampleExcel() async {
    try {
      final excel = xl.Excel.createExcel();
      final sheet = excel['Mẫu sản lượng'];

      // Header row
      sheet.appendRow([
        xl.TextCellValue('Ngày (dd/MM/yyyy)'),
        xl.TextCellValue('Mã nhân viên'),
        xl.TextCellValue('Mã sản phẩm'),
        xl.TextCellValue('Số lượng'),
        xl.TextCellValue('Ghi chú'),
      ]);

      // Sample data rows
      final today = DateFormat('dd/MM/yyyy').format(DateTime.now());
      final yesterday = DateFormat('dd/MM/yyyy')
          .format(DateTime.now().subtract(const Duration(days: 1)));
      sheet.appendRow([
        xl.TextCellValue(today),
        xl.TextCellValue('NV001'),
        xl.TextCellValue('SP001'),
        const xl.DoubleCellValue(10),
        xl.TextCellValue('Sản phẩm A'),
      ]);
      sheet.appendRow([
        xl.TextCellValue(today),
        xl.TextCellValue('NV001'),
        xl.TextCellValue('SP002'),
        const xl.DoubleCellValue(5),
        xl.TextCellValue(''),
      ]);
      sheet.appendRow([
        xl.TextCellValue(yesterday),
        xl.TextCellValue('NV002'),
        xl.TextCellValue('SP001'),
        const xl.DoubleCellValue(8),
        xl.TextCellValue('Ca sáng'),
      ]);

      excel.delete('Sheet1');

      final bytes = excel.encode();
      if (bytes != null) {
        await file_saver.saveFileBytes(
            Uint8List.fromList(bytes),
            'mau_san_lương.xlsx',
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        appNotification.showSuccess(
            title: 'Thành công', message: tr('Đã tải file mẫu'));
      }
    } catch (e) {
      appNotification.showError(
          title: 'Không tạo được tệp mẫu', message: AppErrorUtils.userMessage(e));
    }
  }

  void _showExcelImportDialog() {
    DateTime defaultDate = DateTime.now();
    List<Map<String, dynamic>> previewRows = [];
    bool isParsed = false;
    bool hasDateColumn = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final isMobile = Responsive.isMobile(ctx);

          Future<void> onImport() async {
            if (!isParsed || previewRows.isEmpty) return;
            Navigator.pop(ctx);
            final res = await _apiService.importProductionFromExcel({
              'workDate': defaultDate.toIso8601String(),
              'rows': previewRows,
            });
            if (res['isSuccess'] == true) {
              final data = res['data'];
              // Nhập lại cùng ngày thì máy chủ cập nhật dòng cũ, không tạo dòng mới.
              final done = ((data?['created'] ?? 0) + (data?['updated'] ?? 0)).toInt();
              final errors = List<String>.from(data?['errors'] ?? []);
              if (errors.isEmpty) {
                appNotification.showSuccess(title: 'Import thành công', message: 'Đã nhập $done dòng');
              } else {
                unawaited(showNotAllDone(
                  mounted ? context : null,
                  title: done == 0 ? 'Chưa nhập được dòng nào' : 'Mới nhập được $done/${previewRows.length} dòng',
                  reasons: errors,
                  next: 'Sửa hoặc bỏ các dòng này rồi nhập lại, dòng đã nhập không bị cộng thêm.',
                ));
              }
              _reloadCurrentTab();
            } else {
              appNotification.showError(
                  title: 'Không nhập được từ Excel', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
            }
          }

          final formContent = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Instructions
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: SboxColors.successSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0))),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Định dạng Excel:'),
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    SizedBox(height: 4),
                    Text(tr('• Cột A: Ngày (dd/MM/yyyy) — nếu không có sẽ dùng ngày mặc định'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Cột B: Mã nhân viên'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Cột C: Mã sản phẩm'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Cột D: Số lượng'), style: TextStyle(fontSize: 12)),
                    Text(tr('• Cột E: Ghi chú (tùy chọn)'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Dòng 1 là tiêu đề (bỏ qua)'),
                        style: TextStyle(fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Download sample + Date picker row
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _downloadSampleExcel,
                    icon: const Icon(Icons.download, size: 16),
                    label: Text(tr('Tải file mẫu'),
                        style: TextStyle(fontSize: 13)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: HrmPageChrome.primaryNavy,
                      side: const BorderSide(color: HrmPageChrome.primaryNavy),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: InkWell(
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: defaultDate,
                          firstDate: DateTime(2020),
                          lastDate: DateTime(2030),
                        );
                        if (picked != null) {
                          setDlgState(() => defaultDate = picked);
                        }
                      },
                      child: InputDecorator(
                        decoration: InputDecoration(
                            labelText: tr('Ngày mặc định (khi cột Ngày trống)'),
                            border: OutlineInputBorder(),
                            isDense: true),
                        child:
                            Text(tr(DateFormat('dd/MM/yyyy').format(defaultDate))),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // Pick file button
              Center(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final result = await FilePicker.platform.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: ['xlsx', 'xls'],
                      withData: true,
                    );
                    if (result == null || result.files.single.bytes == null) {
                      return;
                    }
                    setDlgState(() => isParsed = false);
                    try {
                      final parsed = await compute(
                        _parseProductionExcelIsolate,
                        result.files.single.bytes!.toList(),
                      );
                      setDlgState(() {
                        previewRows = List<Map<String, dynamic>>.from(
                            (parsed['rows'] as List).map(
                                (e) => Map<String, dynamic>.from(e as Map)));
                        isParsed = true;
                        hasDateColumn = parsed['hasDateColumn'] == true;
                      });
                    } catch (e) {
                      appNotification.showError(
                          title: 'Không đọc được tệp Excel',
                          message: 'Tệp có thể không đúng mẫu. Tải tệp mẫu về, điền lại rồi chọn.');
                    }
                  },
                  icon: const Icon(Icons.upload_file),
                  label: Text(
                      tr(isParsed ? 'Chọn file khác' : 'Chọn file Excel (.xlsx)')),
                ),
              ),
              // Preview
              if (isParsed) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text(tr('Xem trước: ${previewRows.length} dòng hợp lệ'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    if (hasDateColumn) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(tr('Có cột Ngày'),
                            style: TextStyle(
                                fontSize: 11,
                                color: HrmPageChrome.primaryNavy,
                                fontWeight: FontWeight.w500)),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SingleChildScrollView(
                      child: DataTable(
                        headingRowHeight: 36,
                        dataRowMinHeight: 32,
                        dataRowMaxHeight: 36,
                        columnSpacing: 16,
                        columns: [
                          if (hasDateColumn)
                            DataColumn(
                                label: Text(tr('Ngày'),
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600))),
                          DataColumn(
                              label: Text(tr('Mã NV'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600))),
                          DataColumn(
                              label: Text(tr('Mã SP'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600))),
                          DataColumn(
                              label: Text(tr('SL'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600))),
                          DataColumn(
                              label: Text(tr('Ghi chú'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600))),
                        ],
                        rows: previewRows
                            .take(10)
                            .map((r) => DataRow(cells: [
                                  if (hasDateColumn)
                                    DataCell(Text(tr('${r['workDate'] ?? ''}'),
                                        style: const TextStyle(fontSize: 12))),
                                  DataCell(Text(tr('${r['employeeCode']}'),
                                      style: const TextStyle(fontSize: 12))),
                                  DataCell(Text(tr('${r['productCode']}'),
                                      style: const TextStyle(fontSize: 12))),
                                  DataCell(Text(tr('${r['quantity']}'),
                                      style: const TextStyle(fontSize: 12))),
                                  DataCell(Text(trLabel('${r['note'] ?? ''}'),
                                      style: const TextStyle(fontSize: 12))),
                                ]))
                            .toList(),
                      ),
                    ),
                  ),
                ),
                if (previewRows.length > 10)
                  Text(tr('... và ${previewRows.length - 10} dòng nữa'),
                      style: const TextStyle(
                          fontSize: 12, color: SboxColors.slate500)),
              ],
            ],
          );

          if (isMobile) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr('Import từ Excel')),
                  leading: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx)),
                  backgroundColor: SboxColors.isBoss ? SboxColors.bar : HrmPageChrome.primaryNavy,
                  foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                  actions: sboxBarActions([
                    TextButton(
                      onPressed:
                          !isParsed || previewRows.isEmpty ? null : onImport,
                      style:
                          TextButton.styleFrom(foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white),
                      child: Text(tr('Import')),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: formContent,
                ),
              ),
            );
          }

          return ScrollableAlertDialog(
            title: Row(
              children: [
                Icon(Icons.table_chart, color: HrmPageChrome.primaryNavy, size: 24),
                SizedBox(width: 8),
                Text(tr('Import từ Excel')),
              ],
            ),
            content: SizedBox(
              width: 650,
              child: SingleChildScrollView(child: formContent),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy'))),
              FilledButton(
                onPressed: !isParsed || previewRows.isEmpty ? null : onImport,
                child: Text(tr('Import')),
              ),
            ],
          );
        },
      ),
    );
  }

  // ═══════════ GOOGLE SHEET SYNC ═══════════

  void _showGSheetSyncDialog() {
    final urlCtl = TextEditingController();
    List<String> sheetNames = [];
    // Map: sheetName -> {selected: bool, date: DateTime}
    Map<String, Map<String, dynamic>> tabConfig = {};
    bool isTesting = false;
    bool isSyncing = false;
    bool isConnected = false;

    DateTime tryParseTabDate(String tabName) {
      // Try common date formats in tab names
      for (final fmt in [
        'dd-MM-yyyy',
        'dd/MM/yyyy',
        'yyyy-MM-dd',
        'd-M-yyyy',
        'd/M/yyyy',
        'ddMMyyyy'
      ]) {
        try {
          return DateFormat(fmt).parseStrict(tabName.trim());
        } catch (_) {}
      }
      return DateTime.now();
    }

    bool looksLikeDate(String tabName) {
      for (final fmt in [
        'dd-MM-yyyy',
        'dd/MM/yyyy',
        'yyyy-MM-dd',
        'd-M-yyyy',
        'd/M/yyyy',
        'ddMMyyyy'
      ]) {
        try {
          DateFormat(fmt).parseStrict(tabName.trim());
          return true;
        } catch (_) {}
      }
      return false;
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final isMobile = Responsive.isMobile(ctx);

          Future<void> onSync() async {
            if (!isConnected ||
                isSyncing ||
                !tabConfig.values.any((c) => c['selected'] == true)) {
              return;
            }
            setDlgState(() => isSyncing = true);

            final tabs = <Map<String, dynamic>>[];
            for (final name in sheetNames) {
              final cfg = tabConfig[name]!;
              if (cfg['selected'] == true) {
                tabs.add({
                  'sheetName': name,
                  'workDate': (cfg['date'] as DateTime).toIso8601String(),
                });
              }
            }

            final res = tabs.length == 1
                ? await _apiService.syncProductionFromGSheet({
                    'spreadsheetUrl': urlCtl.text.trim(),
                    'sheetName': tabs.first['sheetName'],
                    'workDate': tabs.first['workDate'],
                  })
                : await _apiService.syncProductionFromGSheetMulti({
                    'spreadsheetUrl': urlCtl.text.trim(),
                    'tabs': tabs,
                  });

            setDlgState(() => isSyncing = false);
            if (res['isSuccess'] == true) {
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              final data = res['data'];
              final created = data?['created'] ?? data?['totalCreated'] ?? 0;
              final errors = List<String>.from(data?['errors'] ?? []);
              final done = 'Đã tạo $created bản ghi từ ${tabs.length} sheet';
              if (errors.isEmpty) {
                appNotification.showSuccess(title: 'Đồng bộ thành công', message: done);
              } else {
                unawaited(showNotAllDone(
                  mounted ? context : null,
                  title: 'Còn dữ liệu chưa đồng bộ được',
                  done: done,
                  reasons: errors,
                  next: 'Sửa trên Google Sheet rồi đồng bộ lại.',
                ));
              }
              _reloadCurrentTab();
            } else {
              appNotification.showError(
                  title: 'Không đồng bộ được từ Google Sheet', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
            }
          }

          final syncEnabled = isConnected &&
              !isSyncing &&
              tabConfig.values.any((c) => c['selected'] == true);

          final formContent = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Instructions
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: SboxColors.brand50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SboxColors.brand100),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Định dạng Google Sheet:'),
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    SizedBox(height: 4),
                    Text(tr('• Cột đầu tiên: Mã nhân viên'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Các cột tiếp theo: Tên hoặc mã sản phẩm → giá trị = số lượng'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Mỗi tab sheet = 1 ngày (đặt tên tab theo ngày dd-MM-yyyy để tự nhận)'),
                        style: TextStyle(fontSize: 12)),
                    Text(tr('• Chọn nhiều tab để đồng bộ nhiều ngày cùng lúc'),
                        style: TextStyle(fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              // Spreadsheet URL
              TextField(
                controller: urlCtl,
                decoration: InputDecoration(
                  labelText: tr('URL Google Sheet *'),
                  hintText: tr('https://docs.google.com/spreadsheets/d/...'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixIcon: isTesting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(strokeWidth: 2)))
                      : IconButton(
                          icon: const Icon(Icons.link, size: 20),
                          tooltip: tr('Kiểm tra kết nối'),
                          onPressed: () async {
                            if (urlCtl.text.trim().isEmpty) return;
                            setDlgState(() {
                              isTesting = true;
                              isConnected = false;
                            });
                            final res = await _apiService
                                .testProductionGSheetConnection({
                              'spreadsheetUrl': urlCtl.text.trim(),
                              'sheetName': '',
                              'workDate': DateTime.now().toIso8601String(),
                            });
                            if (res['isSuccess'] == true &&
                                res['data']?['connected'] == true) {
                              final names = List<String>.from(
                                  res['data']?['sheetNames'] ?? []);
                              final config = <String, Map<String, dynamic>>{};
                              for (final name in names) {
                                config[name] = {
                                  'selected': names.length ==
                                      1, // auto-select if single sheet
                                  'date': tryParseTabDate(name),
                                  'isDateName': looksLikeDate(name),
                                };
                              }
                              setDlgState(() {
                                sheetNames = names;
                                tabConfig = config;
                                isConnected = true;
                                isTesting = false;
                              });
                            } else {
                              setDlgState(() {
                                isTesting = false;
                              });
                              appNotification.showError(
                                  title: 'Không kết nối được Google Sheet',
                                  message: res['message'] ??
                                      'Kiểm tra kết nối rồi thử lại.');
                            }
                          },
                        ),
                ),
              ),
              if (isConnected) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.check_circle,
                        color: HrmPageChrome.primaryNavy, size: 16),
                    const SizedBox(width: 4),
                    Text(tr('Đã kết nối (${sheetNames.length} sheets)'),
                        style: const TextStyle(
                            fontSize: 12, color: HrmPageChrome.primaryNavy)),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        setDlgState(() {
                          for (final name in sheetNames) {
                            tabConfig[name]!['selected'] = true;
                          }
                        });
                      },
                      child: Text(tr('Chọn tất cả'),
                          style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // Sheet tabs list
                Container(
                  constraints: const BoxConstraints(maxHeight: 280),
                  decoration: BoxDecoration(
                    border: Border.all(color: SboxColors.slate200),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: sheetNames.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, idx) {
                      final name = sheetNames[idx];
                      final cfg = tabConfig[name]!;
                      final isSelected = cfg['selected'] as bool;
                      final date = cfg['date'] as DateTime;
                      final isDateName = cfg['isDateName'] as bool;

                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: Row(
                          children: [
                            Checkbox(
                              value: isSelected,
                              activeColor: (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1A73E8)),
                              onChanged: (v) => setDlgState(
                                  () => cfg['selected'] = v ?? false),
                            ),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(tr(name),
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: isSelected
                                            ? SboxColors.slate900
                                            : SboxColors.slate400,
                                      )),
                                  if (isDateName)
                                    Text(tr('Tự nhận ngày từ tên tab'),
                                        style: TextStyle(
                                            fontSize: 10,
                                            color: HrmPageChrome.primaryNavy)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: InkWell(
                                onTap: isSelected
                                    ? () async {
                                        final picked = await showDatePicker(
                                          context: context,
                                          initialDate: date,
                                          firstDate: DateTime(2020),
                                          lastDate: DateTime(2030),
                                        );
                                        if (picked != null) {
                                          setDlgState(
                                              () => cfg['date'] = picked);
                                        }
                                      }
                                    : null,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 6),
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                        color: isSelected
                                            ? SboxColors.slate300
                                            : SboxColors.slate200),
                                    borderRadius: BorderRadius.circular(6),
                                    color: isSelected
                                        ? Colors.white
                                        : SboxColors.slate50,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.calendar_today,
                                          size: 12,
                                          color: isSelected
                                              ? SboxColors.slate500
                                              : SboxColors.slate300),
                                      const SizedBox(width: 4),
                                      Text(
                                        tr(DateFormat('dd/MM/yyyy').format(date)),
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: isSelected
                                              ? SboxColors.slate900
                                              : SboxColors.slate300,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          );

          if (isMobile) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr('Đồng bộ Google Sheet')),
                  leading: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx)),
                  backgroundColor: SboxColors.isBoss ? SboxColors.bar : (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1A73E8)),
                  foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                  actions: sboxBarActions([
                    TextButton(
                      onPressed: syncEnabled ? onSync : null,
                      style:
                          TextButton.styleFrom(foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white),
                      child: isSyncing
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: SboxColors.isBoss ? SboxColors.onBar : Colors.white))
                          : Text(tr('Đồng bộ')),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: formContent,
                ),
              ),
            );
          }

          return ScrollableAlertDialog(
            title: Row(
              children: [
                Icon(Icons.cloud_download, color: (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1A73E8)), size: 24),
                SizedBox(width: 8),
                Text(tr('Đồng bộ Google Sheet')),
              ],
            ),
            content: SizedBox(
              width: 600,
              child: SingleChildScrollView(child: formContent),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy'))),
              FilledButton(
                onPressed: syncEnabled ? onSync : null,
                child: isSyncing
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(tr('Đồng bộ')),
              ),
            ],
          );
        },
      ),
    );
  }

  void _confirmDeleteEntry(Map<String, dynamic> entry) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Xóa bản ghi sản lượng này?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              child: Text(tr('Xóa'))),
        ],
      ),
    );
    if (confirm == true) {
      final res =
          await _apiService.deleteProductionEntry(entry['id'].toString());
      if (res['isSuccess'] == true) {
        appNotification.showSuccess(title: 'Thành công', message: tr('Đã xóa'));
        _reloadCurrentTab();
      } else {
        appNotification.showError(
            title: 'Không xóa được sản lượng',
            message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    }
  }
}

class _BatchLine {
  String? productItemId;
  final TextEditingController qtyCtl = TextEditingController();
  final TextEditingController noteCtl = TextEditingController();
}

/// Ô chọn sản phẩm có tìm kiếm — không dựng dropdown hàng trăm item (đơ máy).
class _CatalogPickerField extends StatelessWidget {
  const _CatalogPickerField({
    required this.items,
    required this.onChanged,
    this.selectedId,
    this.label,
    this.hint = 'Chọn sản phẩm',
  });

  final List<Map<String, dynamic>> items;
  final String? selectedId;
  final String? label;
  final String hint;
  final ValueChanged<String?> onChanged;

  String _labelOf(Map<String, dynamic> item) {
    final name = item['name']?.toString() ?? '';
    final gn =
        (item['productGroupName'] ?? item['groupName'] ?? '').toString();
    return gn.isEmpty ? name : '$name ($gn)';
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        var query = '';
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final q = query.trim().toLowerCase();
            final filtered = q.isEmpty
                ? items
                : items.where((i) {
                    final name = (i['name']?.toString() ?? '').toLowerCase();
                    final code = (i['code']?.toString() ?? '').toLowerCase();
                    final gn = (i['productGroupName'] ?? i['groupName'] ?? '')
                        .toString()
                        .toLowerCase();
                    return name.contains(q) ||
                        code.contains(q) ||
                        gn.contains(q);
                  }).toList();
            return SizedBox(
              height: MediaQuery.sizeOf(ctx).height * 0.7,
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: SboxColors.slate200,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(tr('Chọn sản phẩm'),
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700)),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: TextField(
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: tr('Tìm tên, mã, nhóm...'),
                        prefixIcon: const Icon(Icons.search, size: 20),
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (v) => setSheet(() => query = v),
                    ),
                  ),
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(child: Text(tr('Không tìm thấy sản phẩm')))
                        : ListView.separated(
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1, indent: 16),
                            itemBuilder: (_, i) {
                              final item = filtered[i];
                              final id = item['id']?.toString();
                              final sel = id == selectedId;
                              return ListTile(
                                selected: sel,
                                title: Text(tr(_labelOf(item)),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                                subtitle: (item['code']?.toString() ?? '')
                                        .isEmpty
                                    ? null
                                    : Text(tr(item['code'].toString())),
                                trailing: sel
                                    ? const Icon(Icons.check_circle,
                                        color: HrmPageChrome.primaryNavy)
                                    : null,
                                onTap: () => Navigator.pop(ctx, id),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    Map<String, dynamic>? sel;
    if (selectedId != null) {
      for (final i in items) {
        if (i['id']?.toString() == selectedId) {
          sel = i;
          break;
        }
      }
    }
    return InkWell(
      onTap: () => _open(context),
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label == null ? null : tr(label!),
          hintText: tr(hint),
          border: const OutlineInputBorder(),
          isDense: true,
          suffixIcon: const Icon(Icons.arrow_drop_down),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        ),
        child: Text(
          tr(sel == null ? hint : _labelOf(sel)),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            color: sel == null ? SboxColors.slate400 : SboxColors.slate900,
          ),
        ),
      ),
    );
  }
}
