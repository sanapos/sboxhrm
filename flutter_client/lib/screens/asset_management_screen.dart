import 'dart:math' as math;
import '../utils/app_error_utils.dart';
import '../utils/vietnamese_font.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:image_picker/image_picker.dart';
import '../services/api_service.dart';
import '../widgets/auth_cached_image.dart';
import '../utils/number_formatter.dart';
import '../utils/safe_navigator.dart';
import '../models/asset.dart';
import '../models/employee.dart';
import '../utils/responsive_helper.dart';
import '../widgets/loading_widget.dart';
import '../widgets/empty_state.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/api_action.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../widgets/hrm_responsive_list_layout.dart';
import '../widgets/app_scroll_safe.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/page_top_actions.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/asset_ui.dart';
import '../utils/asset_qr_label_print.dart';
import '../utils/excel_report_builder.dart';
import '../providers/auth_provider.dart';
import 'assets/asset_dashboard_view.dart';
import 'package:zkteco_flutter_client/widgets/scanner_error_view.dart';
import '../utils/employee_label.dart';
class AssetManagementScreen extends StatefulWidget {
  const AssetManagementScreen({super.key});

  @override
  State<AssetManagementScreen> createState() => _AssetManagementScreenState();
}

class _AssetManagementScreenState extends State<AssetManagementScreen> {
  final ApiService _apiService = ApiService();
  final _currencyFormat = NumberFormat.currency(locale: 'vi_VN', symbol: 'đ');
  final _searchController = TextEditingController();

  // Tab navigation
  int _currentTab = 0; // 0=Tổng quan, 1=Tài sản, 2=Kho, 3=Kiểm kê, 4=Lịch sử
  int _dashboardVersion = 0;

  // Data
  List<Asset> _assets = [];
  List<AssetCategory> _categories = [];
  List<AssetTransfer> _transfers = [];
  List<AssetInventory> _inventories = [];
  List<Employee> _employees = [];

  /// Chỉ tên; người trùng tên («Ngân QA Thu») mới kèm mã để cấp phát đúng người.
  String _empLabel(Employee e) =>
      EmployeeLabels([for (final x in _employees) if (x.fullName.trim() == e.fullName.trim()) (x.fullName, x.employeeCode)])
          .of(trName(e.fullName), e.employeeCode);
  AssetStatistics? _statistics;
  List<StockTransaction> _stockTransactions = [];
  StockSummary? _stockSummary;
  // ignore: unused_field
  int _stockTxTotal = 0;

  // Loading
  bool _isLoading = true;
  int _totalAssets = 0;
  int _currentPage = 1;
  int _pageSize = 20;
  final List<int> _pageSizeOptions = [20, 50, 100, 200];

  // Filters
  String? _searchQuery;
  AssetStatus? _statusFilter;
  AssetType? _typeFilter;
  String? _categoryFilter;
  int? _historyTypeFilter;
  bool _showOverviewPanel = true;
  bool _showHistoryOverview = true;

  // Selection
  final Set<String> _selectedAssetIds = {};

