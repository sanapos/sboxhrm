import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../notification_overlay.dart';
import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../services/pos_network_monitor.dart';
import '../../services/pos_offline_service.dart';
import '../../services/pos_product_image_cache.dart';
import '../../services/pos_sell_catalog_cache.dart';
import '../../services/signalr_service.dart';
import '../../screens/main_layout.dart' show ScreenRefreshNotifier;
import '../../utils/app_error_utils.dart';
import '../../utils/pos_category_tree.dart';
import '../../utils/pos_combo_stock.dart';
import '../../utils/pos_floor_realtime.dart';
import '../../utils/pos_local_stock.dart';
import '../../utils/pos_price_list_resolver.dart';
import '../../utils/pos_purchase_product_lookup.dart';
import '../../utils/pos_owner_password_gate.dart';
import '../../utils/pos_qty_rules.dart';
import '../../utils/pos_sell_category_layout.dart';
import '../../utils/pos_sell_stock_patch.dart';
import '../../utils/pos_sell_unit_views.dart';
import '../../utils/vn_search.dart';
import 'pos_catalog_sort_sheet.dart';
import 'pos_form_keyboard.dart';
import 'pos_h_scroll_chip_row.dart';
import 'pos_mobile_widgets.dart';
import 'pos_qty_area_dialog.dart';
import 'pos_sell_category_rail.dart';
import '../pos_barcode_scanner.dart';
import 'pos_product_image.dart';
import 'pos_still_picture.dart';
import 'pos_product_unit_view.dart';
import 'pos_theme.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
const _blue = PosTheme.kiotBlue;

/// Lưới hàng hóa bán trực tiếp — chế độ Bán thường (nhóm phía trên hoặc cột trái + lưới).
class PosSellProductGrid extends StatefulWidget {
  const PosSellProductGrid({
    super.key,
    required this.api,
    required this.onPick,
    this.onDecrement,
    this.onSetQty,
    this.onStockSynced,
    this.localStock,
    this.storeId,
    this.pageSize = 24,
    this.sellListLayout = false,
    this.cartQtyByProductId = const {},
    this.priceOverrides = const {},
    this.allowNegativeStock = false,
    this.canSortCatalog = true,
  });

  final ApiService api;
  final ValueChanged<PosPurchaseLookupPick> onPick;

  /// Vừa nhận tồn mới từ máy chủ. Gọi hàm kèm theo với một món: trả món với tồn mới, hoặc chính nó nếu không đổi.
  final ValueChanged<PosProduct Function(PosProduct p)>? onStockSynced;

  /// Hàng máy này đã lấy mà máy chủ chưa biết (đơn thu lúc mất mạng, bàn đã rời) → trừ khỏi số còn bán.
  final PosLocalStock Function()? localStock;

  /// Giảm 1 SP trong giỏ (màn chọn hàng hóa — nút −).
  final ValueChanged<PosProduct>? onDecrement;
  /// Đặt SL nháp (chạm vào số lượng trên hàng đã chọn).
  final void Function(PosProduct product, double qty, {String? areaNote})?
      onSetQty;
  /// Store hiện tại — dùng key cache catalog local.
  final String? storeId;
  final int pageSize;
  /// Mobile bán hàng: danh sách dọc kiểu KiotViet (không lưới).
  final bool sellListLayout;

  /// Hiện nút «Sắp xếp menu»: máy chủ chỉ cho quản lý / người sửa được hàng hóa đổi thứ tự món cả cửa hàng.
  final bool canSortCatalog;

  /// Số lượng đã chọn trong giỏ (theo productId) — dùng highlight + sắp xếp.
  final Map<String, double> cartQtyByProductId;
  /// Giá theo bảng giá đang chọn (khóa từ posPriceListItemKey).
  final Map<String, double> priceOverrides;
  /// Thiết lập ngành: cho phép bán khi hết hàng / tồn âm.
  final bool allowNegativeStock;

  @override
  State<PosSellProductGrid> createState() => PosSellProductGridState();
}

class PosSellProductGridState extends State<PosSellProductGrid> {
  /// Chỗ chạm gần nhất trên lưới / danh sách — điểm xuất phát hiệu ứng bay vào giỏ.
  Offset? _lastPointer;
  Offset? _flyOrigin;
  DateTime? _flyOriginAt;

  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final _gridScroll = ScrollController();
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  List<PosProduct> _allProducts = [];
  List<PosProduct> _products = [];
  List<PosCatalogItem> _categories = [];
  String? _categoryId;
  bool _loading = true;
  bool _loadingCategories = true;
  String? _loadError;
  static const _apiPageSize = 48;
  int _nextApiPage = 1;
  int _serverTotal = 0;
  bool _hasMore = true;
  bool _loadingMore = false;
  int _loadGen = 0;
  final Map<String, List<PosProductUnitView>> _unitViewsCache = {};
  /// Dấu phiên bản món lúc lưu [_unitViewsCache] — món đổi giá / ĐVT thì cache cũ bỏ.
  final Map<String, String> _unitViewsStamp = {};

  List<PosProductUnitView>? _unitViewsCached(PosProduct p) {
    final cached = _unitViewsCache[p.id];
    if (cached == null) return null;
    if (_unitViewsStamp[p.id] != posSellViewsStamp(p)) {
      _unitViewsCache.remove(p.id);
      _unitViewsStamp.remove(p.id);
      _unitViewsFullyLoaded.remove(p.id);
      return null;
    }
    return cached;
  }

  void _unitViewsPut(PosProduct p, List<PosProductUnitView> views) {
    _unitViewsCache[p.id] = views;
    _unitViewsStamp[p.id] = posSellViewsStamp(p);
  }
  final Map<String, Future<List<PosProductUnitView>>> _unitViewsLoading = {};
  final Set<String> _unitViewsFullyLoaded = {};
  /// ĐVT vừa chọn trên list mobile — tăng SL giữ đúng đơn vị, không về ĐVT mặc định.
  final Map<String, String> _listUnitKeyByProduct = {};
  Map<String, double> _lastPriceOverrides = const {};
  Timer? _searchDebounce;
  Timer? _imagePrefetchDebounce;
  bool _lockMode = false;
  final Set<String> _soldOutBusyIds = {};
  DateTime _soldOutDayStamp = _vnCalendarDate();

  static DateTime _vnCalendarDate() {
    final vn = DateTime.now().toUtc().add(const Duration(hours: 7));
    return DateTime(vn.year, vn.month, vn.day);
  }

