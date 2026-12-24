import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_product.dart';
import '../models/pos_sell_industry.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../services/branch_session.dart';
import '../utils/pos_sell_settings_helper.dart';
import '../utils/file_saver.dart' as file_saver;
import '../utils/responsive_helper.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../utils/number_formatter.dart';
import '../utils/pos_kiot_time_range.dart';
import '../widgets/empty_state.dart';
import '../widgets/loading_widget.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_barcode_label_dialog.dart';
import '../widgets/pos/pos_scale_label_dialog.dart';
import 'pos/pos_reorder_suggestions_screen.dart';
import 'pos/pos_promotions_screen.dart';
import '../widgets/pos/pos_catalog_manage.dart';
import '../widgets/pos/pos_product_column_prefs.dart';
import '../widgets/pos/pos_module_toolbar.dart';
import '../widgets/pos/pos_product_filter_sidebar.dart';
import '../widgets/pos/pos_product_data_table.dart';
import '../widgets/pos/pos_product_table_columns.dart';
import '../widgets/pos/pos_product_type_badge.dart';
import '../widgets/pos/pos_product_type_filter_bar.dart';
import '../widgets/pos/pos_category_chip_bar.dart';
import '../widgets/pos/pos_ai_menu_import.dart';
import '../widgets/pos/pos_sample_catalog_picker.dart';
import '../widgets/pos/pos_opening_stock_import_dialog.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos/pos_product_expansion_panel.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import '../widgets/pos/pos_unit_chip_selector.dart';
import '../utils/pos_product_type_picker.dart';
import '../utils/pos_purchase_product_lookup.dart';
import '../widgets/pos/pos_hub_scope.dart';
import 'pos/pos_price_lists_screen.dart';
import '../widgets/pos/pos_product_image.dart';
import '../utils/navigation_notifier.dart';
import 'pos/pos_product_detail_screen.dart';
import 'pos/pos_product_editor_page.dart';
import '../widgets/pos/pos_master_detail_layout.dart';
import '../widgets/pos/pos_unsaved_changes.dart';
import 'pos/pos_topping_groups_screen.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_ui.dart';
import '../widgets/pos/pos_list_filters.dart';
/// Danh sách hàng hóa — giao diện kiểu KiotViet.
class PosProductsScreen extends StatefulWidget {
  const PosProductsScreen({super.key, this.initialStockFilter = PosStockFilter.all});

  /// Mở sẵn bộ lọc tồn (vd «Hàng đã hết» trên SBOX BOSS mở thẳng danh sách hàng hết).
  final PosStockFilter initialStockFilter;

  @override
  State<PosProductsScreen> createState() => _PosProductsScreenState();
}