  // Side panels
  bool _showTransfers = false;
  bool _showCategories = false;
  bool _showInventories = false;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    setState(() => _isLoading = true);
    try {
      await Future.wait([
        _loadEmployees(),
        _loadAssets(),
        _loadCategories(),
        _loadStatistics(refreshDashboard: false),
      ]);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadEmployees() async {
    final employees = await _apiService.getEmployeesForSelect();
    if (mounted) {
      setState(() {
        _employees = employees.map((e) => Employee.fromJson(e)).toList();
      });
    }
  }

  Future<void> _loadAssets() async {
    final result = await _apiService.getAssets(
      page: _currentPage,
      pageSize: _pageSize,
      search: _searchQuery,
      status: _statusFilter?.index,
      assetType: _typeFilter?.index,
      categoryId: _categoryFilter,
    );
    if (result['isSuccess'] == true && result['data'] != null) {
      final data = result['data'];
      if (mounted) {
        setState(() {
          _assets = (data['items'] as List?)?.map((e) => Asset.fromJson(e)).toList() ?? [];
          _totalAssets = data['totalCount'] ?? 0;
        });
      }
    }
  }

  Future<void> _loadCategories() async {
    final result = await _apiService.getAssetCategories(hierarchical: true);
    if (result['isSuccess'] == true && result['data'] != null) {
      if (mounted) {
        setState(() {
          _categories = (result['data'] as List?)?.map((e) => AssetCategory.fromJson(e)).toList() ?? [];
        });
      }
    }
  }

  Future<void> _loadTransfers() async {
    final result = await _apiService.getAssetTransfers(page: 1, pageSize: 500);
    if (result['isSuccess'] == true && result['data'] != null) {
      final data = result['data'];
      if (mounted) {
        setState(() {
          _transfers = (data is List ? data : (data['items'] as List?) ?? []).map((e) => AssetTransfer.fromJson(e)).toList();
        });
      }
    }
  }

  Future<void> _loadInventories() async {
    final result = await _apiService.getAssetInventories(page: 1, pageSize: 500);
    if (result['isSuccess'] == true && result['data'] != null) {
      final data = result['data'];
      if (mounted) {
        setState(() {
          _inventories = (data is List ? data : (data['items'] as List?) ?? []).map((e) => AssetInventory.fromJson(e)).toList();
        });
      }
    }
  }

  /// [refreshDashboard]: dựng lại tab Tổng quan — sau thêm / sửa / chuyển tài sản trước đây
  /// tab «Tài sản» đã đếm 1 mà Tổng quan vẫn «Chưa có tài sản nào».
  Future<void> _loadStatistics({bool refreshDashboard = true}) async {
    final result = await _apiService.getAssetStatistics();
    if (result['isSuccess'] == true && result['data'] != null) {
      if (mounted) {
        setState(() {
          _statistics = AssetStatistics.fromJson(result['data']);
          if (refreshDashboard) _dashboardVersion++;
        });
      }
    }
  }

  Future<void> _loadStockTransactions({int? typeFilter, String? search}) async {
    final result = await _apiService.getStockTransactions(
      page: 1, pageSize: 500, // tab không phân trang — trước chỉ lấy 100 phiếu mới nhất
      transactionType: typeFilter,
      search: search,
    );
    if (result['isSuccess'] == true && result['data'] != null) {
      final data = result['data'];
      if (mounted) {
        setState(() {
          _stockTransactions = (data['items'] as List?)?.map((e) => StockTransaction.fromJson(e)).toList() ?? [];
          _stockTxTotal = data['total'] ?? 0;
        });
      }
    }
  }

  Future<void> _loadStockSummary() async {
    final result = await _apiService.getStockSummary();
    if (result['isSuccess'] == true && result['data'] != null) {
      if (mounted) {
        setState(() {
          _stockSummary = StockSummary.fromJson(result['data']);
        });
      }
    }
  }

  void _onSearch(String value) {
    setState(() {
      _searchQuery = value.isEmpty ? null : value;
      _currentPage = 1;
    });
    _loadAssets();
  }

  void _clearFilters() {
    setState(() {
      _statusFilter = null;
      _typeFilter = null;
      _categoryFilter = null;
      _searchQuery = null;
      _searchController.clear();
      _currentPage = 1;
    });
    _loadAssets();
  }

  bool get _hasActiveFilters =>
      _statusFilter != null ||
      _typeFilter != null ||
      _categoryFilter != null ||
      (_searchQuery != null && _searchQuery!.isNotEmpty);

  String _assetFilterSubtitle() {
    final parts = <String>[];
    if (_searchQuery != null && _searchQuery!.isNotEmpty) {
      parts.add(_searchQuery!);
    }
    if (_statusFilter != null) parts.add(getAssetStatusLabel(_statusFilter!));
    if (_typeFilter != null) parts.add(getAssetTypeLabel(_typeFilter!));
    if (_categoryFilter != null) {
      final name = _categories
          .where((c) => c.id == _categoryFilter)
          .map((c) => c.name)
          .firstWhere((n) => n.isNotEmpty, orElse: () => 'Danh mục');
      parts.add(name);
    }
    if (parts.isEmpty) return 'Tìm kiếm, trạng thái, loại, danh mục';
    return parts.join(' · ');
  }

  // ==================== QR SCAN ====================
  void _showQrScanDialog() {
    showDialog(
      context: context,
      builder: (ctx) => _AssetQrScanDialog(
        onAssetScanned: (code) async {
          Navigator.pop(ctx);
          await _lookupAssetByCode(code);
        },
      ),
    );
  }

  // ==================== IN TEM QR ====================
  /// Tài sản sẽ in: đang chọn (nếu có), không thì toàn bộ danh sách đang hiển thị.
  List<Asset> get _qrPrintTargets {
    if (_selectedAssetIds.isEmpty) return _assets;
    return _assets.where((a) => _selectedAssetIds.contains(a.id)).toList();
  }

  Future<void> _printQrLabels(List<Asset> assets) async {
    if (assets.isEmpty) {
      NotificationOverlayManager().showError(title: 'Chưa có tài sản', message: 'Chọn tài sản cần in tem QR');
      return;
    }
    final auth = context.read<AuthProvider>();
    final company = ExcelReportContext.resolve(
      token: auth.token,
      email: auth.user?.email,
      fullName: auth.user?.fullName,
    ).storeName;
    await showAssetQrLabelPrintDialog(context, assets: assets, companyName: company);
  }

  Future<void> _lookupAssetByCode(String code) async {
    final result = await SafeNavigator.runWithLoadingDialog(
      context: context,
      action: () => _apiService.lookupAssetByCode(code),
    );
    if (!mounted || result == null) return;

    if (result['isSuccess'] == true && result['data'] != null) {
      final asset = Asset.fromJson(result['data']);
      if (mounted) _showAssetDetail(asset);
    } else {
      if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tìm thấy',
          message: result['message'] ?? 'Không tìm thấy tài sản',
        );
      }
    }
  }

  void _handleInventoryAction(AssetInventory inventory, String action) async {
    if (action == 'detail') {
      _showInventoryDetailDialog(inventory);
      return;
    }

    final isDelete = action == 'delete';
    final title = isDelete ? 'Xóa đợt kiểm kê?' : 'Hủy đợt kiểm kê?';
    final message = isDelete
        ? 'Bạn có chắc muốn xóa "${inventory.name}"? Dữ liệu sẽ bị mất vĩnh viễn.'
        : 'Bạn có chắc muốn hủy "${inventory.name}"?';
    final confirmText = isDelete ? 'Xóa' : 'Hủy kiểm kê';
    final confirmColor = isDelete ? SboxColors.danger : SboxColors.warning;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr(title), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text(tr(message)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Đóng'), style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: confirmColor, foregroundColor: Colors.white),
            child: Text(tr(confirmText)),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final result = isDelete
        ? await _apiService.deleteInventory(inventory.id)
        : await _apiService.cancelInventory(inventory.id);

    if (result['isSuccess'] == true) {
      _loadInventories();
      if (mounted) {
        NotificationOverlayManager().showSuccess(
          title: 'Thành công',
          message: isDelete ? 'Đã xóa đợt kiểm kê' : 'Đã hủy đợt kiểm kê',
        );
      }
    } else {
      if (mounted) {
        NotificationOverlayManager().showError(
          title: isDelete ? 'Không xóa được đợt kiểm kê' : 'Không hủy được đợt kiểm kê',
          message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.',
        );
      }
    }
  }

  void _showInventoryDetailDialog(AssetInventory inventory) async {
    final result = await SafeNavigator.runWithLoadingDialog(
      context: context,
      action: () => _apiService.getInventoryDetail(inventory.id),
    );
    if (!mounted || result == null) return;

    if (result['isSuccess'] == true && result['data'] != null) {
      final detail = AssetInventory.fromJson(result['data']);
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => _InventoryDetailDialog(
            inventory: detail,
            apiService: _apiService,
            onRefresh: () {
              _loadInventories();
              _loadAssets();
              _loadStockSummary();
              _loadStockTransactions();
            },
          ),
        );
      }
    } else if (mounted) {
      NotificationOverlayManager().showError(
        title: 'Không mở được đợt kiểm kê',
        message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  // Inventory actions continue below — detail dialog ends above.

  // ==================== BUILD ====================
  @override
  Widget build(BuildContext context) {
    return RegisterPageTopActions(
      actions: _buildTopActions(),
      child: Scaffold(
        backgroundColor: HrmPageChrome.background,
        body: _isLoading ? const LoadingWidget() : _buildBody(),
      ),
    );
  }

  List<Widget> _buildTopActions() {
    final canCreate =
        Provider.of<PermissionProvider>(context, listen: false).canCreate('Asset');

    return [
      HrmTopBarAction(
        icon: Icons.swap_horiz,
        label: 'Chuyển giao',
        onPressed: () {
          // Bảng chỉ vẽ trong tab «Tài sản» — đang ở tab khác thì chuyển sang trước.
          if (_currentTab != 1) _switchTab(1);
          setState(() {
            _showTransfers = !_showTransfers;
            _showCategories = false;
            _showInventories = false;
          });
          if (_showTransfers && _transfers.isEmpty) _loadTransfers();
        },
      ),
      HrmTopBarAction(
        icon: Icons.category,
        label: 'Danh mục',
        onPressed: () {
          if (_currentTab != 1) _switchTab(1);
          setState(() {
            _showCategories = !_showCategories;
            _showTransfers = false;
            _showInventories = false;
          });
        },
      ),
      HrmTopBarAction(
        icon: Icons.checklist,
        label: 'Kiểm kê',
        onPressed: () => _switchTab(3),
      ),
      HrmTopBarAction(
        icon: Icons.qr_code_scanner,
        label: 'Quét QR tài sản',
        onPressed: _showQrScanDialog,
      ),
      HrmTopBarAction(
        icon: Icons.qr_code_2_rounded,
        label: _selectedAssetIds.isEmpty ? 'In tem QR' : 'In tem QR (${_selectedAssetIds.length})',
        onPressed: () => _printQrLabels(_qrPrintTargets),
      ),
      if (canCreate)
        HrmTopBarAction(
          icon: Icons.add,
          label: 'Thêm tài sản',
          primary: true,
          showLabel: true,
          onPressed: () => _showAssetDialog(),
        ),
    ];
  }

  void _switchTab(int tab) {
    setState(() {
      _currentTab = tab;
      _showTransfers = false;
      _showCategories = false;
      _showInventories = false;
    });
    if (tab == 0) setState(() => _dashboardVersion++);
    if (tab == 1) _loadAssets();
    if (tab == 2) { _loadStockSummary(); _loadAssets(); }
    if (tab == 3) _loadInventories();
    if (tab == 4) _loadStockTransactions(typeFilter: _historyTypeFilter);
  }

  /// Từ Tổng quan: chạm thẻ số liệu → mở danh sách lọc theo trạng thái.
  void _openAssetsFiltered(AssetStatus? status) {
    setState(() {
      _statusFilter = status;
      _currentPage = 1;
    });
    _switchTab(1);
  }

  Widget _buildBody() {
    return Column(
      children: [
        _buildTabBar(),
        Expanded(
          child: switch (_currentTab) {
            0 => AssetDashboardView(
                key: ValueKey(_dashboardVersion),
                onOpenAssets: _openAssetsFiltered,
              ),
            1 => _buildProductTab(),
            2 => _buildStockTab(),
            3 => _buildInventoryTab(),
            _ => _buildHistoryTab(),
          },
        ),
      ],
    );
  }

  Widget _buildTabBar() {
    final isMobile = Responsive.isMobile(context);
    final tabs = <(IconData, String, int?)>[
      (Icons.space_dashboard_rounded, 'Tổng quan', null),
      (Icons.inventory_2_rounded, 'Tài sản', _statistics?.totalAssets),
      (Icons.warehouse_rounded, 'Kho', null),
      (Icons.fact_check_rounded, 'Kiểm kê', null),
      (Icons.history_rounded, 'Lịch sử', null),
    ];
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: SboxColors.slate200)),
      ),
      padding: EdgeInsets.symmetric(horizontal: isMobile ? 8 : 20, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < tabs.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _tabPill(
                  icon: tabs[i].$1,
                  label: tabs[i].$2,
                  count: tabs[i].$3,
                  active: _currentTab == i,
                  onTap: () => _switchTab(i),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _tabPill({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    int? count,
  }) {
    final fg = active ? Colors.white : SboxColors.slate600;
    return Material(
      color: active ? SboxColors.brand600 : SboxColors.slate50,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? SboxColors.brand600 : SboxColors.slate200),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 17, color: fg),
            const SizedBox(width: 6),
            Text(tr(label), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg)),
            if (count != null && count > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: active ? Colors.white.withValues(alpha: 0.25) : SboxColors.slate200,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text('$count', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _buildProductTab() {
    final isMobile = Responsive.isMobile(context);
    final hasPanel = _showTransfers || _showCategories;

    if (isMobile && hasPanel) return _buildActivePanel();

    final listLayout = HrmResponsiveListLayout(
      padding: isMobile
          ? const EdgeInsets.fromLTRB(12, 8, 12, 0)
          : EdgeInsets.zero,
      headerSections: _productTabHeaderSections(isMobile),
      desktopBody: Column(
        children: [
          Expanded(child: _buildAssetTable()),
          _buildPagination(),
        ],
      ),
      mobileSlivers: (_) => _productTabMobileSlivers(),
    );

    return isMobile
        ? listLayout
        : Row(
            children: [
              Expanded(child: listLayout),
              if (_showTransfers) _buildTransfersPanel(),
              if (_showCategories) _buildCategoriesPanel(),
            ],
          );
  }

  List<Widget> _productTabHeaderSections(bool isMobile) => [
        _buildOverviewSection(),
      ];

  Widget _buildOverviewSection() {
    return HrmCollapsibleOverview(
      expanded: _showOverviewPanel,
      onToggle: () =>
          setState(() => _showOverviewPanel = !_showOverviewPanel),
      subtitle: _assetFilterSubtitle(),
      trailing: _hasActiveFilters
          ? TextButton(
              onPressed: _clearFilters,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(tr('Xóa lọc'),
                  style: const TextStyle(fontSize: 12, color: SboxColors.danger)),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildStatCards(),
          const SizedBox(height: 8),
          _buildSearchField(),
          const SizedBox(height: 8),
          _buildFilterBar(),
          if (_selectedAssetIds.isNotEmpty) ...[
            const SizedBox(height: 8),
            _buildSelectedInfo(),
          ],
        ],
      ),
    );
  }

  List<Widget> _productTabMobileSlivers() {
    return [
      SliverFillRemaining(
        hasScrollBody: true,
        child: _buildAssetTable(),
      ),
    ];
  }

  Widget _buildInventoryTab() {
    // Split inventories by status
    final inProgress = _inventories.where((i) => i.isInProgress).toList();
    final completed = _inventories.where((i) => i.isCompleted).toList();
    final cancelled = _inventories.where((i) => i.isCancelled).toList();

    // Stats
    final totalInventories = _inventories.length;
    final totalChecked = _inventories.fold<int>(0, (s, i) => s + i.checkedCount);
    final totalAssets = _inventories.fold<int>(0, (s, i) => s + i.totalAssets);
    final totalIssues = _inventories.fold<int>(0, (s, i) => s + i.issueCount);

    return Container(
      color: SboxColors.slate50,
      child: Column(
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: SboxColors.slate200)),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.fact_check_outlined, size: 20, color: SboxColors.isBoss ? SboxColors.iconOnBox : HrmPageChrome.primaryNavy),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('Kiểm kê hàng hóa'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: SboxColors.slate900)),
                      if (totalInventories > 0)
                        Text(tr('$totalInventories đợt · $totalChecked/$totalAssets đã kiểm'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                    ],
                  ),
                ),
                FilledButton.icon(
                  onPressed: () => _showInventoryDialog(),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(tr('Tạo mới'), style: TextStyle(fontSize: 13)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                ),
              ],
            ),
          ),
          // Content
          Expanded(
            child: _inventories.isEmpty
                ? const Center(child: EmptyState(icon: Icons.fact_check_outlined, title: 'Chưa có đợt kiểm kê', description: 'Tạo đợt kiểm kê để kiểm soát hàng hóa'))
                : RefreshIndicator(
                    onRefresh: _loadInventories,
                    child: ListView(
                      padding: const EdgeInsets.all(12),
                      children: [
                        // Stats overview
                        if (totalInventories > 0) ...[
                          Row(
                            children: [
                              _inventoryStatChip(Icons.hourglass_top, '${inProgress.length}', 'Đang thực hiện', SboxColors.brand500),
                              const SizedBox(width: 8),
                              _inventoryStatChip(Icons.check_circle, '${completed.length}', 'Hoàn thành', SboxColors.success),
                              const SizedBox(width: 8),
                              _inventoryStatChip(Icons.warning_amber, '$totalIssues', 'Vấn đề', SboxColors.warning),
                            ],
                          ),
                          const SizedBox(height: 16),
                        ],
                        // In progress section
                        if (inProgress.isNotEmpty) ...[
                          _inventorySectionHeader('Đang thực hiện', Icons.hourglass_top, SboxColors.brand500, inProgress.length),
                          const SizedBox(height: 8),
                          ...inProgress.map((inv) => _buildInventoryItem(inv)),
                          const SizedBox(height: 16),
                        ],
                        // Completed section
                        if (completed.isNotEmpty) ...[
                          _inventorySectionHeader('Hoàn thành', Icons.check_circle, SboxColors.success, completed.length),
                          const SizedBox(height: 8),
                          ...completed.map((inv) => _buildInventoryItem(inv)),
                          const SizedBox(height: 16),
                        ],
                        // Cancelled section
                        if (cancelled.isNotEmpty) ...[
                          _inventorySectionHeader('Đã hủy', Icons.cancel, SboxColors.danger, cancelled.length),
                          const SizedBox(height: 8),
                          ...cancelled.map((inv) => _buildInventoryItem(inv)),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _inventoryStatChip(IconData icon, String value, String label, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.2)),
          boxShadow: [BoxShadow(color: color.withValues(alpha: 0.06), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: Column(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(height: 4),
            Text(tr(value), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
            Text(tr(label), style: TextStyle(fontSize: 9, color: color.withValues(alpha: 0.7), fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }

  Widget _inventorySectionHeader(String title, IconData icon, Color color, int count) {
    return Row(
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Text(tr(title), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
          child: Text(tr('$count'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        ),
      ],
    );
  }

  // ==================== STOCK TAB ====================
  Widget _buildStockTab() {
    final isMobile = Responsive.isMobile(context);
    final summary = _stockSummary;

    return Container(
      color: SboxColors.slate50,
      child: Column(
        children: [
          // Summary cards
          if (summary != null)
            Container(
              padding: EdgeInsets.all(isMobile ? 12 : 16),
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _stockSummaryCard('Tổng SP', '${summary.totalProducts}', Icons.inventory_2, HrmPageChrome.primaryNavy),
                  _stockSummaryCard('Tổng tồn kho', '${summary.totalStockQuantity}', Icons.warehouse, SboxColors.success),
                  _stockSummaryCard('Đã nhập', '+${summary.totalStockIn}', Icons.arrow_downward, SboxColors.brand600),
                  _stockSummaryCard(trAs('Đã xuất', 'Đã xuất kho'), '-${summary.totalStockOut}', Icons.arrow_upward, SboxColors.danger),
                ],
              ),
            ),
          // Action buttons
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _showStockDialog(isStockIn: true),
                    icon: const Icon(Icons.add_box, size: 20),
                    label: Text(tr('Nhập kho')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: SboxColors.success, foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _showStockDialog(isStockIn: false),
                    icon: const Icon(Icons.outbox, size: 20),
                    label: Text(tr('Xuất kho')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: SboxColors.danger, foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // Low stock warnings
          if (summary != null && summary.lowStockItems.isNotEmpty) ...[
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: SboxColors.warningSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFCD34D)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.warning_amber, size: 18, color: SboxColors.warning),
                      SizedBox(width: 6),
                      Text(tr('Sản phẩm sắp hết'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: SboxColors.warning)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ...summary.lowStockItems.take(5).map((item) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      children: [
                        Expanded(child: Text(trLabel(item.assetName ?? item.assetCode ?? "SP"), style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: SboxColors.dangerSoft, borderRadius: BorderRadius.circular(4)),
                          child: Text(tr('Còn ${item.quantity} ${item.unit ?? ""}'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.danger)),
                        ),
                      ],
                    ),
                  )),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          // Product stock list
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: SboxColors.slate200),
              ),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: SboxColors.slate200))),
                    child: Row(
                      children: [
                        Expanded(flex: 3, child: Text(tr('Sản phẩm'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.slate500))),
                        Expanded(flex: 1, child: Text(tr('Tồn'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.slate500), textAlign: TextAlign.center)),
                        Expanded(flex: 1, child: Text(tr('ĐVT'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.slate500), textAlign: TextAlign.center)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _assets.isEmpty
                        ? Center(child: Text(tr('Chưa có sản phẩm'), style: TextStyle(color: SboxColors.slate400)))
                        : ListView.builder(
                            padding: EdgeInsets.zero,
                            itemCount: _assets.length,
                            itemBuilder: (context, index) {
                              final asset = _assets[index];
                              return InkWell(
                                onTap: () => _showStockDetailDialog(asset),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: SboxColors.slate100))),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        flex: 3,
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(trLabel(asset.name), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
                                            Text(tr(asset.assetCode), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                                          ],
                                        ),
                                      ),
                                      Expanded(
                                        flex: 1,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: asset.quantity <= 5 ? SboxColors.dangerSoft : SboxColors.successSoft,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            tr('${asset.quantity}'),
                                            style: TextStyle(
                                              fontSize: 13, fontWeight: FontWeight.bold,
                                              color: asset.quantity <= 5 ? SboxColors.danger : SboxColors.success,
                                            ),
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 1,
                                        child: Text(trLabel(asset.unit), style: const TextStyle(fontSize: 12, color: SboxColors.slate500), textAlign: TextAlign.center),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _stockSummaryCard(String label, String value, IconData icon, Color color) {
    final isMobile = Responsive.isMobile(context);
    final width = isMobile ? (MediaQuery.of(context).size.width - 36) / 2 : 160.0;
    return Container(
      width: width,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 20, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr(value), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
                Text(tr(label), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showStockDialog({required bool isStockIn}) {
    String? selectedAssetId;
    final qtyCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    bool isSubmitting = false;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          return ScrollableAlertDialog(
            title: Row(
              children: [
                Icon(isStockIn ? Icons.add_box : Icons.outbox, color: isStockIn ? SboxColors.success : SboxColors.danger),
                const SizedBox(width: 8),
                Text(tr(isStockIn ? 'Nhập kho' : 'Xuất kho')),
              ],
            ),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 400,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Select product
                    DropdownButtonFormField<String>(
                      initialValue: selectedAssetId,
                      decoration: InputDecoration(
                        labelText: tr('Sản phẩm *'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                      items: _assets.map((a) => DropdownMenuItem(
                        value: a.id,
                        child: Text(tr('${a.name} (Tồn: ${a.quantity})'), style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
                      )).toList(),
                      onChanged: (v) => setDialogState(() => selectedAssetId = v),
                    ),
                    const SizedBox(height: 12),
                    // Quantity
                    TextField(
                      controller: qtyCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: tr('Số lượng *'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Reason
                    TextField(
                      controller: reasonCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Lý do *'),
                        hintText: tr(isStockIn ? 'VD: Nhập hàng mới, bổ sung...' : 'VD: Bán hàng, hỏng, mất...'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Reference code
                    TextField(
                      controller: refCtrl,
                      decoration: InputDecoration(
                        labelText: tr('Mã phiếu (tuỳ chọn)'),
                        hintText: tr('VD: PN-001, PX-002...'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Notes
                    TextField(
                      controller: notesCtrl,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: tr('Ghi chú'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
              FilledButton(
                onPressed: isSubmitting ? null : () async {
                  if (selectedAssetId == null || qtyCtrl.text.isEmpty || reasonCtrl.text.isEmpty) {
                    NotificationOverlayManager().showWarning(title: 'Phiếu chưa đủ thông tin', message: 'Chọn sản phẩm, nhập số lượng và lý do.');
                    return;
                  }
                  final qty = int.tryParse(qtyCtrl.text);
                  if (qty == null || qty <= 0) {
                    NotificationOverlayManager().showWarning(title: 'Số lượng chưa đúng', message: 'Nhập số lượng lớn hơn 0.');
                    return;
                  }
                  setDialogState(() => isSubmitting = true);
                  final result = isStockIn
                      ? await _apiService.stockIn(assetId: selectedAssetId!, quantity: qty, reason: reasonCtrl.text, referenceCode: refCtrl.text.isNotEmpty ? refCtrl.text : null, notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null)
                      : await _apiService.stockOut(assetId: selectedAssetId!, quantity: qty, reason: reasonCtrl.text, referenceCode: refCtrl.text.isNotEmpty ? refCtrl.text : null, notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null);
                  if (!context.mounted) return;
                  Navigator.pop(context);
                  if (result['isSuccess'] == true) {
                    NotificationOverlayManager().showSuccess(title: 'Thành công', message: isStockIn ? 'Đã nhập kho $qty SP' : 'Đã xuất kho $qty SP');
                    _loadAssets();
                    _loadStockSummary();
                    _loadStockTransactions();
                  } else {
                    NotificationOverlayManager().showError(title: isStockIn ? 'Không nhập kho được' : 'Không xuất kho được', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: isStockIn ? SboxColors.success : SboxColors.danger,
                  foregroundColor: Colors.white,
                ),
                child: isSubmitting
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(tr(isStockIn ? 'Nhập kho' : 'Xuất kho')),
              ),
            ],
          );
        },
      ),
    ).then((_) {
      qtyCtrl.dispose();
      reasonCtrl.dispose();
      refCtrl.dispose();
      notesCtrl.dispose();
    });
  }

  void _showStockDetailDialog(Asset asset) {
    showDialog(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Row(
          children: [
            const Icon(Icons.inventory_2, color: HrmPageChrome.primaryNavy, size: 22),
            const SizedBox(width: 8),
            Expanded(child: Text(trLabel(asset.name), style: const TextStyle(fontSize: 16), maxLines: 2, overflow: TextOverflow.ellipsis)),
          ],
        ),
        content: SizedBox(
          width: 350,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _stockDetailRow('Mã SP', asset.assetCode),
              _stockDetailRow('Tồn kho', '${asset.quantity} ${asset.unit}'),
              _stockDetailRow('Giá', _currencyFormat.format(asset.purchasePrice)),
              _stockDetailRow('Giá trị tồn', _currencyFormat.format(asset.purchasePrice * asset.quantity)),
              if (asset.location != null) _stockDetailRow('Vị trí', asset.location!),
              const Divider(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _showStockDialog(isStockIn: true);
                      },
                      icon: const Icon(Icons.add_box, size: 18, color: SboxColors.success),
                      label: Text(tr('Nhập'), style: TextStyle(color: SboxColors.success)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _showStockDialog(isStockIn: false);
                      },
                      icon: const Icon(Icons.outbox, size: 18, color: SboxColors.danger),
                      label: Text(tr('Xuất'), style: TextStyle(color: SboxColors.danger)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Đóng')))],
      ),
    );
  }

  Widget _stockDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 100, child: Text(tr(label), style: const TextStyle(fontSize: 13, color: SboxColors.slate500))),
          Expanded(child: Text(tr(value), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600), textAlign: TextAlign.right)),
        ],
      ),
    );
  }

  // ==================== HISTORY TAB ====================
  Widget _buildHistoryTab() {
    return Container(
      color: SboxColors.slate50,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: HrmCollapsibleOverview(
              expanded: _showHistoryOverview,
              onToggle: () => setState(
                  () => _showHistoryOverview = !_showHistoryOverview),
              subtitle: _historyTypeFilter == null
                  ? 'Tất cả giao dịch'
                  : _historyTypeFilter == 0
                      ? 'Nhập kho'
                      : _historyTypeFilter == 1
                          ? 'Xuất kho'
                          : 'Điều chỉnh',
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in <(int?, String)>[
                    (null, 'Tất cả'),
                    (0, 'Nhập kho'),
                    (1, 'Xuất kho'),
                    (2, 'Điều chỉnh'),
                  ])
                    FilterChip(
                      selected: _historyTypeFilter == e.$1,
                      label: Text(tr(e.$2),
                          style: const TextStyle(fontSize: 12)),
                      onSelected: (_) {
                        setState(() => _historyTypeFilter = e.$1);
                        _loadStockTransactions(typeFilter: e.$1);
                      },
                      selectedColor:
                          HrmPageChrome.primaryNavy.withValues(alpha: 0.14),
                      checkmarkColor: HrmPageChrome.primaryNavy,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    ),
                ],
              ),
            ),
          ),
          // Transaction list
          Expanded(
            child: _stockTransactions.isEmpty
                ? const Center(child: EmptyState(icon: Icons.history, title: 'Chưa có giao dịch', description: 'Nhập/xuất kho để thấy lịch sử'))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _stockTransactions.length,
                    itemBuilder: (context, index) {
                      final tx = _stockTransactions[index];
                      final isIn = tx.isStockIn;
                      final isAdj = tx.isAdjustment;
                      final color = isIn ? SboxColors.success : isAdj ? SboxColors.warning : SboxColors.danger;
                      final icon = isIn ? Icons.arrow_downward : isAdj ? Icons.sync : Icons.arrow_upward;
                      final typeLabel = isIn ? 'Nhập kho' : isAdj ? 'Điều chỉnh' : 'Xuất kho';
                      final sign = isIn ? '+' : isAdj ? (tx.quantity >= 0 ? '+' : '') : '-';

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SboxColors.slate100),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                              child: Icon(icon, size: 20, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(child: Text(trLabel(tx.assetName ?? tx.assetCode ?? 'SP'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6)),
                                        child: Text(tr('$sign${tx.quantity.abs()}'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: color)),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(4)),
                                        child: Text(tr(typeLabel), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color)),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(tr('Tồn: ${tx.balanceAfter}'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                                      const Spacer(),
                                      Text(tr(DateFormat('dd/MM HH:mm').format(tx.transactionDate)), style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
                                    ],
                                  ),
                                  if (tx.reason != null && tx.reason!.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(trLabel(tx.reason!), style: const TextStyle(fontSize: 11, color: SboxColors.slate500), maxLines: 1, overflow: TextOverflow.ellipsis),
                                    ),
                                  if (tx.performedByName != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(tr('Bởi: ${tx.performedByName}'), style: const TextStyle(fontSize: 10, color: SboxColors.slate400)),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildActivePanel() {
    if (_showTransfers) return _buildTransfersPanel();
    if (_showCategories) return _buildCategoriesPanel();
    if (_showInventories) return _buildInventoriesPanel();
    return const SizedBox();
  }

  // ==================== STAT CARDS ====================
  Widget _buildStatCards() {
    final stats = _statistics;
    int countOf(AssetStatus st) =>
        stats?.byStatus?.where((b) => b.status == st).fold<int>(0, (s, b) => s + b.count) ?? 0;
    const order = [
      AssetStatus.active,
      AssetStatus.inStock,
      AssetStatus.inMaintenance,
      AssetStatus.broken,
      AssetStatus.lost,
      AssetStatus.disposed,
    ];
    Widget chip(String label, int count, bool selected, Color color, VoidCallback onTap, {IconData? icon}) {
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Material(
          color: selected ? color.withValues(alpha: 0.12) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: selected ? color : SboxColors.slate200, width: selected ? 1.5 : 1),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 16, color: color), const SizedBox(width: 6)],
                Text(tr(label), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                    color: selected ? color : SboxColors.slate700)),
                const SizedBox(width: 6),
                Text('$count', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: color)),
              ]),
            ),
          ),
        ),
      );
    }

    void pick(AssetStatus? st) {
      setState(() {
        _statusFilter = st;
        _currentPage = 1;
      });
      _loadAssets();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: Row(children: [
            chip('Tất cả', stats?.totalAssets ?? 0, _statusFilter == null, SboxColors.brand600,
                () => pick(null), icon: Icons.apps_rounded),
            for (final st in order)
              if (countOf(st) > 0 || _statusFilter == st)
                chip(getAssetStatusLabel(st), countOf(st), _statusFilter == st, AssetUi.statusColor(st),
                    () => pick(_statusFilter == st ? null : st), icon: AssetUi.statusIcon(st)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: Wrap(spacing: 16, runSpacing: 4, children: [
            Text(tr('Nguyên giá ${_currencyFormat.format(stats?.totalPurchaseValue ?? 0)}'),
                style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
            Text(tr('Còn lại ${_currencyFormat.format(stats?.totalCurrentValue ?? 0)}'),
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SboxColors.slate800)),
            if ((stats?.warrantyExpiringSoon ?? 0) > 0)
              Text(tr('⚠ ${stats!.warrantyExpiringSoon} sắp hết bảo hành'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.warningText)),
          ]),
        ),
      ],
    );
  }

  // ==================== SEARCH + FILTER ====================
  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      onSubmitted: _onSearch,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        hintText: tr('Tìm kiếm tài sản...'),
        hintStyle: const TextStyle(color: SboxColors.slate400, fontSize: 13),
        prefixIcon: const Icon(Icons.search, size: 20, color: SboxColors.slate400),
        suffixIcon: _searchQuery != null
            ? IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _searchController.clear();
                  _onSearch('');
                },
              )
            : null,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: SboxColors.slate200)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: SboxColors.slate200)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide:
                const BorderSide(color: HrmPageChrome.primaryNavy, width: 2)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }

  Widget _buildSelectedInfo() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr('${_selectedAssetIds.length} đã chọn'),
                style: const TextStyle(
                    color: HrmPageChrome.primaryNavy,
                    fontWeight: FontWeight.w500,
                    fontSize: 13)),
            const SizedBox(width: 8),
            InkWell(
              key: const ValueKey('asset-selected-print-qr'),
              onTap: () => _printQrLabels(_qrPrintTargets),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.qr_code_2_rounded, size: 16, color: HrmPageChrome.primaryNavy),
                const SizedBox(width: 3),
                Text(tr('In tem QR'),
                    style: const TextStyle(
                        color: HrmPageChrome.primaryNavy, fontWeight: FontWeight.w700, fontSize: 13)),
              ]),
            ),
            const SizedBox(width: 10),
            InkWell(
              onTap: () => setState(() => _selectedAssetIds.clear()),
              child: const Icon(Icons.close,
                  size: 16, color: HrmPageChrome.primaryNavy),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar() {
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        _buildFilterDropdown<AssetStatus>(
          label: 'Trạng thái',
          value: _statusFilter,
          items: AssetStatus.values
              .map((s) => DropdownMenuItem(
                  value: s,
                  child: Text(tr(getAssetStatusLabel(s)),
                      style: const TextStyle(fontSize: 13))))
              .toList(),
          onChanged: (v) {
            setState(() {
              _statusFilter = v;
              _currentPage = 1;
            });
            _loadAssets();
          },
        ),
        _buildFilterDropdown<AssetType>(
          label: 'Loại tài sản',
          value: _typeFilter,
          items: AssetType.values
              .map((t) => DropdownMenuItem(
                  value: t,
                  child: Text(tr(getAssetTypeLabel(t)),
                      style: const TextStyle(fontSize: 13))))
              .toList(),
          onChanged: (v) {
            setState(() {
              _typeFilter = v;
              _currentPage = 1;
            });
            _loadAssets();
          },
        ),
        _buildFilterDropdown<String>(
          label: 'Danh mục',
          value: _categoryFilter,
          items: _categories
              .map((c) => DropdownMenuItem(
                  value: c.id,
                  child:
                      Text(trLabel(c.name), style: const TextStyle(fontSize: 13))))
              .toList(),
          onChanged: (v) {
            setState(() {
              _categoryFilter = v;
              _currentPage = 1;
            });
            _loadAssets();
          },
        ),
      ],
    );
  }

  Widget _buildFilterDropdown<T>({
    required String label,
    required T? value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: value != null ? HrmPageChrome.primaryNavy : SboxColors.slate200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          hint: Text(tr(label), style: const TextStyle(fontSize: 13, color: SboxColors.slate400)),
          items: [
            DropdownMenuItem<T>(value: null, child: Text(tr('Tất cả $label'), style: const TextStyle(fontSize: 13))),
            ...items,
          ],
          onChanged: onChanged,
          isDense: true,
          icon: const Icon(Icons.keyboard_arrow_down, size: 18),
        ),
      ),
    );
  }

  // ==================== ASSET TABLE ====================
  Widget _buildAssetTable() {
    if (_assets.isEmpty) {
      return const EmptyState(
        icon: Icons.inventory_2_outlined,
        title: 'Chưa có tài sản',
        description: 'Nhấn "Thêm tài sản" để bắt đầu',
      );
    }

    if (Responsive.isMobile(context)) {
      return _buildMobileAssetList();
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(24, 0, 24, 0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AppTableScroll(
          child: _buildDataTable(),
        ),
      ),
    );
  }

  Widget _buildMobileAssetList() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 80),
      itemCount: _assets.length,
      itemBuilder: (context, index) {
        final asset = _assets[index];
        final book = _bookValue(asset);
        final purchase = asset.purchasePrice * asset.quantity;
        final depreciated = purchase > 0 && book < purchase;
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: SboxColors.slate200),
          ),
          foregroundDecoration: _selectedAssetIds.contains(asset.id)
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: HrmPageChrome.primaryNavy, width: 2),
                )
              : null,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            // Nhấn giữ để chọn nhiều (in tem QR hàng loạt); đang chọn thì chạm để chọn / bỏ chọn.
            onLongPress: () => setState(() => _toggleSelected(asset)),
            onTap: () => _selectedAssetIds.isEmpty ? _showAssetDetail(asset) : setState(() => _toggleSelected(asset)),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _assetThumb(asset, size: 56),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(
                            child: Text(asset.name,
                                maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: SboxColors.slate900)),
                          ),
                          _buildRowActions(asset),
                        ]),
                        const SizedBox(height: 2),
                        Text(
                          [
                            asset.assetCode,
                            if ((asset.brand ?? '').isNotEmpty) asset.brand!,
                            if ((asset.model ?? '').isNotEmpty) asset.model!,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _buildStatusBadge(asset.status),
                            if (asset.warrantyExpiringSoon)
                              _miniTag(Icons.verified_user_outlined, 'BH còn ${asset.daysUntilWarrantyExpiry} ngày',
                                  SboxColors.warningText, SboxColors.warningSoft),
                            if (asset.quantity > 1)
                              _miniTag(Icons.layers_outlined, '${asset.quantity} ${asset.unit}',
                                  SboxColors.slate700, SboxColors.slate100),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                            child: Row(children: [
                              const Icon(Icons.person_outline_rounded, size: 15, color: SboxColors.slate500),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  asset.currentAssigneeName ?? (asset.location ?? tr('Chưa cấp phát')),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
                                ),
                              ),
                            ]),
                          ),
                          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            Text(_currencyFormat.format(book),
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
                            if (depreciated)
                              Text(tr('Nguyên giá ${_currencyFormat.format(purchase)}'),
                                  style: const TextStyle(fontSize: 10.5, color: SboxColors.slate400)),
                          ]),
                        ]),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _toggleSelected(Asset asset) {
    if (!_selectedAssetIds.remove(asset.id)) _selectedAssetIds.add(asset.id);
  }

  Widget _miniTag(IconData icon, String text, Color fg, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 3),
          Text(tr(text), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
        ]),
      );

  Widget _buildDataTable() {
    return DataTable(
      headingRowColor: WidgetStateProperty.all(SboxColors.slate50),
      headingTextStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: SboxColors.slate500),
      dataTextStyle: const TextStyle(fontSize: 13, color: SboxColors.slate900),
      columnSpacing: 16,
      horizontalMargin: 16,
      showCheckboxColumn: true,
      columns: [
        DataColumn(label: Expanded(child: Text(tr('MÃ TÀI SẢN'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('TÊN TÀI SẢN'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('LOẠI'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('TRẠNG THÁI'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('NGƯỜI DÙNG'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('NGUYÊN GIÁ'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('CÒN LẠI'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text(tr('SỐ LƯỢNG'), textAlign: TextAlign.center))),
        DataColumn(label: Expanded(child: Text('', textAlign: TextAlign.center))),
      ],
      rows: _assets.map((asset) => _buildAssetRow(asset)).toList(),
    );
  }

  DataRow _buildAssetRow(Asset asset) {
    final isSelected = _selectedAssetIds.contains(asset.id);
    return DataRow(
      selected: isSelected,
      onSelectChanged: (selected) {
        setState(() {
          if (selected == true) {
            _selectedAssetIds.add(asset.id);
          } else {
            _selectedAssetIds.remove(asset.id);
          }
        });
      },
      cells: [
        // Asset code
        DataCell(Center(
          child: InkWell(
            onTap: () => _showAssetDetail(asset),
            child: Text(tr(asset.assetCode), style: const TextStyle(color: HrmPageChrome.primaryNavy, fontWeight: FontWeight.w600, fontSize: 13)),
          ),
        )),
        // Ảnh + tên + serial
        DataCell(InkWell(
          onTap: () => _showAssetDetail(asset),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _assetThumb(asset, size: 36),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(asset.name, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                  if (asset.serialNumber != null)
                    Text(tr('S/N: ${asset.serialNumber}'), style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
                ],
              ),
            ),
          ]),
        )),
        // Type
        DataCell(Center(child: Text(tr(getAssetTypeLabel(asset.assetType)), style: const TextStyle(fontSize: 12)))),
        // Status
        DataCell(Center(child: _buildStatusBadge(asset.status))),
        // Assignee
        DataCell(Center(
          child: asset.currentAssigneeName != null
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.15),
                      child: Text(
                        tr(asset.currentAssigneeName![0].toUpperCase()),
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.isBoss ? SboxColors.gold : HrmPageChrome.primaryNavy),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(child: Text(trName(asset.currentAssigneeName!), overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
                  ],
                )
              : Text(tr('—'), style: TextStyle(color: SboxColors.slate300)),
        )),
        // Nguyên giá / giá trị còn lại (đã nhân số lượng)
        DataCell(Center(child: Text(_currencyFormat.format(asset.purchasePrice * asset.quantity),
            style: const TextStyle(fontSize: 12, color: SboxColors.slate500)))),
        DataCell(Center(child: Text(_currencyFormat.format(_bookValue(asset)),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)))),
        // Quantity
        DataCell(Center(child: Text(tr('${asset.quantity}'), style: const TextStyle(fontSize: 12)))),
        // Actions
        DataCell(Center(child: _buildRowActions(asset))),
      ],
    );
  }

  Widget _buildStatusBadge(AssetStatus status) => AssetUi.statusChip(status, dense: true);

  /// Ảnh đại diện tài sản (ảnh chính, không có thì biểu tượng loại).
  Widget _assetThumb(Asset asset, {double size = 44}) {
    final url = asset.primaryImageUrl;
    if (url == null || url.isEmpty) return AssetUi.typeAvatar(asset.assetType, size: size);
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: AuthCachedImage(
        imagePath: url,
        apiService: _apiService,
        width: size,
        height: size,
        errorWidget: (_, __, ___) => AssetUi.typeAvatar(asset.assetType, size: size),
      ),
    );
  }

  /// Giá trị còn lại (sau khấu hao) × số lượng.
  double _bookValue(Asset a) => (a.currentValue ?? a.purchasePrice) * a.quantity;

  Widget _buildRowActions(Asset asset) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (asset.warrantyExpiringSoon)
          Tooltip(
            message: tr('Sắp hết bảo hành'),
            child: Container(
              margin: const EdgeInsets.only(right: 4),
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: SboxColors.warningSoft,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Icon(Icons.warning_amber, size: 14, color: SboxColors.warning),
            ),
          ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_horiz, size: 20, color: SboxColors.slate400),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          itemBuilder: (context) => [
            _buildPopupItem('view', Icons.visibility_outlined, 'Xem chi tiết'),
            _buildPopupItem('print_qr', Icons.qr_code_2_rounded, 'In tem QR'),
            if (Provider.of<PermissionProvider>(context, listen: false).canEdit('Asset'))
            _buildPopupItem('edit', Icons.edit_outlined, 'Chỉnh sửa'),
            const PopupMenuDivider(),
            if (asset.currentAssigneeId == null)
              _buildPopupItem('assign', Icons.person_add_outlined, 'Cấp phát'),
            if (asset.currentAssigneeId != null) ...[
              _buildPopupItem('transfer', Icons.swap_horiz, 'Chuyển giao'),
              _buildPopupItem('return', Icons.keyboard_return, 'Thu hồi'),
            ],
            const PopupMenuDivider(),
            if (Provider.of<PermissionProvider>(context, listen: false).canDelete('Asset'))
            _buildPopupItem('delete', Icons.delete_outline, 'Xóa', isDestructive: true),
          ],
          onSelected: (value) => _handleAssetAction(asset, value),
        ),
      ],
    );
  }

  PopupMenuItem<String> _buildPopupItem(String value, IconData icon, String label, {bool isDestructive = false}) {
    final color = isDestructive ? SboxColors.danger : SboxColors.slate600;
    return PopupMenuItem(
      value: value,
      height: 40,
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Text(tr(label), style: TextStyle(fontSize: 13, color: color)),
        ],
      ),
    );
  }

  // ==================== PAGINATION ====================
  Widget _buildPagination() {
    final totalPages = (_totalAssets / _pageSize).ceil();
    if (totalPages <= 1 && _totalAssets <= _pageSize) return const SizedBox(height: 8);

    final start = _totalAssets > 0 ? ((_currentPage - 1) * _pageSize) + 1 : 0;
    final end = (_currentPage * _pageSize).clamp(0, _totalAssets);

    return Container(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Text(tr('Hiển thị $start-$end / $_totalAssets'),
            style: const TextStyle(fontSize: 12, color: SboxColors.slate400),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('Hiển thị:'), style: TextStyle(fontSize: 12, color: SboxColors.slate500)),
              const SizedBox(width: 8),
              Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: SboxColors.slate50,
                  border: Border.all(color: SboxColors.slate200),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    value: _pageSize,
                    isDense: true,
                    style: TextStyle(fontSize: 13, color: SboxColors.slate800),
                    items: _pageSizeOptions.map((s) => DropdownMenuItem(value: s, child: Text(tr('$s')))).toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setState(() { _pageSize = v; _currentPage = 1; });
                        _loadAssets();
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildPageButton(Icons.chevron_left, _currentPage > 1, () {
                setState(() => _currentPage--);
                _loadAssets();
              }),
              const SizedBox(width: 8),
              Text(tr('$_currentPage / $totalPages'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              const SizedBox(width: 8),
              _buildPageButton(Icons.chevron_right, _currentPage < totalPages, () {
                setState(() => _currentPage++);
                _loadAssets();
              }),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPageButton(IconData icon, bool enabled, VoidCallback onTap) {
    return Material(
      color: enabled ? Colors.white : SboxColors.slate100,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: SboxColors.slate200),
          ),
          child: Icon(icon, size: 18, color: enabled ? SboxColors.slate600 : SboxColors.slate300),
        ),
      ),
    );
  }

  // ==================== SIDE PANELS ====================
  Widget _buildTransfersPanel() {
    return Container(
      width: Responsive.isMobile(context) ? double.infinity : 380,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(left: BorderSide(color: SboxColors.slate200)),
      ),
      child: Column(
        children: [
          _buildPanelHeader('Lịch sử chuyển giao', Icons.swap_horiz, () => setState(() => _showTransfers = false)),
          Expanded(
            child: _transfers.isEmpty
                ? Center(child: Text(tr('Chưa có dữ liệu'), style: TextStyle(color: SboxColors.slate400)))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _transfers.length,
                    itemBuilder: (context, index) => _buildTransferItem(_transfers[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoriesPanel() {
    return Container(
      width: Responsive.isMobile(context) ? double.infinity : 350,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(left: BorderSide(color: SboxColors.slate200)),
      ),
      child: Column(
        children: [
          _buildPanelHeader('Danh mục', Icons.category, () => setState(() => _showCategories = false),
            action: IconButton(
              icon: const Icon(Icons.add, size: 20, color: HrmPageChrome.primaryNavy),
              onPressed: () => _showCategoryDialog(),
              tooltip: tr('Thêm danh mục'),
            ),
          ),
          Expanded(
            child: _categories.isEmpty
                ? Center(child: Text(tr('Chưa có danh mục'), style: TextStyle(color: SboxColors.slate400)))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _categories.length,
                    itemBuilder: (context, index) => _buildCategoryItem(_categories[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildInventoriesPanel() {
    return Container(
      width: Responsive.isMobile(context) ? double.infinity : 380,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(left: BorderSide(color: SboxColors.slate200)),
      ),
      child: Column(
        children: [
          _buildPanelHeader('Kiểm kê', Icons.checklist, () => setState(() => _showInventories = false),
            action: IconButton(
              icon: const Icon(Icons.add, size: 20, color: HrmPageChrome.primaryNavy),
              onPressed: () => _showInventoryDialog(),
              tooltip: tr('Tạo đợt kiểm kê'),
            ),
          ),
          Expanded(
            child: _inventories.isEmpty
                ? Center(child: Text(tr('Chưa có đợt kiểm kê'), style: TextStyle(color: SboxColors.slate400)))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _inventories.length,
                    itemBuilder: (context, index) => _buildInventoryItem(_inventories[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildPanelHeader(String title, IconData icon, VoidCallback onClose, {Widget? action}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: SboxColors.slate200)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: HrmPageChrome.primaryNavy),
          const SizedBox(width: 8),
          Text(tr(title), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: SboxColors.slate900)),
          const Spacer(),
          if (action != null) action,
          IconButton(icon: const Icon(Icons.close, size: 18), onPressed: onClose, color: SboxColors.slate400),
        ],
      ),
    );
  }

  Widget _buildTransferItem(AssetTransfer transfer) {
    final color = _getTransferTypeColor(transfer.transferType);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate100),
        color: const Color(0xFFFAFBFC),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                child: Icon(_getTransferTypeIcon(transfer.transferType), size: 16, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(trLabel(transfer.assetName ?? 'Tài sản'), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13), overflow: TextOverflow.ellipsis),
              ),
              if (!transfer.isConfirmed)
                InkWell(
                  onTap: () => _confirmTransfer(transfer),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(tr('Xác nhận'), style: TextStyle(fontSize: 11, color: HrmPageChrome.primaryNavy, fontWeight: FontWeight.w600)),
                  ),
                )
              else
                const Icon(Icons.check_circle, size: 16, color: HrmPageChrome.primaryNavy),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(tr(getTransferTypeLabel(transfer.transferType)), style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w500)),
              const Spacer(),
              Text(tr(DateFormat('dd/MM/yyyy').format(transfer.transferDate)), style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
            ],
          ),
          if (transfer.fromUserName != null || transfer.toUserName != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  if (transfer.fromUserName != null) Text(trName(transfer.fromUserName!), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                  if (transfer.fromUserName != null && transfer.toUserName != null)
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: Icon(Icons.arrow_forward, size: 12, color: SboxColors.slate300)),
                  if (transfer.toUserName != null) Text(trName(transfer.toUserName!), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCategoryItem(AssetCategory category, {int level = 0}) {
    return Column(
      children: [
        Container(
          margin: EdgeInsets.only(left: level * 16.0, bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: const Color(0xFFFAFBFC),
            border: Border.all(color: SboxColors.slate100),
          ),
          child: Row(
            children: [
              Icon(level > 0 ? Icons.subdirectory_arrow_right : Icons.folder, size: 16, color: HrmPageChrome.primaryNavy),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(trLabel(category.name), style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13)),
                    Text(tr('${category.categoryCode} • ${category.assetCount} TS'), style: const TextStyle(fontSize: 11, color: SboxColors.slate400)),
                  ],
                ),
              ),
              if (!category.isActive)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: SboxColors.slate100, borderRadius: BorderRadius.circular(4)),
                  child: Text(tr('Ẩn'), style: TextStyle(fontSize: 10, color: SboxColors.slate400)),
                ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 16, color: SboxColors.slate400),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                itemBuilder: (context) => [
                  if (Provider.of<PermissionProvider>(context, listen: false).canEdit('Asset'))
                  _buildPopupItem('edit', Icons.edit_outlined, 'Sửa'),
                  if (Provider.of<PermissionProvider>(context, listen: false).canCreate('Asset'))
                  _buildPopupItem('add_sub', Icons.add, 'Thêm danh mục con'),
                  const PopupMenuDivider(),
                  if (Provider.of<PermissionProvider>(context, listen: false).canDelete('Asset'))
                  _buildPopupItem('delete', Icons.delete_outline, 'Xóa', isDestructive: true),
                ],
                onSelected: (value) => _handleCategoryAction(category, value),
              ),
            ],
          ),
        ),
        if (category.subCategories != null)
          ...category.subCategories!.map((sub) => _buildCategoryItem(sub, level: level + 1)),
      ],
    );
  }

  Widget _buildInventoryItem(AssetInventory inventory) {
    final isInProgress = inventory.isInProgress;
    final isCompleted = inventory.isCompleted;
    final statusColor = isInProgress ? SboxColors.brand500 : isCompleted ? SboxColors.success : SboxColors.danger;
    final statusIcon = isInProgress ? Icons.hourglass_top : isCompleted ? Icons.check_circle : Icons.cancel;
    final statusLabel = inventory.statusName.isNotEmpty ? inventory.statusName : (isInProgress ? 'Đang thực hiện' : isCompleted ? 'Hoàn thành' : 'Đã hủy');
    final progress = inventory.progressPercent / 100;
    final dateStr = DateFormat('dd/MM/yyyy').format(inventory.startDate);

    return InkWell(
      onTap: () => _showInventoryDetailDialog(inventory),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: statusColor.withValues(alpha: 0.15)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: Column(
          children: [
            // Top colored accent bar
            Container(
              height: 3,
              decoration: BoxDecoration(
                color: statusColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Title row
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: SboxColors.isBoss ? SboxColors.iconBox : statusColor.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(statusIcon, size: 18, color: SboxColors.isBoss ? SboxColors.iconOnBox : statusColor),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(trLabel(inventory.name), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: SboxColors.slate900), maxLines: 2, overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Icon(Icons.tag, size: 11, color: SboxColors.slate400),
                                const SizedBox(width: 3),
                                Text(tr(inventory.inventoryCode), style: TextStyle(fontSize: 11, color: SboxColors.slate500, fontWeight: FontWeight.w500)),
                                const SizedBox(width: 10),
                                Icon(Icons.calendar_today_outlined, size: 11, color: SboxColors.slate400),
                                const SizedBox(width: 3),
                                Text(tr(dateStr), style: TextStyle(fontSize: 11, color: SboxColors.slate500)),
                              ],
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        icon: Icon(Icons.more_vert, size: 18, color: SboxColors.slate400),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        itemBuilder: (context) => [
                          PopupMenuItem(value: 'detail', child: Row(children: [Icon(Icons.open_in_new, size: 16, color: SboxColors.brand500), SizedBox(width: 8), Text(tr('Xem chi tiết'))])),
                          if (isInProgress)
                            PopupMenuItem(value: 'cancel', child: Row(children: [Icon(Icons.block, size: 16, color: SboxColors.warning), SizedBox(width: 8), Text(tr('Hủy kiểm kê'), style: TextStyle(color: SboxColors.warning))])),
                          const PopupMenuDivider(),
                          PopupMenuItem(value: 'delete', child: Row(children: [Icon(Icons.delete_outline, size: 16, color: SboxColors.danger), SizedBox(width: 8), Text(tr('Xóa'), style: TextStyle(color: SboxColors.danger))])),
                        ],
                        onSelected: (value) => _handleInventoryAction(inventory, value),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Progress bar
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: progress,
                            backgroundColor: SboxColors.slate200,
                            valueColor: AlwaysStoppedAnimation(statusColor),
                            minHeight: 6,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(tr('${inventory.progressPercent.toStringAsFixed(0)}%'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: statusColor)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Bottom stats row
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(6)),
                        child: Text(tr(statusLabel), style: TextStyle(fontSize: 10, color: statusColor, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: SboxColors.slate100, borderRadius: BorderRadius.circular(6)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.check, size: 12, color: SboxColors.slate500),
                            const SizedBox(width: 3),
                            Text(tr('${inventory.checkedCount}/${inventory.totalAssets}'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.slate500)),
                          ],
                        ),
                      ),
                      if (inventory.issueCount > 0) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(color: SboxColors.warningSoft, borderRadius: BorderRadius.circular(6)),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.warning_amber, size: 12, color: SboxColors.warning),
                              const SizedBox(width: 3),
                              Text(tr('${inventory.issueCount}'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.warning)),
                            ],
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (isInProgress)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: HrmPageChrome.primaryNavy,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_arrow, size: 12, color: Colors.white),
                              SizedBox(width: 2),
                              Text(tr('Tiếp tục'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Colors.white)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== Colors ====================
  Color _getTransferTypeColor(AssetTransferType type) {
    switch (type) {
      case AssetTransferType.assignment: return HrmPageChrome.primaryNavy;
      case AssetTransferType.transfer: return SboxColors.warning;
      case AssetTransferType.returnAsset: return HrmPageChrome.primaryNavy;
      case AssetTransferType.maintenance: return HrmPageChrome.primaryNavy;
      case AssetTransferType.disposal: return SboxColors.danger;
    }
  }

  IconData _getTransferTypeIcon(AssetTransferType type) {
    switch (type) {
      case AssetTransferType.assignment: return Icons.person_add;
      case AssetTransferType.transfer: return Icons.swap_horiz;
      case AssetTransferType.returnAsset: return Icons.keyboard_return;
      case AssetTransferType.maintenance: return Icons.build;
      case AssetTransferType.disposal: return Icons.delete_forever;
    }
  }

  // ==================== DIALOGS ====================
  void _showAssetDialog({Asset? asset}) {
    final isEdit = asset != null;
    final codeCtrl = TextEditingController(text: asset?.assetCode ?? '');
    final nameCtrl = TextEditingController(text: asset?.name ?? '');
    final descCtrl = TextEditingController(text: asset?.description ?? '');
    final serialCtrl = TextEditingController(text: asset?.serialNumber ?? '');
    final modelCtrl = TextEditingController(text: asset?.model ?? '');
    final brandCtrl = TextEditingController(text: asset?.brand ?? '');
    final sizeCtrl = TextEditingController(text: asset?.size ?? '');
    final colorCtrl = TextEditingController(text: asset?.color ?? '');
    final priceCtrl = TextEditingController(text: formatNumber(asset?.purchasePrice));
    final qtyCtrl = TextEditingController(text: asset?.quantity.toString() ?? '1');
    final unitCtrl = TextEditingController(text: asset?.unit ?? tr('Cái'));
    final locationCtrl = TextEditingController(text: asset?.location ?? '');
    final notesCtrl = TextEditingController(text: asset?.notes ?? '');
    final supplierCtrl = TextEditingController(text: asset?.supplier ?? '');
    final invoiceCtrl = TextEditingController(text: asset?.invoiceNumber ?? '');
    final warrantyCtrl = TextEditingController(text: asset?.warrantyMonths?.toString() ?? '');

    AssetType selectedType = asset?.assetType ?? AssetType.electronics;
    AssetStatus selectedStatus = asset?.status ?? AssetStatus.inStock;
    String? selectedCategory = asset?.categoryId;
    DateTime? purchaseDate = asset?.purchaseDate;
    List<_PickedImage> pickedImages = [];

    void scanQrForField(TextEditingController ctrl, StateSetter setDialogState) {
      showDialog(
        context: context,
        builder: (_) => _AssetQrScanDialog(
          onAssetScanned: (code) {
            Navigator.pop(context);
            setDialogState(() => ctrl.text = code);
          },
        ),
      );
    }

    final isMobile = Responsive.isMobile(context);
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          Widget qrField(String label, TextEditingController ctrl) {
            return Row(children: [
              Expanded(child: _dialogField(label, ctrl)),
              const SizedBox(width: 6),
              Material(
                color: HrmPageChrome.primaryNavy.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  onTap: () => scanQrForField(ctrl, setDialogState),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    width: 44, height: 44,
                    alignment: Alignment.center,
                    child: const Icon(Icons.qr_code_scanner_rounded, color: HrmPageChrome.primaryNavy, size: 22),
                  ),
                ),
              ),
            ]);
          }
          final formContent = SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Basic info
                        Text(tr('Thông tin cơ bản'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: SboxColors.slate600)),
                        const SizedBox(height: 12),
                        // Điện thoại: mỗi ô một hàng — 2 ô + 2 nút quét chung hàng cắt nhãn «Mã tài s…».
                        if (isMobile) ...[
                          qrField('Mã tài sản *', codeCtrl),
                          const SizedBox(height: 12),
                          qrField('Số Serial', serialCtrl),
                        ] else
                          Row(children: [
                            Expanded(child: qrField('Mã tài sản *', codeCtrl)),
                            const SizedBox(width: 16),
                            Expanded(child: qrField('Số Serial', serialCtrl)),
                          ]),
                        const SizedBox(height: 12),
                        _dialogField('Tên tài sản *', nameCtrl),
                        const SizedBox(height: 12),
                        _dialogField('Mô tả', descCtrl, maxLines: 2),
                        const SizedBox(height: 20),

                        // Classification
                        Text(tr('Phân loại'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: SboxColors.slate600)),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(child: _dialogField('Model', modelCtrl)),
                          const SizedBox(width: 16),
                          Expanded(child: _dialogField('Thương hiệu', brandCtrl)),
                        ]),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(child: _dialogField('Size / Kích thước', sizeCtrl)),
                          const SizedBox(width: 16),
                          Expanded(child: _dialogField('Màu sắc', colorCtrl)),
                        ]),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(
                            child: _dialogDropdown<AssetType>('Loại tài sản', selectedType,
                              AssetType.values.map((t) => DropdownMenuItem(value: t, child: Text(tr(getAssetTypeLabel(t))))).toList(),
                              (v) => setDialogState(() => selectedType = v!),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _dialogDropdown<String?>('Danh mục', selectedCategory,
                              [DropdownMenuItem(value: null, child: Text(tr('Không'))),
                               ..._categories.map((c) => DropdownMenuItem(value: c.id, child: Text(trLabel(c.name))))],
                              (v) => setDialogState(() => selectedCategory = v),
                            ),
                          ),
                        ]),
                        if (isEdit) ...[
                          const SizedBox(height: 12),
                          _dialogDropdown<AssetStatus>('Trạng thái', selectedStatus,
                            AssetStatus.values.map((s) => DropdownMenuItem(value: s, child: Text(tr(getAssetStatusLabel(s))))).toList(),
                            (v) => setDialogState(() => selectedStatus = v!),
                          ),
                        ],
                        const SizedBox(height: 20),

                        // Financial
                        Text(tr('Tài chính & Mua sắm'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: SboxColors.slate600)),
                        const SizedBox(height: 12),
                        // Điện thoại: giá mua một hàng riêng — 3 ô chung hàng cắt nhãn «Số lư…».
                        if (isMobile) ...[
                          _dialogField('Giá mua *', priceCtrl, inputType: TextInputType.number, suffix: 'VND'),
                          const SizedBox(height: 12),
                          Row(children: [
                            Expanded(child: _dialogField('Số lượng', qtyCtrl, inputType: TextInputType.number)),
                            const SizedBox(width: 16),
                            Expanded(child: _dialogField('Đơn vị', unitCtrl)),
                          ]),
                        ] else
                          Row(children: [
                            Expanded(flex: 2, child: _dialogField('Giá mua *', priceCtrl, inputType: TextInputType.number, suffix: 'VND')),
                            const SizedBox(width: 16),
                            Expanded(child: _dialogField('Số lượng', qtyCtrl, inputType: TextInputType.number)),
                            const SizedBox(width: 16),
                            Expanded(child: _dialogField('Đơn vị', unitCtrl)),
                          ]),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(child: _dialogField('Nhà cung cấp', supplierCtrl)),
                          const SizedBox(width: 16),
                          Expanded(child: _dialogField('Số hóa đơn', invoiceCtrl)),
                        ]),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(
                            child: InkWell(
                              onTap: () async {
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate: purchaseDate ?? DateTime.now(),
                                  firstDate: DateTime(2000),
                                  lastDate: DateTime.now(),
                                );
                                if (date != null) setDialogState(() => purchaseDate = date);
                              },
                              child: InputDecorator(
                                decoration: _dialogDecoration('Ngày mua'),
                                child: Text(
                                  tr(purchaseDate != null ? DateFormat('dd/MM/yyyy').format(purchaseDate!) : 'Chọn ngày'),
                                  style: TextStyle(color: purchaseDate != null ? SboxColors.slate900 : SboxColors.slate400),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(child: _dialogField('Bảo hành (tháng)', warrantyCtrl, inputType: TextInputType.number)),
                        ]),
                        const SizedBox(height: 12),
                        _dialogField('Vị trí', locationCtrl),
                        const SizedBox(height: 12),
                        _dialogField('Ghi chú', notesCtrl, maxLines: 2),
                        const SizedBox(height: 20),

                        // Images
                        Text(tr('Hình ảnh sản phẩm'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: SboxColors.slate600)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8, runSpacing: 8,
                          children: [
                            ...pickedImages.asMap().entries.map((entry) => Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.memory(entry.value.bytes, width: 80, height: 80, fit: BoxFit.cover),
                                ),
                                Positioned(top: 2, right: 2, child: GestureDetector(
                                  onTap: () => setDialogState(() => pickedImages.removeAt(entry.key)),
                                  child: Container(
                                    padding: const EdgeInsets.all(2),
                                    decoration: const BoxDecoration(color: SboxColors.textSecondary, shape: BoxShape.circle),
                                    child: const Icon(Icons.close, size: 14, color: Colors.white),
                                  ),
                                )),
                              ],
                            )),
                            GestureDetector(
                              onTap: () async {
                                final source = await showModalBottomSheet<ImageSource>(
                                  context: context,
                                  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
                                  builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
                                    ListTile(leading: const Icon(Icons.camera_alt), title: Text(tr('Chụp ảnh')), onTap: () => Navigator.pop(ctx, ImageSource.camera)),
                                    ListTile(leading: const Icon(Icons.photo_library), title: Text(tr('Chọn từ thư viện')), onTap: () => Navigator.pop(ctx, ImageSource.gallery)),
                                  ])),
                                );
                                if (source == null) return;
                                final picker = ImagePicker();
                                final photo = await picker.pickImage(source: source, maxWidth: 1920, maxHeight: 1920, imageQuality: 80);
                                if (photo != null) {
                                  final bytes = await photo.readAsBytes();
                                  setDialogState(() => pickedImages.add(_PickedImage(Uint8List.fromList(bytes), photo.name)));
                                }
                              },
                              child: Container(
                                width: 80, height: 80,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: SboxColors.slate300, style: BorderStyle.solid),
                                  color: SboxColors.slate100,
                                ),
                                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                                  Icon(Icons.add_photo_alternate, color: SboxColors.slate500, size: 24),
                                  SizedBox(height: 4),
                                  Text(tr('Thêm ảnh'), style: TextStyle(fontSize: 10, color: SboxColors.slate500)),
                                ]),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
          final actionButtons = Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500)),
                      ),
                      const SizedBox(width: 12),
                      BusyButton(
                        onPressed: () => _saveAsset(
                          context, isEdit: isEdit, assetId: asset?.id,
                          code: codeCtrl.text, name: nameCtrl.text, description: descCtrl.text,
                          serial: serialCtrl.text, model: modelCtrl.text, brand: brandCtrl.text,
                          size: sizeCtrl.text, color: colorCtrl.text,
                          price: priceCtrl.text, quantity: qtyCtrl.text, unit: unitCtrl.text,
                          supplier: supplierCtrl.text, invoice: invoiceCtrl.text,
                          warranty: warrantyCtrl.text, location: locationCtrl.text, notes: notesCtrl.text,
                          type: selectedType, status: selectedStatus, categoryId: selectedCategory,
                          purchaseDate: purchaseDate, images: pickedImages,
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: Text(tr(isEdit ? 'Cập nhật' : 'Thêm mới')),
                      ),
                    ],
            ),
          );
          if (isMobile) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(tr(isEdit ? 'Chỉnh sửa tài sản' : 'Thêm tài sản mới')),
                    leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ),
                  body: formContent,
                  bottomNavigationBar: actionButtons,
                ),
              ),
            );
          }
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: Container(
              width: MediaQuery.of(context).size.width * 0.6,
              constraints: const BoxConstraints(maxWidth: 800, maxHeight: 700),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: Row(
                      children: [
                        Icon(isEdit ? Icons.edit : Icons.add_circle, color: HrmPageChrome.primaryNavy),
                        const SizedBox(width: 10),
                        Text(tr(isEdit ? 'Chỉnh sửa tài sản' : 'Thêm tài sản mới'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                        const Spacer(),
                        IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                      ],
                    ),
                  ),
                  Flexible(child: formContent),
                  Container(
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: actionButtons,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      codeCtrl.dispose();
      nameCtrl.dispose();
      descCtrl.dispose();
      serialCtrl.dispose();
      modelCtrl.dispose();
      brandCtrl.dispose();
      priceCtrl.dispose();
      qtyCtrl.dispose();
      unitCtrl.dispose();
      locationCtrl.dispose();
      notesCtrl.dispose();
      supplierCtrl.dispose();
      invoiceCtrl.dispose();
      warrantyCtrl.dispose();
    });
  }

  Future<void> _saveAsset(BuildContext dialogContext, {
    required bool isEdit, String? assetId,
    required String code, required String name, String? description,
    String? serial, String? model, String? brand,
    String? size, String? color,
    required String price, required String quantity, required String unit,
    String? supplier, String? invoice, String? warranty, String? location, String? notes,
    required AssetType type, required AssetStatus status, String? categoryId,
    DateTime? purchaseDate, List<_PickedImage>? images,
  }) async {
    if (code.isEmpty || name.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Chưa nhập mã hoặc tên tài sản', message: 'Nhập cả mã và tên rồi lưu lại.');
      return;
    }

    final Future<Map<String, dynamic>> sending;
    if (isEdit && assetId != null) {
      sending = _apiService.updateAsset(
        assetId,
        assetCode: code, name: name,
        description: description?.isNotEmpty == true ? description : null,
        serialNumber: serial?.isNotEmpty == true ? serial : null,
        model: model?.isNotEmpty == true ? model : null,
        brand: brand?.isNotEmpty == true ? brand : null,
        size: size?.isNotEmpty == true ? size : null,
        color: color?.isNotEmpty == true ? color : null,
        assetType: type.index, categoryId: categoryId, status: status.index,
        quantity: int.tryParse(quantity) ?? 1, unit: unit,
        purchasePrice: parseFormattedNumber(price)?.toDouble() ?? 0, purchaseDate: purchaseDate,
        supplier: supplier?.isNotEmpty == true ? supplier : null,
        invoiceNumber: invoice?.isNotEmpty == true ? invoice : null,
        warrantyMonths: int.tryParse(warranty ?? ''),
        location: location?.isNotEmpty == true ? location : null,
        notes: notes?.isNotEmpty == true ? notes : null,
      );
    } else {
      sending = _apiService.createAsset(
        assetCode: code, name: name,
        description: description?.isNotEmpty == true ? description : null,
        serialNumber: serial?.isNotEmpty == true ? serial : null,
        model: model?.isNotEmpty == true ? model : null,
        brand: brand?.isNotEmpty == true ? brand : null,
        size: size?.isNotEmpty == true ? size : null,
        color: color?.isNotEmpty == true ? color : null,
        assetType: type.index, categoryId: categoryId,
        quantity: int.tryParse(quantity) ?? 1, unit: unit,
        purchasePrice: parseFormattedNumber(price)?.toDouble() ?? 0, purchaseDate: purchaseDate,
        supplier: supplier?.isNotEmpty == true ? supplier : null,
        invoiceNumber: invoice?.isNotEmpty == true ? invoice : null,
        warrantyMonths: int.tryParse(warranty ?? ''),
        location: location?.isNotEmpty == true ? location : null,
        notes: notes?.isNotEmpty == true ? notes : null,
      );
    }

    if (!await closeWhenDone(dialogContext, sending, failed: 'Không lưu được tài sản')) return;
    // Upload images if any
    final savedAssetId = assetId ?? (await sending)['data']?['id']?.toString();
    if (savedAssetId != null && images != null && images.isNotEmpty) {
      await sendPhotos(this, images.indexed, (photo) async {
        final (i, img) = photo;
        final uploadResult = await _apiService.uploadFile(img.bytes.toList(), img.name, folder: 'assets');
        final fileUrl = uploadResult['data']?['fileUrl'];
        if (uploadResult['isSuccess'] != true || fileUrl == null) return {...uploadResult, 'isSuccess': false};
        return _apiService.addAssetImage(
          assetId: savedAssetId,
          imageUrl: fileUrl,
          fileName: img.name,
          isPrimary: i == 0,
        );
      }, missing: (left) => 'Đã lưu tài sản, còn $left ảnh chưa tải lên');
    }
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(title: 'Thành công', message: isEdit ? 'Đã cập nhật tài sản' : 'Đã thêm tài sản mới');
    _loadAssets();
    _loadStatistics();
  }

  void _showAssetDetail(Asset asset) {
    final isMobile = Responsive.isMobile(context);
    // Tạo future 1 lần — builder của dialog có thể rebuild (resize/bàn phím)
    final inventoryHistoryFuture =
        _apiService.getAssetInventoryHistory(asset.id);
    showDialog(
      context: context,
      builder: (context) {
        final bodyContent = SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _assetQrBlock(asset),
                      const SizedBox(height: 16),
                      _detailSection('Thông tin chung', [
                        if (asset.qrCode != null && asset.qrCode != asset.assetCode) _detailRow('Mã QR', asset.qrCode!),
                        _detailRow('Loại', getAssetTypeLabel(asset.assetType)),
                        if (asset.categoryName != null) _detailRow('Danh mục', asset.categoryName!),
                        if (asset.serialNumber != null) _detailRow('Số Serial', asset.serialNumber!),
                        if (asset.model != null) _detailRow('Model', asset.model!),
                        if (asset.brand != null) _detailRow('Thương hiệu', asset.brand!),
                        if (asset.size != null) _detailRow('Size / Kích thước', asset.size!),
                        if (asset.color != null) _detailRow('Màu sắc', asset.color!),
                        _detailRow('Số lượng', '${asset.quantity} ${asset.unit}'),
                        if (asset.location != null) _detailRow('Vị trí', asset.location!),
                      ]),
                      const SizedBox(height: 16),
                      _detailSection('Tài chính', [
                        _detailRow('Giá mua', _currencyFormat.format(asset.purchasePrice)),
                        if (asset.currentValue != null) _detailRow('Giá trị hiện tại', _currencyFormat.format(asset.currentValue)),
                        if (asset.purchaseDate != null) _detailRow('Ngày mua', DateFormat('dd/MM/yyyy').format(asset.purchaseDate!)),
                        if (asset.supplier != null) _detailRow('Nhà cung cấp', asset.supplier!),
                        if (asset.invoiceNumber != null) _detailRow('Số hóa đơn', asset.invoiceNumber!),
                      ]),
                      if (asset.warrantyMonths != null) ...[
                        const SizedBox(height: 16),
                        _detailSection('Bảo hành', [
                          _detailRow('Thời hạn', '${asset.warrantyMonths} tháng'),
                          if (asset.warrantyExpiry != null)
                            _detailRow(
                              'Hết hạn',
                              DateFormat('dd/MM/yyyy').format(asset.warrantyExpiry!),
                              valueColor: asset.isWarrantyExpired ? SboxColors.danger : asset.warrantyExpiringSoon ? SboxColors.warning : null,
                            ),
                        ]),
                      ],
                      if (asset.currentAssigneeName != null) ...[
                        const SizedBox(height: 16),
                        _detailSection('Người sử dụng', [
                          _detailRow('Tên', asset.currentAssigneeName!),
                          if (asset.assignedDate != null) _detailRow('Từ ngày', DateFormat('dd/MM/yyyy').format(asset.assignedDate!)),
                        ]),
                      ],
                      if (asset.notes != null && asset.notes!.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        _detailSection('Ghi chú', [
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(trLabel(asset.notes!), style: const TextStyle(color: SboxColors.slate600, fontSize: 13)),
                          ),
                        ]),
                      ],
                      const SizedBox(height: 16),
                      // Inventory history section
                      FutureBuilder<Map<String, dynamic>>(
                        future: inventoryHistoryFuture,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState == ConnectionState.waiting) {
                            return _detailSection('Lịch sử kiểm kê', [
                              const Padding(padding: EdgeInsets.all(12), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
                            ]);
                          }
                          final data = snapshot.data;
                          if (data == null || data['isSuccess'] != true) {
                            return const SizedBox.shrink();
                          }
                          final history = data['data'] as List? ?? [];
                          if (history.isEmpty) {
                            return _detailSection('Lịch sử kiểm kê', [
                              Padding(padding: EdgeInsets.all(8), child: Text(tr('Chưa có lần kiểm kê nào'), style: TextStyle(color: SboxColors.slate400, fontSize: 13))),
                            ]);
                          }
                          return _detailSection('Lịch sử kiểm kê (${history.length})', history.map<Widget>((h) {
                            final date = h['inventoryDate'] != null ? DateFormat('dd/MM/yyyy').format(DateTime.parse(h['inventoryDate'])) : '';
                            final invStatus = h['inventoryStatus'] ?? 0;
                            final expected = h['expectedQuantity'] ?? 0;
                            final actual = h['actualQuantity'] ?? expected;
                            final diff = h['diff'] ?? (actual - expected);
                            final isChecked = h['isChecked'] ?? false;
                            final statusColor = invStatus == 1 ? SboxColors.success : invStatus == 2 ? SboxColors.danger : SboxColors.warning;
                            final statusLabel = h['inventoryStatusName'] ?? (invStatus == 1 ? 'Hoàn thành' : invStatus == 2 ? 'Đã hủy' : 'Đang kiểm');
                            return InkWell(
                              onTap: () {
                                // Open inventory detail when tapped
                                final invId = h['inventoryId'];
                                if (invId != null) {
                                  Navigator.pop(context);
                                  _showInventoryDetailDialog(AssetInventory(
                                    id: invId,
                                    inventoryCode: h['inventoryCode'] ?? '',
                                    name: h['inventoryName'] ?? '',
                                    startDate: h['inventoryDate'] != null ? DateTime.parse(h['inventoryDate']) : DateTime.now(),
                                    createdAt: DateTime.now(),
                                    status: invStatus,
                                  ));
                                }
                              },
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: SboxColors.slate200)),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Expanded(child: Text(trLabel(h['inventoryName'] ?? ''), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(4)),
                                      child: Text(tr(statusLabel), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: statusColor)),
                                    ),
                                  ]),
                                  const SizedBox(height: 4),
                                  Row(children: [
                                    Text(tr(date), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                                    if (!isChecked) ...[
                                      const Spacer(),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(color: SboxColors.warning.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(4)),
                                        child: Text(tr('Chưa kiểm'), style: TextStyle(fontSize: 10, color: SboxColors.warning, fontWeight: FontWeight.w600)),
                                      ),
                                    ],
                                    if (isChecked) ...[
                                      const Spacer(),
                                      Text(tr('TK: $expected'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                                      const SizedBox(width: 8),
                                      Text(tr('TT: $actual'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                                      const SizedBox(width: 8),
                                      Text(tr('CL: ${diff > 0 ? "+$diff" : "$diff"}'),
                                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.success : SboxColors.slate500)),
                                    ],
                                  ]),
                                  if (h['hasIssue'] == true && h['issueDescription'] != null && h['issueDescription'].toString().isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(tr('Vấn đề: ${h['issueDescription']}'), style: const TextStyle(fontSize: 11, color: SboxColors.danger)),
                                  ],
                                ]),
                              ),
                            );
                          }).toList());
                        },
                      ),
                    ],
                  ),
        );
        final actionButtons = Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () { Navigator.pop(context); _showAssetDialog(asset: asset); },
                      icon: const Icon(Icons.edit, size: 16),
                      label: Text(tr('Sửa')),
                      style: OutlinedButton.styleFrom(foregroundColor: SboxColors.slate600),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('asset-detail-print-qr'),
                      onPressed: () => _printQrLabels([asset]),
                      icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                      label: Text(tr(isMobile ? 'Tem QR' : 'In tem QR')),
                    ),
                    const Spacer(),
                    if (asset.currentAssigneeId == null)
                      FilledButton.icon(
                        onPressed: () { Navigator.pop(context); _showAssignDialog(asset); },
                        icon: const Icon(Icons.person_add, size: 16),
                        label: Text(tr('Cấp phát')),
                        style: FilledButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy),
                      ),
                    if (asset.currentAssigneeId != null) ...[
                      OutlinedButton.icon(
                        onPressed: () { Navigator.pop(context); _showTransferDialog(asset); },
                        icon: const Icon(Icons.swap_horiz, size: 16),
                        label: Text(tr('Chuyển giao')),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () { Navigator.pop(context); _showReturnDialog(asset); },
                        icon: const Icon(Icons.keyboard_return, size: 16),
                        label: Text(tr('Thu hồi')),
                        style: ElevatedButton.styleFrom(backgroundColor: SboxColors.warning, foregroundColor: Colors.white),
                      ),
                    ],
                  ],
          ),
        );
        if (isMobile) {
          return Dialog(
            insetPadding: EdgeInsets.zero,
            child: SizedBox(
              width: double.infinity,
              height: double.infinity,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(trLabel(asset.name)),
                  leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ),
                body: bodyContent,
                bottomNavigationBar: actionButtons,
              ),
            ),
          );
        }
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Container(
            width: math.min(600, MediaQuery.of(context).size.width - 32).toDouble(),
            constraints: const BoxConstraints(maxHeight: 700),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: const BoxDecoration(
                    border: Border(bottom: BorderSide(color: SboxColors.slate200)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.inventory_2, color: SboxColors.isBoss ? SboxColors.iconOnBox : HrmPageChrome.primaryNavy),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Text(tr(asset.assetCode), style: const TextStyle(color: HrmPageChrome.primaryNavy, fontWeight: FontWeight.w600, fontSize: 13)),
                              const SizedBox(width: 8),
                              _buildStatusBadge(asset.status),
                            ]),
                            const SizedBox(height: 4),
                            Text(trLabel(asset.name), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: SboxColors.slate900)),
                          ],
                        ),
                      ),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                    ],
                  ),
                ),
                Flexible(child: bodyContent),
                Container(
                  decoration: const BoxDecoration(border: Border(top: BorderSide(color: SboxColors.slate200))),
                  child: actionButtons,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Mã QR của tài sản (đúng nội dung in trên tem) + nút in tem.
  Widget _assetQrBlock(Asset asset) {
    final payload = assetQrPayload(asset);
    if (payload.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: SboxColors.slate200),
              borderRadius: BorderRadius.circular(8),
            ),
            clipBehavior: Clip.antiAlias,
            child: AssetQrCodeView(key: const ValueKey('asset-detail-qr'), data: payload, size: 112),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Mã QR tài sản'), style: const TextStyle(color: SboxColors.slate400, fontSize: 12)),
                const SizedBox(height: 2),
                SelectableText(payload,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: SboxColors.slate900)),
                const SizedBox(height: 4),
                Text(tr('Dán tem lên tài sản — quét bằng «Quét QR tài sản» hoặc khi kiểm kê để mở đúng tài sản.'),
                    style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailSection(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: SboxColors.slate600)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: SboxColors.slate50,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _detailRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(width: 140, child: Text(tr(label), style: const TextStyle(color: SboxColors.slate400, fontSize: 13))),
          Expanded(child: Text(tr(value), style: TextStyle(fontWeight: FontWeight.w500, fontSize: 13, color: valueColor ?? SboxColors.slate900))),
        ],
      ),
    );
  }

  void _showCategoryDialog({AssetCategory? category, String? parentId}) {
    final isEdit = category != null;
    final codeCtrl = TextEditingController(text: category?.categoryCode ?? '');
    final nameCtrl = TextEditingController(text: category?.name ?? '');
    final descCtrl = TextEditingController(text: category?.description ?? '');

    final isMobile = Responsive.isMobile(context);
    showDialog(
      context: context,
      builder: (context) {
        final formContent = SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isMobile) ...[
                Text(tr(isEdit ? 'Sửa danh mục' : 'Thêm danh mục mới'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 20),
              ],
              _dialogField('Mã danh mục *', codeCtrl),
              const SizedBox(height: 12),
              _dialogField('Tên danh mục *', nameCtrl),
              const SizedBox(height: 12),
              _dialogField('Mô tả', descCtrl, maxLines: 2),
            ],
          ),
        );
        Future<Null> onSave() async {
                      if (codeCtrl.text.isEmpty || nameCtrl.text.isEmpty) {
                        NotificationOverlayManager().showWarning(title: 'Chưa nhập mã hoặc tên danh mục', message: 'Nhập cả mã và tên rồi lưu lại.');
                        return;
                      }
                      Map<String, dynamic> result;
                      if (isEdit) {
                        result = await _apiService.updateAssetCategory(category.id, categoryCode: codeCtrl.text, name: nameCtrl.text, description: descCtrl.text.isNotEmpty ? descCtrl.text : null, parentCategoryId: category.parentCategoryId);
                      } else {
                        result = await _apiService.createAssetCategory(categoryCode: codeCtrl.text, name: nameCtrl.text, description: descCtrl.text.isNotEmpty ? descCtrl.text : null, parentCategoryId: parentId);
                      }
                      if (!context.mounted) return;
                      Navigator.pop(context);
                      if (!mounted) return;
                      if (result['isSuccess'] == true) {
                        NotificationOverlayManager().showSuccess(title: 'Thành công', message: isEdit ? 'Đã cập nhật danh mục' : 'Đã thêm danh mục mới');
                        _loadCategories();
                      } else {
                        NotificationOverlayManager().showError(title: 'Không lưu được danh mục', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                      }
        }
        final actionButtons = Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: onSave,
                    style: ElevatedButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                    child: Text(tr(isEdit ? 'Cập nhật' : 'Thêm')),
                  ),
                ],
          ),
        );
        if (isMobile) {
          return Dialog(
            insetPadding: EdgeInsets.zero,
            child: SizedBox(
              width: double.infinity,
              height: double.infinity,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr(isEdit ? 'Sửa danh mục' : 'Thêm danh mục mới')),
                  leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ),
                body: formContent,
                bottomNavigationBar: actionButtons,
              ),
            ),
          );
        }
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: SizedBox(
            width: math.min(420, MediaQuery.of(context).size.width - 32).toDouble(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                formContent,
                actionButtons,
              ],
            ),
          ),
        );
      },
    ).then((_) {
      codeCtrl.dispose();
      nameCtrl.dispose();
      descCtrl.dispose();
    });
  }

  void _showInventoryDialog() {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final searchCtrl = TextEditingController();
    DateTime startDate = DateTime.now();
    DateTime? endDate;
    String? responsibleUserId;
    String searchText = '';
    // Track selected items with their expected quantities
    Map<String, int> itemQuantities = {}; // assetId -> expectedQty
    Map<String, int?> actualQuantities = {}; // assetId -> actual qty
    Map<String, String> itemNotes = {}; // assetId -> notes
    Map<String, Uint8List?> itemImages = {}; // assetId -> image bytes
    Map<String, String?> itemImageNames = {}; // assetId -> image filename
    final sentImages = <Uint8List, String>{}; // ảnh đã lên máy chủ: bấm «Tạo» lại không phải gửi lần nữa
    Map<String, TextEditingController> actualQtyControllers = {};
    String? expandedItemId;
    int step = 0; // 0 = info, 1 = select items with qty
    bool isLoading = false;
    bool isCreating = false;
    List<Asset> allAssets = List.from(_assets);
    bool allLoaded = _assets.length >= _totalAssets;

    Future<void> loadAllAssets(StateSetter setDialogState) async {
      if (allLoaded || isLoading) return;
      setDialogState(() => isLoading = true);
      final result = await _apiService.getAssets(page: 1, pageSize: 9999);
      if (result['isSuccess'] == true && result['data'] != null) {
        final data = result['data'];
        final items = (data['items'] as List?)?.map((e) => Asset.fromJson(e)).toList() ?? [];
        allAssets = items;
        allLoaded = true;
      }
      setDialogState(() => isLoading = false);
    }

    final isMobile = Responsive.isMobile(context);
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final displayAssets = allAssets.where((a) {
            if (searchText.isNotEmpty) {
              final q = searchText.toLowerCase();
              return (a.name.toLowerCase().contains(q)) ||
                  a.assetCode.toLowerCase().contains(q);
            }
            return true;
          }).toList();

          final selectedCount = itemQuantities.length;

          // Step 0: Basic info
          Widget buildInfoStep() {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _dialogField('Tên đợt kiểm kê *', nameCtrl),
                  const SizedBox(height: 12),
                  _dialogField('Mô tả', descCtrl, maxLines: 2),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: InkWell(
                        onTap: () async {
                          final date = await showDatePicker(context: context, initialDate: startDate, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
                          if (date != null) setDialogState(() => startDate = date);
                        },
                        child: InputDecorator(
                          decoration: _dialogDecoration('Ngày bắt đầu *'),
                          child: Text(tr(DateFormat('dd/MM/yyyy').format(startDate))),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: InkWell(
                        onTap: () async {
                          final date = await showDatePicker(context: context, initialDate: endDate ?? startDate.add(const Duration(days: 7)), firstDate: startDate, lastDate: DateTime.now().add(const Duration(days: 365)));
                          if (date != null) setDialogState(() => endDate = date);
                        },
                        child: InputDecorator(
                          decoration: _dialogDecoration('Ngày kết thúc'),
                          child: Text(tr(endDate != null ? DateFormat('dd/MM/yyyy').format(endDate!) : 'Chọn ngày'), style: TextStyle(color: endDate != null ? SboxColors.slate900 : SboxColors.slate400)),
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  _dialogDropdown<String?>('Người phụ trách', responsibleUserId,
                    [DropdownMenuItem(value: null, child: Text(tr('Chọn người phụ trách'))),
                     ..._employees.map((e) => DropdownMenuItem(value: e.id, child: Text(_empLabel(e), overflow: TextOverflow.ellipsis)))],
                    (v) => setDialogState(() => responsibleUserId = v),
                  ),
                  const SizedBox(height: 12),
                  _dialogField('Ghi chú', notesCtrl, maxLines: 2),
                ],
              ),
            );
          }

          // Step 1: Select items with actual qty input
          Widget buildItemSelectStep() {
            return Column(
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Column(
                    children: [
                      TextField(
                        controller: searchCtrl,
                        decoration: InputDecoration(
                          hintText: tr('Tìm hàng hóa...'),
                          prefixIcon: const Icon(Icons.search, size: 20),
                          suffixIcon: searchText.isNotEmpty ? IconButton(icon: const Icon(Icons.clear, size: 18), onPressed: () { searchCtrl.clear(); setDialogState(() => searchText = ''); }) : null,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onChanged: (v) => setDialogState(() => searchText = v),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          GestureDetector(
                            onTap: () => setDialogState(() {
                              if (itemQuantities.length == allAssets.length) {
                                itemQuantities.clear();
                                actualQuantities.clear();
                              } else {
                                for (final a in allAssets) {
                                  itemQuantities.putIfAbsent(a.id, () => a.quantity);
                                }
                              }
                            }),
                            child: Row(children: [
                              Icon(itemQuantities.length == allAssets.length ? Icons.check_box : Icons.check_box_outline_blank, size: 20, color: HrmPageChrome.primaryNavy),
                              const SizedBox(width: 6),
                              Text(tr('Chọn tất cả'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                            ]),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(color: HrmPageChrome.primaryNavy.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(14)),
                            child: Text(tr('Đã chọn: $selectedCount'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HrmPageChrome.primaryNavy)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
                if (isLoading)
                  const Expanded(child: Center(child: CircularProgressIndicator()))
                else
                  Expanded(
                    child: displayAssets.isEmpty
                        ? Center(child: Text(tr('Không tìm thấy hàng hóa'), style: TextStyle(color: SboxColors.slate400)))
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            itemCount: displayAssets.length,
                            itemBuilder: (context, index) {
                              final asset = displayAssets[index];
                              final isSelected = itemQuantities.containsKey(asset.id);
                              final stockQty = asset.quantity;
                              final actualQty = actualQuantities[asset.id];
                              final hasActual = actualQty != null;
                              final diff = hasActual ? actualQty - stockQty : null;
                              final isExpanded = expandedItemId == asset.id;

                              if (!actualQtyControllers.containsKey(asset.id)) {
                                actualQtyControllers[asset.id] = TextEditingController(text: actualQty?.toString() ?? '');
                              }

                              return Container(
                                margin: const EdgeInsets.only(bottom: 6),
                                decoration: BoxDecoration(
                                  color: isSelected ? SboxColors.brand50 : Colors.white,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isSelected
                                        ? (diff != null && diff < 0 ? const Color(0xFFFCA5A5) : SboxColors.brand200)
                                        : SboxColors.slate200,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    // Main row: checkbox + info + stock badge
                                    Padding(
                                      padding: EdgeInsets.fromLTRB(10, 10, 10, isSelected ? 0 : 10),
                                      child: Row(
                                        children: [
                                          GestureDetector(
                                            onTap: () => setDialogState(() {
                                              if (isSelected) {
                                                itemQuantities.remove(asset.id);
                                                actualQuantities.remove(asset.id);
                                                actualQtyControllers[asset.id]?.clear();
                                                if (expandedItemId == asset.id) expandedItemId = null;
                                              } else {
                                                itemQuantities[asset.id] = asset.quantity;
                                              }
                                            }),
                                            child: Icon(isSelected ? Icons.check_box : Icons.check_box_outline_blank, size: 20, color: isSelected ? HrmPageChrome.primaryNavy : SboxColors.slate400),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(trLabel(asset.name), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
                                                Text(tr('Mã: ${asset.assetCode}'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(color: SboxColors.slate100, borderRadius: BorderRadius.circular(6)),
                                            child: Text(tr('Tồn: $stockQty'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.slate500)),
                                          ),
                                        ],
                                      ),
                                    ),
                                    // Actual qty row (only when selected)
                                    if (isSelected) ...[
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(40, 6, 10, 8),
                                        child: Row(
                                          children: [
                                            SizedBox(
                                              width: 100,
                                              height: 36,
                                              child: TextField(
                                                controller: actualQtyControllers[asset.id],
                                                keyboardType: TextInputType.number,
                                                decoration: InputDecoration(
                                                  labelText: tr('SL thực tế'),
                                                  labelStyle: const TextStyle(fontSize: 11),
                                                  isDense: true,
                                                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                                  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: HrmPageChrome.primaryNavy)),
                                                ),
                                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                                                onChanged: (v) {
                                                  final parsed = int.tryParse(v);
                                                  setDialogState(() {
                                                    if (v.isEmpty) {
                                                      actualQuantities.remove(asset.id);
                                                    } else if (parsed != null) {
                                                      actualQuantities[asset.id] = parsed;
                                                    }
                                                  });
                                                },
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            if (diff != null)
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: diff < 0 ? SboxColors.dangerSoft : diff > 0 ? SboxColors.warningSoft : SboxColors.successSoft,
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      diff < 0 ? Icons.trending_down : diff > 0 ? Icons.trending_up : Icons.check_circle,
                                                      size: 14,
                                                      color: diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success,
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      tr(diff < 0 ? 'Hụt: ${diff.abs()}' : diff > 0 ? 'Thừa: +$diff' : 'Khớp'),
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontWeight: FontWeight.w600,
                                                        color: diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            const Spacer(),
                                            GestureDetector(
                                              onTap: () => setDialogState(() {
                                                expandedItemId = isExpanded ? null : asset.id;
                                              }),
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                                decoration: BoxDecoration(
                                                  color: (itemNotes[asset.id]?.isNotEmpty == true || itemImages[asset.id] != null)
                                                      ? SboxColors.successSoft : SboxColors.slate100,
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      itemImages[asset.id] != null ? Icons.image : Icons.note_add,
                                                      size: 14,
                                                      color: SboxColors.slate500,
                                                    ),
                                                    Icon(isExpanded ? Icons.expand_less : Icons.expand_more, size: 16, color: SboxColors.slate500),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                    // Expanded: notes + image
                                    if (isSelected && isExpanded) ...[
                                      const Divider(height: 1),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(40, 8, 10, 10),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            TextField(
                                              decoration: InputDecoration(
                                                hintText: tr('Ghi chú cho sản phẩm này...'),
                                                hintStyle: const TextStyle(fontSize: 12, color: SboxColors.slate400),
                                                isDense: true,
                                                contentPadding: const EdgeInsets.all(10),
                                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                              ),
                                              style: const TextStyle(fontSize: 12),
                                              maxLines: 2,
                                              controller: TextEditingController(text: itemNotes[asset.id] ?? ''),
                                              onChanged: (v) => itemNotes[asset.id] = v,
                                            ),
                                            const SizedBox(height: 8),
                                            Row(
                                              children: [
                                                if (itemImages[asset.id] != null) ...[
                                                  Stack(
                                                    clipBehavior: Clip.none,
                                                    children: [
                                                      ClipRRect(
                                                        borderRadius: BorderRadius.circular(6),
                                                        child: Image.memory(itemImages[asset.id]!, width: 50, height: 50, fit: BoxFit.cover),
                                                      ),
                                                      Positioned(
                                                        top: -6, right: -6,
                                                        child: GestureDetector(
                                                          onTap: () => setDialogState(() {
                                                            itemImages.remove(asset.id);
                                                            itemImageNames.remove(asset.id);
                                                          }),
                                                          child: Container(
                                                            padding: const EdgeInsets.all(2),
                                                            decoration: const BoxDecoration(color: SboxColors.danger, shape: BoxShape.circle),
                                                            child: const Icon(Icons.close, size: 12, color: Colors.white),
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(width: 8),
                                                ],
                                                OutlinedButton.icon(
                                                  onPressed: () async {
                                                    final picker = ImagePicker();
                                                    final source = await showDialog<ImageSource>(
                                                      context: context,
                                                      builder: (ctx) => SimpleDialog(
                                                        title: Text(tr('Chọn nguồn ảnh')),
                                                        children: [
                                                          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ImageSource.camera), child: ListTile(leading: Icon(Icons.camera_alt), title: Text(tr('Chụp ảnh')))),
                                                          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ImageSource.gallery), child: ListTile(leading: Icon(Icons.photo_library), title: Text(tr('Thư viện')))),
                                                        ],
                                                      ),
                                                    );
                                                    if (source == null) return;
                                                    final file = await picker.pickImage(source: source, maxWidth: 1024, imageQuality: 80);
                                                    if (file == null) return;
                                                    final bytes = await file.readAsBytes();
                                                    setDialogState(() {
                                                      itemImages[asset.id] = bytes;
                                                      itemImageNames[asset.id] = file.name;
                                                    });
                                                  },
                                                  icon: const Icon(Icons.camera_alt, size: 16),
                                                  label: Text(tr(itemImages[asset.id] != null ? 'Đổi ảnh' : 'Thêm ảnh'), style: const TextStyle(fontSize: 12)),
                                                  style: OutlinedButton.styleFrom(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    minimumSize: Size.zero,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
              ],
            );
          }

          Widget buildActions() {
            return Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: SboxColors.slate200))),
              child: Row(
                children: [
                  if (step > 0)
                    TextButton.icon(
                      onPressed: () => setDialogState(() => step = 0),
                      icon: const Icon(Icons.arrow_back, size: 18),
                      label: Text(tr('Quay lại')),
                      style: TextButton.styleFrom(foregroundColor: SboxColors.slate500),
                    ),
                  const Spacer(),
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
                  const SizedBox(width: 12),
                  if (step == 0)
                    FilledButton.icon(
                      onPressed: () {
                        if (nameCtrl.text.isEmpty) {
                          NotificationOverlayManager().showWarning(title: 'Chưa đặt tên đợt kiểm kê', message: 'Đặt tên để phân biệt với các đợt khác.');
                          return;
                        }
                        setDialogState(() => step = 1);
                        if (!allLoaded) loadAllAssets(setDialogState);
                      },
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      label: Text(tr('Chọn hàng hóa')),
                      style: ElevatedButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                    ),
                  if (step == 1)
                    FilledButton.icon(
                      onPressed: (selectedCount == 0 || isCreating) ? null : () async {
                        setDialogState(() => isCreating = true);
                        try {
                          // Upload images first
                          final Map<String, String?> imageUrls = {};
                          for (final entry in {...itemImages}.entries) {
                            final bytes = entry.value;
                            if (bytes == null) continue;
                            if (sentImages[bytes] == null) {
                              final uploadResult = await _apiService.uploadFile(
                                bytes.toList(),
                                itemImageNames[entry.key] ?? 'inventory_check.jpg',
                                folder: 'inventory',
                              );
                              final fileUrl = uploadResult['data']?['fileUrl']?.toString();
                              if (uploadResult['isSuccess'] != true || fileUrl == null) {
                                final name = allAssets.where((a) => a.id == entry.key).firstOrNull?.name ?? '';
                                NotificationOverlayManager().showError(
                                    title: 'Không tạo được đợt kiểm kê',
                                    message: 'Ảnh của «$name» chưa tải lên được.\n${apiReason(uploadResult)}');
                                return;
                              }
                              sentImages[bytes] = fileUrl;
                            }
                            imageUrls[entry.key] = sentImages[bytes];
                          }
                          // Build items list with quantities + actual qty + notes
                          final items = itemQuantities.entries.map((e) {
                            final item = <String, dynamic>{'assetId': e.key, 'expectedQuantity': e.value};
                            if (actualQuantities.containsKey(e.key)) {
                              item['actualQuantity'] = actualQuantities[e.key];
                            }
                            String? note = itemNotes[e.key];
                            final imgUrl = imageUrls[e.key];
                            if (imgUrl != null) {
                              note = '${note != null && note.isNotEmpty ? '$note\n' : ''}[IMG]$imgUrl[/IMG]';
                            }
                            if (note != null && note.isNotEmpty) item['notes'] = note;
                            return item;
                          }).toList();
                          if (!context.mounted) return;
                          final sending = _apiService.createAssetInventory(
                            name: nameCtrl.text,
                            description: descCtrl.text.isNotEmpty ? descCtrl.text : null,
                            startDate: startDate, endDate: endDate,
                            responsibleUserId: responsibleUserId,
                            notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null,
                            items: items,
                          );
                          if (!await closeWhenDone(context, sending, failed: 'Không tạo được đợt kiểm kê') || !mounted) return;
                          NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã tạo đợt kiểm kê với $selectedCount hàng hóa'));
                          _loadInventories();
                        } finally {
                          if (context.mounted) setDialogState(() => isCreating = false);
                        }
                      },
                      icon: isCreating ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.check, size: 18),
                      label: Text(tr('Tạo ($selectedCount)')),
                      style: ElevatedButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                    ),
                ],
              ),
            );
          }

          Widget buildStepIndicator() {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: SboxColors.slate200))),
              child: Row(
                children: [
                  _stepDot(0, step, 'Thông tin'),
                  Expanded(child: Container(height: 1, color: step >= 1 ? HrmPageChrome.primaryNavy : SboxColors.slate200)),
                  _stepDot(1, step, 'Chọn hàng hóa'),
                ],
              ),
            );
          }

          if (isMobile) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(tr(step == 0 ? 'Tạo đợt kiểm kê' : 'Chọn hàng hóa kiểm kê')),
                    leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ),
                  body: Column(
                    children: [
                      buildStepIndicator(),
                      Expanded(child: step == 0 ? buildInfoStep() : buildItemSelectStep()),
                    ],
                  ),
                  bottomNavigationBar: buildActions(),
                ),
              ),
            );
          }
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: SizedBox(
              width: math.min(520, MediaQuery.of(context).size.width - 32).toDouble(),
              height: step == 0 ? null : MediaQuery.of(context).size.height * 0.85,
              child: Column(
                mainAxisSize: step == 0 ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                    child: Row(children: [
                      const Icon(Icons.checklist, color: HrmPageChrome.primaryNavy, size: 22),
                      const SizedBox(width: 8),
                      Expanded(child: Text(tr('Tạo đợt kiểm kê mới'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                      IconButton(icon: const Icon(Icons.close, size: 20), onPressed: () => Navigator.pop(context)),
                    ]),
                  ),
                  buildStepIndicator(),
                  if (step == 0) buildInfoStep() else Expanded(child: buildItemSelectStep()),
                  buildActions(),
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      nameCtrl.dispose();
      descCtrl.dispose();
      notesCtrl.dispose();
      searchCtrl.dispose();
      for (final c in actualQtyControllers.values) {
        c.dispose();
      }
    });
  }

  Widget _stepDot(int index, int current, String label) {
    final isActive = current >= index;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24, height: 24,
          decoration: BoxDecoration(
            color: isActive ? HrmPageChrome.primaryNavy : Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: isActive ? HrmPageChrome.primaryNavy : SboxColors.slate300, width: 2),
          ),
          child: Center(child: Text(tr('${index + 1}'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: isActive ? Colors.white : SboxColors.slate400))),
        ),
        const SizedBox(width: 6),
        Text(tr(label), style: TextStyle(fontSize: 12, fontWeight: isActive ? FontWeight.w600 : FontWeight.normal, color: isActive ? HrmPageChrome.primaryNavy : SboxColors.slate400)),
      ],
    );
  }

  void _showAssignDialog(Asset asset) {
    String? selectedUserId;
    final reasonCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final formContent = SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isMobile) ...[
                  Text(tr('Cấp phát tài sản'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                ],
                Text(tr('Tài sản: ${asset.name}'), style: const TextStyle(color: SboxColors.slate500)),
                const SizedBox(height: 20),
                _dialogDropdown<String?>('Cấp cho *', selectedUserId,
                  _employees.map((e) => DropdownMenuItem(value: e.id, child: Text(_empLabel(e), overflow: TextOverflow.ellipsis))).toList(),
                  (v) => setDialogState(() => selectedUserId = v),
                ),
                const SizedBox(height: 12),
                _dialogField('Lý do', reasonCtrl),
                const SizedBox(height: 12),
                _dialogField('Ghi chú', notesCtrl, maxLines: 2),
              ],
            ),
          );
          final actionButtons = Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: () async {
                        if (selectedUserId == null) {
                          NotificationOverlayManager().showWarning(title: 'Chưa chọn người nhận', message: 'Chọn nhân viên nhận tài sản.');
                          return;
                        }
                        final result = await _apiService.assignAsset(assetId: asset.id, toUserId: selectedUserId!, reason: reasonCtrl.text.isNotEmpty ? reasonCtrl.text : null, notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null);
                        if (!context.mounted) return;
                        Navigator.pop(context);
                        if (!mounted) return;
                        if (result['isSuccess'] == true) {
                          NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã cấp phát tài sản'));
                          _loadAssets(); _loadStatistics();
                        } else {
                          NotificationOverlayManager().showError(title: 'Không giao được tài sản', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                        }
                      },
                      style: ElevatedButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                      child: Text(tr('Cấp phát')),
                    ),
                  ],
            ),
          );
          if (isMobile) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(tr('Cấp phát tài sản')),
                    leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ),
                  body: formContent,
                  bottomNavigationBar: actionButtons,
                ),
              ),
            );
          }
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: SizedBox(
              width: math.min(450, MediaQuery.of(context).size.width - 32).toDouble(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  formContent,
                  actionButtons,
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      reasonCtrl.dispose();
      notesCtrl.dispose();
    });
  }

  void _showTransferDialog(Asset asset) {
    String? selectedUserId;
    final reasonCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final formContent = SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isMobile) ...[
                  Text(tr('Chuyển giao tài sản'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                ],
                Text(tr('Tài sản: ${asset.name}'), style: const TextStyle(color: SboxColors.slate500)),
                Text(tr('Đang sử dụng: ${asset.currentAssigneeName}'), style: const TextStyle(color: SboxColors.slate400, fontSize: 13)),
                const SizedBox(height: 20),
                _dialogDropdown<String?>('Chuyển cho *', selectedUserId,
                  _employees.where((e) => e.id != asset.currentAssigneeId).map((e) => DropdownMenuItem(value: e.id, child: Text(_empLabel(e), overflow: TextOverflow.ellipsis))).toList(),
                  (v) => setDialogState(() => selectedUserId = v),
                ),
                const SizedBox(height: 12),
                _dialogField('Lý do', reasonCtrl),
                const SizedBox(height: 12),
                _dialogField('Ghi chú', notesCtrl, maxLines: 2),
              ],
            ),
          );
          final actionButtons = Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: () async {
                        if (selectedUserId == null) {
                          NotificationOverlayManager().showWarning(title: 'Chưa chọn người nhận', message: 'Chọn nhân viên nhận tài sản.');
                          return;
                        }
                        final result = await _apiService.transferAsset(assetId: asset.id, fromUserId: asset.currentAssigneeId!, toUserId: selectedUserId!, reason: reasonCtrl.text.isNotEmpty ? reasonCtrl.text : null, notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null);
                        if (!context.mounted) return;
                        Navigator.pop(context);
                        if (!mounted) return;
                        if (result['isSuccess'] == true) {
                          NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã chuyển giao tài sản'));
                          _loadAssets(); _loadStatistics();
                        } else {
                          NotificationOverlayManager().showError(title: 'Không chuyển được tài sản', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                        }
                      },
                      style: ElevatedButton.styleFrom(backgroundColor: SboxColors.warning, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                      child: Text(tr('Chuyển giao')),
                    ),
                  ],
            ),
          );
          if (isMobile) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(tr('Chuyển giao tài sản')),
                    leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ),
                  body: formContent,
                  bottomNavigationBar: actionButtons,
                ),
              ),
            );
          }
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: SizedBox(
              width: math.min(450, MediaQuery.of(context).size.width - 32).toDouble(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  formContent,
                  actionButtons,
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      reasonCtrl.dispose();
      notesCtrl.dispose();
    });
  }

  void _showReturnDialog(Asset asset) {
    final reasonCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    InventoryCondition condition = InventoryCondition.good;
    final isMobile = Responsive.isMobile(context);

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final formContent = SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isMobile) ...[
                  Text(tr('Thu hồi tài sản'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                ],
                Text(tr('Tài sản: ${asset.name}'), style: const TextStyle(color: SboxColors.slate500)),
                Text(tr('Thu hồi từ: ${asset.currentAssigneeName}'), style: const TextStyle(color: SboxColors.slate400, fontSize: 13)),
                const SizedBox(height: 20),
                _dialogDropdown<InventoryCondition>('Tình trạng khi thu hồi', condition,
                  InventoryCondition.values.map((c) => DropdownMenuItem(value: c, child: Text(tr(getConditionLabel(c))))).toList(),
                  (v) => setDialogState(() => condition = v!),
                ),
                const SizedBox(height: 12),
                _dialogField('Lý do thu hồi', reasonCtrl),
                const SizedBox(height: 12),
                _dialogField('Ghi chú', notesCtrl, maxLines: 2),
              ],
            ),
          );
          final actionButtons = Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: () async {
                        final result = await _apiService.returnAsset(assetId: asset.id, fromUserId: asset.currentAssigneeId!, reason: reasonCtrl.text.isNotEmpty ? reasonCtrl.text : null, notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null, returnCondition: condition.index);
                        if (!context.mounted) return;
                        Navigator.pop(context);
                        if (!mounted) return;
                        if (result['isSuccess'] == true) {
                          NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã thu hồi tài sản'));
                          _loadAssets(); _loadStatistics();
                        } else {
                          NotificationOverlayManager().showError(title: 'Không thu hồi được tài sản', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                        }
                      },
                      style: ElevatedButton.styleFrom(backgroundColor: SboxColors.warning, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                      child: Text(tr('Thu hồi')),
                    ),
                  ],
            ),
          );
          if (isMobile) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(tr('Thu hồi tài sản')),
                    leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ),
                  body: formContent,
                  bottomNavigationBar: actionButtons,
                ),
              ),
            );
          }
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: SizedBox(
              width: math.min(450, MediaQuery.of(context).size.width - 32).toDouble(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  formContent,
                  actionButtons,
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      reasonCtrl.dispose();
      notesCtrl.dispose();
    });
  }

  // ==================== ACTIONS ====================
  void _handleAssetAction(Asset asset, String action) {
    switch (action) {
      case 'view': _showAssetDetail(asset); break;
      case 'print_qr': _printQrLabels([asset]); break;
      case 'edit': _showAssetDialog(asset: asset); break;
      case 'assign': _showAssignDialog(asset); break;
      case 'transfer': _showTransferDialog(asset); break;
      case 'return': _showReturnDialog(asset); break;
      case 'delete': _confirmDeleteAsset(asset); break;
    }
  }

  void _handleCategoryAction(AssetCategory category, String action) {
    switch (action) {
      case 'edit': _showCategoryDialog(category: category); break;
      case 'add_sub': _showCategoryDialog(parentId: category.id); break;
      case 'delete': _confirmDeleteCategory(category); break;
    }
  }

  Future<void> _confirmDeleteAsset(Asset asset) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Bạn có chắc muốn xóa tài sản "${asset.name}"?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: SboxColors.danger, foregroundColor: Colors.white),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final result = await _apiService.deleteAsset(asset.id);
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã xóa tài sản'));
        _loadAssets(); _loadStatistics();
      } else {
        NotificationOverlayManager().showError(title: 'Không xóa được tài sản', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    }
  }

  Future<void> _confirmDeleteCategory(AssetCategory category) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Bạn có chắc muốn xóa danh mục "${category.name}"?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: SboxColors.danger, foregroundColor: Colors.white),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final result = await _apiService.deleteAssetCategory(category.id);
      if (!mounted) return;
      if (result['isSuccess'] == true) {
        NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã xóa danh mục'));
        _loadCategories();
      } else {
        NotificationOverlayManager().showError(title: 'Không xóa được danh mục', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    }
  }

  Future<void> _confirmTransfer(AssetTransfer transfer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(tr('Xác nhận nhận tài sản')),
        content: Text(tr('Bạn xác nhận đã nhận tài sản "${transfer.assetName ?? 'Tài sản'}"?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy),
            child: Text(tr('Xác nhận')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final result = await _apiService.confirmAssetTransfer(transfer.id);
    if (!mounted) return;
    if (result['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(title: 'Thành công', message: tr('Đã xác nhận chuyển giao'));
      _loadTransfers();
    } else {
      NotificationOverlayManager().showError(title: 'Không xác nhận được chuyển giao', message: result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  // ==================== FORM HELPERS ====================
  Widget _dialogField(String label, TextEditingController controller, {int maxLines = 1, TextInputType? inputType, String? suffix}) {
    final isMoney = suffix == 'VND' || suffix == 'VNĐ' || suffix == 'đ';
    return TextField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: inputType,
      inputFormatters: isMoney ? [ThousandSeparatorFormatter()] : null,
      style: const TextStyle(fontSize: 14, color: SboxColors.slate900),
      decoration: InputDecoration(
        labelText: tr(label),
        labelStyle: const TextStyle(fontSize: 13, color: SboxColors.slate400),
        suffixText: trN(suffix),
        filled: true,
        fillColor: SboxColors.slate50,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: SboxColors.slate200)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: SboxColors.slate200)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: HrmPageChrome.primaryNavy, width: 2)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
    );
  }

  InputDecoration _dialogDecoration(String label) {
    return InputDecoration(
      labelText: tr(label),
      labelStyle: const TextStyle(fontSize: 13, color: SboxColors.slate400),
      filled: true,
      fillColor: SboxColors.slate50,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: SboxColors.slate200)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: SboxColors.slate200)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: HrmPageChrome.primaryNavy, width: 2)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    );
  }

  Widget _dialogDropdown<T>(String label, T? value, List<DropdownMenuItem<T>> items, ValueChanged<T?> onChanged) {
    // isExpanded: nhãn «Tên · Mã NV» dài không tràn ô trên điện thoại hẹp.
    return DropdownButtonFormField<T>(
      initialValue: value,
      isExpanded: true,
      decoration: _dialogDecoration(label),
      items: items,
      onChanged: onChanged,
      // style của DropdownButton thay hẳn kiểu chữ theme → phải tự giữ font chính,
      // thiếu là ô chọn hiện font hệ thống (Android 6 nhảy font CJK, lỗi dấu).
      style: const TextStyle(
          fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback, fontSize: 14, color: SboxColors.slate900),
    );
  }
}

