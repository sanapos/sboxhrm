import 'package:flutter/material.dart';
import '../widgets/hrm_page_chrome.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../providers/auth_provider.dart';
import '../utils/excel_report_builder.dart';
import '../services/api_service.dart';
import '../utils/file_saver.dart' as file_saver;
import '../widgets/notification_overlay.dart';
import '../widgets/page_top_actions.dart';
import '../utils/asset_report_helpers.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/responsive_helper.dart';
import 'package:excel/excel.dart' as excel_lib;
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import 'assets/asset_dashboard_view.dart';
import '../widgets/reports/report_breakdown_sheet.dart';
const _theme = HrmPageChrome.primaryNavy;
const _rowH = 52.0;
const _hdrH = 42.0;

class AssetReportScreen extends StatefulWidget {
  const AssetReportScreen({super.key});

  @override
  State<AssetReportScreen> createState() => _AssetReportScreenState();
}

class _AssetReportScreenState extends State<AssetReportScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();
  final _fmtMoney = NumberFormat('#,##0', 'vi_VN');
  late TabController _tabs;

  int? _statusFilter;
  int? _typeFilter;
  String? _categoryId;
  String _search = '';
  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _datePreset = 'this_month';
  String _department = '';
  int? _stockTypeFilter;
  String? _inventoryId;
  bool _onlyVariance = true;
  int _warrantyDays = 30;
  bool _includeExpiredWarranty = false;

  bool _loading = false;
  Map<String, dynamic> _summary = {};
  List<Map<String, dynamic>> _register = [];
  /// Tổng của danh mục (máy chủ cộng: nguyên giá × SL, giá trị còn lại) — ghi vào file Excel.
  Map<String, dynamic> _registerTotals = {};
  /// Mã thế hệ tải — đổi bộ lọc / tab khi lần trước chưa xong: bỏ kết quả cũ.
  int _loadSeq = 0;
  List<Map<String, dynamic>> _assignments = [];
  List<Map<String, dynamic>> _transfers = [];
  List<Map<String, dynamic>> _stockLedger = [];
  Map<String, dynamic> _stockSummary = {};
  List<Map<String, dynamic>> _inventoryVariance = [];
  Map<String, dynamic> _invVarianceSummary = {};
  List<Map<String, dynamic>> _warrantyItems = [];
  Map<String, dynamic> _warrantySummary = {};
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _inventories = [];
  final _pngKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 7, vsync: this);
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) {
        setState(() {});
        _loadTab(_tabs.index);
      }
    });
    _loadCategories();
    _loadInventories();
    _loadTab(0);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    try {
      final r = await _api.getAssetCategories();
      if (r['isSuccess'] == true && mounted) {
        final data = r['data'];
        final list = data is List ? data : (data is Map ? data['items'] : null);
        if (list is List) {
          setState(() {
            _categories = list
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _loadInventories() async {
    try {
      final r = await _api.getAssetInventories(pageSize: 100);
      if (r['isSuccess'] == true && mounted) {
        final data = r['data'];
        final items = data is Map ? data['items'] : (data is List ? data : null);
        if (items is List) {
          setState(() {
            _inventories = items
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
          });
        }
      }
    } catch (_) {}
  }

  /// Lần tải [seq] còn là lần mới nhất (màn còn mở) — chỉ khi đó mới ghi kết quả.
  bool _isCurrent(int seq) => mounted && seq == _loadSeq;

  /// API trả lỗi: xóa dữ liệu cũ của tab (không hiện số của bộ lọc trước) và báo lỗi.
  void _loadFailed(Map<String, dynamic> r, VoidCallback clear) {
    setState(clear);
    NotificationOverlayManager().showError(
        title: 'Không tải được báo cáo tài sản', message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
  }

  Future<void> _loadTab(int index) async {
    _sheetRefresh?.call();
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    try {
      switch (index) {
        case 0:
          // Tab Tổng quan không có bộ lọc (bảng điều khiển tự tải) → số liệu xuất cũng không lọc,
          // tránh file khác màn khi bộ lọc của tab khác còn bật.
          final r = await _api.getAssetReportSummary();
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true && r['data'] is Map) {
            setState(() => _summary = Map<String, dynamic>.from(r['data'] as Map));
          } else {
            _loadFailed(r, () => _summary = {});
          }
          break;
        case 1:
          final r = await _api.getAssetReportRegister(
            status: _statusFilter,
            assetType: _typeFilter,
            categoryId: _categoryId,
            search: _search.isEmpty ? null : _search,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true) {
            final data = r['data'];
            final items = data is Map ? data['items'] : null;
            setState(() {
              _register = _parseList(items);
              _registerTotals = data is Map ? (Map<String, dynamic>.from(data)..remove('items')) : {};
            });
          } else {
            _loadFailed(r, () {
              _register = [];
              _registerTotals = {};
            });
          }
          break;
        case 2:
          final r = await _api.getAssetReportAssignments(
            status: _statusFilter,
            department: _department.isEmpty ? null : _department,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true) {
            final data = r['data'];
            final items = data is Map ? data['assignments'] : null;
            setState(() => _assignments = _parseList(items));
          } else {
            _loadFailed(r, () => _assignments = []);
          }
          break;
        case 3:
          final r = await _api.getAssetReportTransfers(
            from: _from,
            to: _to,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true) {
            final data = r['data'];
            final items = data is Map ? data['items'] : null;
            setState(() => _transfers = _parseList(items));
          } else {
            _loadFailed(r, () => _transfers = []);
          }
          break;
        case 4:
          final r = await _api.getAssetReportStockLedger(
            from: _from,
            to: _to,
            transactionType: _stockTypeFilter,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true && r['data'] is Map) {
            final data = Map<String, dynamic>.from(r['data'] as Map);
            setState(() {
              _stockSummary = data;
              _stockLedger = _parseList(data['items']);
            });
          } else {
            _loadFailed(r, () {
              _stockSummary = {};
              _stockLedger = [];
            });
          }
          break;
        case 5:
          final r = await _api.getAssetReportInventoryVariance(
            inventoryId: _inventoryId,
            onlyVariance: _onlyVariance,
            from: _from,
            to: _to,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true && r['data'] is Map) {
            final data = Map<String, dynamic>.from(r['data'] as Map);
            setState(() {
              _invVarianceSummary = data;
              _inventoryVariance = _parseList(data['items']);
            });
          } else {
            _loadFailed(r, () {
              _invVarianceSummary = {};
              _inventoryVariance = [];
            });
          }
          break;
        case 6:
          final r = await _api.getAssetReportWarrantyExpiring(
            days: _warrantyDays,
            includeExpired: _includeExpiredWarranty,
          );
          if (!_isCurrent(seq)) return;
          if (r['isSuccess'] == true && r['data'] is Map) {
            final data = Map<String, dynamic>.from(r['data'] as Map);
            setState(() {
              _warrantySummary = data;
              _warrantyItems = _parseList(data['items']);
            });
          } else {
            _loadFailed(r, () {
              _warrantySummary = {};
              _warrantyItems = [];
            });
          }
          break;
      }
    } catch (e) {
      debugPrint('asset_report load: $e');
    } finally {
      if (_isCurrent(seq)) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> _parseList(dynamic items) {
    if (items is! List) return [];
    return items
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  static double _money(dynamic v) => assetReportMoney(v);

  bool get _useTableLayout => Responsive.preferTableListLayout(context);

  /// Chỉ đếm bộ lọc có tác dụng ở tab đang mở (trước đây đếm cả lọc của tab khác → «Bộ lọc (2)» mà
  /// danh sách không lọc gì).
  int get _activeFilterCount {
    final idx = _tabs.index;
    var n = 0;
    if (idx >= 1 && idx <= 2 && _statusFilter != null) n++;
    if (idx == 1 && _typeFilter != null) n++;
    if (idx == 1 && _categoryId != null) n++;
    if (idx == 1 && _search.isNotEmpty) n++;
    if (idx == 2 && _department.isNotEmpty) n++;
    if (idx == 4 && _stockTypeFilter != null) n++;
    if (idx == 5 && _inventoryId != null) n++;
    if (!_onlyVariance && idx == 5) n++;
    if (_includeExpiredWarranty && idx == 6) n++;
    return n;
  }

  static const _statusNames = {0: 'Đang dùng', 5: 'Trong kho', 1: 'Bảo trì', 2: 'Hỏng', 3: 'Đã thanh lý', 4: 'Đã mất'};
  static const _typeNames = {0: 'Điện tử', 1: 'Nội thất', 2: 'Phương tiện', 3: 'Công cụ', 4: 'Máy móc', 5: 'Phần mềm', 6: 'Khác'};
  static const _stockTypeNames = {0: 'Nhập kho', 1: 'Xuất kho', 2: 'Điều chỉnh'};

  /// Kỳ dữ liệu ghi vào file (tab có lọc ngày / tab bảo hành).
  String? get _exportPeriodLabel {
    final idx = _tabs.index;
    if (idx == 3 || idx == 4 || idx == 5) return _rangeLabel;
    if (idx == 6) return 'Trong $_warrantyDays ngày tới${_includeExpiredWarranty ? ' · gồm đã hết hạn' : ''}';
    return null;
  }

  /// Bộ lọc đang áp cho tab hiện tại — ghi vào file Excel.
  String? get _exportFilterLabel {
    final idx = _tabs.index;
    final cat = _categories.where((c) => c['id']?.toString() == _categoryId).firstOrNull;
    final inv = _inventories.where((c) => c['id']?.toString() == _inventoryId).firstOrNull;
    final parts = <String>[
      if (idx >= 1 && idx <= 2 && _statusFilter != null) 'Trạng thái: ${_statusNames[_statusFilter] ?? _statusFilter}',
      if (idx == 1 && _typeFilter != null) 'Loại: ${_typeNames[_typeFilter] ?? _typeFilter}',
      if (idx == 1 && _categoryId != null) 'Danh mục: ${cat?['name'] ?? _categoryId}',
      if (idx == 1 && _search.isNotEmpty) 'Tìm: $_search',
      if (idx == 2 && _department.isNotEmpty) 'Phòng ban: $_department',
      if (idx == 4 && _stockTypeFilter != null) 'Loại GD: ${_stockTypeNames[_stockTypeFilter] ?? _stockTypeFilter}',
      if (idx == 5 && _inventoryId != null) 'Đợt: ${inv?['inventoryCode'] ?? _inventoryId}',
      if (idx == 5) _onlyVariance ? 'Chỉ dòng chênh lệch / có vấn đề' : 'Mọi dòng đã kiểm',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _exportRegister() async {
    if (_register.isEmpty) {
      NotificationOverlayManager()
          .showWarning(title: 'Chưa có dữ liệu để xuất', message: 'Chọn báo cáo khác hoặc bỏ bớt bộ lọc.');
      return;
    }
    const headers = [
      'Mã TS',
      'Tên',
      'Loại',
      'Danh mục',
      'Trạng thái',
      'SL',
      'Giá mua (1 đơn vị)',
      'Giá trị HT (1 đơn vị)',
      'Người giữ',
      'Vị trí',
    ];
    final wb = ExcelReportBuilder.createWorkbook(sheetName: 'Danh muc tai san');
    final sh = wb['Danh muc tai san'];
    final auth = context.read<AuthProvider>();
    final exportCtx = ExcelReportContext.resolve(
      token: auth.token,
      email: auth.user?.email,
      fullName: auth.user?.fullName,
    );
    final layout = ExcelReportBuilder.applyMeta(
      sh,
      title: 'DANH MỤC TÀI SẢN',
      columnCount: headers.length,
      storeName: exportCtx.storeName,
      filterLabel: _exportFilterLabel,
      exportedBy: exportCtx.exportedBy,
      rowCount: _register.length,
      summaryLines: [
        if (_registerTotals.isNotEmpty) ...[
          'Tổng nguyên giá (giá mua × SL): ${_fmtMoney.format(_money(_registerTotals['totalPurchaseValue']))} đ',
          'Tổng giá trị còn lại: ${_fmtMoney.format(_money(_registerTotals['totalCurrentValue']))} đ',
        ],
      ],
    );
    ExcelReportBuilder.applyHeaderRow(sh, layout.headerRow, headers);
    var rowIdx = layout.dataStartRow;
    for (final r in _register) {
      ExcelReportBuilder.writeRow(sh, rowIdx++, [
        excel_lib.TextCellValue(r['assetCode']?.toString() ?? ''),
        excel_lib.TextCellValue(r['name']?.toString() ?? ''),
        excel_lib.TextCellValue(r['assetTypeName']?.toString() ?? ''),
        excel_lib.TextCellValue(r['categoryName']?.toString() ?? ''),
        excel_lib.TextCellValue(r['statusName']?.toString() ?? ''),
        excel_lib.IntCellValue((r['quantity'] as num?)?.toInt() ?? 1),
        excel_lib.DoubleCellValue(_money(r['purchasePrice'])),
        excel_lib.DoubleCellValue(
            _money(r['currentValue'] ?? r['purchasePrice'])),
        excel_lib.TextCellValue(r['assigneeName']?.toString() ?? ''),
        excel_lib.TextCellValue(r['location']?.toString() ?? ''),
      ]);
    }
    final bytes = ExcelReportBuilder.encodeReport(wb);
    if (bytes == null) return;
    await file_saver.saveFileBytes(
      bytes,
      'bao-cao-tai-san-danh-muc-${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.xlsx',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    );
  }

  /// Dữ liệu xuất (PNG / Excel) theo tab đang chọn. Số tiền/số lượng giữ dạng num.
  ({
    String title,
    String filePrefix,
    List<String> headers,
    List<List<dynamic>> rows,
    List<String> summaryLines,
  }) _exportData() {
    final tab = _tabs.index;
    late final String title;
    late final String filePrefix;
    late final List<String> headers;
    late final List<List<dynamic>> rows;
    var summaryLines = const <String>[];
    switch (tab) {
      case 0:
        {
        title = 'Tài sản — tổng hợp';
        filePrefix = 'TaiSan_TongHop';
        // Cột «Số lượng» chỉ chứa số tài sản; tiền ở cột «Giá trị» (trước đây tiền nằm chung cột số lượng).
        headers = ['Nhóm', 'Tên', 'Số lượng', 'Giá trị'];
        rows = [
          ['Tổng', 'Tổng tài sản', _summary['totalAssets'] ?? 0, null],
          ['Giá trị', 'Tổng nguyên giá', null, _money(_summary['totalPurchaseValue'])],
          ['Giá trị', 'Giá trị còn lại', null, _money(_summary['totalCurrentValue'])],
        ];
        void addGroups(String group, dynamic groups) {
          if (groups is! List) return;
          for (final g in groups) {
            if (g is! Map) continue;
            final m = Map<String, dynamic>.from(g);
            rows.add([
              group,
              m['statusName'] ?? m['assetTypeName'] ?? m['categoryName'] ?? '-',
              m['count'] ?? 0,
              m['totalValue'] == null ? null : _money(m['totalValue']),
            ]);
          }
        }
        addGroups('Trạng thái', _summary['byStatus']);
        addGroups('Loại', _summary['byType']);
        addGroups('Danh mục', _summary['byCategory']);
        }
      case 1:
        title = 'Danh mục tài sản';
        filePrefix = 'TaiSan_DanhMuc';
        headers = ['Mã TS', 'Tên', 'Loại', 'Danh mục', 'Trạng thái', 'Người giữ', 'Giá trị'];
        rows = [
          for (final r in _register)
            [
              r['assetCode']?.toString() ?? '',
              r['name']?.toString() ?? '',
              r['assetTypeName']?.toString() ?? '',
              r['categoryName']?.toString() ?? '',
              r['statusName']?.toString() ?? '',
              r['assigneeName']?.toString() ?? '-',
              _money(r['currentValue'] ?? r['purchasePrice']),
            ],
        ];
      case 2:
        title = 'Cấp phát tài sản';
        filePrefix = 'TaiSan_CapPhat';
        headers = ['Mã TS', 'Tên TS', 'NV', 'Phòng ban', 'Trạng thái', 'Giá trị'];
        rows = [
          for (final r in _assignments)
            [
              r['assetCode']?.toString() ?? '',
              r['assetName']?.toString() ?? '',
              r['employeeName']?.toString() ?? '',
              r['department']?.toString() ?? '',
              r['statusName']?.toString() ?? '',
              _money(r['value']),
            ],
        ];
      case 3:
        title = 'Chuyển giao tài sản';
        filePrefix = 'TaiSan_ChuyenGiao';
        headers = ['Ngày', 'Loại', 'Mã TS', 'Tên', 'Từ', 'Đến', 'SL'];
        rows = [
          for (final r in _transfers)
            [
              assetReportFormatDate(r['transferDate']),
              r['transferTypeName']?.toString() ?? '',
              r['assetCode']?.toString() ?? '',
              r['assetName']?.toString() ?? '',
              r['fromUserName']?.toString() ?? '-',
              r['toUserName']?.toString() ?? '-',
              r['quantity'] ?? 1,
            ],
        ];
      case 4:
        title = 'Nhập xuất kho tài sản';
        filePrefix = 'TaiSan_Kho';
        headers = ['Ngày', 'Loại', 'Mã TS', 'Tên', 'SL', 'Tồn sau', 'Phiếu', 'Người TH'];
        summaryLines = [
          'Giao dịch: ${_stockSummary['totalCount'] ?? 0}',
          'Nhập: ${_stockSummary['totalStockIn'] ?? 0} · Xuất: ${_stockSummary['totalStockOut'] ?? 0}',
        ];
        rows = [
          for (final r in _stockLedger)
            [
              assetReportFormatDate(r['transactionDate']),
              r['transactionTypeName']?.toString() ?? '',
              r['assetCode']?.toString() ?? '',
              r['assetName']?.toString() ?? '',
              r['quantity'] ?? 0,
              r['balanceAfter'] ?? 0,
              r['referenceCode']?.toString() ?? '',
              r['performedByName']?.toString() ?? '',
            ],
        ];
      case 5:
        title = 'Kiểm kê tài sản';
        filePrefix = 'TaiSan_KiemKe';
        headers = ['Đợt KK', 'Mã TS', 'Tên', 'Kỳ vọng', 'Thực tế', 'Chênh', 'TT', 'Vấn đề'];
        summaryLines = [
          'Dòng: ${_invVarianceSummary['totalCount'] ?? 0}',
          'SL lệch: ${_invVarianceSummary['varianceCount'] ?? 0} · Có vấn đề: ${_invVarianceSummary['issueCount'] ?? 0}',
        ];
        rows = [
          for (final r in _inventoryVariance)
            [
              r['inventoryCode']?.toString() ?? '',
              r['assetCode']?.toString() ?? '',
              r['assetName']?.toString() ?? '',
              r['expectedQuantity'] ?? 0,
              r['actualQuantity'],
              r['variance'] ?? 0,
              r['conditionName']?.toString() ?? '',
              r['hasIssue'] == true ? (r['issueDescription']?.toString() ?? 'Có') : '',
            ],
        ];
      default:
        title = 'Bảo hành tài sản';
        filePrefix = 'TaiSan_BaoHanh';
        headers = ['Mã TS', 'Tên', 'Danh mục', 'Hết BH', 'Còn (ngày)', 'Người giữ'];
        summaryLines = [
          'Tổng: ${_warrantySummary['totalCount'] ?? 0}',
          'Sắp hết: ${_warrantySummary['expiringSoonCount'] ?? 0} · Đã hết: ${_warrantySummary['expiredCount'] ?? 0}',
        ];
        rows = [
          for (final r in _warrantyItems)
            [
              r['assetCode']?.toString() ?? '',
              r['name']?.toString() ?? '',
              r['categoryName']?.toString() ?? '',
              assetReportFormatDate(r['warrantyExpiry']),
              r['daysRemaining'] is num
                  ? (r['daysRemaining'] as num).toInt()
                  : (r['isExpired'] == true ? 'Hết' : '-'),
              r['assigneeName']?.toString() ?? '-',
            ],
        ];
    }
    return (
      title: title,
      filePrefix: filePrefix,
      headers: headers,
      rows: rows,
      summaryLines: summaryLines,
    );
  }

  Future<void> _exportPng() async {
    final d = _exportData();
    await ClientPngExport.table(
      context: context,
      title: d.title,
      filePrefix: d.filePrefix,
      headers: d.headers,
      rows: d.rows,
      summaryLines: d.summaryLines,
    );
  }

  /// Tab Danh mục dùng [_exportRegister] (đủ cột); các tab khác xuất cùng dữ liệu với PNG.
  Future<void> _exportExcel() async {
    if (_tabs.index == 1) {
      await _exportRegister();
      return;
    }
    final d = _exportData();
    await ClientExcelExport.export(
      context: context,
      title: d.title.toUpperCase(),
      sheetName: d.filePrefix,
      filePrefix: d.filePrefix,
      headers: d.headers,
      rows: d.rows,
      periodLabel: _exportPeriodLabel,
      filterLabel: _exportFilterLabel,
      summaryLines: d.summaryLines,
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = context.watch<PermissionProvider>();
    final canExport = perm.canExport('AssetReport') || perm.canExport('Asset');

    // Xuất ảnh / Excel đăng ký vào thao tác chung: điện thoại → nút nổi góc dưới phải; máy tính → thanh trên.
    // Trước đây nút «Xuất» nằm lẻ trên một thanh riêng (tab Tổng quan chỉ có mỗi nút này).
    return RegisterPageTopActions(
      actions: [
        if (canExport)
          HrmTopBarAction(
            icon: Icons.file_download_outlined,
            label: _tabs.index == 1 ? 'Xuất Excel danh mục' : 'Xuất Excel',
            onPressed: _exportExcel,
          ),
        if (canExport)
          HrmTopBarAction(
            icon: Icons.image_outlined,
            label: 'Xuất ảnh PNG',
            onPressed: _exportPng,
          ),
      ],
      child: Scaffold(
      backgroundColor: HrmPageChrome.background,
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _theme))
          : RepaintBoundary(
              key: _pngKey,
              child: !_useTableLayout
                  ? _buildMobileBody(canExport)
                  : Column(
                      children: [
                        Material(
                          color: Colors.white,
                          child: TabBar(
                            controller: _tabs,
                            isScrollable: true,
                            labelColor: _theme,
                            unselectedLabelColor: SboxColors.slate600,
                            indicatorColor: _theme,
                            tabAlignment: TabAlignment.start,
                            tabs: [
                              Tab(text: tr('Tổng quan')),
                              Tab(text: tr('Danh mục')),
                              Tab(text: tr('Cấp phát')),
                              Tab(text: tr('Chuyển giao')),
                              Tab(text: tr('Nhập/xuất kho')),
                              Tab(text: tr('Kiểm kê CL')),
                              Tab(text: tr('Bảo hành')),
                            ],
                          ),
                        ),
                        const Divider(height: 1, color: SboxColors.slate200),
                        _buildToolbar(canExport),
                        Expanded(
                          child: TabBarView(
                            controller: _tabs,
                            children: [
                              _buildSummaryTab(),
                              _buildRegisterTab(),
                              _buildAssignmentsTab(),
                              _buildTransfersTab(),
                              _buildStockLedgerTab(),
                              _buildInventoryVarianceTab(),
                              _buildWarrantyTab(),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
      ),
    );
  }

  /// Ngăn lọc đang mở — gọi lại khi bộ lọc đổi để cập nhật giá trị hiển thị.
  VoidCallback? _sheetRefresh;

  bool get _tabHasFilters => _tabs.index != 0;
  bool get _tabHasDate => _tabs.index == 3 || _tabs.index == 4 || _tabs.index == 5;

  /// Một dòng gọn: Bộ lọc (n) · nhãn bộ lọc đang bật · Xuất. Tab Tổng quan không có bộ lọc (dashboard tự tải).
  Widget _buildToolbar(bool canExport) {
    final chips = _activeFilterChips();
    // Không còn gì để lọc (tab Tổng quan) → không vẽ thanh trống.
    if (!_tabHasFilters && !_tabHasDate && chips.isEmpty) return const SizedBox.shrink();
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (_tabHasFilters)
            OutlinedButton.icon(
              onPressed: _openFilterSheet,
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: Text(_activeFilterCount == 0 ? tr('Bộ lọc') : tr('Bộ lọc ($_activeFilterCount)')),
              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          if (_tabHasFilters && _activeFilterCount > 0)
            TextButton(onPressed: _clearFilters, child: Text(tr('Xóa lọc'))),
        ]),
        if (_tabHasDate) ...[
          const SizedBox(height: 6),
          ReportDateRangeFilterBar(
            from: _from,
            to: _to,
            preset: _datePreset,
            compact: !_useTableLayout,
            onChanged: (f, t, p) {
              setState(() {
                _from = f;
                _to = t;
                _datePreset = p;
              });
              _loadTab(_tabs.index);
            },
          ),
        ],
        if (chips.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: chips),
        ],
      ]),
    );
  }

  List<Widget> _activeFilterChips() {
    if (!_tabHasFilters) return const [];
    Widget chip(String label, VoidCallback onClear) => InputChip(
          label: Text(tr(label), style: const TextStyle(fontSize: 12)),
          onDeleted: () {
            onClear();
            _loadTab(_tabs.index);
          },
          visualDensity: VisualDensity.compact,
        );
    const statusNames = _statusNames;
    const typeNames = _typeNames;
    final idx = _tabs.index;
    final cat = _categories.where((c) => c['id']?.toString() == _categoryId).firstOrNull;
    final inv = _inventories.where((c) => c['id']?.toString() == _inventoryId).firstOrNull;
    return [
      if (idx >= 1 && idx <= 2 && _statusFilter != null)
        chip('Trạng thái: ${statusNames[_statusFilter] ?? _statusFilter}', () => setState(() => _statusFilter = null)),
      if (idx <= 1 && _typeFilter != null)
        chip('Loại: ${typeNames[_typeFilter] ?? _typeFilter}', () => setState(() => _typeFilter = null)),
      if (idx <= 1 && _categoryId != null)
        chip('Danh mục: ${cat?['name'] ?? '…'}', () => setState(() => _categoryId = null)),
      if (idx == 1 && _search.isNotEmpty) chip('Tìm: $_search', () => setState(() => _search = '')),
      if (idx == 2 && _department.isNotEmpty) chip('Phòng ban: $_department', () => setState(() => _department = '')),
      if (idx == 4 && _stockTypeFilter != null)
        chip(const {0: 'Nhập kho', 1: 'Xuất kho', 2: 'Điều chỉnh'}[_stockTypeFilter] ?? 'Loại GD', () => setState(() => _stockTypeFilter = null)),
      if (idx == 5 && _inventoryId != null)
        chip('Đợt: ${inv?['inventoryCode'] ?? '…'}', () => setState(() => _inventoryId = null)),
    ];
  }

  Future<void> _openFilterSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        _sheetRefresh = () {
          if (ctx.mounted) setSheet(() {});
        };
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(ctx).bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(tr('Bộ lọc'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              ..._filterFieldsForTab(compact: true),
              const SizedBox(height: 4),
              Row(children: [
                TextButton(
                  onPressed: _activeFilterCount == 0 ? null : _clearFilters,
                  child: Text(tr('Xóa lọc')),
                ),
                const Spacer(),
                FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Xong'))),
              ]),
            ]),
          ),
        );
      }),
    );
    _sheetRefresh = null;
  }

  Widget _buildMobileBody(bool canExport) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildMobileSectionChips(),
        _buildToolbar(canExport),
        Expanded(child: _buildActiveTabContent()),
      ],
    );
  }

  Widget _buildMobileSectionChips() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SizedBox(
        height: 44,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: Responsive.horizontalScrollPadding,
          clipBehavior: Clip.none,
          itemCount: assetReportMobileSections.length,
          separatorBuilder: (_, __) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final sec = assetReportMobileSections[i];
            final selected = _tabs.index == i;
            return FilterChip(
              label: Text(tr(sec.label), style: const TextStyle(fontSize: 12)),
              avatar: Icon(sec.icon,
                  size: 16,
                  color: selected ? Colors.white : SboxColors.slate500),
              selected: selected,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              selectedColor: _theme,
              labelStyle: TextStyle(
                color: selected ? Colors.white : SboxColors.slate700,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
              onSelected: (_) {
                _tabs.animateTo(i);
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildActiveTabContent() {
    switch (_tabs.index) {
      case 0:
        return _buildSummaryTab();
      case 1:
        return _buildRegisterTab();
      case 2:
        return _buildAssignmentsTab();
      case 3:
        return _buildTransfersTab();
      case 4:
        return _buildStockLedgerTab();
      case 5:
        return _buildInventoryVarianceTab();
      case 6:
        return _buildWarrantyTab();
      default:
        return const SizedBox.shrink();
    }
  }

  void _clearFilters() {
    setState(() {
      _statusFilter = null;
      _typeFilter = null;
      _categoryId = null;
      _search = '';
      _department = '';
      _stockTypeFilter = null;
      _inventoryId = null;
      _onlyVariance = true;
      _includeExpiredWarranty = false;
    });
    _loadTab(_tabs.index);
  }

  List<Widget> _filterFieldsForTab({required bool compact}) {
    final w = compact ? double.infinity : 140.0;
    final fields = <Widget>[];

    if (_tabs.index <= 2 || _tabs.index == 0) {
      fields.add(_filterDrop<int?>(
        width: w,
        label: 'Trạng thái',
        value: _statusFilter,
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
          DropdownMenuItem(value: 0, child: Text(tr('Đang dùng'))),
          DropdownMenuItem(value: 5, child: Text(tr('Trong kho'))),
          DropdownMenuItem(value: 1, child: Text(tr('Bảo trì'))),
          DropdownMenuItem(value: 2, child: Text(tr('Hỏng'))),
          DropdownMenuItem(value: 3, child: Text(tr('Đã thanh lý'))),
          DropdownMenuItem(value: 4, child: Text(tr('Đã mất'))),
        ],
        onChanged: (v) {
          setState(() => _statusFilter = v);
          _loadTab(_tabs.index);
        },
      ));
    }

    if (_tabs.index <= 1) {
      fields.add(_filterDrop<int?>(
        width: w,
        label: 'Loại TS',
        value: _typeFilter,
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
          DropdownMenuItem(value: 0, child: Text(tr('Điện tử'))),
          DropdownMenuItem(value: 1, child: Text(tr('Nội thất'))),
          DropdownMenuItem(value: 2, child: Text(tr('Phương tiện'))),
          DropdownMenuItem(value: 3, child: Text(tr('Công cụ'))),
          DropdownMenuItem(value: 4, child: Text(tr('Máy móc'))),
          DropdownMenuItem(value: 5, child: Text(tr('Phần mềm'))),
          DropdownMenuItem(value: 6, child: Text(tr('Khác'))),
        ],
        onChanged: (v) {
          setState(() => _typeFilter = v);
          _loadTab(_tabs.index);
        },
      ));
      fields.add(_filterDrop<String?>(
        width: w,
        label: 'Danh mục',
        value: _categoryId,
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
          ..._categories.map((c) => DropdownMenuItem(
                value: c['id']?.toString(),
                child: Text(trLabel(c['name']?.toString() ?? '-'),
                    overflow: TextOverflow.ellipsis),
              )),
        ],
        onChanged: (v) {
          setState(() => _categoryId = v);
          _loadTab(_tabs.index);
        },
      ));
    }

    if (_tabs.index == 1) {
      fields.add(_searchField(
        width: w,
        label: 'Tìm mã/tên/serial',
        onSearch: (v) {
          setState(() => _search = v.trim());
          _loadTab(1);
        },
      ));
    }

    if (_tabs.index == 2) {
      fields.add(_searchField(
        width: w,
        label: 'Phòng ban',
        onSearch: (v) {
          setState(() => _department = v.trim());
          _loadTab(2);
        },
      ));
    }

    if (_tabs.index == 4) {
      fields.add(_filterDrop<int?>(
        width: w,
        label: 'Loại GD kho',
        value: _stockTypeFilter,
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
          DropdownMenuItem(value: 0, child: Text(tr('Nhập kho'))),
          DropdownMenuItem(value: 1, child: Text(tr('Xuất kho'))),
          DropdownMenuItem(value: 2, child: Text(tr('Điều chỉnh'))),
        ],
        onChanged: (v) {
          setState(() => _stockTypeFilter = v);
          _loadTab(4);
        },
      ));
    }

    if (_tabs.index == 5) {
      fields.add(_filterDrop<String?>(
        width: w,
        label: 'Đợt kiểm kê',
        value: _inventoryId,
        items: [
          DropdownMenuItem(value: null, child: Text(tr('Tất cả'))),
          ..._inventories.map((inv) => DropdownMenuItem(
                value: inv['id']?.toString(),
                child: Text(
                  '${inv['inventoryCode'] ?? ''} - ${inv['name'] ?? ''}',
                  overflow: TextOverflow.ellipsis,
                ),
              )),
        ],
        onChanged: (v) {
          setState(() => _inventoryId = v);
          _loadTab(5);
        },
      ));
      fields.add(Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          label: Text(tr('Chỉ chênh lệch'), style: TextStyle(fontSize: 12)),
          selected: _onlyVariance,
          onSelected: (v) {
            setState(() => _onlyVariance = v);
            _loadTab(5);
          },
        ),
      ));
    }

    if (_tabs.index == 6) {
      fields.add(_filterDrop<int>(
        width: w,
        label: 'Trong (ngày)',
        value: _warrantyDays,
        items: [
          DropdownMenuItem(value: 7, child: Text(tr('7 ngày'))),
          DropdownMenuItem(value: 30, child: Text(tr('30 ngày'))),
          DropdownMenuItem(value: 60, child: Text(tr('60 ngày'))),
          DropdownMenuItem(value: 90, child: Text(tr('90 ngày'))),
        ],
        onChanged: (v) {
          if (v != null) {
            setState(() => _warrantyDays = v);
            _loadTab(6);
          }
        },
      ));
      fields.add(Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          label:
              Text(tr('Gồm đã hết hạn'), style: TextStyle(fontSize: 12)),
          selected: _includeExpiredWarranty,
          onSelected: (v) {
            setState(() => _includeExpiredWarranty = v);
            _loadTab(6);
          },
        ),
      ));
    }

    if (compact) {
      return fields
          .map((f) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: f,
              ))
          .toList();
    }
    return fields;
  }

  Widget _filterDrop<T>({
    required double width,
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    final child = InputDecorator(
      decoration: InputDecoration(
        labelText: tr(label),
        labelStyle: const TextStyle(fontSize: 11),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          style: const TextStyle(fontSize: 12, color: SboxColors.slate900),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
    if (width == double.infinity) return child;
    return SizedBox(width: width, child: child);
  }

  Widget _searchField({
    required double width,
    required String label,
    required ValueChanged<String> onSearch,
  }) {
    final field = TextField(
      decoration: InputDecoration(
        labelText: tr(label),
        labelStyle: const TextStyle(fontSize: 11),
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        prefixIcon: const Icon(Icons.search, size: 18),
      ),
      textInputAction: TextInputAction.search,
      onSubmitted: onSearch,
    );
    if (width == double.infinity) return field;
    return SizedBox(width: width, child: field);
  }

  /// Tổng quan: dùng chung bảng điều khiển tài sản (giá trị còn lại sau khấu hao,
  /// tỷ lệ sử dụng, phân bổ, mua sắm 12 tháng, tuổi tài sản, việc cần xử lý).
  Widget _buildSummaryTab() => const AssetDashboardView(forReport: true);

  Widget _buildRegisterTab() => _buildDataView(
        _register,
        ['Mã TS', 'Tên', 'Loại', 'Danh mục', 'Trạng thái', 'Người giữ', 'Giá trị'],
        (r) => [
          r['assetCode']?.toString() ?? '',
          r['name']?.toString() ?? '',
          r['assetTypeName']?.toString() ?? '',
          r['categoryName']?.toString() ?? '',
          r['statusName']?.toString() ?? '',
          r['assigneeName']?.toString() ?? '-',
          _fmtMoney.format(_money(r['currentValue'] ?? r['purchasePrice'])),
        ],
        mobileCard: _registerCard,
      );

  Widget _buildAssignmentsTab() => _buildDataView(
        _assignments,
        ['Mã TS', 'Tên TS', 'NV', 'Phòng ban', 'Trạng thái', 'Giá trị'],
        (r) => [
          r['assetCode']?.toString() ?? '',
          r['assetName']?.toString() ?? '',
          r['employeeName']?.toString() ?? '',
          r['department']?.toString() ?? '',
          r['statusName']?.toString() ?? '',
          _fmtMoney.format(_money(r['value'])),
        ],
        mobileCard: _assignmentCard,
      );

  Widget _buildTransfersTab() => _buildDataView(
        _transfers,
        ['Ngày', 'Loại', 'Mã TS', 'Tên', 'Từ', 'Đến', 'SL'],
        (r) => [
          assetReportFormatDate(r['transferDate']),
          r['transferTypeName']?.toString() ?? '',
          r['assetCode']?.toString() ?? '',
          r['assetName']?.toString() ?? '',
          r['fromUserName']?.toString() ?? '-',
          r['toUserName']?.toString() ?? '-',
          '${r['quantity'] ?? 1}',
        ],
        mobileCard: _transferCard,
      );

  Widget _buildStockLedgerTab() {
    return _tabWithSummaryChips(
      chips: [
        _miniChip('Giao dịch', '${_stockSummary['totalCount'] ?? 0}', onTap: _stockTypeSheet),
        _miniChip('Nhập', '${_stockSummary['totalStockIn'] ?? 0}',
            onTap: () => _stockSheet('Nhập kho theo tài sản', 'Nhập kho', countOnly: false)),
        _miniChip('Xuất', '${_stockSummary['totalStockOut'] ?? 0}',
            onTap: () => _stockSheet('Xuất kho theo tài sản', 'Xuất kho', countOnly: false)),
        _miniChip('Điều chỉnh', '${_stockSummary['totalAdjustments'] ?? 0}',
            onTap: () => _stockSheet('Điều chỉnh kho theo tài sản', 'Điều chỉnh', countOnly: true)),
      ],
      showChips: _stockSummary.isNotEmpty,
      rows: _stockLedger,
      headers: ['Ngày', 'Loại', 'Mã TS', 'Tên', 'SL', 'Tồn sau', 'Phiếu', 'Người TH'],
      rowBuilder: (r) => [
        assetReportFormatDate(r['transactionDate']),
        r['transactionTypeName']?.toString() ?? '',
        r['assetCode']?.toString() ?? '',
        r['assetName']?.toString() ?? '',
        '${r['quantity'] ?? 0}',
        '${r['balanceAfter'] ?? 0}',
        r['referenceCode']?.toString() ?? '',
        r['performedByName']?.toString() ?? '',
      ],
      mobileCard: _stockCard,
    );
  }

  /// Ô tóm tắt đầu tab — bấm để xem các dòng làm nên con số.
  Widget _miniChip(String label, String value, {VoidCallback? onTap}) {
    return Material(
      color: _theme.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('$label: $value'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            if (onTap != null) ...[
              const SizedBox(width: 2),
              const Icon(Icons.chevron_right_rounded, size: 16, color: SboxColors.slate500),
            ],
          ]),
        ),
      ),
    );
  }

  String _assetLabel(Map<String, dynamic> r) {
    final code = r['assetCode']?.toString() ?? '';
    final name = (r['assetName'] ?? r['name'])?.toString() ?? '';
    return [code, name].where((s) => s.isNotEmpty).join(' · ');
  }

  String get _rangeLabel => '${DateFormat('dd/MM/yyyy').format(_from)} – ${DateFormat('dd/MM/yyyy').format(_to)}';

  void _sheet(String title, List<ReportBreakdownRow> rows, {String? subtitle, String Function(num v)? format}) =>
      showReportBreakdownSheet(
        context,
        title: title,
        subtitle: subtitle,
        rows: rows,
        valueFormat: format ?? (v) => _fmtMoney.format(v),
        emptyText: 'Không có dữ liệu trong khoảng lọc',
      );

  static double _qty(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  /// Nhập / xuất kho: gom theo tài sản (cùng danh sách máy chủ cộng ra ô tóm tắt).
  void _stockSheet(String title, String typeName, {required bool countOnly}) => _sheet(
        title,
        reportGroupBreakdown<Map<String, dynamic>>(
          _stockLedger.where((r) => r['transactionTypeName'] == typeName),
          keyOf: _assetLabel,
          valueOf: countOnly ? null : (r) => _qty(r['quantity']).abs(),
          captionOf: (n, g) => '$n phiếu',
        ),
        subtitle: _rangeLabel,
        format: (v) => _fmtMoney.format(v),
      );

  void _stockTypeSheet() {
    const codes = {'Nhập kho': 0, 'Xuất kho': 1, 'Điều chỉnh': 2};
    final rows = reportGroupBreakdown<Map<String, dynamic>>(
      _stockLedger,
      keyOf: (r) => r['transactionTypeName']?.toString() ?? '',
      captionOf: (n, g) => 'SL ${_fmtMoney.format(g.fold<double>(0, (s, r) => s + _qty(r['quantity']).abs()))}',
    );
    _sheet(
      'Giao dịch kho theo loại',
      [
        for (final r in rows)
          ReportBreakdownRow(
            label: tr(r.label),
            value: r.value,
            caption: r.caption,
            onTap: codes[r.label] == null || _stockTypeFilter == codes[r.label]
                ? null
                : () {
                    Navigator.of(context).pop();
                    setState(() => _stockTypeFilter = codes[r.label]);
                    _loadTab(4);
                  },
          ),
      ],
      subtitle: _rangeLabel,
      format: (v) => '${_fmtMoney.format(v)} GD',
    );
  }

  void _inventorySheet(String title, bool Function(Map<String, dynamic> r) where, {required bool issues}) => _sheet(
        title,
        [
          for (final r in _inventoryVariance.where(where))
            ReportBreakdownRow(
              label: _assetLabel(r),
              value: issues ? 1 : _qty(r['variance']).abs(),
              valueText: issues ? (r['conditionName']?.toString() ?? '') : 'Chênh ${r['variance'] ?? 0}',
              caption: issues
                  ? [r['inventoryCode'], r['issueDescription']].whereType<Object>().join(' · ')
                  : '${r['inventoryCode'] ?? ''} · kỳ vọng ${r['expectedQuantity'] ?? 0} · thực tế ${r['actualQuantity'] ?? '-'}',
            ),
        ]..sort((a, b) => b.value.compareTo(a.value)),
      );

  void _warrantySheet(String title, bool Function(Map<String, dynamic> r) where) {
    final items = _warrantyItems.where(where).toList()
      ..sort((a, b) => _qty(a['daysRemaining']).compareTo(_qty(b['daysRemaining'])));
    _sheet(
      title,
      [
        for (final r in items)
          ReportBreakdownRow(
            label: _assetLabel(r),
            value: _qty(r['daysRemaining']).abs(),
            valueText: r['isExpired'] == true
                ? tr('Đã hết')
                : (r['daysRemaining'] is num ? '${(r['daysRemaining'] as num).toInt()} ngày' : '-'),
            caption: [
              'Hết BH ${assetReportFormatDate(r['warrantyExpiry'])}',
              if ((r['assigneeName']?.toString() ?? '').isNotEmpty) r['assigneeName'].toString(),
            ].join(' · '),
          ),
      ],
      subtitle: 'Trong $_warrantyDays ngày tới${_includeExpiredWarranty ? ' · gồm đã hết hạn' : ''}',
    );
  }

  Widget _buildInventoryVarianceTab() {
    return _tabWithSummaryChips(
      chips: [
        _miniChip('Dòng', '${_invVarianceSummary['totalCount'] ?? 0}',
            onTap: () => _sheet(
                  'Dòng kiểm kê theo đợt',
                  reportGroupBreakdown<Map<String, dynamic>>(
                    _inventoryVariance,
                    keyOf: (r) => r['inventoryCode']?.toString() ?? '',
                    captionOf: (n, g) =>
                        '${g.where((r) => r['quantityMismatch'] == true).length} lệch SL · ${g.where((r) => r['hasIssue'] == true).length} có vấn đề',
                  ),
                  subtitle: _rangeLabel,
                  format: (v) => '${_fmtMoney.format(v)} dòng',
                )),
        _miniChip('SL lệch', '${_invVarianceSummary['varianceCount'] ?? 0}',
            onTap: () => _inventorySheet('Tài sản lệch số lượng', (r) => r['quantityMismatch'] == true, issues: false)),
        _miniChip('Có vấn đề', '${_invVarianceSummary['issueCount'] ?? 0}',
            onTap: () => _inventorySheet('Tài sản có vấn đề khi kiểm kê', (r) => r['hasIssue'] == true, issues: true)),
      ],
      showChips: _invVarianceSummary.isNotEmpty,
      rows: _inventoryVariance,
      headers: ['Đợt KK', 'Mã TS', 'Tên', 'Kỳ vọng', 'Thực tế', 'Chênh', trAs('TT', 'Tình trạng'), 'Vấn đề'],
      rowBuilder: (r) => [
        r['inventoryCode']?.toString() ?? '',
        r['assetCode']?.toString() ?? '',
        r['assetName']?.toString() ?? '',
        '${r['expectedQuantity'] ?? 0}',
        '${r['actualQuantity'] ?? '-'}',
        '${r['variance'] ?? 0}',
        r['conditionName']?.toString() ?? '',
        r['hasIssue'] == true ? (r['issueDescription']?.toString() ?? 'Có') : '',
      ],
      mobileCard: _inventoryCard,
    );
  }

  Widget _buildWarrantyTab() {
    return _tabWithSummaryChips(
      chips: [
        _miniChip('Tổng', '${_warrantySummary['totalCount'] ?? 0}',
            onTap: () => _sheet(
                  'Bảo hành theo danh mục',
                  reportGroupBreakdown<Map<String, dynamic>>(
                    _warrantyItems,
                    keyOf: (r) => r['categoryName']?.toString() ?? '',
                    captionOf: (n, g) =>
                        '${g.where((r) => r['isExpired'] != true).length} sắp hết · ${g.where((r) => r['isExpired'] == true).length} đã hết',
                  ),
                  format: (v) => '${_fmtMoney.format(v)} TS',
                )),
        _miniChip('Sắp hết', '${_warrantySummary['expiringSoonCount'] ?? 0}',
            onTap: () => _warrantySheet('Tài sản sắp hết bảo hành', (r) => r['isExpired'] != true)),
        _miniChip('Đã hết', '${_warrantySummary['expiredCount'] ?? 0}',
            onTap: () => _warrantySheet('Tài sản đã hết bảo hành', (r) => r['isExpired'] == true)),
      ],
      showChips: _warrantySummary.isNotEmpty,
      rows: _warrantyItems,
      headers: ['Mã TS', 'Tên', 'Danh mục', 'Hết BH', 'Còn (ngày)', 'Người giữ'],
      rowBuilder: (r) {
        final days = r['daysRemaining'];
        final daysStr = days is num
            ? '${days.toInt()}'
            : (r['isExpired'] == true ? 'Hết' : '-');
        return [
          r['assetCode']?.toString() ?? '',
          r['name']?.toString() ?? '',
          r['categoryName']?.toString() ?? '',
          assetReportFormatDate(r['warrantyExpiry']),
          daysStr,
          r['assigneeName']?.toString() ?? '-',
        ];
      },
      mobileCard: _warrantyCard,
      rowColor: (r) {
        if (r['isExpired'] == true) {
          return Colors.red.withValues(alpha: 0.06);
        }
        final d = r['daysRemaining'];
        if (d is num && d <= 7) {
          return Colors.orange.withValues(alpha: 0.08);
        }
        return null;
      },
    );
  }

  Widget _tabWithSummaryChips({
    required List<Widget> chips,
    required bool showChips,
    required List<Map<String, dynamic>> rows,
    required List<String> headers,
    required List<String> Function(Map<String, dynamic>) rowBuilder,
    required Widget Function(Map<String, dynamic>) mobileCard,
    Color? Function(Map<String, dynamic>)? rowColor,
  }) {
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(tr('Không có dữ liệu trong khoảng lọc')),
        ),
      );
    }
    if (_useTableLayout) {
      final table = _dataTable(rows, headers, rowBuilder, rowColor: rowColor);
      if (!showChips) return table;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Wrap(spacing: 8, runSpacing: 8, children: chips),
          ),
          Expanded(child: table),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 12),
      children: [
        if (showChips)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(spacing: 8, runSpacing: 8, children: chips),
          ),
        if (showChips) const SizedBox(height: 8),
        ...rows.map(
          (r) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            child: mobileCard(r),
          ),
        ),
      ],
    );
  }

  Widget _buildDataView(
    List<Map<String, dynamic>> rows,
    List<String> headers,
    List<String> Function(Map<String, dynamic>) rowBuilder, {
    required Widget Function(Map<String, dynamic>) mobileCard,
    Color? Function(Map<String, dynamic>)? rowColor,
  }) {
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(tr('Không có dữ liệu trong khoảng lọc')),
        ),
      );
    }
    if (_useTableLayout) {
      return _dataTable(rows, headers, rowBuilder, rowColor: rowColor);
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: rows.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) => mobileCard(rows[i]),
    );
  }

  Widget _assetCardBase({
    required String title,
    required String code,
    required String subtitle,
    String? trailing,
    Color? trailingColor,
    Widget? badge,
    Map<String, dynamic>? raw,
  }) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate200),
      ),
      child: InkWell(
        onTap: raw == null ? null : () => _showRowDetail(title, raw),
        child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(tr(title),
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600)),
                ),
                if (badge != null) badge,
              ],
            ),
            const SizedBox(height: 4),
            Text(tr(code),
                style: TextStyle(fontSize: 11, color: SboxColors.slate600)),
            const SizedBox(height: 4),
            Text(tr(subtitle),
                style: TextStyle(fontSize: 12, color: SboxColors.slate700)),
            if (trailing != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Text(tr(trailing),
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: trailingColor ?? _theme)),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }

  static const _detailLabels = <String, String>{
    'assetCode': 'Mã tài sản',
    'assetName': 'Tên tài sản',
    'name': 'Tên',
    'categoryName': 'Nhóm',
    'assetTypeName': 'Loại',
    'statusName': 'Tình trạng',
    'assigneeName': 'Người giữ',
    'employeeName': 'Nhân viên',
    'department': 'Phòng ban',
    'purchasePrice': 'Nguyên giá',
    'currentValue': 'Giá trị còn lại',
    'value': 'Giá trị',
    'quantity': 'Số lượng',
    'transferDate': 'Ngày chuyển',
    'transferTypeName': 'Loại chuyển',
    'fromUserName': 'Từ',
    'toUserName': 'Đến',
    'transactionDate': 'Ngày giao dịch',
    'transactionTypeName': 'Loại giao dịch',
    'referenceCode': 'Phiếu',
    'performedByName': 'Người thực hiện',
    'balanceAfter': 'Tồn sau',
    'inventoryCode': 'Mã kiểm kê',
    'expectedQuantity': 'SL kỳ vọng',
    'actualQuantity': 'SL thực tế',
    'variance': 'Chênh lệch',
    'conditionName': 'Tình trạng',
    'issueDescription': 'Vấn đề',
    'warrantyExpiry': 'Hết bảo hành',
    'daysRemaining': 'Còn (ngày)',
    'note': 'Ghi chú',
    'notes': 'Ghi chú',
  };

  /// Bấm một dòng báo cáo tài sản → xem toàn bộ thông tin của dòng đó.
  Future<void> _showRowDetail(String title, Map<String, dynamic> r) async {
    final guid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}$');
    final rows = <(String, String)>[];
    for (final e in r.entries) {
      final v = e.value;
      if (v == null || v is Map || v is List || '$v'.isEmpty || guid.hasMatch('$v')) continue;
      if (e.key.toLowerCase().endsWith('id')) continue;
      final label = _detailLabels[e.key] ?? e.key;
      var text = '$v';
      if (e.key.toLowerCase().contains('date') || e.key.toLowerCase().contains('expiry')) {
        text = assetReportFormatDate(v);
      } else if (v is bool) {
        text = v ? 'Có' : 'Không';
      }
      rows.add((label, text));
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (k, v) in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 130, child: Text(tr(k), style: TextStyle(fontSize: 12, color: SboxColors.slate600))),
                      Expanded(child: Text(tr(v), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                    ]),
                  ),
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng')))],
      ),
    );
  }

  Widget _statusBadge(String? status) {
    final color = assetReportStatusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(tr(status ?? '—'),
          style: TextStyle(
              fontSize: 10, fontWeight: FontWeight.w600, color: color)),
    );
  }

  Widget _registerCard(Map<String, dynamic> r) {
    final value = _money(r['currentValue'] ?? r['purchasePrice']);
    return _assetCardBase(
      raw: r,
      title: r['name']?.toString() ?? '—',
      code: r['assetCode']?.toString() ?? '',
      subtitle:
          '${r['categoryName'] ?? ''} · ${r['assetTypeName'] ?? ''}\nNgười giữ: ${r['assigneeName'] ?? '—'}',
      trailing: '${_fmtMoney.format(value)} đ',
      badge: _statusBadge(r['statusName']?.toString()),
    );
  }

  Widget _assignmentCard(Map<String, dynamic> r) {
    return _assetCardBase(
      raw: r,
      title: r['assetName']?.toString() ?? '—',
      code: r['assetCode']?.toString() ?? '',
      subtitle:
          '${r['employeeName'] ?? '—'} · ${r['department'] ?? '—'}',
      trailing: '${_fmtMoney.format(_money(r['value']))} đ',
      badge: _statusBadge(r['statusName']?.toString()),
    );
  }

  Widget _transferCard(Map<String, dynamic> r) {
    return _assetCardBase(
      raw: r,
      title: r['assetName']?.toString() ?? '—',
      code: r['assetCode']?.toString() ?? '',
      subtitle:
          '${assetReportFormatDate(r['transferDate'])} · ${r['transferTypeName'] ?? ''}\n${r['fromUserName'] ?? '—'} → ${r['toUserName'] ?? '—'}',
      trailing: 'SL: ${r['quantity'] ?? 1}',
    );
  }

  Widget _stockCard(Map<String, dynamic> r) {
    return _assetCardBase(
      raw: r,
      title: r['assetName']?.toString() ?? '—',
      code: r['assetCode']?.toString() ?? '',
      subtitle:
          '${assetReportFormatDate(r['transactionDate'])} · ${r['transactionTypeName'] ?? ''}\nPhiếu: ${r['referenceCode'] ?? '—'} · ${r['performedByName'] ?? ''}',
      trailing: 'SL ${r['quantity'] ?? 0} · Tồn ${r['balanceAfter'] ?? 0}',
    );
  }

  Widget _inventoryCard(Map<String, dynamic> r) {
    final variance = r['variance'] ?? 0;
    final hasIssue = r['hasIssue'] == true;
    return _assetCardBase(
      raw: r,
      title: r['assetName']?.toString() ?? '—',
      code: '${r['inventoryCode'] ?? ''} · ${r['assetCode'] ?? ''}',
      subtitle:
          'Kỳ vọng ${r['expectedQuantity'] ?? 0} · Thực tế ${r['actualQuantity'] ?? '-'}\n${r['conditionName'] ?? ''}${hasIssue ? ' · ${r['issueDescription'] ?? 'Có vấn đề'}' : ''}',
      trailing: 'Chênh: $variance',
      trailingColor:
          (variance is num && variance != 0) ? SboxColors.danger : _theme,
    );
  }

  Widget _warrantyCard(Map<String, dynamic> r) {
    final days = r['daysRemaining'];
    final expired = r['isExpired'] == true;
    final daysStr = days is num
        ? '${days.toInt()} ngày'
        : (expired ? 'Đã hết hạn' : '—');
    return _assetCardBase(
      raw: r,
      title: r['name']?.toString() ?? '—',
      code: r['assetCode']?.toString() ?? '',
      subtitle:
          '${r['categoryName'] ?? ''}\nHết BH: ${assetReportFormatDate(r['warrantyExpiry'])} · $daysStr\nNgười giữ: ${r['assigneeName'] ?? '—'}',
      trailing: daysStr,
      trailingColor: expired
          ? SboxColors.danger
          : (days is num && days <= 7
              ? SboxColors.warning
              : _theme),
    );
  }

  Widget _dataTable(
    List<Map<String, dynamic>> rows,
    List<String> headers,
    List<String> Function(Map<String, dynamic>) rowBuilder, {
    Color? Function(Map<String, dynamic>)? rowColor,
  }) {
    if (rows.isEmpty) {
      return Center(child: Text(tr('Không có dữ liệu trong khoảng lọc')));
    }
    // Cuộn dọc + ngang: trước đây chỉ cuộn ngang → danh sách dài tràn đáy, không kéo xuống được.
    return SingleChildScrollView(
      child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
          headingRowHeight: _hdrH,
          dataRowMinHeight: _rowH,
          dataRowMaxHeight: _rowH,
          headingRowColor: WidgetStateProperty.all(_theme.withValues(alpha: 0.08)),
          columns: headers
              .map((h) => DataColumn(
                  label: Text(tr(h),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 12))))
              .toList(),
          rows: rows
              .map((r) => DataRow(
                  color: rowColor != null
                      ? WidgetStateProperty.all(rowColor(r))
                      : null,
                  cells: rowBuilder(r)
                      .map((c) => DataCell(Text(tr(c),
                          style: const TextStyle(fontSize: 12),
                          overflow: TextOverflow.ellipsis)))
                      .toList()))
              .toList(),
      ),
      ),
    );
  }
}