class _PosProductsScreenState extends State<PosProductsScreen> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy HH:mm', 'vi_VN');

  bool _loading = true;
  List<PosProduct> _items = [];
  int _total = 0;
  double _totalOnHand = 0;
  int _page = 1;
  static const _pageSize = 50;
  int _totalPages = 1;
  bool _loadingMore = false;
  final _listScroll = ScrollController();

  List<PosCatalogItem> _categories = [];
  List<PosCatalogItem> _brands = [];
  List<PosCatalogItem> _locations = [];
  List<PosCatalogItem> _suppliers = [];

  String? _categoryFilter;
  String? _brandFilter;
  String? _locationFilter;
  String? _supplierFilter;
  PosProductType? _typeFilter;
  late PosStockFilter _stockFilter = widget.initialStockFilter;
  PosStockoutFilter _stockoutFilter = PosStockoutFilter.all;
  bool? _directSaleFilter;
  // Mặc định «Theo thực đơn» — cùng thứ tự với màn bán hàng / «Sắp xếp menu»
  // (trước là «mới thêm trước», nhìn như không theo thứ tự nào).
  PosProductSortBy _sortBy = PosProductSortBy.menu;
  bool _sortDesc = false;
  bool _includeInactive = false;
  PosKiotTimeFilterState _createdTimeFilter = PosKiotTimeFilterState.allTime();
  bool _useStockoutCustom = false;
  DateTime? _stockoutBefore;
  bool _isExporting = false;
  final Set<String> _selectedIds = {};
  Set<PosProductTableColumn> _visibleColumns = defaultPosProductVisibleColumns();
  String? _expandedProductId;
  String? _selectedVariantId;
  final Map<String, List<PosProductVariant>> _variantsByProductId = {};
  final Set<String> _variantsLoadingIds = {};
  final Map<String, String?> _unitViewVariantIdByProductId = {};

  /// Ngành hàng của cửa hàng — dùng để ẩn các mục chỉ F&B (NVL, topping).
  PosSellProfile? _sellProfile;
  /// F&B, hoặc cửa hàng đã có NVL / topping (đổi ngành từ cafe sang bán lẻ vẫn lọc / tạo / sửa NVL được).
  bool _hasFnbItems = false;
  bool get _fnbTypes => (_sellProfile?.usesFnbItemTypes ?? true) || _hasFnbItems;

  @override
  void initState() {
    super.initState();
    ScreenRefreshNotifier.posProducts.addListener(_onExternalRefresh);
    NavigationNotifier.currentModuleCode.addListener(_onModuleVisible);
    _loadColumnPrefs();
    _loadSellProfile();
    _listScroll.addListener(_onProductListScroll);
    _loadAll();
  }

  Future<void> _loadSellProfile() async {
    try {
      final res = await PosSellSettingsHelper(_api).load();
      final p = res.settings?.sellProfile;
      await PosSellSettingsHelper.refreshUsage(_api);
      final hasFnb = PosSellSettingsHelper.usageHas('fnbItems');
      if (p != null) posProductPickerFnbTypes = p.usesFnbItemTypes || hasFnb;
      if (mounted && p != null) {
        setState(() {
          _sellProfile = p;
          _hasFnbItems = hasFnb;
        });
      }
    } catch (_) {}
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    _reloadProducts();
  }

  void _onModuleVisible() {
    if (!mounted) return;
    if (NavigationNotifier.currentModuleCode.value == 'PosProducts') {
      _reloadProducts();
    }
  }

  Future<void> _loadColumnPrefs() async {
    final cols = await loadPosProductVisibleColumns();
    if (mounted) setState(() => _visibleColumns = cols);
  }

  @override
  void dispose() {
    ScreenRefreshNotifier.posProducts.removeListener(_onExternalRefresh);
    NavigationNotifier.currentModuleCode.removeListener(_onModuleVisible);
    _searchDebounce?.cancel();
    _listScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  PosProductType? get _typeFilterParam => _typeFilter;

  /// Chip nhóm khi đang lọc theo loại (vd Dịch vụ): chỉ nhóm có hàng loại đó (kèm nhóm cha,
  /// nhóm đang chọn). Trước đây vẫn hiện mọi nhóm, bấm vào ra danh sách trống.
  /// Chỉ lọc khi đã có đủ danh mục trên máy ([_localCatalog]); danh mục lớn thì giữ nguyên.
  List<PosCatalogItem> get _chipCategories {
    final type = _typeFilter;
    final catalog = _localCatalog;
    if (type == null || catalog == null) return _categories;
    final keep = <String>{
      for (final p in catalog)
        if (p.productType == type && (p.categoryId ?? '').isNotEmpty) p.categoryId!,
      if (_categoryFilter != null) _categoryFilter!,
    };
    final byId = {for (final c in _categories) c.id: c};
    for (final id in keep.toList()) {
      var parent = byId[id]?.parentId;
      var guard = 0;
      while (parent != null && guard++ < 20 && keep.add(parent)) {
        parent = byId[parent]?.parentId;
      }
    }
    return _categories.where((c) => keep.contains(c.id)).toList();
  }

  List<PosProduct>? _localCatalog;

  bool get _canFilterLocally =>
      _localCatalog != null &&
      _searchCtrl.text.trim().isEmpty &&
      !_includeInactive &&
      _stockoutFilter == PosStockoutFilter.all &&
      !_useStockoutCustom;

  void _captureLocalCatalogIfComplete() {
    if (_searchCtrl.text.trim().isNotEmpty) return;
    if (_typeFilter != null) return;
    if (_categoryFilter != null ||
        _brandFilter != null ||
        _locationFilter != null ||
        _supplierFilter != null) return;
    if (_stockFilter != PosStockFilter.all) return;
    if (_stockoutFilter != PosStockoutFilter.all || _useStockoutCustom) return;
    if (_directSaleFilter != null) return;
    if (_createdTimeFilter.preset != PosKiotTimePreset.allTime ||
        _createdTimeFilter.isCustom) return;
    if (_total > _pageSize) {
      _localCatalog = null;
      return;
    }
    _localCatalog = List<PosProduct>.of(_items);
  }

  List<PosProduct> _sortLocal(List<PosProduct> list) {
    int dir(int c) => _sortDesc ? -c : c;
    if (_sortBy == PosProductSortBy.menu) {
      final cats = {for (final c in _categories) c.id: c};
      return posSortProductsByMenu(list, cats);
    }
    list.sort((a, b) {
      final primary = switch (_sortBy) {
        PosProductSortBy.code =>
          dir(a.productCode.toLowerCase().compareTo(b.productCode.toLowerCase())),
        PosProductSortBy.price => dir(a.basePrice.compareTo(b.basePrice)),
        PosProductSortBy.stock => dir(a.onHandQty.compareTo(b.onHandQty)),
        PosProductSortBy.name =>
          dir(a.name.toLowerCase().compareTo(b.name.toLowerCase())),
        _ => dir((a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
            .compareTo(b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))),
      };
      if (primary != 0) return primary;
      if (a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
      return 0;
    });
    return list;
  }

  void _applyLocalFilters() {
    var list = List<PosProduct>.of(_localCatalog!);
    if (_typeFilter != null) {
      list = list.where((p) => p.productType == _typeFilter).toList();
    }
    if (_categoryFilter != null) {
      // Giống server (categoryIncludeChildren=true): chọn nhóm cha thì có cả hàng của nhóm con.
      final ids = posCategoryWithDescendants(_categories, _categoryFilter!);
      list = list.where((p) => ids.contains(p.categoryId)).toList();
    }
    if (_brandFilter != null) {
      list = list.where((p) => p.brandId == _brandFilter).toList();
    }
    if (_locationFilter != null) {
      list = list.where((p) => p.storageLocationId == _locationFilter).toList();
    }
    if (_supplierFilter != null) {
      list = list.where((p) => p.supplierId == _supplierFilter).toList();
    }
    if (_directSaleFilter != null) {
      list = list.where((p) => p.isDirectSale == _directSaleFilter).toList();
    }
    if (!_includeInactive) {
      list = list.where((p) => p.isActive).toList();
    }
    final from = _createdTimeFilter.from;
    final to = _createdTimeFilter.to;
    if (from != null) {
      list = list
          .where((p) => p.createdAt != null && !p.createdAt!.isBefore(from))
          .toList();
    }
    if (to != null) {
      list = list
          .where((p) => p.createdAt != null && !p.createdAt!.isAfter(to))
          .toList();
    }
    switch (_stockFilter) {
      case PosStockFilter.outOfStock:
        list = list
            .where((p) => p.tracksStock && p.onHandQty <= 0)
            .toList();
      case PosStockFilter.belowMin:
        list = list
            .where((p) =>
                p.tracksStock &&
                p.minStockQty > 0 &&
                p.onHandQty > 0 &&
                p.onHandQty <= p.minStockQty)
            .toList();
      case PosStockFilter.aboveMax:
        list = list
            .where((p) =>
                p.tracksStock &&
                p.maxStockQty > 0 &&
                p.onHandQty > p.maxStockQty)
            .toList();
      case PosStockFilter.all:
        break;
    }
    _items = _sortLocal(list);
    _total = _items.length;
    _page = 1;
    _totalPages = 1;
    _totalOnHand = _items.fold(0.0, (a, b) => a + b.onHandQty);
  }

  Future<void> _reloadProducts({bool forceNetwork = false}) async {
    if (!forceNetwork && _canFilterLocally) {
      _applyLocalFilters();
      _dropMissingDetail();
      if (mounted) setState(() {});
      return;
    }
    await _loadProducts(page: 1);
    _dropMissingDetail();
    if (mounted) setState(() {});
  }

  void _dropMissingDetail() {
    final cur = _detailProduct;
    if (!_md || cur == null || _detailHandle.isDirty()) return;
    if (_items.any((x) => x.id == cur.id)) return;
    _detailProduct = null;
    _detailTemplate = null;
    _detailSeq++;
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await Future.wait([_loadCatalogs(), _loadProducts()]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadCatalogs() async {
    final results = await Future.wait([
      _api.getPosProductCategories(),
      _api.getPosProductBrands(),
      _api.getPosStorageLocations(),
      _api.getPosSuppliers(),
    ]);
    if (!mounted) return;
    if (results[0]['isSuccess'] == true && results[0]['data'] is List) {
      _categories = (results[0]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[1]['isSuccess'] == true && results[1]['data'] is List) {
      _brands = (results[1]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[2]['isSuccess'] == true && results[2]['data'] is List) {
      _locations = (results[2]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[3]['isSuccess'] == true && results[3]['data'] is List) {
      _suppliers = (results[3]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
  }

  void _onCreatedTimeFilterChanged(PosKiotTimeFilterState s) {
    setState(() => _createdTimeFilter = s);
    _reloadProducts();
  }

  Future<void> _loadProducts({int? page, bool append = false}) async {
    if (page != null) _page = page;
    if (append) {
      if (_loadingMore || _page > _totalPages) return;
      _loadingMore = true;
    }
    final res = await _api.getPosProducts(
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      categoryId: _categoryFilter,
      brandId: _brandFilter,
      storageLocationId: _locationFilter,
      supplierId: _supplierFilter,
      productType: _typeFilterParam,
      isDirectSale: _directSaleFilter,
      stockFilter: _stockFilter,
      stockoutFilter: _useStockoutCustom
          ? PosStockoutFilter.all
          : _stockoutFilter,
      sortBy: _sortBy,
      sortDesc: _sortDesc,
      includeInactive: _includeInactive,
      createdFrom: _createdTimeFilter.from,
      createdTo: _createdTimeFilter.to,
      page: _page,
      pageSize: _pageSize,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = res['data'] as Map<String, dynamic>;
      final list = data['items'] as List? ?? [];
      _localCatalog = null;
      final parsed = list
          .map((e) => PosProduct.fromJson(e as Map<String, dynamic>))
          .toList();
      if (_useStockoutCustom && _stockoutBefore != null) {
        final before = _stockoutBefore!;
        parsed.removeWhere((p) =>
            p.estimatedStockoutDate == null ||
            p.estimatedStockoutDate!.isAfter(before));
      }
      if (append) {
        final seen = {for (final p in _items) p.id};
        for (final p in parsed) {
          if (seen.add(p.id)) _items.add(p);
        }
      } else {
        _items = parsed;
      }
      _total = (data['total'] as num?)?.toInt() ?? _items.length;
      _totalPages = (_total / _pageSize).ceil().clamp(1, 9999);
      final summary = data['summary'] as Map<String, dynamic>?;
      _totalOnHand = (summary?['totalOnHandQty'] as num?)?.toDouble() ??
          _items.fold(0.0, (a, b) => a + b.onHandQty);
      _captureLocalCatalogIfComplete();
      _prefetchVariantsForPage();
    } else if (mounted) {
      NotificationOverlayManager().showError(
        title: 'Không tải được hàng hóa',
        message: res['message']?.toString() ?? 'Vui lòng thử lại sau',
      );
    }
    _loadingMore = false;
  }

  void _onProductListScroll() {
    if (!_listScroll.hasClients) return;
    final pos = _listScroll.position;
    if (pos.maxScrollExtent <= 0) return;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      _loadMoreProducts();
    }
  }

  Future<void> _loadMoreProducts() async {
    if (_loading || _loadingMore) return;
    if (_page >= _totalPages) return;
    await _loadProducts(page: _page + 1, append: true);
    if (mounted) setState(() {});
  }

  Future<void> _prefetchVariantsForPage() async {
    for (final p in _items) {
      if (p.variantCount > 0 &&
          !_variantsByProductId.containsKey(p.id) &&
          !_variantsLoadingIds.contains(p.id)) {
        await _loadVariantsForProduct(p);
      }
    }
  }

  void _setUnitView(PosProduct p, String? variantId) {
    setState(() {
      _unitViewVariantIdByProductId[p.id] = variantId;
      _selectedVariantId = variantId;
    });
  }

  Future<void> _openCreate(PosProductType type) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canCreate('PosProducts')) return;
    if (_md) {
      if (_detailHandle.isDirty() && !await confirmDiscardUnsavedChanges(context)) return;
      if (!mounted) return;
      setState(() {
        _detailProduct = null;
        _detailTemplate = null;
        _detailNewType = type;
        _detailSeq++;
        _detailHandle.isDirty = () => false;
      });
      return;
    }
    final saved = await PosProductEditorPage.open(
      context,
      productType: type,
    );
    if (saved == true) {
      await Future.wait([_loadCatalogs(), _loadProducts(page: 1)]);
      if (mounted) setState(() {});
    }
  }

  void _toggleExpand(PosProduct p) {
    final next = _expandedProductId == p.id ? null : p.id;
    setState(() {
      _expandedProductId = next;
      if (next == null) _selectedVariantId = null;
    });
    if (next != null) {
      _variantsByProductId.remove(p.id);
      _loadVariantsForProduct(p);
    }
  }

  void _selectVariant(PosProduct p, PosProductVariant? v) {
    setState(() {
      if (v == null) {
        _selectedVariantId = null;
      } else {
        _expandedProductId = p.id;
        _selectedVariantId = v.id;
      }
    });
    if (v != null && !_variantsByProductId.containsKey(p.id)) {
      _loadVariantsForProduct(p);
    }
  }

  Future<void> _loadVariantsForProduct(PosProduct p, {bool force = false}) async {
    if (!force &&
        (_variantsByProductId.containsKey(p.id) ||
            _variantsLoadingIds.contains(p.id))) {
      return;
    }
    setState(() => _variantsLoadingIds.add(p.id));
    final res = await _api.getPosProductVariants(p.id);
    if (!mounted) return;
    setState(() {
      _variantsLoadingIds.remove(p.id);
      if (res['isSuccess'] == true && res['data'] is List) {
        _variantsByProductId[p.id] = (res['data'] as List)
            .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
            .toList();
      } else {
        _variantsByProductId[p.id] = [];
      }
    });
  }

  Future<void> _addSameTypeProduct(PosProduct p) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canEdit('PosProducts')) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Bạn không có quyền sửa hàng hóa'),
      );
      return;
    }
    final saved = await PosProductEditorPage.open(
      context,
      productType: p.productType,
      product: p,
      openUnitSetup: true,
      unitSetupAddMore: true,
    );
    if (!mounted) return;
    if (saved == true) {
      _variantsByProductId.remove(p.id);
      await _loadProducts();
      if (mounted) {
        setState(() {
          _expandedProductId = p.id;
        });
        await _loadVariantsForProduct(p);
      }
    }
  }

  Future<void> _copyProduct(PosProduct p) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canCreate('PosProducts')) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Bạn không có quyền thêm hàng hóa'),
      );
      return;
    }

    PosProduct source = p;
    final detail = await _api.getPosProduct(p.id);
    if (detail['isSuccess'] == true && detail['data'] is Map) {
      source = PosProduct.fromJson(detail['data'] as Map<String, dynamic>);
    }

    final saved = await PosProductEditorPage.open(
      context,
      productType: source.productType,
      templateProduct: source,
    );
    if (!mounted) return;
    if (saved == true) {
      await _loadProducts(page: 1);
      setState(() {});
    }
  }

  Future<void> _deleteProduct(PosProduct p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa hàng hóa')),
        content: Text(tr('Xóa «${p.name}»?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.deletePosProduct(p.id);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() {
        _items.removeWhere((x) => x.id == p.id);
        _selectedIds.remove(p.id);
        if (_expandedProductId == p.id) _expandedProductId = null;
        if (_total > 0) _total -= 1;
      });
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: tr('Đã xóa hàng hóa'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      await _loadProducts();
      if (mounted) setState(() {});
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ?? 'Không thể xóa',
      );
    }
  }

  Future<void> _printLabel(PosProduct p) async {
    if (p.allowDecimalQty) {
      final kind = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.scale_outlined),
                title: Text(tr('Cân & in tem theo khối lượng')),
                subtitle: Text(tr('Mỗi gói một tem: khối lượng, thành tiền, HSD')),
                onTap: () => Navigator.pop(ctx, 'scale'),
              ),
              ListTile(
                leading: const Icon(Icons.qr_code),
                title: Text(tr('Tem mã vạch thường')),
                onTap: () => Navigator.pop(ctx, 'plain'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || kind == null) return;
      if (kind == 'scale') {
        await showPosScaleLabelDialog(context, product: p);
        return;
      }
    }
    await showPosBarcodeLabelDialog(context, [p]);
  }

  Future<void> _openEdit(PosProduct p) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canEdit('PosProducts')) return;
    final saved = await PosProductEditorPage.open(
      context,
      productType: p.productType,
      product: p,
    );
    if (saved == true) {
      _variantsByProductId.remove(p.id);
      await _loadProducts();
      if (mounted) {
        setState(() {
          if (_expandedProductId == p.id) {
            _loadVariantsForProduct(p);
          }
        });
      }
    }
  }

  Future<void> _openEditVariant(PosProduct p, PosProductVariant v) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canEdit('PosProducts')) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Bạn không có quyền sửa hàng hóa'),
      );
      return;
    }
    final saved = await PosProductEditorPage.openVariantUnitSetup(
      context,
      product: p,
      variant: v,
    );
    if (!mounted) return;
    if (saved == true) {
      _variantsByProductId.remove(p.id);
      await _loadProducts();
      if (mounted) {
        setState(() {
          _expandedProductId = p.id;
          _selectedVariantId = v.id;
        });
        await _loadVariantsForProduct(p);
      }
    }
  }

  Future<void> _toggleFavorite(PosProduct p, bool next) async {
    await _api.togglePosProductFavorite(p.id, next);
    await _loadProducts();
    if (mounted) setState(() {});
  }

  Future<void> _quickEditPrice(PosProduct p) async {
    final ctrl = TextEditingController(
        text: tr(NumberFormat('#,###', 'vi_VN').format(p.basePrice.round())));
    final val = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Sửa giá bán — ${p.name}')),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          inputFormatters: [ThousandSeparatorFormatter()],
          decoration: PosTheme.inputDecoration(label: 'Giá bán'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, parseFormattedNumber(ctrl.text)?.toDouble()),
            style: PosTheme.filledButtonStyle,
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (val == null) return;
    final res = await _api.patchPosProductQuick(p.id, basePrice: val);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      await _loadProducts();
      setState(() {});
    }
  }

  Future<void> _quickEditStock(PosProduct p) async {
    // Giữ phần lẻ (hàng cân kg) + chọn sẵn để gõ đè.
    final init = formatViQty(p.onHandQty);
    final ctrl = TextEditingController(text: init)
      ..selection = TextSelection(baseOffset: 0, extentOffset: init.length);
    final val = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Sửa tồn kho — ${p.name}')),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: PosTheme.inputDecoration(label: 'Tồn kho'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, parseViDecimal(ctrl.text)),
            style: PosTheme.filledButtonStyle,
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (val == null) return;
    final res = await _api.patchPosProductQuick(p.id, onHandQty: val);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      await _loadProducts();
      setState(() {});
      ScreenRefreshNotifier.refreshPosAfterStockChange();
    }
  }

  Future<void> _refreshExpandedVariants() async {
    final id = _expandedProductId;
    if (id == null) return;
    final p = _items.cast<PosProduct?>().firstWhere(
          (x) => x?.id == id,
          orElse: () => null,
        );
    if (p != null) {
      _variantsByProductId.remove(p.id);
      await _loadVariantsForProduct(p, force: true);
    }
  }

  Future<void> _quickEditVariantPrice(PosProduct p, PosProductVariant v) async {
    final ctrl = TextEditingController(
        text: tr(NumberFormat('#,###', 'vi_VN').format(v.basePrice.round())));
    final val = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Sửa giá bán — ${v.name}')),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          inputFormatters: [ThousandSeparatorFormatter()],
          decoration: PosTheme.inputDecoration(label: 'Giá bán'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, parseFormattedNumber(ctrl.text)?.toDouble()),
            style: PosTheme.filledButtonStyle,
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (val == null) return;
    final res = await _api.patchPosProductVariantQuick(p.id, v.id, basePrice: val);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      await _loadProducts();
      await _refreshExpandedVariants();
      if (mounted) setState(() {});
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ?? 'Không thể cập nhật giá',
      );
    }
  }

  Future<void> _quickEditVariantStock(PosProduct p, PosProductVariant v) async {
    final init = formatViQty(v.onHandQty);
    final ctrl = TextEditingController(text: init)
      ..selection = TextSelection(baseOffset: 0, extentOffset: init.length);
    final val = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Sửa tồn kho — ${v.name}')),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: PosTheme.inputDecoration(label: 'Tồn kho'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, parseViDecimal(ctrl.text)),
            style: PosTheme.filledButtonStyle,
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (val == null) return;
    final res = await _api.patchPosProductVariantQuick(p.id, v.id, onHandQty: val);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      await _loadProducts();
      await _refreshExpandedVariants();
      if (mounted) setState(() {});
      ScreenRefreshNotifier.refreshPosAfterStockChange();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ?? 'Không thể cập nhật tồn',
      );
    }
  }

  Future<void> _deleteVariant(PosProduct p, PosProductVariant v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa hàng cùng loại')),
        content: Text(tr('Xóa «${v.name}» (${v.skuCode})?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.deletePosProductVariant(p.id, v.id);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      if (_selectedVariantId == v.id) _selectedVariantId = null;
      setState(() {
        final list = _variantsByProductId[p.id];
        if (list != null) {
          _variantsByProductId[p.id] =
              list.where((x) => x.id != v.id).toList();
        }
      });
      await _loadProducts();
      _variantsByProductId.remove(p.id);
      await _loadVariantsForProduct(p, force: true);
      if (mounted) setState(() {});
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: tr('Đã xóa hàng cùng loại'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ?? 'Không thể xóa',
      );
    }
  }

  Future<void> _exportExcel(PermissionProvider perm) async {
    if (!perm.canExport('PosProducts')) return;
    setState(() => _isExporting = true);
    try {
      final res = await _api.exportPosProductsExcel(
        productType: _typeFilter,
        all: true,
      );
      if (res['isSuccess'] == true) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          'hang_hoa_pos_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        NotificationOverlayManager().showSuccess(
            title: 'Xuất file',
            message: tr(
                'Đã xuất đủ danh sách (kể cả ngừng KD) — mỗi loại một sheet'));
      } else if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Xuất Excel thất bại',
          message: res['message']?.toString() ?? 'Vui lòng thử lại',
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _openAiMenuImport() async {
    final created = await showPosAiMenuImport(context, _api);
    if (created && mounted) await _reloadProducts(forceNetwork: true);
  }

  Future<void> _importExcel(PermissionProvider perm,
      {PosProductType? forceProductType}) async {
    if (!perm.canCreate('PosProducts')) return;
    final fileResult = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      // .xls (Excel 97-2003) máy chủ không đọc được — nhận .xlsx hoặc .csv.
      allowedExtensions: ['xlsx', 'csv'],
      withData: true,
    );
    if (fileResult == null || fileResult.files.isEmpty) return;
    final file = fileResult.files.first;
    if (file.name.toLowerCase().endsWith('.xls')) {
      NotificationOverlayManager().showError(
        title: tr('Chưa đọc được file .xls'),
        message: tr('Mở file bằng Excel, chọn Lưu thành (Save As) dạng .xlsx rồi chọn lại.'),
      );
      return;
    }
    if (file.bytes == null) return;
    final res = await _api.importPosProductsExcelFile(
      file.bytes!,
      file.name,
      forceProductType: forceProductType,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'] as Map<String, dynamic>?;
      List<String> strList(String key) =>
          ((data?[key] as List?) ?? const []).map((e) => '$e').toList();
      final rowErrors = strList('errors');
      // «warnings» gộp sheet bị bỏ, lỗi sheet Combo / BienThe / DonVi, cảnh báo ép loại và tồn kho.
      // Trước đây comboErrors không hiện ở đâu nên combo lỗi mà người dùng không biết vì sao.
      final warnings = strList('warnings');
      final extraWarn = warnings.isEmpty
          ? [...strList('comboErrors'), ...strList('variantErrors'), ...strList('unitErrors')]
          : warnings;

      final parts = <String>[
        '${tr('Tạo mới')}: ${data?['created'] ?? 0}',
        '${tr('Cập nhật')}: ${data?['updated'] ?? 0}',
      ];
      if ((data?['renamed'] ?? 0) != 0) parts.add('${tr('Đổi mã')}: ${data?['renamed']}');
      final byType = (data?['byType'] as List?) ?? const [];
      final typeText = byType
          .map((e) => '${(e as Map)['name']} ${e['count']}')
          .join(' · ');
      if ((data?['comboLinesApplied'] ?? 0) != 0) {
        parts.add('${tr('Combo')}: ${data?['comboLinesApplied']}');
      }
      if ((data?['variantsApplied'] ?? 0) != 0) {
        parts.add('${tr('Biến thể')}: ${data?['variantsApplied']}');
      }
      if ((data?['unitsApplied'] ?? 0) != 0) {
        parts.add('${tr('Đơn vị')}: ${data?['unitsApplied']}');
      }
      NotificationOverlayManager().showSuccess(
        title: 'Import thành công',
        message: parts.join(', ') + (typeText.isEmpty ? '' : '\n$typeText'),
      );
      if (rowErrors.isNotEmpty || extraWarn.isNotEmpty) {
        await _showImportReport(rowErrors, extraWarn, typeText);
      }
      await _loadAll();
      setState(() {});
    } else {
      NotificationOverlayManager().showError(
        title: 'Import lỗi',
        message: tr((res['message'] ?? 'Không nhập được file').toString()),
      );
    }
  }

  /// Danh sách lỗi dòng + cảnh báo sheet sau khi nhập. Thông báo nổi bị cắt chữ nên phải mở hộp thoại,
  /// không thì người dùng không bao giờ thấy «sheet X bị bỏ» hay «không tìm thấy mã combo».
  Future<void> _showImportReport(
      List<String> rowErrors, List<String> warnings, String typeText) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Kết quả nhập Excel')),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (typeText.isNotEmpty) ...[
                  Text(tr('Đã nhập theo loại'),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  SelectableText(typeText),
                  const SizedBox(height: 12),
                ],
                if (warnings.isNotEmpty) ...[
                  Text(tr('Cảnh báo (${warnings.length})'),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  SelectableText(warnings.map((e) => '• $e').join('\n')),
                  const SizedBox(height: 12),
                ],
                if (rowErrors.isNotEmpty) ...[
                  Text(tr('${rowErrors.length} dòng không nhập được'),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  SelectableText(
                      rowErrors.take(200).map((e) => '• $e').join('\n') +
                          (rowErrors.length > 200 ? '\n…' : '')),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đóng')),
          ),
        ],
      ),
    );
  }

  /// type = null → mẫu đủ loại (1 sheet có cột «Loại hàng» + sheet Combo / BienThe / DonVi).
  Future<void> _downloadProductTemplate(PosProductType? type) async {
    final res = await _api.exportPosProductsExcelTemplate(type);
    if (res['isSuccess'] != true || res['data'] == null) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr((res['message'] ?? 'Không tải được mẫu').toString()),
      );
      return;
    }
    final bytes = Uint8List.fromList(List<int>.from(res['data']));
    final slug = switch (type) {
      PosProductType.service => 'dich_vu',
      PosProductType.combo => 'combo',
      PosProductType.material => 'nvl',
      PosProductType.topping => 'topping',
      PosProductType.goods => 'hang_hoa',
      null => 'du_loai',
    };
    await file_saver.saveFileBytes(
      bytes,
      'mau_${slug}_pos.xlsx',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    );
    NotificationOverlayManager().showSuccess(
      title: 'Mẫu Excel',
      message: tr(type == null
          ? 'Đã tải mẫu đủ loại (có cột Loại hàng, sheet Combo / BienThe / DonVi)'
          : 'Đã tải mẫu ${posProductTypeLabel(type)}'),
    );
  }

  Future<void> _openTypeHub(
    PermissionProvider perm, {
    required String title,
    bool showCreate = true,
    bool showImport = true,
    bool showTemplate = true,
  }) async {
    final pick = await showPosProductTypeHub(
      context,
      title: title,
      showCreate: showCreate,
      showImport: showImport && perm.canCreate('PosProducts'),
      showTemplate: showTemplate && perm.canCreate('PosProducts'),
      // Nhập theo loại ÉP mọi dòng trong file thành loại đã chọn — phải nói rõ trước khi chọn.
      importWarning: showCreate
          ? null
          : 'Nhập Excel ở đây sẽ ĐỔI MỌI DÒNG trong file thành loại bạn chọn. '
              'File có nhiều loại thì dùng «Nhập Excel (giữ cột Loại hàng)».',
    );
    if (pick == null || !mounted) return;
    switch (pick.action) {
      case PosProductTypePickAction.create:
        await _openCreate(pick.type);
      case PosProductTypePickAction.importExcel:
        await _importExcel(perm, forceProductType: pick.type);
      case PosProductTypePickAction.downloadTemplate:
        await _downloadProductTemplate(pick.type);
    }
  }

  /// Chọn nhiều hàng → đổi nhóm một lần (trước đây phải mở từng món).
  Future<void> _batchChangeCategory() async {
    if (_selectedIds.isEmpty) return;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canEdit('PosProducts')) {
      NotificationOverlayManager().showError(
        title: 'Không có quyền',
        message: 'Cần quyền Sửa hàng hóa để đổi nhóm hàng',
      );
      return;
    }
    final picked = await showDialog<_BulkCategoryChoice>(
      context: context,
      builder: (ctx) => _BulkCategoryDialog(
        categories: _categories,
        count: _selectedIds.length,
        onCreate: (name) async {
          final res = await _api.createPosProductCategory(name);
          if (res['isSuccess'] != true) {
            NotificationOverlayManager().showError(
              title: 'Không tạo được nhóm',
              message: res['message']?.toString() ?? 'Vui lòng thử lại',
            );
            return null;
          }
          await _loadCatalogs();
          final data = res['data'];
          final id = data is Map ? data['id']?.toString() : null;
          return id == null
              ? null
              : _categories.where((c) => c.id == id).firstOrNull ??
                  PosCatalogItem(id: id, name: name);
        },
      ),
    );
    if (picked == null || !mounted) return;
    final ids = _selectedIds.toList();
    final res = await _api.bulkChangePosProductCategory(ids, picked.categoryId);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final n = (res['data'] is Map ? (res['data']['updated'] as num?)?.toInt() : null) ?? ids.length;
      NotificationOverlayManager().showSuccess(
        title: 'Đã đổi nhóm hàng',
        message: tr('$n hàng → ${picked.label}'),
      );
      setState(() => _selectedIds.clear());
      await _reloadProducts(forceNetwork: true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không đổi được nhóm hàng',
        message: res['message']?.toString() ?? 'Vui lòng thử lại',
      );
    }
  }

  Future<void> _batchPrintLabels() async {
    if (_selectedIds.isEmpty) return;
    final products = _items.where((p) => _selectedIds.contains(p.id)).toList();
    await showPosBarcodeLabelDialog(context, products);
  }

  Future<void> _scanSearch() async {
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    _searchCtrl.text = code;
    await _loadProducts(page: 1);
    if (!mounted) return;
    if (_items.isEmpty) {
      final pick = await lookupOrPickPosProduct(context, _api, code);
      if (pick != null && mounted) await _loadProducts(page: 1);
    }
    if (mounted) setState(() {});
  }

  Future<void> _addCategory() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Thêm nhóm hàng')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: PosTheme.inputDecoration(label: 'Tên nhóm'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            style: PosTheme.filledButtonStyle,
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty) return;
    final res = await _api.createPosProductCategory(
      name,
      parentId: _categoryFilter,
    );
    if (res['isSuccess'] == true) {
      await _loadCatalogs();
      if (mounted) setState(() {});
    }
  }

  Future<void> _manageCatalog(PosCatalogKind kind) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canEdit = perm.canEdit('PosProducts');
    final canDelete = perm.canDelete('PosProducts');
    if (!canEdit && !canDelete) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Bạn không có quyền quản lý danh mục'),
      );
      return;
    }

    List<PosCatalogItem> items;
    switch (kind) {
      case PosCatalogKind.category:
        items = _categories;
      case PosCatalogKind.brand:
        items = _brands;
      case PosCatalogKind.location:
        items = _locations;
      case PosCatalogKind.supplier:
        items = _suppliers;
    }

    await showPosCatalogManageDialog(
      context: context,
      api: _api,
      kind: kind,
      items: items,
      categoriesForParent: _categories,
      canEdit: canEdit,
      canDelete: canDelete,
      onRefresh: () async {
        final prevCategory = _categoryFilter;
        final prevBrand = _brandFilter;
        final prevLocation = _locationFilter;
        final prevSupplier = _supplierFilter;
        await _loadCatalogs();
        if (!mounted) return _categories;
        setState(() {
          if (prevCategory != null &&
              !_categories.any((c) => c.id == prevCategory)) {
            _categoryFilter = null;
          }
          if (prevBrand != null && !_brands.any((c) => c.id == prevBrand)) {
            _brandFilter = null;
          }
          if (prevLocation != null &&
              !_locations.any((c) => c.id == prevLocation)) {
            _locationFilter = null;
          }
          if (prevSupplier != null &&
              !_suppliers.any((c) => c.id == prevSupplier)) {
            _supplierFilter = null;
          }
        });
        await _reloadProducts();
        return switch (kind) {
          PosCatalogKind.category => _categories,
          PosCatalogKind.brand => _brands,
          PosCatalogKind.location => _locations,
          PosCatalogKind.supplier => _suppliers,
        };
      },
    );
  }


  void _onCreateType(String type) {
    final t = switch (type) {
      'goods' => PosProductType.goods,
      'service' => PosProductType.service,
      'combo' => PosProductType.combo,
      'material' => PosProductType.material,
      'topping' => PosProductType.topping,
      _ => null,
    };
    if (t != null) _openCreate(t);
  }

  void _showColumnPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('Hiển thị cột')),
          content: SizedBox(
            width: 320,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: PosProductTableColumn.values
                    .where((c) => c.canToggle)
                    .map((c) => CheckboxListTile(
                          dense: true,
                          activeColor: PosTheme.kiotBlue,
                          title: Text(tr(c.label), style: const TextStyle(fontSize: 13)),
                          value: _visibleColumns.contains(c),
                          onChanged: (v) {
                            setDlg(() {
                              if (v == true) {
                                _visibleColumns.add(c);
                              } else {
                                _visibleColumns.remove(c);
                              }
                            });
                            setState(() {});
                            savePosProductVisibleColumns(_visibleColumns);
                          },
                        ))
                    .toList(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setState(() => _visibleColumns = defaultPosProductVisibleColumns());
                savePosProductVisibleColumns(_visibleColumns);
                Navigator.pop(ctx);
              },
              child: Text(tr('Mặc định')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
              child: Text(tr('Xong')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final wide = Responsive.preferTableListLayout(context) && Responsive.isDesktop(context);
    final mobile = posUseMobileList(context);
    _md = mobile && MediaQuery.sizeOf(context).width >= 1000;
    final inHub = PosHubScope.of(context);

    return Scaffold(
      backgroundColor: SboxColors.page,
      // Màn chia đôi: nút tạo nằm trên thanh đầu (nút nổi che dòng tổng và nút Lưu của form).
      floatingActionButton: mobile && !_md && perm.canCreate('PosProducts')
          ? PosMobileFab(
              onPressed: () => _openTypeHub(
                perm,
                title: 'Tạo hoặc nhập theo loại',
              ),
            )
          : null,
      body: posMobileSafeBody(
        context,
        Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!inHub) const PosModuleToolbar(activeModule: 'PosProducts'),
          if (mobile)
            PosMobileKiotHeader(
              title: 'Hàng hóa',
              onSearch: () => _focusSearch(),
              onFilter: inHub ? null : () => _openMobileFilters(perm),
              onSort: inHub ? null : _showSortSheet,
              onMore: () => _showMobileMoreMenu(perm),
              moreOpensMenu: true,
              onRefresh: inHub ? null : () => _reloadProducts(forceNetwork: true),
              activeFilterCount: _activeMobileFilterCount,
              filterChips: null,
              trailing: _md && perm.canCreate('PosProducts')
                  ? [
                      FilledButton.icon(
                        onPressed: () => _openTypeHub(perm, title: 'Tạo hoặc nhập theo loại'),
                        style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
                        icon: const Icon(Icons.add_rounded, size: 20),
                        label: Text(tr('Thêm hàng')),
                      ),
                      const SizedBox(width: 4),
                    ]
                  : null,
            )
          else
            _buildMainToolbar(perm, wide),
          if (_selectedIds.isNotEmpty) _buildSelectionBar(),
          PosProductTypeFilterBar(
            value: _typeFilter,
            showFnbTypes: _fnbTypes,
            onChanged: (v) async {
              setState(() => _typeFilter = v);
              await _reloadProducts();
            },
          ),
          // Nhóm hàng luôn hiện trên điện thoại / máy POS — trước chỉ có trong ⋯ → Bộ lọc
          // (mở Hàng hóa trong POS thì header không có nút lọc), coi như không có bộ lọc nhóm.
          if (mobile && _categories.isNotEmpty)
            PosCategoryChipBar(
              categories: _chipCategories,
              value: _categoryFilter,
              onChanged: (v) => _setAndReload(() => _categoryFilter = v),
            ),
          const Divider(height: 1, color: PosTheme.border),
          // Salon / gym chủ yếu bán dịch vụ — «Tổng tồn 0» chỉ gây rối khi chưa có hàng tồn.
          if (_showsMobileStockSummary) _buildMobileStockSummary(),
          Expanded(
            child: _loading
                ? LoadingWidget(message: tr('Đang tải hàng hóa…'))
                : _md
                    // Màn ngang rộng dạng mobile (C20): danh sách trái · sửa / xem hàng bên phải như T1.
                    ? PosMasterDetailLayout(
                        prefsKey: 'products',
                        initialFraction: 0.4,
                        minMasterWidth: 400,
                        minDetailWidth: 520,
                        master: Column(
                          children: [
                            Expanded(child: _buildContent(perm, wide)),
                            _buildPagination(),
                          ],
                        ),
                        detail: _buildDetailPane(perm),
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Column(
                              children: [
                                Expanded(child: _buildContent(perm, wide)),
                                _buildPagination(),
                              ],
                            ),
                          ),
                        ],
                      ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _buildMainToolbar(PermissionProvider perm, bool wide) {
    final mobile = posUseMobileList(context);
    return Material(
      color: mobile ? Colors.white : SboxColors.page,
      elevation: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(mobile ? 12 : 24, mobile ? 12 : 16, mobile ? 12 : 24, 12),
        decoration: mobile
            ? const BoxDecoration(border: Border(bottom: BorderSide(color: PosTheme.border)))
            : null,
        child: mobile
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: tr('Bộ lọc'),
                        onPressed: () => _openMobileFilters(perm),
                        icon: const Icon(Icons.filter_list),
                      ),
                      Expanded(
                        child: Text(tr('Hàng hóa'),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: PosTheme.textPrimary,
                          ),
                        ),
                      ),
                      PopupMenuButton<String>(
                        onSelected: (v) {
                          if (v == 'refresh') {
                            _loadAll();
                          } else if (v == 'columns') {
                            _showColumnPicker();
                          } else if (v == 'scan') {
                            _scanSearch();
                          } else if (v == 'export' && perm.canExport('PosProducts')) {
                            _exportExcel(perm);
                          } else if (v == 'import' && perm.canCreate('PosProducts')) {
                            _importExcel(perm);
                          } else if (v == 'import_typed' &&
                              perm.canCreate('PosProducts')) {
                            _openTypeHub(
                              perm,
                              title: 'Nhập Excel ép 1 loại',
                              showCreate: false,
                            );
                          } else if (v == 'template_all' &&
                              perm.canCreate('PosProducts')) {
                            // ignore: discarded_futures
                            _downloadProductTemplate(null);
                          } else if (v == 'sample_menu' &&
                              perm.canCreate('PosProducts')) {
                            // ignore: discarded_futures
                            () async {
                              final created = await showPosSampleCatalogPicker(
                                context,
                                _api,
                                categories: _categories,
                              );
                              if (created != null && mounted) {
                                await _reloadProducts(forceNetwork: true);
                              }
                            }();
                          } else if (v == 'ai_menu' &&
                              perm.canCreate('PosProducts')) {
                            // ignore: discarded_futures
                            _openAiMenuImport();
                          } else if (v == 'create_hub' &&
                              perm.canCreate('PosProducts')) {
                            _openTypeHub(perm, title: 'Tạo hoặc nhập theo loại');
                          } else if (v == 'promotions') {
                            Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => const PosPromotionsScreen()));
                          } else if (v == 'scale_label') {
                            // ignore: discarded_futures
                            showPosScaleLabelDialog(context);
                          } else if (v == 'reorder') {
                            Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => const PosReorderSuggestionsScreen()));
                          } else if (v == 'price_lists') {
                            Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => PosHubScope.pushed(child: const PosPriceListsScreen())));
                          } else if (v == 'topping_groups') {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const PosToppingGroupsScreen(),
                              ),
                            );
                          } else if (v.startsWith('create_') &&
                              perm.canCreate('PosProducts')) {
                            _onCreateType(v.replaceFirst('create_', ''));
                          }
                        },
                        itemBuilder: (_) => [
                          if (perm.canCreate('PosProducts')) ...[
                            PopupMenuItem(
                                value: 'sample_menu',
                                child: Text(tr('Thêm từ menu / catalog mẫu'))),
                            PopupMenuItem(
                                value: 'ai_menu',
                                child: Text(tr('Quét ảnh menu bằng AI'))),
                            PopupMenuItem(
                                value: 'create_hub',
                                child: Text(tr('Tạo / nhập theo loại'))),
                          ],
                          PopupMenuItem(
                              value: 'price_lists',
                              child: Text(tr('Bảng giá (giá sỉ / VIP / theo kỳ)'))),
                          if (perm.canView('PosPromotions'))
                          PopupMenuItem(
                              value: 'promotions',
                              child: Text(tr('Khuyến mãi (giờ vàng, mua X tặng Y…)'))),
                          if (perm.canEdit('PosProducts'))
                          PopupMenuItem(
                              value: 'scale_label',
                              child: Text(tr('Cân & in tem hàng cân'))),
                          if (perm.canView('PosReportStock'))
                          PopupMenuItem(
                              value: 'reorder',
                              child: Text(tr('Hàng cần nhập thêm'))),
                          if (_fnbTypes)
                          PopupMenuItem(
                              value: 'topping_groups',
                              child: Text(tr('Nhóm topping'))),
                          PopupMenuItem(
                              value: 'columns', child: Text(tr('Hiển thị cột'))),
                          PopupMenuItem(
                              value: 'scan', child: Text(tr('Quét mã vạch'))),
                          if (perm.canExport('PosProducts'))
                            PopupMenuItem(
                                value: 'export', child: Text(tr('Xuất file'))),
                          if (perm.canCreate('PosProducts')) ...[
                            PopupMenuItem(
                                value: 'import',
                                child: Text(tr('Nhập Excel (giữ cột Loại hàng)'))),
                            PopupMenuItem(
                                value: 'template_all',
                                child: Text(tr('Tải mẫu Excel đủ loại'))),
                            PopupMenuItem(
                                value: 'import_typed',
                                child: Text(tr('Nhập Excel ép 1 loại / tải mẫu 1 loại'))),
                          ],
                          PopupMenuItem(
                              value: 'refresh', child: Text(tr('Làm mới'))),
                        ],
                        icon: const Icon(Icons.more_vert),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      hintText: tr('Theo mã, tên hàng'),
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: PosBarcodeScanIcon(
                        controller: _searchCtrl,
                        iconSize: 20,
                        onScanned: (_) {
                          // ignore: discarded_futures
                          _reloadProducts();
                        },
                      ),
                      filled: true,
                      fillColor: (SboxColors.posApp ? SboxColors.page : Color(0xFFF5F7FA)),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onSubmitted: (_) => _reloadProducts(),
                  ),
                  if (perm.canCreate('PosProducts')) ...[
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: () => _openTypeHub(
                        perm,
                        title: 'Tạo hoặc nhập theo loại',
                      ),
                      icon: const Icon(Icons.add, size: 18),
                      style: FilledButton.styleFrom(
                        backgroundColor: PosTheme.kiotBlue,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      label: Text(tr('Tạo mới')),
                    ),
                  ],
                ],
              )
            : LayoutBuilder(builder: (_, c) => _buildDesktopFilterBar(perm, c.maxWidth)),
      ),
    );
  }

  Future<void> _setAndReload(VoidCallback fn) async {
    setState(fn);
    await _reloadProducts();
  }

  /// Desktop: một hàng như HRM — tìm kiếm · bộ lọc chính · nút thao tác (không còn cột lọc trái).
  Widget _buildDesktopFilterBar(PermissionProvider perm, double width) {
    // Màn 1280 (Sunmi T1) có menu trái: NCC và Thương hiệu nằm trong «Bộ lọc khác»
    // để bộ lọc gọn một hàng; đang lọc theo ô nào thì ô đó vẫn hiện.
    final roomy = width >= 1100;
    final canCreate = perm.canCreate('PosProducts');
    final advanced = _activeMobileFilterCount -
        [_categoryFilter, _brandFilter, _supplierFilter].where((x) => x != null).length -
        (_stockFilter != PosStockFilter.all ? 1 : 0);
    return SboxFilterBar(
      searchHint: 'Theo mã, tên hàng',
      searchController: _searchCtrl,
      onSearch: _onSearchChanged,
      filters: [
        PosPickChip(
          label: 'Nhóm hàng',
          value: _categoryFilter,
          options: {
            for (final (c, depth) in posCategoriesInMenuOrder(_categories))
              c.id: depth > 0 ? '${'  ' * depth}› ${c.name}' : c.name,
          },
          onChanged: (v) => _setAndReload(() => _categoryFilter = v),
        ),
        SboxFilterChip<PosProductSortBy>(
          label: 'Sắp xếp',
          value: _sortBy,
          options: {
            for (final o in _sortOptions) o: _sortLabel(o),
          },
          onChanged: (v) => _setAndReload(() => _applySort(v)),
        ),
        SboxFilterChip<PosStockFilter>(
          label: 'Tồn kho',
          value: _stockFilter,
          options: const {
            PosStockFilter.all: 'Tất cả',
            PosStockFilter.belowMin: 'Dưới định mức',
            PosStockFilter.outOfStock: 'Hết hàng',
            PosStockFilter.aboveMax: 'Vượt định mức',
          },
          onChanged: (v) => _setAndReload(() => _stockFilter = v),
        ),
        if (_suppliers.isNotEmpty && (roomy || _supplierFilter != null))
          PosPickChip(
            label: 'NCC',
            value: _supplierFilter,
            options: {for (final c in _suppliers) c.id: c.name},
            onChanged: (v) => _setAndReload(() => _supplierFilter = v),
          ),
        if (_brands.isNotEmpty && (roomy || _brandFilter != null))
          PosPickChip(
            label: 'Thương hiệu',
            value: _brandFilter,
            options: {for (final c in _brands) c.id: c.name},
            onChanged: (v) => _setAndReload(() => _brandFilter = v),
          ),
        InkWell(
          borderRadius: SboxRadius.mdAll,
          onTap: () => _openMobileFilters(perm),
          child: PosChipFrame(
            label: '',
            value: advanced > 0 ? 'Bộ lọc khác ($advanced)' : 'Bộ lọc khác',
            icon: Icons.tune_rounded,
            active: advanced > 0,
          ),
        ),
      ],
      actions: [
        if (canCreate)
          SboxButton(
            label: 'Tạo mới',
            icon: Icons.add,
            onPressed: () => _openTypeHub(perm, title: 'Tạo hoặc nhập theo loại'),
          ),
        if (perm.canExport('PosProducts'))
          SboxButton.secondary(
            label: 'Xuất file',
            icon: Icons.download_outlined,
            loading: _isExporting,
            onPressed: _isExporting ? null : () => _exportExcel(perm),
          ),
        PopupMenuButton<String>(
          tooltip: tr('Thêm thao tác'),
          onSelected: (v) => _runMoreAction(v, perm),
          itemBuilder: (_) => [
            for (final (gi, g) in _moreActionGroups(perm, mobile: false).indexed) ...[
              if (gi > 0) const PopupMenuDivider(),
              for (final (value, icon, text) in g.$2) _menuItem(value, icon, text),
            ],
          ],
          child: const PosChipFrame(label: '', value: 'Thêm', icon: Icons.more_horiz),
        ),
      ],
    );
  }

  /// Mọi chức năng phụ của màn Hàng hóa — dùng chung menu «Thêm» máy lớn và bảng ⋯ điện thoại.
  /// Trước điện thoại phải bấm ⋯ → «Thêm chức năng» mới tới bảng, mà bảng chỉ có 4 mục
  /// (thiếu nhập Excel, bảng giá, khuyến mãi, quản lý nhóm hàng / NCC…).
  List<(String, List<(String, IconData, String)>)> _moreActionGroups(
    PermissionProvider perm, {
    required bool mobile,
  }) {
    final canCreate = perm.canCreate('PosProducts');
    final canManage = perm.canEdit('PosProducts') || perm.canDelete('PosProducts');
    final inHub = PosHubScope.of(context);
    final filterLabel = _activeMobileFilterCount > 0 ? 'Bộ lọc ($_activeMobileFilterCount)' : 'Bộ lọc';
    return [
      if (mobile)
        ('Xem', [
          ('filter', Icons.filter_list, filterLabel),
          ('sort', Icons.import_export, 'Sắp xếp'),
          ('refresh', Icons.sync, inHub ? 'Làm mới' : 'Đồng bộ'),
        ]),
      if (canCreate)
        ('Thêm / nhập hàng', [
          if (mobile) ('create', Icons.add_box_outlined, 'Tạo / nhập theo loại'),
          ('sample_menu', Icons.restaurant_menu, 'Thêm từ catalog mẫu'),
          ('import', Icons.table_view_outlined, 'Nhập Excel (giữ cột Loại hàng)'),
          ('template_all', Icons.download_outlined, 'Tải mẫu Excel đủ loại'),
          ('import_typed', Icons.upload_file, 'Nhập Excel ép 1 loại / tải mẫu 1 loại'),
          ('ai_menu', Icons.auto_awesome_outlined, 'Quét ảnh menu bằng AI'),
        ]),
      ('Giá & kho', [
        ('price_lists', Icons.price_change_outlined, 'Bảng giá (giá sỉ / VIP / theo kỳ)'),
        if (perm.canView('PosPromotions'))
          ('promotions', Icons.local_offer_outlined, 'Khuyến mãi (giờ vàng, mua X tặng Y…)'),
        if (perm.canEdit('PosProducts'))
          ('scale_label', Icons.scale_outlined, 'Cân & in tem hàng cân'),
        if (perm.canEdit('PosProducts'))
          ('opening_stock', Icons.inventory_outlined, 'Nhập tồn đầu kỳ từ Excel'),
        if (perm.canView('PosReportStock'))
          ('reorder', Icons.production_quantity_limits, 'Hàng cần nhập thêm'),
        if (_fnbTypes) ('topping_groups', Icons.local_cafe_outlined, 'Nhóm topping'),
      ]),
      if (canManage)
        ('Danh mục', [
          ('m_category', Icons.folder_outlined, 'Quản lý nhóm hàng'),
          ('m_supplier', Icons.local_shipping_outlined, 'Quản lý nhà cung cấp'),
          ('m_brand', Icons.sell_outlined, 'Quản lý thương hiệu'),
          ('m_location', Icons.place_outlined, 'Quản lý vị trí'),
        ]),
      ('Công cụ', [
        if (!mobile) ('columns', Icons.view_column_outlined, 'Hiển thị cột'),
        ('scan', Icons.qr_code_scanner, 'Quét mã vạch'),
        if (mobile && perm.canExport('PosProducts'))
          ('export', Icons.download_outlined, 'Xuất file Excel'),
      ]),
    ];
  }

  Future<void> _runMoreAction(String v, PermissionProvider perm) async {
    switch (v) {
      case 'filter':
        _openMobileFilters(perm);
      case 'sort':
        _showSortSheet();
      case 'refresh':
        if (PosHubScope.of(context)) {
          await _reloadProducts();
        } else {
          await _loadAll();
        }
      case 'create':
        _openTypeHub(perm, title: 'Tạo hoặc nhập theo loại');
      case 'export':
        if (!_isExporting) _exportExcel(perm);
      case 'sample_menu':
        final created = await showPosSampleCatalogPicker(context, _api, categories: _categories);
        if (created != null && mounted) await _reloadProducts(forceNetwork: true);
      case 'import_typed':
        _openTypeHub(perm, title: 'Nhập Excel ép 1 loại', showCreate: false);
      case 'import':
        _importExcel(perm);
      case 'template_all':
        await _downloadProductTemplate(null);
      case 'ai_menu':
        _openAiMenuImport();
      case 'topping_groups':
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PosToppingGroupsScreen()));
      case 'price_lists':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PosHubScope.pushed(child: const PosPriceListsScreen())));
      case 'columns':
        _showColumnPicker();
      case 'scan':
        _scanSearch();
      case 'promotions':
        await Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const PosPromotionsScreen()));
      case 'scale_label':
        await showPosScaleLabelDialog(context);
      case 'opening_stock':
        if (!perm.canEdit('PosProducts')) return;
        if (await showPosOpeningStockImportDialog(context) && mounted) {
          await _reloadProducts(forceNetwork: true);
        }
      case 'reorder':
        await Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PosReorderSuggestionsScreen()));
      case 'm_category':
        _manageCatalog(PosCatalogKind.category);
      case 'm_supplier':
        _manageCatalog(PosCatalogKind.supplier);
      case 'm_brand':
        _manageCatalog(PosCatalogKind.brand);
      case 'm_location':
        _manageCatalog(PosCatalogKind.location);
    }
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String text) => PopupMenuItem(
        value: value,
        child: Row(children: [
          Icon(icon, size: 18, color: SboxColors.slate500),
          const SizedBox(width: 10),
          Text(tr(text)),
        ]),
      );

  Timer? _searchDebounce;

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () => _reloadProducts());
  }

  Widget _buildSelectionBar() {
    return Material(
      color: PosTheme.kiotBlueLight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Text(tr('Đã chọn ${_selectedIds.length}'),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() => _selectedIds.clear()),
              child: Text(tr('Bỏ chọn')),
            ),
            const SizedBox(width: 8),
            if (Provider.of<PermissionProvider>(context, listen: false).canEdit('PosProducts')) ...[
              OutlinedButton.icon(
                onPressed: _batchChangeCategory,
                icon: const Icon(Icons.drive_file_move_outline, size: 18),
                label: Text(tr('Đổi nhóm hàng')),
              ),
              const SizedBox(width: 8),
            ],
            FilledButton.icon(
              onPressed: _batchPrintLabels,
              icon: const Icon(Icons.qr_code, size: 18),
              label: Text(tr('In tem mã vạch')),
              style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
            ),
          ],
        ),
      ),
    );
  }

  int get _activeMobileFilterCount {
    var n = 0;
    if (_categoryFilter != null) n++;
    if (_stockFilter != PosStockFilter.all) n++;
    if (_stockoutFilter != PosStockoutFilter.all) n++;
    if (_brandFilter != null) n++;
    return n;
  }

  void _focusSearch() {
    // Mở dialog tìm nhanh
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tìm hàng hoá')),
        content: TextField(
          controller: _searchCtrl,
          autofocus: true,
          decoration: InputDecoration(hintText: tr('Mã, tên hàng…')),
          onSubmitted: (_) {
            Navigator.pop(ctx);
            _reloadProducts();
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              _reloadProducts();
            },
            child: Text(tr('Tìm')),
          ),
        ],
      ),
    );
  }

  static const _sortOptions = [
    PosProductSortBy.menu,
    PosProductSortBy.name,
    PosProductSortBy.createdAt,
    PosProductSortBy.price,
    PosProductSortBy.stock,
    PosProductSortBy.code,
  ];

  String _sortLabel(PosProductSortBy s) => switch (s) {
        PosProductSortBy.menu => 'Theo thực đơn',
        PosProductSortBy.name => 'Tên hàng (A → Z)',
        PosProductSortBy.createdAt => 'Mới thêm gần đây',
        PosProductSortBy.price => 'Giá bán (cao → thấp)',
        PosProductSortBy.stock => 'Tồn kho (nhiều → ít)',
        PosProductSortBy.code => 'Mã hàng',
      };

  /// Chiều mặc định theo từng kiểu (trước đây giữ `_sortDesc = true` nên «Tên hàng» ra Z → A).
  void _applySort(PosProductSortBy s) {
    _sortBy = s;
    _sortDesc = switch (s) {
      PosProductSortBy.createdAt ||
      PosProductSortBy.price ||
      PosProductSortBy.stock =>
        true,
      _ => false,
    };
  }

  void _showSortSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final o in _sortOptions)
              ListTile(
                title: Text(tr(_sortLabel(o))),
                subtitle: o == PosProductSortBy.menu
                    ? Text(tr('Nhóm trước, món trong nhóm sau — như màn bán hàng'))
                    : null,
                trailing: _sortBy == o
                    ? Icon(Icons.check, color: PosTheme.kiotBlue)
                    : null,
                onTap: () async {
                  setState(() => _applySort(o));
                  Navigator.pop(ctx);
                  await _reloadProducts();
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showMobileMoreMenu(PermissionProvider perm) {
    final groups = _moreActionGroups(perm, mobile: true);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        // Cuộn được: trên V2s đủ mục thì mục cuối bị cắt ở đáy màn hình.
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.85),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (gi, g) in groups.indexed) ...[
                  if (gi > 0) const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                    child: Text(
                      tr(g.$1),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: SboxColors.slate500,
                      ),
                    ),
                  ),
                  for (final (value, icon, text) in g.$2)
                    ListTile(
                      dense: true,
                      leading: Icon(icon),
                      title: Text(tr(text)),
                      onTap: () {
                        Navigator.pop(ctx);
                        unawaited(_runMoreAction(value, perm));
                      },
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool get _showsMobileStockSummary =>
      posUseMobileList(context) &&
      !PosHubScope.of(context) &&
      !_mixedStockUnits &&
      !((_sellProfile?.usesSessionPackages ?? false) && _totalOnHand == 0);

  /// Hàng đang hiện có nhiều ĐVT (Ly, Phần, Lon…) — cộng tồn ra một số vô nghĩa («Tồn: 886»)
  /// nên không hiện tổng tồn, chỉ đếm số mặt hàng.
  bool get _mixedStockUnits {
    final units = <String>{};
    for (final p in _items) {
      if (p.onHandQty == 0) continue;
      units.add(p.baseUnitName.trim().toLowerCase());
      if (units.length > 1) return true;
    }
    return false;
  }

  Widget _buildMobileStockSummary() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Row(
        children: [
          Text(tr('Tổng tồn'),
              style: TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          const Spacer(),
          Text(
            tr(_moneyFmt.format(_totalOnHand)),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Future<void> _resetMobileFilters() async {
    setState(() {
      _categoryFilter = null;
      _brandFilter = null;
      _locationFilter = null;
      _supplierFilter = null;
      _typeFilter = null;
      _stockFilter = PosStockFilter.all;
      _stockoutFilter = PosStockoutFilter.all;
      _directSaleFilter = null;
      _includeInactive = false;
    });
    await _reloadProducts();
  }

  void _openMobileFilters(PermissionProvider perm) {
    showPosMobileFilterSheet(
      context,
      title: 'Bộ lọc',
      onReset: _resetMobileFilters,
      onApply: () => _reloadProducts(),
      child: PosProductFilterSidebar(
          categories: _categories,
          brands: _brands,
          locations: _locations,
          suppliers: _suppliers,
          categoryId: _categoryFilter,
          brandId: _brandFilter,
          locationId: _locationFilter,
          supplierId: _supplierFilter,
          productType: _typeFilter,
          stockFilter: _stockFilter,
          stockoutFilter: _stockoutFilter,
          directSaleFilter: _directSaleFilter,
          includeInactive: _includeInactive,
          createdTimeFilter: _createdTimeFilter,
          useStockoutCustom: _useStockoutCustom,
          stockoutBefore: _stockoutBefore,
          onCategoryChanged: (v) async {
            setState(() => _categoryFilter = v);
            await _reloadProducts();
          },
          onBrandChanged: (v) async {
            setState(() => _brandFilter = v);
            await _reloadProducts();
          },
          onLocationChanged: (v) async {
            setState(() => _locationFilter = v);
            await _reloadProducts();
          },
          onSupplierChanged: (v) async {
            setState(() => _supplierFilter = v);
            await _reloadProducts();
          },
          onProductTypeChanged: (v) async {
            setState(() => _typeFilter = v);
            await _reloadProducts();
          },
          onStockFilterChanged: (v) async {
            setState(() => _stockFilter = v);
            await _reloadProducts();
          },
          onStockoutFilterChanged: (v) async {
            setState(() => _stockoutFilter = v);
            await _reloadProducts();
          },
          onDirectSaleFilterChanged: (v) async {
            setState(() => _directSaleFilter = v);
            await _reloadProducts();
          },
          onIncludeInactiveChanged: (v) async {
            setState(() => _includeInactive = v);
            await _reloadProducts();
          },
          onCreatedTimeFilterChanged: _onCreatedTimeFilterChanged,
          onStockoutCustomChanged: (v) async {
            setState(() => _useStockoutCustom = v);
            await _reloadProducts();
          },
          onStockoutBeforeChanged: (d) async {
            setState(() => _stockoutBefore = d);
            await _reloadProducts();
          },
          onCreateCategory:
              perm.canCreate('PosProducts') ? _addCategory : null,
          onManageCategory: (perm.canEdit('PosProducts') ||
                  perm.canDelete('PosProducts'))
              ? () => _manageCatalog(PosCatalogKind.category)
              : null,
          onManageSupplier: (perm.canEdit('PosProducts') ||
                  perm.canDelete('PosProducts'))
              ? () => _manageCatalog(PosCatalogKind.supplier)
              : null,
          onManageLocation: (perm.canEdit('PosProducts') ||
                  perm.canDelete('PosProducts'))
              ? () => _manageCatalog(PosCatalogKind.location)
              : null,
          onManageBrand: (perm.canEdit('PosProducts') ||
                  perm.canDelete('PosProducts'))
              ? () => _manageCatalog(PosCatalogKind.brand)
              : null,
        ),
    );
  }

  Widget _buildContent(PermissionProvider perm, bool wide) {
    if (_items.isEmpty) {
      // Đang lọc loại / tìm kiếm mà không ra gì: trước đây vẫn báo «Chưa có hàng hóa» (tab Combo trống
      // trong khi cửa hàng có 8 mặt hàng).
      final emptyTypeTitle = switch (_typeFilter) {
        PosProductType.goods => 'Chưa có hàng hóa',
        PosProductType.service => 'Chưa có dịch vụ',
        PosProductType.combo => 'Chưa có combo',
        PosProductType.material => 'Chưa có nguyên vật liệu',
        PosProductType.topping => 'Chưa có topping',
        null => null,
      };
      if (emptyTypeTitle != null || _searchCtrl.text.trim().isNotEmpty) {
        return EmptyState(
          icon: Icons.search_off_rounded,
          title: emptyTypeTitle != null && _searchCtrl.text.trim().isEmpty
              ? emptyTypeTitle
              : 'Không có hàng phù hợp',
          description: 'Đổi bộ lọc hoặc từ khóa tìm kiếm',
        );
      }
      return EmptyState(
        icon: Icons.inventory_2_outlined,
        title: 'Chưa có hàng hóa',
        description: perm.canCreate('PosProducts')
            ? (_fnbTypes
                ? 'Nhấn «Thêm hàng» để thêm hàng hóa, dịch vụ, combo, NVL hoặc topping'
                : 'Nhấn «Thêm hàng» để thêm hàng hóa, dịch vụ hoặc combo')
            : null,
      );
    }

    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Số mặt hàng · tồn kho đã có ở chân trang — không lặp lại phía trên bảng.
          Expanded(
            child: Material(
              color: Colors.white,
              child: PosProductDataTable(
                items: _items,
                moneyFmt: _moneyFmt,
                dateFmt: _dateFmt,
                sortBy: _sortBy,
                sortDesc: _sortDesc,
                visibleColumns: _visibleColumns,
                expandedProductId: _expandedProductId,
                selectedVariantId: _selectedVariantId,
                onSelectVariant: _selectVariant,
                onSort: (col, desc) async {
                  setState(() {
                    _sortBy = col;
                    _sortDesc = desc;
                  });
                  await _reloadProducts();
                },
                onToggleExpand: _toggleExpand,
                onEdit: _openEdit,
                onEditVariant: _openEditVariant,
                onCopy: _copyProduct,
                onDelete: _deleteProduct,
                onPrintLabel: _printLabel,
                onExpansionChanged: () async {
                  final id = _expandedProductId;
                  if (id != null) _variantsByProductId.remove(id);
                  await _loadProducts();
                  if (mounted) {
                    setState(() {});
                    if (id != null) {
                      final p = _items.cast<PosProduct?>().firstWhere(
                            (x) => x?.id == id,
                            orElse: () => null,
                          );
                      if (p != null) await _loadVariantsForProduct(p);
                    }
                  }
                },
                onToggleFavorite: _toggleFavorite,
                selectedIds: _selectedIds,
                onToggleSelect: (p, v) => setState(() {
                  if (v) {
                    _selectedIds.add(p.id);
                  } else {
                    _selectedIds.remove(p.id);
                  }
                }),
                onToggleSelectAll: (all) => setState(() {
                  if (all) {
                    _selectedIds.addAll(_items.map((p) => p.id));
                  } else {
                    _selectedIds.clear();
                  }
                }),
                canEdit: perm.canEdit('PosProducts'),
                onQuickPrice:
                    perm.canEdit('PosProducts') ? _quickEditPrice : null,
                onQuickStock:
                    perm.canEdit('PosProducts') ? _quickEditStock : null,
                onQuickVariantPrice: perm.canEdit('PosProducts')
                    ? _quickEditVariantPrice
                    : null,
                onQuickVariantStock: perm.canEdit('PosProducts')
                    ? _quickEditVariantStock
                    : null,
                onDeleteVariant:
                    perm.canEdit('PosProducts') ? _deleteVariant : null,
                variantsByProductId: _variantsByProductId,
                variantsLoadingIds: _variantsLoadingIds,
                unitViewVariantIdByProductId: _unitViewVariantIdByProductId,
                onUnitViewChanged: _setUnitView,
                onAddSameType: perm.canEdit('PosProducts')
                    ? _addSameTypeProduct
                    : null,
              ),
            ),
          ),
        ],
      );
    }

    return ListView.separated(
      controller: _listScroll,
      padding: Responsive.fabListInsets(
        context,
        base: const EdgeInsets.only(bottom: 8),
        enabled: perm.canCreate('PosProducts'),
      ),
      itemCount: _items.length + (_loadingMore ? 1 : 0),
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 70),
      itemBuilder: (context, i) {
        if (i >= _items.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final p = _items[i];
        final row = _buildKiotMobileProductRow(p, perm);
        return _md && _detailProduct?.id == p.id ? KeyedSubtree(key: _detailRowKey, child: row) : row;
      },
    );
  }

  Future<void> _showMobileProductActions(PosProduct p, PermissionProvider perm) async {
    final variants = _variantsByProductId[p.id] ?? [];
    final unitViewId = _unitViewVariantIdByProductId[p.id];
    final activeView = resolveUnitView(p, variants, unitViewId);
    final canEdit = perm.canEdit('PosProducts');
    final canCreate = perm.canCreate('PosProducts');

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        // Co theo số thao tác (trước dùng tỉ lệ cố định 42–52% màn → thừa khoảng trắng dưới
        // 4 dòng); màn thấp quá thì cuộn trong giới hạn 90% chiều cao.
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: (p.imageUrl ?? '').isEmpty ? null : () => _showImagePreview(p),
                      child: PosProductImage(
                        productId: p.id,
                        imageUrl: p.imageUrl,
                        idFallback: false,
                        updatedAt: p.updatedAt,
                        size: 44,
                        borderRadius: 8,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr(p.name),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(tr('${activeView.displayCode} · ${_moneyFmt.format(activeView.basePrice)} đ'),
                            style: const TextStyle(
                              fontSize: 13,
                              color: PosTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.visibility_outlined),
                title: Text(tr('Xem chi tiết')),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PosProductDetailScreen(product: p),
                    ),
                  );
                },
              ),
              if (p.showsWarehouseStock && BranchSession.instance.branches.length > 1)
                ListTile(
                  leading: const Icon(Icons.store_outlined),
                  title: Text(tr('Tồn theo chi nhánh')),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showBranchStock(p);
                  },
                ),
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: Text(tr(switch (p.productType) {
                    PosProductType.service => 'Sửa dịch vụ',
                    PosProductType.combo => 'Sửa combo',
                    _ => 'Sửa hàng hóa',
                  })),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openEdit(p);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.print_outlined),
                title: Text(tr('In nhãn mã vạch')),
                onTap: () {
                  Navigator.pop(ctx);
                  _printLabel(p);
                },
              ),
              if (canCreate || canEdit)
                ListTile(
                  leading: const Icon(Icons.more_horiz),
                  title: Text(tr('Thao tác khác')),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showMobileProductMoreActions(p, perm);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showMobileProductMoreActions(
      PosProduct p, PermissionProvider perm) async {
    final canEdit = perm.canEdit('PosProducts');
    final canCreate = perm.canCreate('PosProducts');
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canCreate)
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: Text(tr('Sao chép hàng hóa')),
                onTap: () {
                  Navigator.pop(ctx);
                  _copyProduct(p);
                },
              ),
            if (canEdit)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: Text(tr('Xóa hàng hóa'), style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteProduct(p);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Bấm ảnh nhỏ ở danh sách: xem ảnh lớn.
  Future<void> _showImagePreview(PosProduct p) {
    // Vuông, vừa chiều cao màn (T1 ngang chỉ ~630dp) — chừa thanh tiêu đề.
    final screen = MediaQuery.sizeOf(context);
    // Vuông, vừa cả chiều cao (máy ngang) lẫn chiều rộng (điện thoại dọc như C20).
    final side = [screen.height - 160, screen.width - 112, 560.0]
        .reduce((a, b) => a < b ? a : b)
        .clamp(200.0, 560.0);
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
              child: Row(children: [
                Expanded(
                  child: Text(tr(p.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: tr('Đóng'),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: InteractiveViewer(
              maxScale: 4,
              child: PosProductImage(
                productId: p.id,
                imageUrl: p.imageUrl,
                idFallback: false,
                updatedAt: p.updatedAt,
                size: side,
                borderRadius: 0,
                fit: BoxFit.contain,
              ),
            ),
            ),
          ],
        ),
      ),
    );
  }

  /// Bấm nhãn tồn ở danh sách: tồn mặt hàng ở từng chi nhánh.
  Future<void> _showBranchStock(PosProduct p) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tồn theo chi nhánh · ${p.name}')),
        content: SizedBox(
          width: 420,
          child: FutureBuilder<Map<String, dynamic>>(
            future: _api.getBranchStockMatrix(p.id),
            builder: (_, snap) {
              if (!snap.hasData) {
                return const SizedBox(
                    height: 80, child: Center(child: CircularProgressIndicator()));
              }
              final data = snap.data!['data'];
              final rows = data is Map ? (data['branches'] as List? ?? const []) : const [];
              if (rows.isEmpty) {
                return Text(tr(
                    'Cửa hàng chưa chia chi nhánh — tồn chung: ${_moneyFmt.format(p.onHandQty)}'));
              }
              final total = rows.fold<num>(0, (a, b) => a + ((b as Map)['qty'] as num? ?? 0));
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final b in rows.cast<Map>())
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                          b['isHeadquarter'] == true
                              ? Icons.home_work_outlined
                              : Icons.store_outlined,
                          color: PosTheme.kiotBlue),
                      title: Text(tr('${b['name']}${b['isHeadquarter'] == true ? ' (trụ sở)' : ''}')),
                      trailing: Text(
                        _moneyFmt.format(b['qty'] as num? ?? 0),
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: (b['qty'] as num? ?? 0) <= 0
                              ? SboxColors.danger
                              : PosTheme.textPrimary,
                        ),
                      ),
                    ),
                  const Divider(),
                  Row(children: [
                    Expanded(
                      child: Text(tr('Tổng'),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    Text(_moneyFmt.format(total),
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  ]),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
        ],
      ),
    );
  }

  // ── Màn chia đôi (C20 ngang): hàng đang xem / sửa ở cột phải ──
  bool _md = false;
  PosProduct? _detailProduct;

  /// «Lưu & sao chép»: form mới điền sẵn từ hàng vừa lưu.
  PosProduct? _detailTemplate;

  /// «Tạo mới»: form thêm hàng loại này.
  PosProductType? _detailNewType;
  int _detailSeq = 0;
  final _detailHandle = PosProductEditorHandle();

  Future<void> _selectDetail(PosProduct p) async {
    if (_detailProduct?.id == p.id && _detailTemplate == null) return;
    if (_detailHandle.isDirty() && !await confirmDiscardUnsavedChanges(context)) return;
    if (!mounted) return;
    setState(() {
      _detailProduct = p;
      _detailTemplate = null;
      _detailNewType = null;
      _detailSeq++;
      _detailHandle.isDirty = () => false;
    });
  }

  void _closeDetail() {
    setState(() {
      _detailProduct = null;
      _detailTemplate = null;
      _detailNewType = null;
      _detailSeq++;
      _detailHandle.isDirty = () => false;
    });
  }

  Future<void> _onDetailSaved(String? id, {required bool copy}) async {
    PosProduct? saved;
    if (id != null) {
      final res = await _api.getPosProduct(id);
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is Map) {
        saved = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
      }
    }
    final idx = saved == null ? -1 : _items.indexWhere((x) => x.id == saved!.id);
    if (idx >= 0 && _detailNewType == null) {
      _items[idx] = saved!;
      _localCatalog = null;
    } else {
      await _loadProducts(page: 1);
      if (!mounted) return;
    }
    if (_detailNewType != null) await _loadCatalogs();
    if (!mounted) return;
    setState(() {
      _detailHandle.isDirty = () => false;
      _detailNewType = null;
      if (copy && saved != null) {
        _detailProduct = null;
        _detailTemplate = saved;
      } else {
        _detailProduct = saved ?? _detailProduct;
        _detailTemplate = null;
      }
      _detailSeq++;
    });
    if (!copy && saved != null) _revealDetailRow(saved.id);
  }

  /// Dòng đang xem ở cột phải — để cuộn tới sau khi lưu.
  final _detailRowKey = GlobalKey();

  /// Cuộn danh sách tới hàng [id] (dòng chưa dựng thì nhảy ước lượng trước rồi canh lại).
  void _revealDetailRow(String id) {
    final i = _items.indexWhere((x) => x.id == id);
    if (i < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _detailRowKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 250));
        return;
      }
      if (!_listScroll.hasClients) return;
      final pos = _listScroll.position;
      _listScroll.jumpTo((i * 64.0).clamp(0, pos.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _detailRowKey.currentContext;
        if (mounted && c != null) {
          Scrollable.ensureVisible(c, alignment: 0.3, duration: const Duration(milliseconds: 200));
        }
      });
    });
  }

  Widget _buildDetailPane(PermissionProvider perm) {
    final p = _detailProduct;
    final tpl = _detailTemplate;
    final newType = _detailNewType;
    if (p == null && tpl == null && newType == null) {
      return const ColoredBox(
        color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF0F2F5)),
        child: EmptyState(
          icon: Icons.touch_app_outlined,
          title: 'Chọn hàng hóa bên trái',
          description:
              'Chi tiết hiện ở đây — sửa xong bấm «Lưu» hoặc «Lưu & sao chép» để tạo hàng tương tự',
        ),
      );
    }
    if (p != null && !perm.canEdit('PosProducts')) {
      return PosProductDetailScreen(key: ValueKey('view-${p.id}-$_detailSeq'), product: p);
    }
    return PosProductEditorPage(
      key: ValueKey('edit-${p?.id ?? 'new'}-$_detailSeq'),
      productType: (p ?? tpl)?.productType ?? newType!,
      product: p,
      templateProduct: tpl,
      embedded: true,
      handle: _detailHandle,
      onSaved: (id, {required copy}) {
        _onDetailSaved(id, copy: copy);
      },
      onClose: _closeDetail,
    );
  }

  Widget _buildKiotMobileProductRow(PosProduct p, PermissionProvider perm) {
    final variants = _variantsByProductId[p.id] ?? [];
    final unitViews = buildPosProductUnitViews(p, variants);
    final unitViewId = _unitViewVariantIdByProductId[p.id];
    final activeView = resolveUnitView(p, variants, unitViewId);
    final stockUnit = activeView.label.isNotEmpty
        ? activeView.label
        : p.baseUnitName;
    final stockQty = p.productType == PosProductType.combo
        ? (p.sellableQty ?? activeView.onHandQty)
        : activeView.onHandQty;

    return PosMobileProductRow(
      name: p.name,
      code: activeView.displayCode,
      priceText: _moneyFmt.format(activeView.basePrice),
      stockText: !p.showsWarehouseStock
          ? (p.sessionPackLabel ?? '')
          : stockQty <= 0
              ? 'Hết hàng'
              : p.productType == PosProductType.combo
                  ? 'Bán ${_moneyFmt.format(stockQty)}'
                  : 'Tồn ${_moneyFmt.format(stockQty)} $stockUnit',
      // Hàng có tồn: nhãn màu, bấm xem tồn từng chi nhánh (cửa hàng nhiều chi nhánh).
      stockPill: p.showsWarehouseStock,
      stockOut: p.showsWarehouseStock && stockQty <= 0,
      onStockTap: p.showsWarehouseStock && BranchSession.instance.branches.length > 1
          ? () => _showBranchStock(p)
          : null,
      typeBadge: PosProductTypeBadge(type: p.productType, compact: true),
      // Bấm ảnh: xem ảnh lớn; bấm dòng: thao tác.
      image: GestureDetector(
        onTap: (p.imageUrl ?? '').isEmpty ? null : () => _showImagePreview(p),
        child: PosProductImage(
          productId: p.id,
          imageUrl: p.imageUrl,
          idFallback: false,
          updatedAt: p.updatedAt,
          size: 48,
          borderRadius: 8,
        ),
      ),
      // Màn chia đôi: bấm mở bên phải, giữ để xem thao tác (in tem, sao chép, xóa…).
      isSelected: _md && _detailProduct?.id == p.id,
      onTap: _md ? () => _selectDetail(p) : () => _showMobileProductActions(p, perm),
      onLongPress: _md
          ? () => _showMobileProductActions(p, perm)
          : perm.canEdit('PosProducts')
              ? () => _openEdit(p)
              : null,
    );
  }

  Widget _buildMobileProductCard(PosProduct p, PermissionProvider perm) {
    final expanded = _expandedProductId == p.id;
    final variants = _variantsByProductId[p.id] ?? [];
    final displayCount =
        variants.isNotEmpty ? variants.length : p.variantCount;
    final hasVariants = displayCount > 0;
    final loadingVariants = _variantsLoadingIds.contains(p.id);
    final unitViewId = _unitViewVariantIdByProductId[p.id];
    final unitViews = buildPosProductUnitViews(p, variants);
    final activeView = resolveUnitView(p, variants, unitViewId);
    PosProductVariant? focusVariant;
    if (activeView.variantId != null) {
      focusVariant = variants.cast<PosProductVariant?>().firstWhere(
            (v) => v?.id == activeView.variantId,
            orElse: () => null,
          );
    }

    Future<void> onExpansionChanged() async {
      final id = _expandedProductId;
      if (id != null) _variantsByProductId.remove(id);
      await _loadProducts();
      if (!mounted) return;
      setState(() {});
      if (id != null) {
        final prod = _items.cast<PosProduct?>().firstWhere(
              (x) => x?.id == id,
              orElse: () => null,
            );
        if (prod != null) await _loadVariantsForProduct(prod);
      }
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            leading: Checkbox(
              value: _selectedIds.contains(p.id),
              activeColor: PosTheme.kiotBlue,
              onChanged: (v) => setState(() {
                if (v == true) {
                  _selectedIds.add(p.id);
                } else {
                  _selectedIds.remove(p.id);
                }
              }),
            ),
            title: Text(tr(p.name), maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(hasVariants
                      ? '($displayCount) ${activeView.displayCode}'
                      : activeView.displayCode),
                  style: const TextStyle(fontSize: 11),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    PosProductTypeBadge(type: p.productType, compact: true),
                    const SizedBox(width: 6),
                    PosSellingStatusBadge(
                      isActive: p.isActive,
                      isDirectSale: p.isDirectSale,
                    ),
                  ],
                ),
                if (p.productType == PosProductType.goods && unitViews.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: PosUnitChipSelector(
                      views: unitViews,
                      selectedVariantId: unitViewId,
                      compact: true,
                      onChanged: (vid) => _setUnitView(p, vid),
                    ),
                  ),
              ],
            ),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                InkWell(
                  onTap: perm.canEdit('PosProducts')
                      ? () {
                          if (focusVariant != null) {
                            _quickEditVariantPrice(p, focusVariant);
                          } else {
                            _quickEditPrice(p);
                          }
                        }
                      : null,
                  child: Text(
                    tr(_moneyFmt.format(activeView.basePrice)),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                if (!p.showsWarehouseStock)
                  Text(tr(p.sessionPackLabel ?? (p.productType == PosProductType.combo
                      ? 'Combo không quản lý tồn kho'
                      : 'Không trừ kho')),
                    style: TextStyle(fontSize: 11, color: SboxColors.slate600),
                  )
                else if (p.productType == PosProductType.combo)
                  Text(
                    tr('Có thể bán: ${_moneyFmt.format(p.sellableQty ?? activeView.onHandQty)}'),
                    style: TextStyle(
                      fontSize: 11,
                      color: (p.sellableQty ?? activeView.onHandQty) <= 0
                          ? Colors.red
                          : SboxColors.slate500,
                    ),
                  )
                else
                  InkWell(
                    onTap: perm.canEdit('PosProducts')
                        ? () {
                            if (focusVariant != null) {
                              _quickEditVariantStock(p, focusVariant);
                            } else {
                              _quickEditStock(p);
                            }
                          }
                        : null,
                    child: Text(tr('Tồn: ${_moneyFmt.format(activeView.onHandQty)}'),
                      style: TextStyle(
                        fontSize: 11,
                        color: activeView.onHandQty <= 0
                            ? Colors.red
                            : SboxColors.slate500,
                      ),
                    ),
                  ),
              ],
            ),
            onTap: () => _toggleExpand(p),
            onLongPress: () => _openEdit(p),
          ),
          if (expanded) ...[
            if (hasVariants && loadingVariants)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: PosTheme.kiotBlue,
                    ),
                  ),
                ),
              )
            else
              PosProductExpansionPanel(
                product: p,
                focusVariant: focusVariant,
                moneyFmt: _moneyFmt,
                dateFmt: _dateFmt,
                canEdit: perm.canEdit('PosProducts'),
                canCreate: perm.canCreate('PosProducts'),
                canDelete: perm.canDelete('PosProducts'),
                onEdit: () {
                  if (focusVariant != null) {
                    _openEditVariant(p, focusVariant);
                  } else {
                    _openEdit(p);
                  }
                },
                onCopy: () => _copyProduct(p),
                onDelete: () => _deleteProduct(p),
                onPrintLabel: () => _printLabel(p),
                onChanged: onExpansionChanged,
              ),
            if (perm.canEdit('PosProducts') && hasVariants)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => _addSameTypeProduct(p),
                    icon: const Icon(Icons.add, size: 16),
                    label: Text(tr('Thêm hàng cùng loại')),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPagination() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: PosTheme.border)),
      ),
      child: Row(
        children: [
          // Đã có dòng «Tổng tồn» phía trên danh sách → chân trang chỉ đếm số mặt hàng.
          Text(tr((_sellProfile?.usesSessionPackages ?? false) && _totalOnHand == 0 ||
                  _showsMobileStockSummary ||
                  _mixedStockUnits
              ? 'Tổng: ${_moneyFmt.format(_total)} mặt hàng'
              : 'Tổng: ${_moneyFmt.format(_total)} · Tồn: ${_moneyFmt.format(_totalOnHand)}'),
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
          ),
          const Spacer(),
          if (_totalPages > 1 && !posUseMobileList(context))
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: SboxPagerNav(
                  page: _page,
                  pages: _totalPages,
                  onPage: (p) async {
                    await _loadProducts(page: p);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BulkCategoryChoice {
  const _BulkCategoryChoice(this.categoryId, this.label);
  final String? categoryId;
  final String label;
}

/// Hộp chọn nhóm đích cho «Đổi nhóm hàng»: tìm nhanh, «Chưa phân nhóm», tạo nhóm mới ngay tại chỗ.
class _BulkCategoryDialog extends StatefulWidget {
  const _BulkCategoryDialog({
    required this.categories,
    required this.count,
    required this.onCreate,
  });

  final List<PosCatalogItem> categories;
  final int count;
  final Future<PosCatalogItem?> Function(String name) onCreate;

  @override
  State<_BulkCategoryDialog> createState() => _BulkCategoryDialogState();
}

class _BulkCategoryDialogState extends State<_BulkCategoryDialog> {
  final _searchCtrl = TextEditingController();
  bool _creating = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _searchCtrl.text.trim();
    if (name.isEmpty || _creating) return;
    setState(() => _creating = true);
    final item = await widget.onCreate(name);
    if (!mounted) return;
    setState(() => _creating = false);
    if (item != null) Navigator.pop(context, _BulkCategoryChoice(item.id, item.name));
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final rows = [
      for (final (c, depth) in posCategoriesInMenuOrder(widget.categories))
        if (q.isEmpty || c.name.toLowerCase().contains(q)) (c, depth),
    ];
    final exact = widget.categories.any((c) => c.name.trim().toLowerCase() == q);
    return AlertDialog(
      title: Text(tr('Đổi nhóm hàng cho ${widget.count} hàng')),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _searchCtrl,
              autofocus: true,
              decoration: PosTheme.inputDecoration(
                label: 'Tìm hoặc gõ tên nhóm mới',
              ).copyWith(prefixIcon: const Icon(Icons.search, size: 20)),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (rows.length == 1) {
                  Navigator.pop(context, _BulkCategoryChoice(rows.first.$1.id, rows.first.$1.name));
                } else if (rows.isEmpty) {
                  _create();
                }
              },
            ),
            const SizedBox(height: 8),
            if (q.isNotEmpty && !exact)
              ListTile(
                dense: true,
                leading: _creating
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add_circle_outline),
                title: Text(tr('Tạo nhóm «${_searchCtrl.text.trim()}» và chuyển vào')),
                onTap: _creating ? null : _create,
              ),
            Expanded(
              child: ListView(
                children: [
                  if (q.isEmpty)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.layers_clear_outlined),
                      title: Text(tr('Chưa phân nhóm')),
                      onTap: () => Navigator.pop(context, _BulkCategoryChoice(null, tr('Chưa phân nhóm'))),
                    ),
                  for (final (c, depth) in rows)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.only(left: 16.0 + depth * 16, right: 16),
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(c.name),
                      onTap: () => Navigator.pop(context, _BulkCategoryChoice(c.id, c.name)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Hủy'))),
      ],
    );
  }
}