// ==================== HELPER CLASSES ====================
class _PickedImage {
  final Uint8List bytes;
  final String name;
  const _PickedImage(this.bytes, this.name);
}

// ==================== QR SCAN DIALOG ====================
class _AssetQrScanDialog extends StatefulWidget {
  final Function(String code) onAssetScanned;
  const _AssetQrScanDialog({required this.onAssetScanned});

  @override
  State<_AssetQrScanDialog> createState() => _AssetQrScanDialogState();
}

class _AssetQrScanDialogState extends State<_AssetQrScanDialog> {
  MobileScannerController? _scannerController;
  bool _hasScanned = false;
  String? _cameraError;
  bool _showManualInput = false;
  final _manualController = TextEditingController();
  bool _torchOn = false;

  @override
  void initState() {
    super.initState();
    _initScanner();
  }

  void _initScanner() {
    try {
      _scannerController = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        facing: CameraFacing.back,
        formats: [BarcodeFormat.qrCode, BarcodeFormat.code128, BarcodeFormat.code39, BarcodeFormat.ean13],
      );
    } catch (e) {
      setState(() => _cameraError = AppErrorUtils.cameraMessage(e));
    }
  }

  @override
  void dispose() {
    _scannerController?.dispose();
    _manualController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: SizedBox(
        width: isMobile ? double.infinity : 420,
        height: _showManualInput ? 280 : 480,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const BoxDecoration(
                color: HrmPageChrome.primaryNavy,
                borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.qr_code_scanner, color: Colors.white, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(tr('Quét QR / Barcode tài sản'), style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(icon: const Icon(Icons.close, color: Colors.white, size: 20), onPressed: () => Navigator.pop(context), padding: EdgeInsets.zero, constraints: const BoxConstraints()),
                ],
              ),
            ),
            Expanded(
              child: _showManualInput
                  ? Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          TextField(
                            controller: _manualController,
                            autofocus: true,
                            decoration: InputDecoration(
                              labelText: tr('Nhập mã tài sản'),
                              hintText: tr('VD: TS-20240101-0001'),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              prefixIcon: const Icon(Icons.search),
                            ),
                            onSubmitted: (v) {
                              if (v.trim().isNotEmpty) widget.onAssetScanned(v.trim());
                            },
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: () {
                                final v = _manualController.text.trim();
                                if (v.isNotEmpty) widget.onAssetScanned(v);
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: HrmPageChrome.primaryNavy, foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              child: Text(tr('Tìm kiếm')),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Stack(
                      children: [
                        if (_scannerController != null)
                          ClipRRect(
                            child: MobileScanner(
                              errorBuilder: scannerErrorView,
                              controller: _scannerController!,
                              onDetect: (capture) {
                                if (_hasScanned) return;
                                final barcodes = capture.barcodes;
                                if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
                                  final code = barcodes.first.rawValue!.trim();
                                  setState(() => _hasScanned = true);
                                  widget.onAssetScanned(code);
                                }
                              },
                            ),
                          )
                        else
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.camera_alt, size: 48, color: SboxColors.slate400),
                                const SizedBox(height: 8),
                                Text(tr(_cameraError ?? 'Camera không khả dụng'), style: const TextStyle(color: SboxColors.slate400)),
                              ],
                            ),
                          ),
                        if (_cameraError == null && _scannerController != null)
                          ScannerOverlayGate(
                            controller: _scannerController!,
                            child: Center(
                              child: Container(
                                width: 220, height: 220,
                                decoration: BoxDecoration(
                                  border: Border.all(color: _hasScanned ? SboxColors.success : Colors.white.withValues(alpha: 0.6), width: 2),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: _hasScanned ? const Center(child: Icon(Icons.check_circle, color: SboxColors.success, size: 48)) : null,
                              ),
                            ),
                          ),
                        if (_cameraError == null && _scannerController != null && !_hasScanned)
                          Positioned(
                            bottom: 12,
                            left: 0, right: 0,
                            child: ScannerOverlayGate(
                              controller: _scannerController!,
                              child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(
                                  onPressed: () { _scannerController!.toggleTorch(); setState(() => _torchOn = !_torchOn); },
                                  icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off, color: Colors.white),
                                  style: IconButton.styleFrom(backgroundColor: SboxColors.textMuted),
                                ),
                              ],
                            ),
                            ),
                          ),
                      ],
                    ),
            ),
            // Bottom bar
            Container(
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: SboxColors.slate200))),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () => setState(() => _showManualInput = !_showManualInput),
                    icon: Icon(_showManualInput ? Icons.camera_alt : Icons.keyboard, size: 18),
                    label: Text(tr(_showManualInput ? 'Quét mã' : 'Nhập thủ công')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== INVENTORY DETAIL DIALOG ====================
class _InventoryDetailDialog extends StatefulWidget {
  final AssetInventory inventory;
  final ApiService apiService;
  final VoidCallback onRefresh;

  const _InventoryDetailDialog({required this.inventory, required this.apiService, required this.onRefresh});

  @override
  State<_InventoryDetailDialog> createState() => _InventoryDetailDialogState();
}

class _InventoryDetailDialogState extends State<_InventoryDetailDialog> {
  late AssetInventory _inventory;
  bool _isScanning = false;
  bool _showReport = false;

  @override
  void initState() {
    super.initState();
    _inventory = widget.inventory;
    // Auto-show report for completed inventories
    if (_inventory.isCompleted) {
      _showReport = true;
    }
  }

  Future<void> _refreshInventory() async {
    final result = await widget.apiService.getInventoryDetail(_inventory.id);
    if (result['isSuccess'] == true && result['data'] != null) {
      setState(() => _inventory = AssetInventory.fromJson(result['data']));
    }
  }

  void _startQrScan() {
    showDialog(
      context: context,
      builder: (ctx) => _AssetQrScanDialog(
        onAssetScanned: (code) async {
          Navigator.pop(ctx);
          await _scanAndCheckItem(code);
        },
      ),
    );
  }

  Future<void> _scanAndCheckItem(String code) async {
    setState(() => _isScanning = true);

    // First find the matching item in inventory to get expectedQuantity
    final matchedItem = _inventory.items?.firstWhere(
      (i) => i.assetCode == code,
      orElse: () => AssetInventoryItem(id: '', inventoryId: '', assetId: '', expectedQuantity: 0, isChecked: false, hasIssue: false),
    );

    setState(() => _isScanning = false);

    if (matchedItem != null && matchedItem.id.isNotEmpty) {
      // Open manual check dialog so user enters actual quantity
      await _checkItemManually(matchedItem);
    } else {
      // Item not found locally, try scan API
      setState(() => _isScanning = true);
      final result = await widget.apiService.scanInventoryItem(
        inventoryId: _inventory.id,
        code: code,
      );
      if (!mounted) return;
      setState(() => _isScanning = false);

      if (result['isSuccess'] == true) {
        final data = result['data'];
        final assetName = data?['assetName'] ?? code;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('✓ Đã quét: $assetName - Hãy nhập số lượng thực tế')),
          backgroundColor: SboxColors.success,
          duration: const Duration(seconds: 2),
        ));
        await _refreshInventory();
        widget.onRefresh();
        // After refresh, find the item and open check dialog
        final refreshedItem = _inventory.items?.firstWhere(
          (i) => i.assetCode == code,
          orElse: () => AssetInventoryItem(id: '', inventoryId: '', assetId: '', expectedQuantity: 0, isChecked: false, hasIssue: false),
        );
        if (refreshedItem != null && refreshedItem.id.isNotEmpty) {
          await _checkItemManually(refreshedItem);
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr(result['message'] ?? 'Không tìm thấy tài sản')),
            backgroundColor: SboxColors.danger,
          ));
        }
      }
    }
  }

  Future<void> _checkItemManually(AssetInventoryItem item) async {
    int condition = item.condition?.index ?? 0;
    // For unchecked items: default to empty (0) so user MUST enter real count
    // For re-checking: keep previously entered value
    int actualQty = item.isChecked ? (item.actualQuantity ?? 0) : 0;
    bool hasEnteredQty = item.isChecked;
    String? actualLocation = item.actualLocation;
    bool hasIssue = item.hasIssue;
    String? issueDesc = item.issueDescription;
    String? notes;
    Uint8List? imageBytes;
    String? imageName;

    // Extract existing notes without image tag
    if (item.notes != null) {
      notes = item.notes!.replaceAll(RegExp(r'\[IMG\].*?\[/IMG\]'), '').trim();
      if (notes.isEmpty) notes = null;
    }

    final qtyCtrl = TextEditingController(text: item.isChecked ? actualQty.toString() : '');
    final issueCtrl = TextEditingController(text: issueDesc ?? '');
    final notesCtrl = TextEditingController(text: notes ?? '');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final diff = hasEnteredQty ? actualQty - item.expectedQuantity : null;
          final diffColor = diff == null ? SboxColors.slate400 : diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success;
          final diffText = diff == null ? 'Chưa nhập' : diff < 0 ? 'Hao hụt: ${diff.abs()}' : diff > 0 ? 'Thừa: +$diff' : 'Khớp';

          return ScrollableAlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            titlePadding: EdgeInsets.zero,
            title: Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                color: HrmPageChrome.primaryNavy,
                borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(trLabel(item.assetName ?? item.assetCode ?? ''), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white)),
                  if (item.assetCode != null) Text(tr(item.assetCode!), style: const TextStyle(fontSize: 12, color: Colors.white70)),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(6)),
                    child: Row(
                      children: [
                        const Icon(Icons.inventory_2, size: 16, color: Colors.white70),
                        const SizedBox(width: 6),
                        Text(tr('Tồn kho: ${item.expectedQuantity}'), style: const TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w600)),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: diffColor, borderRadius: BorderRadius.circular(4)),
                          child: Text(tr(diffText), style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Actual quantity - prominent
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: SboxColors.slate50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: SboxColors.slate200),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(tr('Số lượng thực tế'), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                        SizedBox(
                          width: 48, height: 36,
                          child: IconButton(
                            onPressed: () { if (actualQty > 0) { actualQty--; hasEnteredQty = true; qtyCtrl.text = actualQty.toString(); setDialogState(() {}); } },
                            icon: const Icon(Icons.remove_circle_outline, size: 22),
                            padding: EdgeInsets.zero,
                            color: SboxColors.slate500,
                          ),
                        ),
                        SizedBox(
                          width: 60,
                          child: TextFormField(
                            controller: qtyCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                            decoration: InputDecoration(
                              contentPadding: const EdgeInsets.symmetric(vertical: 8),
                              border: const OutlineInputBorder(),
                              isDense: true,
                              hintText: tr('?'),
                              hintStyle: TextStyle(color: Colors.red.shade300, fontSize: 18),
                            ),
                            onChanged: (v) {
                              final parsed = int.tryParse(v);
                              if (parsed != null) {
                                setDialogState(() { actualQty = parsed; hasEnteredQty = true; });
                              } else if (v.isEmpty) {
                                setDialogState(() { actualQty = 0; hasEnteredQty = false; });
                              }
                            },
                          ),
                        ),
                        SizedBox(
                          width: 48, height: 36,
                          child: IconButton(
                            onPressed: () { actualQty++; hasEnteredQty = true; qtyCtrl.text = actualQty.toString(); setDialogState(() {}); },
                            icon: const Icon(Icons.add_circle_outline, size: 22),
                            padding: EdgeInsets.zero,
                            color: SboxColors.slate500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: condition,
                    decoration: InputDecoration(labelText: tr('Tình trạng'), border: OutlineInputBorder(), isDense: true),
                    items: [
                      DropdownMenuItem(value: 0, child: Text(tr('Tốt'))),
                      DropdownMenuItem(value: 1, child: Text(tr('Bình thường'))),
                      DropdownMenuItem(value: 2, child: Text(tr('Kém'))),
                      DropdownMenuItem(value: 3, child: Text(tr('Hỏng'))),
                      DropdownMenuItem(value: 4, child: Text(tr('Không tìm thấy'))),
                    ],
                    onChanged: (v) => setDialogState(() => condition = v ?? 0),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    title: Text(tr('Có vấn đề?'), style: TextStyle(fontSize: 14)),
                    value: hasIssue,
                    onChanged: (v) => setDialogState(() => hasIssue = v),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  if (hasIssue) ...[
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: issueCtrl,
                      decoration: InputDecoration(labelText: tr('Mô tả vấn đề'), border: OutlineInputBorder(), isDense: true),
                      maxLines: 2,
                      onChanged: (v) => issueDesc = v.isEmpty ? null : v,
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: notesCtrl,
                    decoration: InputDecoration(labelText: tr('Ghi chú'), border: OutlineInputBorder(), isDense: true),
                    onChanged: (v) => notes = v.isEmpty ? null : v,
                  ),
                  const SizedBox(height: 12),
                  Align(alignment: Alignment.centerLeft, child: Text(tr('Hình ảnh'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
                  const SizedBox(height: 8),
                  if (imageBytes != null) ...[
                    Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.memory(imageBytes!, height: 120, width: double.infinity, fit: BoxFit.cover),
                        ),
                        Positioned(top: 4, right: 4, child: GestureDetector(
                          onTap: () => setDialogState(() { imageBytes = null; imageName = null; }),
                          child: Container(padding: const EdgeInsets.all(4), decoration: const BoxDecoration(color: SboxColors.textSecondary, shape: BoxShape.circle), child: const Icon(Icons.close, size: 16, color: Colors.white)),
                        )),
                      ],
                    ),
                  ] else
                    Row(children: [
                      Expanded(child: OutlinedButton.icon(
                        onPressed: () async {
                          final picker = ImagePicker();
                          final photo = await picker.pickImage(source: ImageSource.camera, maxWidth: 1920, maxHeight: 1920, imageQuality: 80);
                          if (photo != null) { final bytes = await photo.readAsBytes(); setDialogState(() { imageBytes = bytes; imageName = photo.name; }); }
                        },
                        icon: const Icon(Icons.camera_alt, size: 18),
                        label: Text(tr('Chụp ảnh'), style: TextStyle(fontSize: 13)),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10)),
                      )),
                      const SizedBox(width: 8),
                      Expanded(child: OutlinedButton.icon(
                        onPressed: () async {
                          final picker = ImagePicker();
                          final photo = await picker.pickImage(source: ImageSource.gallery, maxWidth: 1920, maxHeight: 1920, imageQuality: 80);
                          if (photo != null) { final bytes = await photo.readAsBytes(); setDialogState(() { imageBytes = bytes; imageName = photo.name; }); }
                        },
                        icon: const Icon(Icons.photo_library, size: 18),
                        label: Text(tr('Thư viện'), style: TextStyle(fontSize: 13)),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10)),
                      )),
                    ]),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'), style: TextStyle(color: SboxColors.slate500))),
              FilledButton(
                onPressed: !hasEnteredQty ? null : () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy),
                child: Text(tr(hasEnteredQty ? 'Xác nhận' : 'Nhập số lượng')),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true) return;

    // Upload image if selected
    String? imageUrl;
    if (imageBytes != null) {
      await sendPhotos(this, [imageBytes!], (bytes) async {
        final uploadResult = await widget.apiService.uploadFile(bytes.toList(), imageName ?? 'inventory_check.jpg', folder: 'inventory');
        imageUrl = uploadResult['data']?['fileUrl'];
        return uploadResult;
      }, missing: (_) => 'Ảnh kiểm kê chưa tải lên được');
    }

    final result = await widget.apiService.checkInventoryItem(
      inventoryItemId: item.id,
      condition: condition,
      actualQuantity: actualQty,
      actualLocation: actualLocation,
      hasIssue: hasIssue,
      issueDescription: issueDesc,
      notes: notesCtrl.text.isNotEmpty ? notesCtrl.text : null,
      imageUrl: imageUrl,
    );
    if (result['isSuccess'] == true) {
      await _refreshInventory();
      widget.onRefresh();
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr(result['message'] ?? 'Chưa lưu được số kiểm kê. Kiểm tra kết nối rồi thử lại.')),
          backgroundColor: SboxColors.danger,
        ));
      }
    }
  }

  Future<void> _completeInventory() async {
    final unchecked = _inventory.totalAssets - _inventory.checkedCount;
    if (unchecked > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => ScrollableAlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Text(tr('Hoàn thành kiểm kê?')),
          content: Text(tr('Còn $unchecked hàng hóa chưa kiểm. Bạn có chắc muốn hoàn thành?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: HrmPageChrome.primaryNavy),
              child: Text(tr('Hoàn thành')),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    final result = await widget.apiService.completeInventory(_inventory.id);
    if (result['isSuccess'] == true) {
      widget.onRefresh();
      // Reload inventory detail and show report
      final detailResult = await widget.apiService.getInventoryDetail(_inventory.id);
      if (detailResult['isSuccess'] == true && detailResult['data'] != null) {
        if (mounted) {
          setState(() {
            _inventory = AssetInventory.fromJson(detailResult['data']);
            _showReport = true;
          });
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('✓ Đã hoàn thành kiểm kê - Xem báo cáo bên dưới')),
            backgroundColor: SboxColors.success,
            duration: Duration(seconds: 3),
          ));
        }
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr(result['message'] ?? 'Chưa hoàn thành được kiểm kê. Kiểm tra kết nối rồi thử lại.')),
          backgroundColor: SboxColors.danger,
        ));
      }
    }
  }

  // Compute shrinkage summary from checked items
  Map<String, dynamic> _computeSummary() {
    final items = _inventory.items ?? [];
    final checkedItems = items.where((i) => i.isChecked).toList();
    int totalExpected = 0;
    int totalActual = 0;
    int lossItems = 0;
    int surplusItems = 0;
    int matchItems = 0;
    int issueItems = 0;

    for (final item in checkedItems) {
      totalExpected += item.expectedQuantity;
      final actual = item.actualQuantity ?? 0;
      totalActual += actual;
      final diff = actual - item.expectedQuantity;
      if (diff < 0) {
        lossItems++;
      } else if (diff > 0) {
        surplusItems++;
      } else {
        matchItems++;
      }
      if (item.hasIssue) {
        issueItems++;
      }
    }

    return {
      'totalExpected': totalExpected,
      'totalActual': totalActual,
      'totalDiff': totalActual - totalExpected,
      'lossItems': lossItems,
      'surplusItems': surplusItems,
      'matchItems': matchItems,
      'issueItems': issueItems,
      'checkedCount': checkedItems.length,
    };
  }

  Widget _buildSummaryCard() {
    final s = _computeSummary();
    final diff = s['totalDiff'] as int;
    final diffColor = diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success;
    final diffLabel = diff < 0 ? 'Hao hụt' : diff > 0 ? 'Thừa' : 'Khớp';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [HrmPageChrome.primaryNavy.withValues(alpha: 0.05), HrmPageChrome.primaryNavy.withValues(alpha: 0.02)],
          begin: Alignment.topLeft, end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.assessment, size: 18, color: HrmPageChrome.primaryNavy),
              const SizedBox(width: 6),
              Text(tr('Báo cáo kiểm kê'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: HrmPageChrome.primaryNavy)),
              const Spacer(),
              Text(tr('${s['checkedCount']}/${_inventory.totalAssets} đã kiểm'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
            ],
          ),
          const SizedBox(height: 10),
          // Main summary row
          Row(
            children: [
              Expanded(child: _summaryBox('Tồn kho', '${s['totalExpected']}', SboxColors.brand500)),
              const SizedBox(width: 8),
              Expanded(child: _summaryBox('Thực tế', '${s['totalActual']}', SboxColors.violet)),
              const SizedBox(width: 8),
              Expanded(child: _summaryBox(diffLabel, '${diff.abs()}', diffColor)),
            ],
          ),
          const SizedBox(height: 8),
          // Detail counts row
          Row(
            children: [
              _countChip(Icons.check_circle, '${s['matchItems']} khớp', SboxColors.success),
              const SizedBox(width: 6),
              _countChip(Icons.trending_down, '${s['lossItems']} hao hụt', SboxColors.danger),
              const SizedBox(width: 6),
              _countChip(Icons.trending_up, '${s['surplusItems']} thừa', SboxColors.warning),
              if ((s['issueItems'] as int) > 0) ...[
                const SizedBox(width: 6),
                _countChip(Icons.warning_amber, '${s['issueItems']} vấn đề', SboxColors.danger),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryBox(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Text(tr(value), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
          const SizedBox(height: 2),
          Text(tr(label), style: TextStyle(fontSize: 10, color: color.withValues(alpha: 0.8), fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  Widget _countChip(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(tr(text), style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    final items = _inventory.items ?? [];
    final checkedItems = items.where((i) => i.isChecked).toList();
    final uncheckedItems = items.where((i) => !i.isChecked).toList();
    final progress = _inventory.totalAssets > 0 ? _inventory.checkedCount / _inventory.totalAssets : 0.0;
    final statusColor = _inventory.isInProgress ? SboxColors.brand500 : _inventory.isCompleted ? SboxColors.success : SboxColors.danger;

    // For report view, sort by shrinkage (most loss first)
    final reportItems = List<AssetInventoryItem>.from(checkedItems)
      ..sort((a, b) {
        final diffA = (a.actualQuantity ?? 0) - a.expectedQuantity;
        final diffB = (b.actualQuantity ?? 0) - b.expectedQuantity;
        return diffA.compareTo(diffB);
      });

    return Dialog(
      insetPadding: isMobile ? EdgeInsets.zero : const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(isMobile ? 0 : 16)),
      child: SizedBox(
        width: isMobile ? double.infinity : 600,
        height: isMobile ? double.infinity : MediaQuery.of(context).size.height * 0.9,
        child: Column(
          children: [
            // ===== HEADER =====
            Container(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [HrmPageChrome.primaryNavy, (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF2D5F8B))],
                  begin: Alignment.topLeft, end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.vertical(top: Radius.circular(isMobile ? 0 : 16)),
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: SboxColors.isBoss ? SboxColors.iconBox : Colors.white.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.fact_check_outlined, color: SboxColors.isBoss ? SboxColors.iconOnBox : Colors.white, size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(trLabel(_inventory.name), style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Text(tr(_inventory.inventoryCode), style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 11)),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(color: statusColor, borderRadius: BorderRadius.circular(4)),
                                      child: Text(
                                        tr(_inventory.isInProgress ? 'Đang thực hiện' : _inventory.isCompleted ? 'Hoàn thành' : 'Đã hủy'),
                                        style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.white70, size: 22),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // Progress section
                      Row(
                        children: [
                          // Progress circle
                          SizedBox(
                            width: 48, height: 48,
                            child: Stack(
                              children: [
                                CircularProgressIndicator(
                                  value: progress,
                                  backgroundColor: Colors.white.withValues(alpha: 0.15),
                                  valueColor: const AlwaysStoppedAnimation((SboxColors.posApp ? SboxColors.brand300 : Color(0xFF34D399))),
                                  strokeWidth: 4,
                                ),
                                Center(
                                  child: Text(tr('${_inventory.progressPercent.toStringAsFixed(0)}%'), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 14),
                          // Stats
                          Expanded(
                            child: Row(
                              children: [
                                _headerStat('Tổng SP', '${_inventory.totalAssets}', Colors.white),
                                Container(width: 1, height: 30, color: Colors.white.withValues(alpha: 0.15), margin: const EdgeInsets.symmetric(horizontal: 10)),
                                _headerStat('Đã kiểm', '${_inventory.checkedCount}', (SboxColors.posApp ? SboxColors.brand300 : Color(0xFF34D399))),
                                Container(width: 1, height: 30, color: Colors.white.withValues(alpha: 0.15), margin: const EdgeInsets.symmetric(horizontal: 10)),
                                _headerStat('Còn lại', '${_inventory.totalAssets - _inventory.checkedCount}', const Color(0xFFFBBF24)),
                                if (_inventory.issueCount > 0) ...[
                                  Container(width: 1, height: 30, color: Colors.white.withValues(alpha: 0.15), margin: const EdgeInsets.symmetric(horizontal: 10)),
                                  _headerStat('Vấn đề', '${_inventory.issueCount}', const Color(0xFFF87171)),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // ===== ACTION BAR =====
            if (_inventory.isInProgress)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 4, offset: const Offset(0, 2))],
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _isScanning ? null : _startQrScan,
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                        label: Text(tr('Quét mã'), style: TextStyle(fontSize: 13)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: SboxColors.success, foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          elevation: 0,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _actionIconBtn(
                      icon: _showReport ? Icons.list_alt : Icons.assessment_outlined,
                      tooltip: tr(_showReport ? 'Danh sách' : 'Báo cáo'),
                      onTap: () => setState(() => _showReport = !_showReport),
                      color: SboxColors.brand500,
                    ),
                    const SizedBox(width: 6),
                    FilledButton.icon(
                      onPressed: _completeInventory,
                      icon: const Icon(Icons.check_circle_outline, size: 16),
                      label: Text(tr('Hoàn thành'), style: TextStyle(fontSize: 12)),
                      style: ElevatedButton.styleFrom(
                        foregroundColor: Colors.white,
                        backgroundColor: HrmPageChrome.primaryNavy,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        elevation: 0,
                      ),
                    ),
                  ],
                ),
              ),
            // Completed/Cancelled bar
            if (!_inventory.isInProgress)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _inventory.isCompleted ? SboxColors.successSoft : SboxColors.dangerSoft,
                  border: Border(bottom: BorderSide(color: _inventory.isCompleted ? (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0)) : const Color(0xFFFECACA))),
                ),
                child: Row(
                  children: [
                    Icon(_inventory.isCompleted ? Icons.check_circle : Icons.cancel, size: 16, color: statusColor),
                    const SizedBox(width: 6),
                    Text(
                      tr(_inventory.isCompleted ? 'Đã hoàn thành' : 'Đã hủy'),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: statusColor),
                    ),
                    if (_inventory.endDate != null) ...[
                      const SizedBox(width: 8),
                      Text(tr('· ${DateFormat('dd/MM/yyyy HH:mm').format(_inventory.endDate!)}'), style: TextStyle(fontSize: 11, color: statusColor.withValues(alpha: 0.7))),
                    ],
                    const Spacer(),
                    _actionIconBtn(
                      icon: _showReport ? Icons.list_alt : Icons.assessment_outlined,
                      tooltip: tr(_showReport ? 'Danh sách' : 'Báo cáo'),
                      onTap: () => setState(() => _showReport = !_showReport),
                      color: SboxColors.brand500,
                    ),
                  ],
                ),
              ),
            if (_isScanning) const LinearProgressIndicator(),
            // Summary card
            if (checkedItems.isNotEmpty) _buildSummaryCard(),
            // ===== ITEM LIST =====
            Expanded(
              child: items.isEmpty
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.inventory_2_outlined, size: 48, color: SboxColors.slate300),
                      SizedBox(height: 8),
                      Text(tr('Chưa có hàng hóa nào'), style: TextStyle(color: SboxColors.slate400, fontSize: 14)),
                    ]))
                  : _showReport
                    ? _buildReportView(reportItems)
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          if (uncheckedItems.isNotEmpty) ...[
                            _sectionLabel('Chưa kiểm', uncheckedItems.length, SboxColors.warning, Icons.radio_button_unchecked),
                            const SizedBox(height: 6),
                            ...uncheckedItems.map((item) => _buildInventoryItemCard(item, checked: false)),
                            const SizedBox(height: 16),
                          ],
                          if (checkedItems.isNotEmpty) ...[
                            _sectionLabel('Đã kiểm', checkedItems.length, SboxColors.success, Icons.check_circle),
                            const SizedBox(height: 6),
                            ...checkedItems.map((item) => _buildInventoryItemCard(item, checked: true)),
                          ],
                        ],
                      ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerStat(String label, String value, Color color) {
    return Column(
      children: [
        Text(tr(value), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
        Text(tr(label), style: TextStyle(fontSize: 9, color: color.withValues(alpha: 0.7), fontWeight: FontWeight.w500)),
      ],
    );
  }

  Widget _actionIconBtn({required IconData icon, required String tooltip, required VoidCallback onTap, required Color color}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 18, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
        ),
      ),
    );
  }

  Widget _sectionLabel(String title, int count, Color color, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Text(tr(title), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
          child: Text(tr('$count'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        ),
      ],
    );
  }

  Widget _buildReportView(List<AssetInventoryItem> reportItems) {
    if (reportItems.isEmpty) {
      return Center(child: Text(tr('Chưa có hàng hóa nào được kiểm'), style: TextStyle(color: SboxColors.slate400)));
    }

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: reportItems.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          // Table header
          return Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            margin: const EdgeInsets.only(bottom: 4),
            decoration: BoxDecoration(
              color: HrmPageChrome.primaryNavy.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                Expanded(flex: 3, child: Text(tr('Hàng hóa'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: SboxColors.slate500))),
                SizedBox(width: 4),
                SizedBox(width: 45, child: Text(tr('Tồn kho'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: SboxColors.slate500), textAlign: TextAlign.center)),
                SizedBox(width: 4),
                SizedBox(width: 45, child: Text(tr('Thực tế'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: SboxColors.slate500), textAlign: TextAlign.center)),
                SizedBox(width: 4),
                SizedBox(width: 55, child: Text(tr('Chênh lệch'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: SboxColors.slate500), textAlign: TextAlign.center)),
              ],
            ),
          );
        }

        final item = reportItems[index - 1];
        final actual = item.actualQuantity ?? 0;
        final diff = actual - item.expectedQuantity;
        final diffColor = diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success;
        final diffText = diff < 0 ? '$diff' : diff > 0 ? '+$diff' : '0';

        String? imageUrl;
        if (item.notes != null && item.notes!.contains('[IMG]')) {
          final imgMatch = RegExp(r'\[IMG\](.*?)\[/IMG\]').firstMatch(item.notes!);
          if (imgMatch != null) imageUrl = imgMatch.group(1);
        }

        return Container(
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
          decoration: BoxDecoration(
            color: diff < 0 ? SboxColors.dangerSoft : diff > 0 ? SboxColors.warningSoft : SboxColors.successSoft,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: diff < 0 ? const Color(0xFFFECACA) : diff > 0 ? const Color(0xFFFED7AA) : (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0)), width: 0.5),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(trLabel(item.assetName ?? ''), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (item.assetCode != null) Text(tr(item.assetCode!), style: const TextStyle(fontSize: 10, color: SboxColors.slate400)),
                    if (item.hasIssue)
                      Row(children: [
                        const Icon(Icons.warning_amber, size: 10, color: SboxColors.danger),
                        const SizedBox(width: 2),
                        Expanded(child: Text(trLabel(item.issueDescription ?? 'Vấn đề'), style: const TextStyle(fontSize: 10, color: SboxColors.danger), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ]),
                    if (imageUrl != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: GestureDetector(
                          onTap: () => showDialog(context: context, builder: (_) => Dialog(
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              AppBar(title: Text(trLabel(item.assetName ?? '')), leading: const CloseButton()),
                              AuthCachedImage(imagePath: imageUrl!, apiService: widget.apiService, fit: BoxFit.contain),
                            ]),
                          )),
                          child: Row(children: [
                            Icon(Icons.image, size: 10, color: SboxColors.brand500),
                            SizedBox(width: 2),
                            Text(tr('Xem ảnh'), style: TextStyle(fontSize: 10, color: SboxColors.brand500, decoration: TextDecoration.underline)),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              SizedBox(width: 45, child: Text(tr('${item.expectedQuantity}'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), textAlign: TextAlign.center)),
              const SizedBox(width: 4),
              SizedBox(width: 45, child: Text(tr('$actual'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: diffColor), textAlign: TextAlign.center)),
              const SizedBox(width: 4),
              Container(
                width: 55,
                padding: const EdgeInsets.symmetric(vertical: 3),
                decoration: BoxDecoration(color: diffColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
                child: Text(tr(diffText), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: diffColor), textAlign: TextAlign.center),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildInventoryItemCard(AssetInventoryItem item, {required bool checked}) {
    String? imageUrl;
    String? displayNotes = item.notes;
    if (item.notes != null && item.notes!.contains('[IMG]')) {
      final imgMatch = RegExp(r'\[IMG\](.*?)\[/IMG\]').firstMatch(item.notes!);
      if (imgMatch != null) {
        imageUrl = imgMatch.group(1);
        displayNotes = item.notes!.replaceAll(RegExp(r'\[IMG\].*?\[/IMG\]'), '').trim();
        if (displayNotes.isEmpty) displayNotes = null;
      }
    }

    final actual = item.actualQuantity ?? 0;
    final diff = checked ? actual - item.expectedQuantity : 0;
    final diffColor = diff < 0 ? SboxColors.danger : diff > 0 ? SboxColors.warning : SboxColors.success;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: checked
            ? (diff < 0 ? SboxColors.dangerSoft : diff > 0 ? SboxColors.warningSoft : SboxColors.successSoft)
            : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: checked
            ? (diff < 0 ? const Color(0xFFFECACA) : diff > 0 ? const Color(0xFFFED7AA) : (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0)))
            : SboxColors.slate200),
      ),
      child: Row(
        children: [
          Icon(
            checked ? Icons.check_circle : Icons.radio_button_unchecked,
            color: checked ? diffColor : SboxColors.slate400,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(trLabel(item.assetName ?? 'Hàng hóa'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                if (item.assetCode != null)
                  Text(tr(item.assetCode!), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                if (!checked)
                  Text(tr('Tồn kho: ${item.expectedQuantity}'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                if (checked) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: SboxColors.brand500.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(4)),
                        child: Text(tr('TK: ${item.expectedQuantity}'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.brand500)),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: SboxColors.violet.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(4)),
                        child: Text(tr('TT: $actual'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.violet)),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: diffColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
                        child: Text(
                          tr(diff < 0 ? '$diff' : diff > 0 ? '+$diff' : '±0'),
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: diffColor),
                        ),
                      ),
                    ],
                  ),
                  if (item.conditionName != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(tr('Tình trạng: ${item.conditionName}'), style: TextStyle(fontSize: 11, color: diffColor)),
                    ),
                ],
                if (item.hasIssue)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      children: [
                        const Icon(Icons.warning_amber, size: 12, color: SboxColors.danger),
                        const SizedBox(width: 4),
                        Expanded(child: Text(trLabel(item.issueDescription ?? 'Có vấn đề'), style: const TextStyle(fontSize: 11, color: SboxColors.danger))),
                      ],
                    ),
                  ),
                if (displayNotes != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(tr(displayNotes), style: const TextStyle(fontSize: 11, color: SboxColors.slate400), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                if (imageUrl != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: GestureDetector(
                      onTap: () => showDialog(context: context, builder: (_) => Dialog(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          AppBar(title: Text(trLabel(item.assetName ?? 'Ảnh kiểm kê')), leading: const CloseButton()),
                          AuthCachedImage(imagePath: imageUrl!, apiService: widget.apiService, fit: BoxFit.contain),
                        ]),
                      )),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: AuthCachedImage(
                          imagePath: imageUrl,
                          apiService: widget.apiService,
                          height: 60,
                          width: 80,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => Container(
                            height: 60,
                            width: 80,
                            color: SboxColors.slate100,
                            child: const Icon(Icons.broken_image, size: 20, color: SboxColors.slate400),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (!checked && _inventory.isInProgress)
            IconButton(
              onPressed: () => _checkItemManually(item),
              icon: const Icon(Icons.edit_note, size: 20, color: HrmPageChrome.primaryNavy),
              tooltip: tr('Kiểm kê'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
            ),
          if (checked && _inventory.isInProgress)
            IconButton(
              onPressed: () => _checkItemManually(item),
              icon: const Icon(Icons.edit, size: 16, color: SboxColors.slate400),
              tooltip: tr('Sửa'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
            ),
        ],
      ),
    );
  }
}