  void _autoResetSoldOutIfNewDay() {
    final today = _vnCalendarDate();
    if (today == _soldOutDayStamp) return;
    _soldOutDayStamp = today;
    if (!_allProducts.any((p) => p.isDailySoldOut)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _allProducts = [
          for (final p in _allProducts)
            p.isDailySoldOut ? p.copyWith(isDailySoldOut: false) : p,
        ];
        _products = [
          for (final p in _products)
            p.isDailySoldOut ? p.copyWith(isDailySoldOut: false) : p,
        ];
      });
    });
  }

  /// Chỉ dữ liệu nhúng — không gọi API khi vẽ lưới (A7/V2s).
  List<PosProductUnitView> _viewsForDisplay(PosProduct p) {
    if (!identical(_lastPriceOverrides, widget.priceOverrides)) {
      _unitViewsCache.clear();
      _unitViewsFullyLoaded.clear();
      _lastPriceOverrides = widget.priceOverrides;
    }

    final cached = _unitViewsCached(p);
    if (cached != null) return cached;

    var views = posProductHasEmbeddedSellViews(p)
        ? buildPosSellUnitViewsFromProduct(p)
        : buildPosProductUnitViews(p, const [], extraUnits: const []);
    views = applyPosPriceListToViews(views, p, widget.priceOverrides);
    if (views.length > 1) {
      _unitViewsPut(p, views);
      _unitViewsFullyLoaded.add(p.id);
    }
    return views;
  }

  Future<List<PosProductUnitView>> _viewsFor(PosProduct p) {
    if (!identical(_lastPriceOverrides, widget.priceOverrides)) {
      _unitViewsCache.clear();
      _unitViewsFullyLoaded.clear();
      _lastPriceOverrides = widget.priceOverrides;
    }

    final cached = _unitViewsCached(p);
    if (cached != null && _unitViewsFullyLoaded.contains(p.id)) {
      return Future.value(cached);
    }

    return _unitViewsLoading.putIfAbsent(p.id, () async {
      var views = await loadPosSellUnitViews(widget.api, p, trustEmbedded: true);
      views = applyPosPriceListToViews(views, p, widget.priceOverrides);
      _unitViewsPut(p, views);
      _unitViewsFullyLoaded.add(p.id);
      _unitViewsLoading.remove(p.id);
      return views;
    });
  }

  void _prefetchPageUnitViews() {
    // Chỉ các món đầu lưới — cache danh mục cũ (thiếu ĐVT nhúng) không được kéo API cho cả nghìn món.
    for (final p in _pageItems.take(60)) {
      _viewsForDisplay(p);
      unawaited(_viewsFor(p).then((views) {
        if (!mounted || views.length < 2) return;
        setState(() {});
      }));
    }
    _imagePrefetchDebounce?.cancel();
    _imagePrefetchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _prefetchPageImages();
    });
  }

  void _prefetchPageImages() {
    final items = _pageItems.take(12).toList();
    var i = 0;
    Future<void> pump() async {
      while (i < items.length) {
        final batch = <Future<void>>[];
        for (var n = 0; n < 2 && i < items.length; n++, i++) {
          final p = items[i];
          batch.add(PosProductImageCacheManager.instance.prefetchProduct(
            api: widget.api,
            productId: p.id,
            imageUrl: p.imageUrl,
            updatedAt: p.updatedAt,
          ));
        }
        await Future.wait(batch);
      }
    }

    // ignore: discarded_futures
    pump();
  }

  @override
  void initState() {
    super.initState();
    ScreenRefreshNotifier.posSellProductGrid.addListener(_onExternalRefresh);
    ScreenRefreshNotifier.posSellStockPatch.addListener(_onStockPatch);
    PosSellCategoryLayoutPrefs.current.addListener(_onCategoryLayoutChanged);
    PosOfflineService.instance.localStockVersion.addListener(_onLocalStock);
    unawaited(PosSellCategoryLayoutPrefs.load());
    _useSavedGroups();
    _loadCategories();
    _gridScroll.addListener(_onScrollNearEnd);
    _loadProducts();
    // Máy ngang: màn thanh toán / sơ đồ bàn thay chỗ lưới nên lưới không nghe được «đã bán» → mở lại phải hỏi phần
    // thay đổi. Trước đây dùng bản lưu còn mới: bán 2,45 kg mà thẻ món trừ thêm 2,45 kg đơn tạm vừa thu (còn ít hàng
    // thì báo «Hết hàng»), và không thấy số máy khác vừa bán, cho tới khi có thay đổi khác.
    _scheduleCatalogDelta();
    // Máy khác sửa món / giá / ĐVT hoặc bán / hủy làm đổi tồn: trước đây lưới (Android 6) không nghe catalogChanged
    // → hiện và bán giá cũ tới khi mở lại màn; giờ vá phần thay đổi (gom 1,5 giây).
    _catalogEventSub = SignalRService().onPosFloorChanged.listen((event) {
      final reason = PosSyncReasons.of(event);
      if (!PosSyncReasons.catalog.contains(reason)) return;
      // Bán hàng chỉ đổi tồn; thêm / đổi tên / sắp xếp nhóm (hoặc nhập Excel) mới cần tải lại nhóm.
      if (reason == 'catalogchanged') _categoriesStale = true;
      _scheduleCatalogDelta();
    });
    // Mất mạng / tắt màn hình thì lỡ tín hiệu ở trên → nối lại là vá ngay (trước đây đợi tới lần sửa kế tiếp).
    _catalogConnSub = SignalRService().onConnectionStateChanged.listen((connected) {
      if (!connected) return;
      _categoriesStale = true;
      _scheduleCatalogDelta();
    });
    _catalogLifecycle = AppLifecycleListener(onResume: () {
      _categoriesStale = true;
      _scheduleCatalogDelta();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onStockPatch();
      if (ScreenRefreshNotifier.posSellProductGrid.value > 0) {
        _onExternalRefresh();
      }
    });
  }

  @override
  void dispose() {
    ScreenRefreshNotifier.posSellProductGrid.removeListener(_onExternalRefresh);
    ScreenRefreshNotifier.posSellStockPatch.removeListener(_onStockPatch);
    PosSellCategoryLayoutPrefs.current.removeListener(_onCategoryLayoutChanged);
    PosOfflineService.instance.localStockVersion.removeListener(_onLocalStock);
    _searchDebounce?.cancel();
    _imagePrefetchDebounce?.cancel();
    _catalogDeltaTimer?.cancel();
    _catalogEventSub?.cancel();
    _catalogConnSub?.cancel();
    _catalogLifecycle?.dispose();
    _gridScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onCategoryLayoutChanged() {
    if (mounted) setState(() {});
  }

  PosLocalStock get _localStock => widget.localStock?.call() ?? PosLocalStock.none;
  String _drawnStock = '';

  /// Vừa thu tiền lúc mất mạng, vừa rời bàn còn món chưa gửi, hoặc vừa gửi xong: số còn bán đổi theo.
  void _onLocalStock() {
    if (!mounted || _localStock.signature == _drawnStock) return;
    // Gửi xong là phần trừ trên máy hết: hỏi máy chủ số mới luôn, không đợi tín hiệu đổi tồn.
    if (PosNetworkMonitor.instance.reachable.value) _scheduleCatalogDelta();
    setState(() {});
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    final storeId = widget.storeId?.trim();
    if (storeId != null && storeId.isNotEmpty) {
      PosSellCatalogCache.instance.invalidate(storeId);
    }
    unawaited(_loadCategories());
    _loadProducts(forceNetwork: true);
  }

  void _onStockPatch() {
    final patch = ScreenRefreshNotifier.posSellStockPatch.value;
    if (patch == null || patch.isEmpty || !mounted) return;
    applyStockLinePatches(patch);
    ScreenRefreshNotifier.posSellStockPatch.value = null;
  }

  void reload({bool forceNetwork = true}) => _loadProducts(forceNetwork: forceNetwork);

  List<PosProduct> get catalogProducts => _allProducts;

  PosProduct? findCatalogProduct(String id) {
    for (final p in _allProducts) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Cập nhật chip ghi chú nhanh trên catalog đang cache.
  void applySaleQuickNotes(String productId, List<String> notes) {
    if (productId.isEmpty) return;
    var changed = false;
    void patch(List<PosProduct> list) {
      for (var i = 0; i < list.length; i++) {
        if (list[i].id != productId) continue;
        list[i] = list[i].copyWith(saleQuickNotes: notes);
        changed = true;
      }
    }

    patch(_allProducts);
    patch(_products);
    if (changed && mounted) setState(() {});
  }

  /// Cập nhật tồn cục bộ theo dòng bán/trả — không reload lưới/ảnh.
  void applyStockLinePatches(List<PosSellStockLineDelta> lines) {
    if (lines.isEmpty) return;
    final merged = mergeStockLineDeltas(lines);
    if (!applyStock((p) => applyPosSellStockLines(p, merged))) return;
    final storeId = widget.storeId?.trim();
    if (storeId != null && storeId.isNotEmpty && !_hasActiveFilter) {
      PosSellCatalogCache.instance.patchMemoryProducts(
        storeId,
        null,
        (p) => applyPosSellStockLines(p, merged),
      );
    }
  }

  /// Tồn mới cho các món đang hiện, kể cả combo / món định lượng dùng hàng vừa bán; [now] trả chính nó thì không đổi. false = không món nào đổi.
  bool applyStock(PosProduct Function(PosProduct p) now) {
    final ids = <String>{};
    final nextAll = List<PosProduct>.from(_allProducts);
    for (var i = 0; i < nextAll.length; i++) {
      final p = now(nextAll[i]);
      if (identical(p, nextAll[i])) continue;
      nextAll[i] = p;
      ids.add(p.id);
    }
    if (ids.isEmpty) return false;
    setState(() {
      _allProducts = nextAll;
      _products = List<PosProduct>.from(_allProducts);
      for (final id in ids) {
        _unitViewsCache.remove(id);
        _unitViewsLoading.remove(id);
      }
    });
    return true;
  }

  /// Sau bán — trừ tồn SP đã bán, không reload lưới/ảnh.
  void applySoldQuantities(Map<String, double> soldByProductId) {
    if (soldByProductId.isEmpty) return;
    final lines = soldByProductId.entries
        .where((e) => e.value > 0)
        .map(
          (e) => PosSellStockLineDelta(
            productId: e.key,
            qty: e.value,
          ),
        )
        .toList();
    applyStockLinePatches(lines);
  }

  void applySoldLinePatches(List<PosSellStockLineDelta> lines) {
    applyStockLinePatches(lines);
  }

  bool get _hasActiveFilter =>
      _searchQuery.trim().isNotEmpty ||
      (_categoryId != null && _categoryId!.isNotEmpty);

  StreamSubscription<Map<String, dynamic>>? _catalogEventSub;
  StreamSubscription<bool>? _catalogConnSub;
  AppLifecycleListener? _catalogLifecycle;
  Timer? _catalogDeltaTimer;

  /// Nhóm hàng có thể đã đổi ở nơi khác → tải lại cùng lượt đồng bộ kế tiếp.
  bool _categoriesStale = false;

  /// Mốc giờ máy chủ của lần tải danh mục gần nhất — vá phần thay đổi từ mốc này.
  DateTime? _catalogDeltaSince;

  void _scheduleCatalogDelta() {
    _catalogDeltaTimer?.cancel();
    _catalogDeltaTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      if (_categoriesStale) {
        _categoriesStale = false;
        unawaited(_loadCategories());
      }
      unawaited(_applyCatalogDelta());
    });
  }

  /// Tải các món đổi sau [_catalogDeltaSince] rồi thay vào lưới / bản lưu danh mục (không tải lại cả lưới, giữ
  /// chỗ cuộn). Món mới chỉ thêm khi lưới đang hiện đủ danh mục; nhiều thay đổi quá thì tải lại trang đầu.
  Future<void> _applyCatalogDelta() async {
    final storeId = widget.storeId?.trim() ?? '';
    if (_loading) {
      _scheduleCatalogDelta();
      return;
    }
    final started = DateTime.now();
    var since = _catalogDeltaSince;
    if (since == null) {
      // Lưới dựng từ bản lưu (chưa hỏi máy chủ): lùi rộng — giờ máy POS có thể lệch giờ máy chủ.
      final snap = storeId.isEmpty ? null : await PosSellCatalogCache.instance.read(storeId);
      since = (snap?.cachedAt ?? started).subtract(const Duration(minutes: 10));
    }
    final gen = _loadGen;
    final res = await widget.api.getPosSellProducts(
      page: 1,
      pageSize: 500,
      updatedSince: since.subtract(const Duration(seconds: 5)),
    );
    if (!mounted || gen != _loadGen || res['isSuccess'] != true || res['data'] is! Map) return;
    final data = res['data'] as Map<String, dynamic>;
    final raw = data['items'] as List? ?? const [];
    if (raw.length >= 500) {
      _loadGen++;
      await _fetchCatalogPage(storeId, reset: true, gen: _loadGen);
      return;
    }
    _catalogDeltaSince = DateTime.tryParse('${data['serverTime'] ?? ''}') ?? started;
    final removed = {
      for (final id in (data['removedIds'] as List? ?? const [])) '$id'.toLowerCase(),
    };
    final changed = <String, PosProduct>{};
    for (final e in raw) {
      if (e is! Map) continue;
      try {
        final p = applyComboSellableToProduct(PosProduct.fromJson(Map<String, dynamic>.from(e)));
        changed[p.id.toLowerCase()] = p;
      } catch (_) {}
    }
    final stocks = parsePosComponentStocks(data['componentStocks']);
    if (changed.isEmpty && removed.isEmpty && stocks.isEmpty) return;
    // Combo / món định lượng dùng hàng vừa đổi tồn: máy chủ chỉ gửi tồn thành phần, tính lại tại máy.
    final recounted = <String>{};
    PosProduct fresh(PosProduct p) {
      final out = changed[p.id.toLowerCase()] ?? applyPosComponentStocks(p, stocks);
      if (!identical(out, p)) recounted.add(p.id.toLowerCase());
      return out;
    }

    widget.onStockSynced?.call((p) => changed[p.id.toLowerCase()] ?? applyPosComponentStocks(p, stocks));

    List<PosProduct> patch(List<PosProduct> list) => [
          for (final p in list)
            if (!removed.contains(p.id.toLowerCase())) fresh(p),
        ];
    final known = {for (final p in _allProducts) p.id.toLowerCase()};
    final added = !_hasActiveFilter && !_hasMore
        ? [for (final e in changed.entries) if (!known.contains(e.key)) e.value]
        : const <PosProduct>[];
    bool touched(String id) => recounted.contains(id.toLowerCase()) || removed.contains(id.toLowerCase());
    setState(() {
      _allProducts = [...patch(_allProducts), ...added];
      _products = [...patch(_products), ...added];
      _unitViewsCache.removeWhere((id, _) => touched(id));
      _unitViewsLoading.removeWhere((id, _) => touched(id));
      _unitViewsFullyLoaded.removeWhere(touched);
    });
    if (storeId.isEmpty) return;
    if (removed.isEmpty && added.isEmpty) {
      PosSellCatalogCache.instance.patchMemoryProducts(
        storeId,
        null,
        fresh,
      );
      PosSellCatalogCache.instance.patchedAt = _catalogDeltaSince;
    } else if (!_hasActiveFilter) {
      await PosSellCatalogCache.instance.write(storeId, items: _allProducts);
    } else {
      await PosSellCatalogCache.instance.invalidate(storeId);
    }
  }

  void _onScrollNearEnd() {
    if (!_gridScroll.hasClients) return;
    final pos = _gridScroll.position;
    // List ngắn (menu F&B trên iPhone): maxScrollExtent < 320 → pixels=0
    // vẫn thỏa "gần cuối" và gọi loadMore page 1, cache bị ghép trùng.
    if (pos.maxScrollExtent < 320) return;
    if (pos.pixels >= pos.maxScrollExtent - 320) {
      unawaited(_loadMore());
    }
  }

  Future<void> _openCatalogSort() async {
    final ok = await showPosCatalogSortSheet(
      context: context,
      api: widget.api,
      categories: _categories,
      products: _allProducts,
      initialCategoryId: _categoryId,
    );
    if (!mounted || !ok) return;
    await _loadCategories();
    await _loadProducts(forceNetwork: true);
  }

  void _onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      final next = raw.trim();
      if (next == _searchQuery) return;
      _searchQuery = next;
      unawaited(_loadProducts(forceNetwork: true));
    });
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: TextField(
        controller: _searchCtrl,
        onChanged: _onSearchChanged,
        onTap: posShowSoftKeyboardOnFieldTap,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: tr('Tìm tên, mã hàng, mã vạch…'),
          isDense: true,
          filled: true,
          fillColor: SboxColors.slate50,
          prefixIcon: const Icon(Icons.search, size: 20, color: PosTheme.textSecondary),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_searchQuery.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: tr('Xóa'),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _searchCtrl.clear();
                    _onSearchChanged('');
                  },
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: tr('Quét QR / mã vạch liên tục'),
                icon: const Icon(Icons.qr_code_scanner, size: 22, color: PosTheme.kiotBlue),
                onPressed: () => unawaited(_scanContinuousAndPick()),
              ),
            ],
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: PosTheme.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: PosTheme.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: PosTheme.kiotBlue, width: 1.4),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        style: const TextStyle(fontSize: 14),
      ),
    );
  }

  Future<void> _loadProducts({bool forceNetwork = false}) async {
    final storeId = widget.storeId?.trim() ?? '';
    _loadGen++;
    final gen = _loadGen;
    _nextApiPage = 1;
    _hasMore = true;
    _loadingMore = false;

    if (!forceNetwork && !_hasActiveFilter && storeId.isNotEmpty) {
      final cached = await PosSellCatalogCache.instance.read(storeId);
      if (cached != null && cached.items.isNotEmpty && gen == _loadGen) {
        if (!mounted) return;
        _useSavedGroups();
        final unique = uniquePosProductsById(cached.items);
        setState(() {
          _allProducts = unique;
          _products = List<PosProduct>.from(unique);
          _serverTotal = unique.length;
          _loading = false;
          // Snapshot cache = đủ catalog; không loadMore page 1 chồng lên.
          _hasMore = false;
        });
        _prefetchPageUnitViews();
        // Cache còn nóng → không gọi API catalog (tránh decode/write lại trên UI).
        if (!await PosSellCatalogCache.instance.shouldSync(storeId)) {
          return;
        }
        _hasMore = true;
      }
    }

    // Đang mất mạng: tìm / lọc nhóm ngay trên danh mục đã lưu, không đợi máy chủ hết giờ.
    if (!PosNetworkMonitor.instance.reachable.value && await _filterSaved(storeId, gen)) return;
    if (gen != _loadGen || !mounted) return;

    if (mounted && (_products.isEmpty || forceNetwork || _hasActiveFilter)) {
      setState(() => _loading = true);
    }
    await _fetchCatalogPage(storeId, reset: true, gen: gen);
  }

  /// Tìm (tên / mã / mã vạch, không dấu) và lọc nhóm (kèm nhóm con) trên danh mục đã lưu ở máy, như máy chủ làm. Trước
  /// đây lúc mất mạng gõ tìm hay bấm nhóm đều không có tác dụng, lưới vẫn hiện cả thực đơn. false = máy chưa lưu gì.
  Future<bool> _filterSaved(String storeId, int gen) async {
    final saved = storeId.isEmpty ? null : await PosSellCatalogCache.instance.read(storeId);
    if (saved == null || saved.items.isEmpty) return false;
    if (gen != _loadGen || !mounted) return true;
    _useSavedGroups();
    final q = vnFold(_searchQuery.trim());
    final groups = <String>{if ((_categoryId ?? '').isNotEmpty) _categoryId!.toLowerCase()};
    for (var grew = groups.isNotEmpty; grew;) {
      grew = false;
      for (final c in _categories) {
        if (groups.contains((c.parentId ?? '').toLowerCase()) && groups.add(c.id.toLowerCase())) grew = true;
      }
    }
    final found = [
      for (final p in uniquePosProductsById(saved.items))
        if ((groups.isEmpty || groups.contains((p.categoryId ?? '').toLowerCase())) &&
            (q.isEmpty || vnFold(p.name).contains(q) || vnFold(p.productCode).contains(q) || vnFold(p.barcode).contains(q)))
          p,
    ];
    setState(() {
      _allProducts = found;
      _products = List<PosProduct>.from(found);
      _serverTotal = found.length;
      _hasMore = false;
      _loading = false;
      _loadingMore = false;
      _loadError = null;
    });
    _prefetchPageUnitViews();
    return true;
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    _loadingMore = true;
    final storeId = widget.storeId?.trim() ?? '';
    await _fetchCatalogPage(storeId, reset: false, gen: _loadGen);
  }

  Future<void> _fetchCatalogPage(
    String storeId, {
    required bool reset,
    required int gen,
  }) async {
    if (!reset) _loadingMore = true;
    DateTime? catalogVersion;
    String? error;
    final page = reset ? 1 : _nextApiPage;
    final batch = <PosProduct>[];
    try {
      final res = await widget.api.getPosSellProducts(
        page: page,
        pageSize: _apiPageSize,
        search: _searchQuery.trim().isEmpty ? null : _searchQuery.trim(),
        categoryId: _categoryId,
      );
      if (!mounted || gen != _loadGen) return;
      if (res['isSuccess'] != true || res['data'] is! Map) {
        error = res['message']?.toString() ?? 'Không tải được danh mục hàng';
      } else {
        final data = res['data'] as Map<String, dynamic>;
        final raw = data['items'] as List? ?? [];
        for (final e in raw) {
          if (e is! Map) continue;
          try {
            batch.add(
              applyComboSellableToProduct(
                PosProduct.fromJson(Map<String, dynamic>.from(e)),
              ),
            );
          } catch (_) {}
        }
        final uniqueBatch = uniquePosProductsById(batch);
        batch
          ..clear()
          ..addAll(uniqueBatch);
        _serverTotal = (data['total'] as num?)?.toInt() ??
            (reset ? batch.length : _allProducts.length + batch.length);
        final verRaw = data['catalogVersion'];
        if (verRaw != null) {
          catalogVersion = DateTime.tryParse(verRaw.toString());
        }
        if (reset) {
          _catalogDeltaSince = DateTime.tryParse('${data['serverTime'] ?? ''}') ?? _catalogDeltaSince;
        }
        _nextApiPage = page + 1;
        _hasMore = batch.length >= _apiPageSize &&
            (reset ? batch.length : _allProducts.length + batch.length) <
                _serverTotal;
      }

      if (storeId.isNotEmpty && !_hasActiveFilter && batch.isNotEmpty) {
        try {
          final toCache = uniquePosProductsById(
            reset ? batch : [..._allProducts, ...batch],
          );
          await PosSellCatalogCache.instance.write(
            storeId,
            items: toCache,
            catalogVersion: catalogVersion,
          );
        } catch (_) {}
      }
    } catch (e) {
      error = AppErrorUtils.userMessage(e);
    }
    if (!mounted || gen != _loadGen) {
      if (mounted && gen == _loadGen) {
        _loading = false;
        _loadingMore = false;
      }
      return;
    }
    if (error != null && reset && await _filterSaved(storeId, gen)) return;
    if (!mounted || gen != _loadGen) return;
    setState(() {
      if (error == null) {
        if (reset) {
          _allProducts = uniquePosProductsById(batch);
          _products = List<PosProduct>.from(_allProducts);
          _unitViewsCache.clear();
          _unitViewsLoading.clear();
          _unitViewsFullyLoaded.clear();
        } else if (batch.isNotEmpty) {
          final seen = {for (final p in _allProducts) p.id.trim().toLowerCase()};
          for (final p in batch) {
            final id = p.id.trim().toLowerCase();
            if (id.isEmpty || !seen.add(id)) continue;
            _allProducts.add(p);
            _products.add(p);
          }
        }
      }
      _loadError = (_allProducts.isEmpty) ? error : null;
      _loading = false;
      _loadingMore = false;
    });
    if (_allProducts.isNotEmpty) _prefetchPageUnitViews();
    if (batch.isNotEmpty) {
      final byId = {for (final p in batch) p.id.toLowerCase(): p};
      widget.onStockSynced?.call((p) => byId[p.id.toLowerCase()] ?? p);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || gen != _loadGen) return;
      if (_hasMore &&
          _gridScroll.hasClients &&
          _gridScroll.position.maxScrollExtent < 48) {
        unawaited(_loadMore());
      }
    });
  }

  Future<void> openCategoryFilter() async {
    if (_loadingCategories) return;
    String? draft = _categoryId;
    await showPosMobileFilterSheet(
      context,
      title: 'Nhóm hàng',
      onReset: () {
        draft = null;
        _selectCategory(null);
      },
      onApply: () => _selectCategory(draft),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _categoryFilterTile('Tất cả', null, draft, (id) => draft = id),
          for (final node in buildPosCategoryTree(_categories))
            ..._categoryFilterTilesForNode(node, draft, (id) => draft = id),
        ],
      ),
    );
  }

  Widget _categoryFilterTile(
    String label,
    String? id,
    String? selected,
    ValueChanged<String?> onSelect,
  ) {
    final isSelected = selected == id;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(tr(label)),
      trailing: isSelected
          ? const Icon(Icons.check, color: PosTheme.kiotBlue, size: 20)
          : null,
      onTap: () => onSelect(id),
    );
  }

  List<Widget> _categoryFilterTilesForNode(
    PosCategoryNode node,
    String? selected,
    ValueChanged<String?> onSelect,
  ) {
    final widgets = <Widget>[
      Padding(
        padding: EdgeInsets.only(left: node.depth * 12.0),
        child: _categoryFilterTile(node.item.name, node.item.id, selected, onSelect),
      ),
    ];
    for (final child in node.children) {
      widgets.addAll(_categoryFilterTilesForNode(child, selected, onSelect));
    }
    return widgets;
  }

  Future<void> _scanAndPick() async {
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    final pick = await lookupOrPickPosProduct(context, widget.api, code);
    if (pick == null || !mounted) return;
    if (pick.product.isDailySoldOut) {
      NotificationOverlayManager().showToast(
        tr('${pick.product.name}: đã hết / tạm khóa'),
        type: NotificationType.warning,
      );
      return;
    }
    await _emitPick(pick);
  }

  /// Quét liên tục trên màn chọn hàng — mỗi mã hợp lệ cộng 1 SP vào bản nháp/giỏ.
  Future<void> _scanContinuousAndPick() async {
    await scanBarcodeContinuously(
      context,
      onScan: (code) async {
        if (!mounted) return;
        final pick = await lookupOrPickPosProduct(context, widget.api, code);
        if (pick != null && mounted) {
          if (pick.product.isDailySoldOut) {
            NotificationOverlayManager().showToast(
              tr('${pick.product.name}: đã hết / tạm khóa'),
              type: NotificationType.warning,
            );
            return;
          }
          await _emitPick(pick);
        }
      },
    );
    if (mounted) setState(() {});
  }

  /// Dùng nhóm đã lưu trên máy tới khi có bản mới của máy chủ.
  void _useSavedGroups() {
    if (_categories.isNotEmpty) return;
    final saved = PosSellCatalogCache.instance.groupsOf(widget.storeId?.trim() ?? '');
    if (saved.isEmpty) return;
    _categories = saved;
    _loadingCategories = false;
  }

  Future<void> _loadCategories() async {
    final res = await widget.api.getPosProductCategories();
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is List) {
      setState(() {
        _categories = (res['data'] as List)
            .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
            .toList();
        unawaited(PosSellCatalogCache.instance.saveGroups(widget.storeId?.trim() ?? '', _categories));
        _loadingCategories = false;
      });
      // Nhóm đang chọn vừa bị xóa ở nơi khác → về «Tất cả», không để lưới trống.
      final selected = (_categoryId ?? '').toLowerCase();
      if (selected.isNotEmpty && !_categories.any((c) => c.id.toLowerCase() == selected)) _selectCategory(null);
    } else {
      setState(() => _loadingCategories = false);
    }
  }

  void _selectCategory(String? id) {
    if (_categoryId == id) return;
    _categoryId = id;
    if (_gridScroll.hasClients) _gridScroll.jumpTo(0);
    unawaited(_loadProducts(forceNetwork: true));
  }

  /// Gói thời gian (karaoke / bi-a / spa…) lên đầu danh sách; món tạm khóa xuống cuối.
  /// Giữ nguyên thứ tự trong từng nhóm.
  List<PosProduct> _withSoldOutLast(List<PosProduct> source) {
    bool pkg(PosProduct p) => p.timePackageMinutes > 0 && !p.isDailySoldOut;
    if (source.length < 2 ||
        (!source.any((p) => p.isDailySoldOut) && !source.any(pkg))) {
      return source;
    }
    return [
      ...source.where(pkg),
      ...source.where((p) => !pkg(p) && !p.isDailySoldOut),
      ...source.where((p) => p.isDailySoldOut),
    ];
  }

  List<PosProduct> get _pageItems => _withSoldOutLast(_products);

  double _qtyInCart(String productId) =>
      widget.cartQtyByProductId[productId] ?? 0;

  List<PosProduct> get _sortedSellListProducts {
    // SP đã chọn nổi lên đầu theo thứ tự đặt (món chọn trước xếp trước).
    // Món tạm khóa luôn xuống cuối menu.
    if (widget.cartQtyByProductId.isEmpty) {
      return _withSoldOutLast(_products);
    }
    final order = <String, int>{};
    var i = 0;
    for (final e in widget.cartQtyByProductId.entries) {
      if (e.value > 0) order[e.key] = i++;
    }
    if (order.isEmpty) return _withSoldOutLast(_products);
    final list = List<PosProduct>.from(_products);
    list.sort((a, b) {
      final ia = order[a.id];
      final ib = order[b.id];
      if (ia != null && ib != null) return ia.compareTo(ib);
      if (ia != null) return -1;
      if (ib != null) return 1;
      final cs = a.sortOrder.compareTo(b.sortOrder);
      if (cs != 0) return cs;
      return a.name.compareTo(b.name);
    });
    return _withSoldOutLast(list);
  }

  Future<void> _promptSellListQty(PosProduct p) async {
    final onSet = widget.onSetQty;
    if (onSet == null) return;
    p = await PosQtyRules.withFreshQtyFlags(widget.api, p);
    if (!mounted) return;
    _replaceProduct(p);
    final storeId = widget.storeId?.trim() ?? '';
    if (storeId.isNotEmpty) {
      PosSellCatalogCache.instance.patchMemoryProducts(
        storeId,
        {p.id},
        (_) => p,
      );
    }
    final cur = _qtyInCart(p.id);
    final result = await showPosLineQtyDialog(
      context: context,
      productName: p.name,
      unitName: p.baseUnitName,
      initialQty: cur <= 0 ? 1 : cur,
      allowDecimal: PosQtyRules.allowsDecimal(p) && !p.allowAreaQty,
      enterByArea: p.allowAreaQty && !p.requiresSerial,
      askLength: p.showAreaLength,
      askWidth: p.showAreaWidth,
      askHeight: p.showAreaHeight,
      productId: p.id,
      quickSizes: p.areaQuickSizes,
      serialOnly: p.requiresSerial,
      offerDecimalToggle: PosQtyRules.canUseDecimal(p) && !p.allowAreaQty,
    );
    if (result == null || !mounted) return;
    var product = p;
    if (PosQtyRules.canUseDecimal(p) && result.decimal != p.allowDecimalQty) {
      final saved = await PosQtyRules.persistAllowDecimal(
        widget.api,
        p,
        result.decimal,
      );
      if (!mounted) return;
      if (saved.product == null) {
        if (!PosQtyRules.isWhole(result.qty)) {
          NotificationOverlayManager().showToast(
            tr(saved.error ?? 'Không lưu được bán số lẻ'),
            type: NotificationType.warning,
          );
          return;
        }
      } else {
        product = saved.product!;
        _replaceProduct(product);
      }
    }
    onSet(product, result.qty, areaNote: result.areaNote);
  }

  void _replaceProduct(PosProduct next) {
    setState(() {
      _allProducts = [
        for (final item in _allProducts)
          if (item.id == next.id) next else item,
      ];
      _products = [
        for (final item in _products)
          if (item.id == next.id) next else item,
      ];
    });
  }

  /// Nhớ kết quả sắp xếp: mỗi lần bấm món màn cha dựng lại → trước đây sort cả danh mục mỗi lần.
  List<PosProduct>? _sellListMemo;
  Object? _sellListMemoSrc;
  int _sellListMemoLen = -1;
  String _sellListMemoKey = '';

  List<PosProduct> get _sortedSellListPageItems {
    final key = widget.cartQtyByProductId.entries
        .where((e) => e.value > 0)
        .map((e) => e.key)
        .join('|');
    final memo = _sellListMemo;
    if (memo != null &&
        identical(_sellListMemoSrc, _products) &&
        _sellListMemoLen == _products.length &&
        _sellListMemoKey == key) {
      return memo;
    }
    final out = _sortedSellListProducts;
    _sellListMemo = out;
    _sellListMemoSrc = _products;
    _sellListMemoLen = _products.length;
    _sellListMemoKey = key;
    return out;
  }

  int _columnsForWidth(double w) {
    if (w >= 560) return 5;
    if (w >= 420) return 4;
    if (w >= 300) return 3;
    return 2;
  }

  double _aspectRatioForWidth(double w, int cols) {
    // Ô thấp hơn (hàng 1 đơn vị không còn thanh đơn vị riêng) → màn ngang
    // thấy thêm một hàng sản phẩm.
    if (cols >= 5) return 0.92;
    if (cols == 4) return 0.88;
    if (cols == 3) return 0.84;
    return 0.80;
  }

  Future<void> _setLockMode(bool enabled) async {
    if (enabled == _lockMode) return;
    if (enabled) {
      final ok = await confirmPosOwnerPassword(
        context,
        title: 'Bật chế độ khóa món',
        message:
            'Nhập mật khẩu tài khoản chủ cửa hàng hoặc quản lý để khóa / mở bán món.',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _lockMode = enabled);
    NotificationOverlayManager().showToast(
      tr(enabled
            ? 'Chế độ khóa món: chạm món để báo hết hoặc bán lại. Ngày mai tự mở.'
            : 'Đã tắt chế độ khóa món'),
      type: NotificationType.info,
    );
  }

  /// Lấy điểm xuất phát hiệu ứng bay vào giỏ (dùng một lần). Null khi món không vào giỏ do
  /// vừa chạm trên lưới (quét mã, đơn đồng bộ về…) — không có gì để bay.
  Offset? takeFlyOrigin() {
    final origin = _flyOrigin;
    final at = _flyOriginAt;
    _flyOrigin = null;
    if (origin == null || at == null) return null;
    return DateTime.now().difference(at).inSeconds < 3 ? origin : null;
  }

  Future<void> _onProductTap(PosProduct p, {PosProductUnitView? view}) async {
    if (_lockMode) {
      await _toggleDailySoldOut(p);
      return;
    }
    _flyOrigin = _lastPointer;
    _flyOriginAt = DateTime.now();
    if (p.isDailySoldOut) {
      NotificationOverlayManager().showToast(
        tr(
              '${p.name}: đã hết / tạm khóa. Bật chế độ khóa món để bán lại.'),
        type: NotificationType.warning,
      );
      return;
    }
    await _pickProduct(p, view: view);
  }

  Future<void> _toggleDailySoldOut(PosProduct p) async {
    if (!_lockMode) return;
    if (_soldOutBusyIds.contains(p.id)) return;
    _soldOutBusyIds.add(p.id);
    final next = !p.isDailySoldOut;
    try {
      final res = await widget.api.patchPosProductDailySoldOut(
        p.id,
        soldOut: next,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        NotificationOverlayManager().showToast(
          tr(
                res['message']?.toString() ?? 'Không đổi được trạng thái món'),
          type: NotificationType.warning,
        );
        return;
      }
      var locked = next;
      final data = res['data'];
      if (data is Map) {
        locked = data['isDailySoldOut'] == true ||
            data['IsDailySoldOut'] == true;
      }
      _applyDailySoldOut(p.id, locked);
      NotificationOverlayManager().showToast(
        tr(locked
              ? '${p.name}: đã hết / tạm khóa'
              : '${p.name}: đã mở bán lại'),
        type: NotificationType.info,
      );
    } finally {
      _soldOutBusyIds.remove(p.id);
    }
  }

  void _applyDailySoldOut(String id, bool locked) {
    PosProduct patch(PosProduct x) => x.copyWith(isDailySoldOut: locked);
    setState(() {
      _allProducts = [
        for (final x in _allProducts) x.id == id ? patch(x) : x,
      ];
      _products = [for (final x in _products) x.id == id ? patch(x) : x];
    });
    final storeId = widget.storeId?.trim() ?? '';
    if (storeId.isNotEmpty) {
      PosSellCatalogCache.instance.patchMemoryProducts(storeId, {id}, patch);
    }
  }

  Future<void> _pickProduct(PosProduct p, {PosProductUnitView? view}) async {
    if (p.isDailySoldOut) {
      NotificationOverlayManager().showToast(
        tr('${p.name}: đã hết / tạm khóa'),
        type: NotificationType.warning,
      );
      return;
    }
    final views = await _viewsFor(p);
    if (!mounted || views.isEmpty) return;
    final left = _localStock.sellable(p, views);
    if (!widget.allowNegativeStock && isPosSellOutOfStock(left.product, left.views)) {
      NotificationOverlayManager().showToast(
        '${p.name}: ${tr('hết hàng')}',
        type: NotificationType.warning,
      );
      return;
    }
    final v = view ?? pickDefaultSellUnitView(left.product, left.views) ?? views.first;
    _listUnitKeyByProduct[p.id] = v.viewKey;
    await _emitPick(PosPurchaseLookupPick(
      product: p,
      variantId: v.variantId,
      unitId: v.unitId,
      unitLabel: v.label,
    ));
  }

  Future<void> _emitPick(PosPurchaseLookupPick pick) async {
    final p = pick.product;
    if (p.allowAreaQty && !p.requiresSerial && widget.onSetQty != null) {
      await _promptSellListQty(p);
      return;
    }
    widget.onPick(pick);
  }

  PosProductUnitView? _listUnitFor(
    PosProduct p,
    List<PosProductUnitView> views,
  ) {
    if (views.isEmpty) return null;
    final key = _listUnitKeyByProduct[p.id];
    if (key != null) {
      for (final v in views) {
        if (v.viewKey == key) return v;
      }
    }
    return pickDefaultSellUnitView(p, views) ?? views.first;
  }

  Future<void> _onListRowTap(PosProduct p, {bool increment = false}) async {
    final views = _localStock.sellable(p, await _viewsFor(p)).views;
    if (!mounted || views.isEmpty) return;
    setState(() {});
    if (views.length == 1) {
      await _onProductTap(p, view: views.first);
      return;
    }
    if (increment || _listUnitKeyByProduct.containsKey(p.id)) {
      await _onProductTap(p, view: _listUnitFor(p, views));
      return;
    }
    await _pickListUnitWithSheet(p, views);
  }

  Future<void> _pickListUnitWithSheet(
    PosProduct p,
    List<PosProductUnitView> views,
  ) async {
    final chosen = await _showUnitPickerSheet(p, views);
    if (chosen == null || !mounted) return;
    setState(() => _listUnitKeyByProduct[p.id] = chosen.viewKey);
    await _onProductTap(p, view: chosen);
  }

  Future<PosProductUnitView?> _showUnitPickerSheet(
    PosProduct p,
    List<PosProductUnitView> views,
  ) {
    final selectedKey = _listUnitKeyByProduct[p.id];
    return showModalBottomSheet<PosProductUnitView>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFD0D5DD),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  trLabel(p.name),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                _compactUnitChoices(ctx, p, views, selectedKey),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _compactUnitChoices(
    BuildContext ctx,
    PosProduct p,
    List<PosProductUnitView> views,
    String? selectedKey,
  ) {
    final cards = [
      for (final v in views) _unitChoiceCard(ctx, p, v, selectedKey),
    ];
    if (views.length <= 3) {
      return Row(
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: cards[i]),
          ],
        ],
      );
    }
    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 2,
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 2.4,
      children: cards,
    );
  }

  Widget _unitChoiceCard(
    BuildContext ctx,
    PosProduct p,
    PosProductUnitView v,
    String? selectedKey,
  ) {
    final selected = v.viewKey == selectedKey;
    final price = v.basePrice > 0
        ? v.basePrice
        : applyPosPriceListToProductBase(p, widget.priceOverrides);
    final left = _localStock.sellable(p, [v]);
    final qty = resolvePosSellAvailableQty(left.product, left.views.single);
    final stockHint = p.tracksStock &&
            qty.isFinite &&
            !qty.isNaN
        ? _qtyFmt.format(qty)
        : null;
    return Material(
      color: selected ? (SboxColors.posApp ? SboxColors.page : Color(0xFFE8F0FE)) : SboxColors.slate50,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => Navigator.pop(ctx, v),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? _blue : SboxColors.slate200,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                tr(v.label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: selected ? _blue : SboxColors.slate900,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _moneyFmt.format(price),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _blue,
                ),
              ),
              if (stockHint != null) ...[
                const SizedBox(height: 1),
                Text(
                  stockHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    color: SboxColors.slate500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _unitBar(PosProduct p, List<PosProductUnitView> views) {
    if (views.isEmpty) {
      final fallback = p.baseUnitName.isNotEmpty ? p.baseUnitName : 'Cái';
      return _unitBarShell(
        children: [
          Expanded(
            child: _unitButton(
              label: fallback,
              isDefault: true,
              onTap: () => _onProductTap(p),
            ),
          ),
        ],
      );
    }

    return _unitBarShell(
      children: [
        for (var i = 0; i < views.length; i++) ...[
          if (i > 0)
            Container(
              width: 1,
              height: 22,
              color: SboxColors.slate200,
            ),
          Expanded(
            child: _unitButton(
              label: views[i].label,
              isDefault: i == 0,
              onTap: () => _onProductTap(p, view: views[i]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _unitBarShell({required List<Widget> children}) {
    return Container(
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(top: BorderSide(color: SboxColors.slate200)),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(_cardInnerRadius)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: Row(children: children),
    );
  }

  Widget _unitButton({
    required String label,
    required bool isDefault,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Text(
          tr(label),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: isDefault ? FontWeight.w700 : FontWeight.w600,
            color: isDefault ? _blue : SboxColors.slate600,
            height: 1.15,
          ),
        ),
      ),
    );
  }

  /// Góc bo bên trong viền thẻ món (thẻ bo 14, viền 1).
  static const double _cardInnerRadius = 13;

  Widget _productCardContent(PosProduct p, List<PosProductUnitView>? views) {
        final left = _localStock.sellable(p, views ?? const []), stock = left.product;
        final view = left.views.isNotEmpty
            ? (pickDefaultSellUnitView(stock, left.views) ?? left.views.first)
            : null;
        // Có khách đặt giữ hàng: ghi «Còn bán» = tồn − khách đặt, khớp danh sách chọn món trên điện
        // thoại (trước thẻ ghi «Tồn 2» mà bấm vào thì báo hết vì cả 2 đã có bàn khác gọi).
        final showSellable = view != null &&
            (stock.reservedQty > 0 || !identical(stock, p)) &&
            p.tracksStock &&
            !(p.variants ?? const <PosProductVariant>[]).any(variantHasRealAttributes);
        final qty = showSellable
            ? resolvePosSellAvailableQty(stock, view)
            : view != null
                ? resolvePosSellListStockQty(stock, left.views)
                : stock.onHandQty;
        final trackStock = switch (p.productType) {
          PosProductType.service => p.hasRecipe,
          // Combo không giữ tồn riêng vẫn hết khi thành phần hết (máy chủ chặn bán) — như dòng danh sách mobile.
          PosProductType.combo => qty.isFinite,
          _ => true,
        };
        final outOfStock = trackStock && isPosSellOutOfStock(stock, left.views);
        final price =
            applyPosPriceListToProductBase(p, widget.priceOverrides);
        // Chỉ hiện thanh chọn đơn vị khi hàng có ≥2 đơn vị; 1 đơn vị thì ghi
        // kèm nhãn giá («50.000 / Cái») — chạm ô là thêm đơn vị đó.
        final unitViews = views ?? const <PosProductUnitView>[];
        final showUnitBar = unitViews.length > 1;
        final singleUnit = unitViews.length == 1
            ? unitViews.first.label
            : (p.baseUnitName.isNotEmpty ? p.baseUnitName : 'Cái');
        return Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: p.isDailySoldOut
                  ? SboxColors.warning
                  : outOfStock
                      ? const Color(0xFFFECACA)
                      : const Color(0xFFE8E8E8),
            ),
          ),
          // Không cắt cả thẻ (Clip.hardEdge): máy bán hàng phải vẽ khuôn cắt cho từng thẻ, mỗi khung
          // tốn 60 ms thay vì 25 ms khi cuộn. Chỉ bo góc ảnh; nhãn giá tự bo góc trên-trái.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _onProductTap(p),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRRect(
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(_cardInnerRadius)),
                              child: PosProductImage(
                                productId: p.id,
                                imageUrl: p.imageUrl,
                                updatedAt: p.updatedAt,
                                size: 96,
                                fill: true,
                                borderRadius: 0,
                              ),
                            ),
                            if (trackStock)
                              Positioned(
                                // Dưới-phải: nhường góc trên cho giá (thẻ hẹp 2 nhãn trên cùng hàng dễ đè nhau).
                                bottom: 4,
                                right: 4,
                                child: _stockBadge(qty: qty, sellable: showSellable),
                              ),
                            // Giá ở góc trên-trái: cùng một chỗ trên mọi thẻ. Trước nằm sát đáy ảnh — thẻ có
                            // thanh chọn size (M | L) / tên 2 dòng thì ảnh thấp hơn, giá lệch lên giữa thẻ.
                            Positioned(
                              left: 0,
                              top: 0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 3),
                                decoration: const BoxDecoration(
                                  color: PosTheme.kiotBlue,
                                  borderRadius: BorderRadius.only(
                                    topLeft: Radius.circular(_cardInnerRadius),
                                    bottomRight: Radius.circular(6),
                                  ),
                                ),
                                child: Text.rich(
                                  TextSpan(
                                    text: tr(_moneyFmt.format(price)),
                                    children: [
                                      if (!showUnitBar)
                                        TextSpan(
                                          text: ' / ${tr(singleUnit)}',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                    ],
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    height: 1.1,
                                  ),
                                ),
                              ),
                            ),
                            if (p.isDailySoldOut)
                              const Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Color(0xAAF8FAFC),
                                    borderRadius: BorderRadius.vertical(
                                        top: Radius.circular(_cardInnerRadius)),
                                  ),
                                  child: Center(
                                    child: _DailySoldOutBadge(),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
                        child: Text(
                          trLabel(p.name),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: p.isDailySoldOut
                                ? SboxColors.slate400
                                : PosTheme.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (showUnitBar) _unitBar(p, unitViews),
            ],
          ),
        );
  }

  Widget _productCard(PosProduct p) {
    return PosStillPicture(child: _productCardContent(p, _viewsForDisplay(p)));
  }

  Widget _stockBadge({required double qty, bool sellable = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: qty <= 0
            ? SboxColors.dangerSoft
            : SboxColors.brand50,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: qty <= 0
              ? const Color(0xFFFCA5A5)
              : SboxColors.brand200,
        ),
      ),
      child: Text(
        tr('${sellable ? 'Còn bán' : 'Tồn'} ${_qtyFmt.format(qty)}'),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: qty <= 0
              ? SboxColors.dangerText
              : SboxColors.brand700,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildSellList() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_products.isEmpty) {
      return Center(
        child: Text(tr('Không có hàng bán trực tiếp'),
          style: TextStyle(color: SboxColors.slate600, fontSize: 13),
        ),
      );
    }

    final pageItems = _sortedSellListPageItems;
    final extra = _loadingMore ? 1 : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: RepaintBoundary(
            child: Scrollbar(
              controller: _gridScroll,
              thumbVisibility: true,
              child: ListView.separated(
                controller: _gridScroll,
                padding: const EdgeInsets.only(bottom: 8),
                itemCount: pageItems.length + extra,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, indent: 70, color: PosTheme.border),
                itemBuilder: (_, i) {
                  if (i >= pageItems.length) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    );
                  }
                  return _sellListRow(pageItems[i]);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _sellListRowContent(PosProduct p, List<PosProductUnitView>? views) {
    final selectedQty = _qtyInCart(p.id);
    final isSelected = selectedQty > 0;
    final left = _localStock.sellable(p, views ?? const []), stock = left.product;
    final view = left.views.isNotEmpty ? _listUnitFor(p, left.views) : null;
    final price = view != null
        ? (view.basePrice > 0
            ? view.basePrice
            : applyPosPriceListToProductBase(p, widget.priceOverrides))
        : applyPosPriceListToProductBase(p, widget.priceOverrides);
    // Mã size sinh tự động («DV00001-size-l») là mã nội bộ — thu ngân chỉ cần mã món; size đã ở chip.
    final rawCode = view?.displayCode ?? p.productCode;
    final code = p.productCode.isNotEmpty &&
            rawCode.toLowerCase().startsWith('${p.productCode.toLowerCase()}-')
        ? p.productCode
        : rawCode;
    final unit = view?.label ?? p.baseUnitName;
    final qty = view != null
        ? resolvePosSellAvailableQty(stock, view)
        : stock.onHandQty;
    final lowStock = p.tracksStock &&
        qty.isFinite &&
        qty > 0 &&
        p.minStockQty > 0 &&
        qty <= p.minStockQty;
    final outOfStock = switch (p.productType) {
          PosProductType.service => p.hasRecipe,
          PosProductType.combo => qty.isFinite,
          _ => true,
        } &&
        isPosSellOutOfStock(stock, left.views);
    final multi = views != null && views.length > 1;
    // Số ở đây = tồn − khách đặt: ghi rõ «Còn bán» khi có khách đặt.
    final sellablePrefix = view != null && (stock.reservedQty > 0 || !identical(stock, p)) && p.tracksStock
        ? 'Còn bán '
        : '';
    final stockQtyText = !qty.isFinite
        ? ''
        : lowStock
            ? 'Sắp hết: ${_qtyFmt.format(qty)}'
            : '$sellablePrefix${_qtyFmt.format(qty)}';
    final stockText = p.isDailySoldOut
        ? 'Đã hết / tạm khóa'
        : outOfStock
            ? 'Hết hàng'
            : stockQtyText.isEmpty
                ? ''
                : multi
                    ? stockQtyText
                    : '$stockQtyText $unit';

    return PosMobileProductRow(
      kiotSellStyle: true,
      isSelected: isSelected,
      selectedQty: isSelected ? selectedQty : null,
      name: p.name,
      code: code,
      unitLabel: multi ? unit : null,
      onUnitTap: multi
          ? () => unawaited(_pickListUnitWithSheet(p, views))
          : null,
      priceText: _moneyFmt.format(price),
      stockText: stockText,
      orderReservedText: null,
      image: PosProductImage(
        productId: p.id,
        imageUrl: p.imageUrl,
        updatedAt: p.updatedAt,
        size: 48,
        borderRadius: 8,
      ),
      onTap: views == null ? null : () => unawaited(_onListRowTap(p)),
      onIncrement: !isSelected || views == null
          ? null
          : () => unawaited(_onListRowTap(p, increment: true)),
      onDecrement: !isSelected || widget.onDecrement == null
          ? null
          : () => widget.onDecrement!(p),
      onQtyTap: !isSelected || widget.onSetQty == null
          ? null
          : () => unawaited(_promptSellListQty(p)),
    );
  }

  Widget _sellListRow(PosProduct p) {
    return _sellListRowContent(p, _viewsForDisplay(p));
  }

  Widget _buildGrid(double gridWidth) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_products.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tr(_loadError != null
                    ? 'Không tải được hàng hóa'
                    : 'Không có hàng bán trực tiếp'),
                textAlign: TextAlign.center,
                style: TextStyle(color: SboxColors.slate700, fontSize: 13),
              ),
              if (_loadError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _loadError!,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: SboxColors.slate500, fontSize: 11),
                ),
              ],
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () => _loadProducts(forceNetwork: true),
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(tr('Thử lại')),
              ),
            ],
          ),
        ),
      );
    }

    final cols = _columnsForWidth(gridWidth);
    final extra = _loadingMore ? 1 : 0;
    // Tính một lần mỗi build — _pageItems lọc/spread lại cả danh sách, gọi trong itemBuilder là O(n²) khi cuộn.
    final pageItems = _pageItems;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: RepaintBoundary(
            child: Scrollbar(
              controller: _gridScroll,
              thumbVisibility: true,
              child: GridView.builder(
                controller: _gridScroll,
                cacheExtent: 280,
                addAutomaticKeepAlives: false,
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  childAspectRatio: _aspectRatioForWidth(gridWidth, cols),
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: pageItems.length + extra,
                itemBuilder: (_, i) {
                  if (i >= pageItems.length) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    );
                  }
                  return _productCard(pageItems[i]);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _horizontalCategoryStrip() {
    return _loadingCategories
        ? const SizedBox(
            height: 46,
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        : PosHScrollChipRow(
            height: 48,
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            trailing: _categoryActions(),
            children: [
              _horizontalCategoryChip('Tất cả', null),
              for (final node in buildPosCategoryTree(_categories))
                ..._horizontalCategoryChipsForNode(node),
            ],
          );
  }

  /// Khóa món + sắp xếp menu: cuối thanh ngang hoặc đáy cột dọc.
  Widget _categoryActions() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: tr(_lockMode
              ? 'Tắt chế độ khóa món'
              : 'Chế độ khóa món — cần mật khẩu chủ cửa hàng'),
          visualDensity: VisualDensity.compact,
          icon: Icon(
            _lockMode ? Icons.lock : Icons.lock_open_outlined,
            size: 22,
            color: _lockMode
                ? SboxColors.warning
                : PosTheme.textSecondary,
          ),
          onPressed: () => unawaited(_setLockMode(!_lockMode)),
        ),
        if (widget.canSortCatalog)
          IconButton(
            tooltip: tr('Sắp xếp menu'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.swap_vert,
                size: 22, color: PosTheme.textSecondary),
            onPressed: _openCatalogSort,
          ),
      ],
    );
  }

  List<Widget> _horizontalCategoryChipsForNode(PosCategoryNode node) {
    final widgets = <Widget>[
      _horizontalCategoryChip(node.item.name, node.item.id),
    ];
    for (final child in node.children) {
      widgets.addAll(_horizontalCategoryChipsForNode(child));
    }
    return widgets;
  }

  Widget _horizontalCategoryChip(String label, String? id) {
    final selected = _categoryId == id;
    // Cả dải cao của thanh nhóm bấm được: viên chip chỉ cao ~32px giữa dải 48–62px, chạm hơi lệch
    // lên / xuống trước đây rơi vào khoảng trống, không chọn được nhóm.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _selectCategory(id),
      child: SizedBox(
        height: double.infinity,
        child: PosStillPicture(
            child: Center(child: _horizontalCategoryPill(label, id, selected))),
      ),
    );
  }

  Widget _horizontalCategoryPill(String label, String? id, bool selected) {
    return Material(
      color: selected ? PosTheme.kiotBlue : Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _selectCategory(id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? PosTheme.kiotBlue : const Color(0xFFD9D9D9),
            ),
          ),
          child: Text(
            tr(label),
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? Colors.white : PosTheme.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) => _lastPointer = e.position,
      child: _buildContent(),
    );
  }

  Widget _buildContent() {
    _autoResetSoldOutIfNewDay();
    _drawnStock = _localStock.signature;
    return LayoutBuilder(
      builder: (context, constraints) {
        final paneWidth = constraints.maxWidth;
        final rail = PosSellCategoryLayoutPrefs.current.value == PosSellCategoryLayout.left &&
            PosSellCategoryRail.fits(paneWidth, listLayout: widget.sellListLayout);
        // Số cột tính theo phần còn lại sau cột nhóm.
        final items = widget.sellListLayout
            ? _buildSellList()
            : _buildGrid(rail ? paneWidth - PosSellCategoryRail.width : paneWidth);
        return Material(
          color: Colors.white,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.sellListLayout)
                _buildSearchBar()
              else if (!rail)
                const SizedBox(height: 6),
              if (!rail) _horizontalCategoryStrip(),
              if (_lockMode) const _LockModeBanner(),
              const Divider(height: 1, color: PosTheme.border),
              Expanded(
                child: rail
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PosSellCategoryRail(
                            categories: _categories,
                            value: _categoryId,
                            loading: _loadingCategories,
                            onChanged: _selectCategory,
                            footer: _categoryActions(),
                          ),
                          Expanded(child: items),
                        ],
                      )
                    : items,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DailySoldOutBadge extends StatelessWidget {
  const _DailySoldOutBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: SboxColors.warning,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        tr('HẾT MÓN'),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _LockModeBanner extends StatelessWidget {
  const _LockModeBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: SboxColors.warningSoft,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Text(
        tr('Chế độ khóa món — chạm để báo hết / bán lại. Ngày mai tự mở bán.'),
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: SboxColors.warningText,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
