import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../services/pos_network_monitor.dart';
import '../../services/pos_offline_service.dart';
import '../../utils/pos_category_tree.dart';
import '../../utils/pos_purchase_product_lookup.dart';
import '../../utils/pos_saved_catalog.dart';
import '../../widgets/pos_barcode_scanner.dart';
import 'pos_form_keyboard.dart';
import 'pos_product_image.dart';
import 'pos_product_unit_view.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
const _blue = SboxColors.brand600;

/// Một dòng gợi ý tìm hàng kiểu KiotViet (có thể là SP gốc hoặc từng ĐVT/biến thể).
class PosPurchaseSearchSuggestion {
  const PosPurchaseSearchSuggestion({
    required this.product,
    this.variantId,
    this.unitId,
    required this.unitLabel,
    required this.displayCode,
    required this.costPrice,
    required this.onHandQty,
  });

  final PosProduct product;
  final String? variantId;
  final String? unitId;
  final String unitLabel;
  final String displayCode;
  final double costPrice;
  final double onHandQty;

  PosPurchaseLookupPick get pick => PosPurchaseLookupPick(
        product: product,
        variantId: variantId,
        unitId: unitId,
        unitLabel: unitLabel,
      );
}

/// Thanh tìm hàng hóa phiếu nhập — dropdown gợi ý giống KiotViet.
class PosPurchaseProductSearchBar extends StatefulWidget {
  const PosPurchaseProductSearchBar({
    super.key,
    required this.api,
    required this.onPick,
    this.onBarcodePick,
    this.onAddProduct,
    this.readOnly = false,
    this.sellMode = false,
    this.hintText = 'Tìm hàng hóa theo mã hoặc tên (F3)',
    this.focusNode,
    this.autofocusOnMount = true,
    this.restoreFocusAfterPick = true,
    this.warnIfNoStock = false,
    this.hideSuffix = false,
    this.compactSellMobile = false,
    this.showBrowseButton = true,
    this.showBarcodeButton = true,
    this.denseBar = false,
  });

  final ApiService api;
  final ValueChanged<PosPurchaseLookupPick> onPick;
  /// Quét mã / Enter sau khi gõ mã — mặc định dùng [onPick] nếu null.
  final ValueChanged<PosPurchaseLookupPick>? onBarcodePick;
  final VoidCallback? onAddProduct;
  final bool readOnly;
  /// Bán hàng: dùng giá bán + API sell products.
  final bool sellMode;
  final String hintText;
  final FocusNode? focusNode;
  final bool autofocusOnMount;
  final bool restoreFocusAfterPick;
  /// Bán hàng, cửa hàng không cho bán âm kho: thêm nhanh hàng mới mà tồn 0 thì hỏi nhập tồn trước.
  final bool warnIfNoStock;
  /// Bán hàng mobile: nút + / quét đặt ngoài thanh tìm.
  final bool hideSuffix;
  /// Bo góc nhỏ, không icon kính lúp — giống KiotViet.
  final bool compactSellMobile;
  /// Icon lưới chọn từ danh sách (4 ô).
  final bool showBrowseButton;
  /// Icon quét mã trong suffix (có thể chuyển ra thanh dưới).
  final bool showBarcodeButton;
  /// Thanh thấp hơn, góc 8 — tablet F&B.
  final bool denseBar;

  @override
  State<PosPurchaseProductSearchBar> createState() =>
      PosPurchaseProductSearchBarState();
}

class PosPurchaseProductSearchBarState extends State<PosPurchaseProductSearchBar> {
  final _ctrl = TextEditingController();
  late final FocusNode _focus;
  late final bool _ownsFocus;
  final _layerLink = LayerLink();
  final _barKey = GlobalKey();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');

  OverlayEntry? _overlay;
  Timer? _debounce;
  List<PosPurchaseSearchSuggestion> _suggestions = [];
  bool _loading = false;
  int _searchGen = 0;

  @override
  void initState() {
    super.initState();
    _ownsFocus = widget.focusNode == null;
    _focus = widget.focusNode ?? FocusNode();
    _focus.addListener(_onFocusChange);
    _ctrl.addListener(_onTextChanged);
    if (widget.autofocusOnMount) {
      WidgetsBinding.instance.addPostFrameCallback((_) => requestSearchFocus(quiet: true));
    }
  }

  /// [quiet]: focus do app tự đặt (mở phiếu / sau khi chọn hàng), không phải người dùng chạm ô.
  /// Máy cảm ứng Android/iOS: giữ focus cho súng quét (gõ phím) nhưng không bật bàn phím ảo —
  /// trước đây mở phiếu nhập/kiểm kho là bàn phím đẩy cả màn lên, mất tiêu đề và danh sách dòng hàng.
  void requestSearchFocus({bool quiet = false}) {
    if (!mounted || widget.readOnly) return;
    _focus.requestFocus();
    final touchOs = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    if (!quiet || !touchOs) return;
    void hide() {
      if (mounted && _focus.hasFocus) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => hide());
    for (final ms in const [120, 320]) {
      Future<void>.delayed(Duration(milliseconds: ms), hide);
    }
  }

  /// Mở camera quét mã vạch / QR rồi thêm vào giỏ.
  Future<void> scanBarcode() => _scanBarcode();

  Future<void> _restoreSearchFocus() async {
    if (!widget.restoreFocusAfterPick) {
      // Thu ngân cảm ứng: bỏ focus để soft keyboard không bật lại sau chọn món.
      await Future.delayed(const Duration(milliseconds: 40));
      if (mounted && _focus.hasFocus) _focus.unfocus();
      return;
    }
    await Future.delayed(const Duration(milliseconds: 40));
    if (mounted) requestSearchFocus(quiet: true);
  }

  void _dispatchPick(PosPurchaseLookupPick pick, {required bool fromBarcode}) {
    if (fromBarcode) {
      (widget.onBarcodePick ?? widget.onPick).call(pick);
    } else {
      widget.onPick(pick);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _removeOverlay();
    _focus.removeListener(_onFocusChange);
    _ctrl.removeListener(_onTextChanged);
    _ctrl.dispose();
    if (_ownsFocus) _focus.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focus.hasFocus) {
      _debounce?.cancel();
      Future.delayed(const Duration(milliseconds: 180), () {
        if (!_focus.hasFocus) _removeOverlay();
      });
    } else if (_ctrl.text.trim().isNotEmpty) {
      _scheduleSearch(_ctrl.text);
    }
  }

  void _onTextChanged() {
    final q = _ctrl.text.trim();
    if (q.isEmpty) {
      _debounce?.cancel();
      setState(() {
        _suggestions = [];
        _loading = false;
      });
      _removeOverlay();
      return;
    }
    _scheduleSearch(q);
  }

  void _scheduleSearch(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), () => _runSearch(q));
  }

  Future<void> _runSearch(String q) async {
    // Ô đã mất focus (bấm sang nút khác / mở dialog) trước khi hết 280ms chờ gõ: đừng bật lại
    // hộp gợi ý — trước đây nó nổi đè lên cả lớp mờ của dialog vừa mở.
    if (!_focus.hasFocus) return;
    final gen = ++_searchGen;
    setState(() => _loading = true);
    _showOverlay();

    if (widget.sellMode && !PosNetworkMonitor.instance.reachable.value) return _suggestSaved(q, gen);
    final exact = await _tryExactSuggestions(q);
    if (gen != _searchGen || !mounted) return;
    if (exact.isNotEmpty) {
      setState(() {
        _loading = false;
        _suggestions = exact;
      });
      _overlay?.markNeedsBuild();
      return;
    }

    final res = widget.sellMode
        ? await widget.api.getPosSellProducts(search: q)
        : await widget.api.getPosProducts(search: q, pageSize: 20);
    if (gen != _searchGen || !mounted) return;
    if (widget.sellMode && PosOfflineService.shouldRetryLater(res)) return _suggestSaved(q, gen);

    final items = <PosProduct>[];
    if (res['isSuccess'] == true) {
      // Sell API trả { items, total }; một số endpoint cũ trả List trực tiếp.
      List raw = const [];
      final data = res['data'];
      if (data is Map) {
        raw = data['items'] as List? ?? const [];
      } else if (data is List) {
        raw = data;
      }
      for (final e in raw) {
        if (e is! Map) continue;
        try {
          items.add(PosProduct.fromJson(Map<String, dynamic>.from(e)));
        } catch (_) {}
      }
    }

    final suggestions = await _expandSuggestions(items);
    if (gen != _searchGen || !mounted) return;

    setState(() {
      _loading = false;
      _suggestions = suggestions;
    });
    _overlay?.markNeedsBuild();
  }

  /// Mất mạng: gợi ý từ danh mục đã lưu trên máy (trước đây ô tìm luôn báo «Không tìm thấy hàng phù hợp»).
  Future<void> _suggestSaved(String q, int gen) async {
    final items = await PosSavedCatalog.items();
    final hit = PosSavedCatalog.byCode(items, q);
    var list = await _expandSuggestions(hit == null ? PosSavedCatalog.search(items, q) : [hit.product], saved: true);
    if (hit?.variantId != null) list = list.where((s) => s.variantId == hit!.variantId).toList();
    if (gen != _searchGen || !mounted) return;
    setState(() {
      _loading = false;
      _suggestions = list;
    });
    _overlay?.markNeedsBuild();
  }

  Future<List<PosPurchaseSearchSuggestion>> _tryExactSuggestions(String q) async {
    final lookup = await widget.api.lookupPosSellItem(q);
    if (lookup['isSuccess'] != true || lookup['data'] is! Map) return [];

    final data = lookup['data'] as Map<String, dynamic>;
    final matchType = data['matchType']?.toString();

    if (matchType == 'variant' && data['variant'] is Map) {
      final vm = data['variant'] as Map<String, dynamic>;
      final productId = data['productId']?.toString() ?? '';
      final variant = PosProductVariant.fromJson(vm);
      final p = PosProduct(
        id: productId,
        productCode: vm['productCode']?.toString() ?? variant.skuCode,
        name: vm['productName']?.toString() ?? variant.name,
        imageUrl: vm['productImageUrl'] as String?,
        costPrice: variant.costPrice,
        basePrice: variant.basePrice,
        onHandQty: variant.onHandQty,
        variantCount: 1,
        baseUnitName: parseVariantUnitName(variant.attributeJson) ?? variant.name,
      );
      return [
        PosPurchaseSearchSuggestion(
          product: p,
          variantId: variant.id,
          unitLabel: parseVariantUnitName(variant.attributeJson) ?? variant.name,
          displayCode: variant.skuCode,
          costPrice: widget.sellMode ? variant.basePrice : variant.costPrice,
          onHandQty: variant.onHandQty,
        ),
      ];
    }

    if (matchType == 'product' && data['product'] is Map) {
      var p = PosProduct.fromJson(data['product'] as Map<String, dynamic>);
      // API tra cứu của màn bán không trả giá vốn → nhập hàng / kiểm kho gõ đúng mã (quét mã vạch)
      // thấy «Giá vốn 0» trong gợi ý. Lấy bản đầy đủ của hàng.
      if (!widget.sellMode && p.costPrice <= 0 && p.id.isNotEmpty) {
        final full = await widget.api.getPosProduct(p.id);
        if (full['isSuccess'] == true && full['data'] is Map) {
          p = PosProduct.fromJson(Map<String, dynamic>.from(full['data'] as Map));
        }
      }
      return _expandSuggestions([p]);
    }
    return [];
  }

  Future<List<PosPurchaseSearchSuggestion>> _expandSuggestions(
      List<PosProduct> products, {bool saved = false}) async {
    final out = <PosPurchaseSearchSuggestion>[];
    for (final p in products) {
      if (p.variantCount > 0) {
        final vRes = saved ? const <String, dynamic>{} : await widget.api.getPosProductVariants(p.id);
        final variants = saved
            ? p.variants
            : vRes['isSuccess'] == true && vRes['data'] is List
                ? (vRes['data'] as List).map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>)).toList()
                : null;
        if (variants != null) {
          for (final view in buildPosProductUnitViews(p, variants)) {
            out.add(PosPurchaseSearchSuggestion(
              product: p,
              variantId: view.variantId,
              unitId: view.unitId,
              unitLabel: view.label,
              displayCode: view.displayCode,
              costPrice: widget.sellMode ? view.basePrice : view.costPrice,
              onHandQty: view.onHandQty,
            ));
          }
          continue;
        }
      }
      out.add(PosPurchaseSearchSuggestion(
        product: p,
        unitLabel: p.baseUnitName,
        displayCode: p.productCode,
        costPrice: widget.sellMode ? p.basePrice : p.costPrice,
        onHandQty: p.onHandQty,
      ));
    }
    return out;
  }

  void _showOverlay() {
    if (_overlay != null) {
      _overlay!.markNeedsBuild();
      return;
    }
    _overlay = OverlayEntry(builder: (ctx) => _buildOverlay());
    Overlay.of(context).insert(_overlay!);
  }

  void _removeOverlay() {
    _overlay?.remove();
    _overlay = null;
  }

  Future<void> _pick(PosPurchaseSearchSuggestion s) async {
    _removeOverlay();
    _ctrl.clear();
    _focus.unfocus();
    setState(() => _suggestions = []);

    PosProduct full = s.product;
    final res = await widget.api.getPosProduct(s.product.id);
    if (res['isSuccess'] == true && res['data'] is Map) {
      full = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
    }
    _dispatchPick(
      PosPurchaseLookupPick(
        product: full,
        variantId: s.variantId,
        unitId: s.unitId,
        unitLabel: s.unitLabel,
      ),
      fromBarcode: false,
    );
    await _restoreSearchFocus();
  }

  Future<void> _submitExact() async {
    final q = _ctrl.text.trim();
    if (q.isEmpty) return;
    // Không thấy hàng → hàm tra cứu tự báo; bấm Hủy hộp thêm nhanh / chọn hàng thì không báo «không tìm thấy».
    final pick = await lookupOrPickPosProduct(context, widget.api, q,
        notifyNotFound: true, warnIfNoStock: widget.warnIfNoStock);
    if (!mounted) return;
    if (pick == null) return;
    _ctrl.clear();
    _removeOverlay();
    _focus.unfocus();
    _dispatchPick(pick, fromBarcode: true);
    await _restoreSearchFocus();
  }

  Future<void> _scanBarcode() async {
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    _ctrl.text = code;
    await _submitExact();
  }

  Future<void> _openBrowseSheet() async {
    _focus.unfocus();
    _removeOverlay();
    final picks = await showModalBottomSheet<List<PosPurchaseLookupPick>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _BrowseProductsSheet(
        api: widget.api,
        sellMode: widget.sellMode,
      ),
    );
    if (picks == null || picks.isEmpty || !mounted) return;
    for (final pick in picks) {
      widget.onPick(pick);
    }
  }

  Widget _buildOverlay() {
    final box = _barKey.currentContext?.findRenderObject() as RenderBox?;
    final width = box?.size.width ?? 480;

    return Positioned(
      width: width,
      child: CompositedTransformFollower(
        link: _layerLink,
        showWhenUnlinked: false,
        offset: const Offset(0, 44),
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(10),
          color: Colors.white,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : _suggestions.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          tr(_ctrl.text.trim().isEmpty
                              ? 'Nhập mã hoặc tên hàng hóa'
                              : 'Không tìm thấy hàng phù hợp'),
                          style: const TextStyle(
                              fontSize: 13, color: PosTheme.textSecondary),
                        ),
                      )
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        shrinkWrap: true,
                        itemCount: _suggestions.length,
                        separatorBuilder: (_, __) =>
                            Divider(height: 1, color: SboxColors.slate200),
                        itemBuilder: (_, i) =>
                            _SuggestionTile(
                          suggestion: _suggestions[i],
                          moneyFmt: _moneyFmt,
                          sellMode: widget.sellMode,
                          onTap: () => _pick(_suggestions[i]),
                        ),
                      ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.readOnly) return const SizedBox.shrink();

    return Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.f3): _FocusSearchIntent()},
      child: Actions(
        actions: {
          _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
            onInvoke: (_) {
              _focus.requestFocus();
              return null;
            },
          ),
        },
        child: CompositedTransformTarget(
          link: _layerLink,
          key: _barKey,
          // Danh sách kết quả (tối đa 360px) thả dưới ô — chừa chỗ để bàn phím không che.
          child: PosImeReserve(
            below: 300,
            child: TextField(
            controller: _ctrl,
            focusNode: _focus,
            style: TextStyle(
              fontSize: widget.denseBar || widget.compactSellMobile ? 13 : 14,
              height: 1.2,
            ),
            decoration: InputDecoration(
              hintText: tr(widget.hintText),
              hintStyle: TextStyle(
                color: SboxColors.slate500,
                fontSize: widget.denseBar || widget.compactSellMobile ? 13 : 14,
              ),
              prefixIcon: widget.compactSellMobile
                  ? null
                  : Icon(
                      Icons.search,
                      size: widget.denseBar ? 18 : 20,
                      color: SboxColors.slate500,
                    ),
              prefixIconConstraints: widget.denseBar
                  ? const BoxConstraints(minWidth: 36, minHeight: 32)
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(
                    widget.compactSellMobile || widget.denseBar ? 8 : 24),
                borderSide: BorderSide(color: SboxColors.slate300),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(
                    widget.compactSellMobile || widget.denseBar ? 8 : 24),
                borderSide: BorderSide(color: SboxColors.slate300),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(
                    widget.compactSellMobile || widget.denseBar ? 8 : 24),
                borderSide: const BorderSide(color: _blue, width: 1.5),
              ),
              isDense: true,
              filled: true,
              fillColor: Colors.white,
              contentPadding: EdgeInsets.symmetric(
                horizontal: widget.compactSellMobile || widget.denseBar ? 10 : 8,
                vertical: widget.denseBar
                    ? 6
                    : (widget.compactSellMobile ? 10 : 12),
              ),
              suffixIcon: _buildSuffixIcons(),
              suffixIconConstraints: widget.denseBar
                  ? const BoxConstraints(minWidth: 0, minHeight: 32)
                  : null,
            ),
            onTap: posShowSoftKeyboardOnFieldTap,
            onSubmitted: (_) => _submitExact(),
          ),
          ),
        ),
      ),
    );
  }

  Widget? _buildSuffixIcons() {
    void onScan(_) {
      // ignore: discarded_futures
      _scanBarcode();
    }

    if (widget.hideSuffix) {
      if (!widget.showBarcodeButton) return null;
      return PosBarcodeScanIcon(iconSize: 20, onScanned: onScan);
    }

    final children = <Widget>[];
    if (widget.showBarcodeButton) {
      children.add(PosBarcodeScanIcon(iconSize: 20, onScanned: onScan));
    }
    if (widget.showBrowseButton) {
      children.add(
        IconButton(
          tooltip: tr('Chọn từ danh sách'),
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.grid_view_rounded,
              size: 20, color: SboxColors.slate600),
          onPressed: _openBrowseSheet,
        ),
      );
    }
    if (widget.onAddProduct != null) {
      children.add(
        IconButton(
          tooltip: tr('Thêm hàng hóa mới'),
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.add, color: _blue, size: 22),
          onPressed: widget.onAddProduct,
        ),
      );
    }
    if (children.isEmpty) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ...children,
        const SizedBox(width: 4),
      ],
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({
    required this.suggestion,
    required this.moneyFmt,
    required this.onTap,
    this.sellMode = false,
    this.compact = false,
    this.selected = false,
    this.qty,
    this.onQtyChanged,
  });

  final PosPurchaseSearchSuggestion suggestion;
  final NumberFormat moneyFmt;
  final VoidCallback onTap;
  final bool sellMode;
  final bool compact;
  final bool selected;
  final double? qty;
  final ValueChanged<double>? onQtyChanged;

  @override
  Widget build(BuildContext context) {
    final p = suggestion.product;
    final price = suggestion.costPrice > 0
        ? suggestion.costPrice
        : (sellMode ? p.basePrice : p.costPrice);
    final padV = compact ? 6.0 : 10.0;
    final img = compact ? 32.0 : 44.0;
    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected ? _blue.withOpacity(0.06) : null,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: padV),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (onQtyChanged != null) ...[
              Icon(
                selected ? Icons.check_box : Icons.check_box_outline_blank,
                size: 22,
                color: selected ? _blue : SboxColors.slate400,
              ),
              const SizedBox(width: 8),
            ],
            PosProductImage(
              productId: p.id,
              imageUrl: p.imageUrl,

              idFallback: false,
              updatedAt: p.updatedAt,
              size: img,
              borderRadius: 6,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      style: TextStyle(
                        fontSize: compact ? 13 : 14,
                        color: PosTheme.textPrimary,
                        height: 1.25,
                      ),
                      children: [
                        TextSpan(
                          text: trLabel(p.name),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (suggestion.unitLabel.isNotEmpty)
                          TextSpan(
                            text: ' · ${trLabel(suggestion.unitLabel)}',
                            style: const TextStyle(
                              color: _blue,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    tr(
                      // Dịch vụ / combo không giữ tồn: bỏ «Tồn 0» (trông như hết hàng).
                      // Ghi rõ «Giá vốn/Giá bán» — trước chỉ «· 5.172» không biết là số gì
                      // (sellMode: costPrice của gợi ý đã là giá bán — basePrice).
                      p.showsWarehouseStock
                          ? '${suggestion.displayCode} · Tồn ${moneyFmt.format(suggestion.onHandQty)} · '
                              '${sellMode ? 'Giá bán' : 'Giá vốn'} ${moneyFmt.format(price)}'
                          : '${suggestion.displayCode} · '
                              '${sellMode ? 'Giá bán' : 'Giá vốn'} ${moneyFmt.format(price)}',
                    ),
                    style: TextStyle(
                      fontSize: compact ? 11 : 12,
                      color: PosTheme.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (selected && onQtyChanged != null) ...[
              const SizedBox(width: 8),
              SizedBox(
                width: 72,
                height: 36,
                child: TextFormField(
                  key: ValueKey('qty_${p.id}_${suggestion.variantId}_$qty'),
                  initialValue: () {
                    final v = qty ?? 1;
                    return v == v.roundToDouble()
                        ? v.toStringAsFixed(0)
                        : v.toStringAsFixed(2);
                  }(),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    hintText: tr('SL'),
                  ),
                  onChanged: (raw) {
                    final v = double.tryParse(
                          raw.replaceAll(',', '.').trim(),
                        ) ??
                        0;
                    if (v > 0) onQtyChanged!(v);
                  },
                  onFieldSubmitted: (raw) {
                    final v = double.tryParse(
                          raw.replaceAll(',', '.').trim(),
                        ) ??
                        1;
                    onQtyChanged!(v <= 0 ? 1 : v);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BrowseProductsSheet extends StatefulWidget {
  const _BrowseProductsSheet({
    required this.api,
    this.sellMode = false,
  });

  final ApiService api;
  final bool sellMode;

  @override
  State<_BrowseProductsSheet> createState() => _BrowseProductsSheetState();
}

Future<List<PosPurchaseSearchSuggestion>> _expandProductSuggestions(
  ApiService api,
  List<PosProduct> products, {
  required bool sellMode,
}) async {
  final out = <PosPurchaseSearchSuggestion>[];
  for (final p in products) {
    if (p.variantCount > 0) {
      final vRes = await api.getPosProductVariants(p.id);
      if (vRes['isSuccess'] == true && vRes['data'] is List) {
        final variants = (vRes['data'] as List)
            .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
            .toList();
        for (final view in buildPosProductUnitViews(p, variants)) {
          out.add(PosPurchaseSearchSuggestion(
            product: p,
            variantId: view.variantId,
            unitId: view.unitId,
            unitLabel: view.label,
            displayCode: view.displayCode,
            costPrice: sellMode ? view.basePrice : view.costPrice,
            onHandQty: view.onHandQty,
          ));
        }
        continue;
      }
    }
    out.add(PosPurchaseSearchSuggestion(
      product: p,
      unitLabel: p.baseUnitName,
      displayCode: p.productCode,
      costPrice: sellMode ? p.basePrice : p.costPrice,
      onHandQty: p.onHandQty,
    ));
  }
  return out;
}

class _BrowseProductsSheetState extends State<_BrowseProductsSheet> {
  final _search = TextEditingController();
  final _productScroll = ScrollController();
  final _categoryScroll = ScrollController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  List<PosPurchaseSearchSuggestion> _items = [];
  List<PosCatalogItem> _categories = [];
  String? _categoryId;
  bool _loading = true;
  bool _loadingCategories = true;
  /// key = productId|variantId|unitId → SL
  final Map<String, double> _draftQty = {};

  String _key(PosPurchaseSearchSuggestion s) =>
      '${s.product.id}|${s.variantId ?? ''}|${s.unitId ?? ''}';

  void _toggle(PosPurchaseSearchSuggestion s) {
    final k = _key(s);
    setState(() {
      if (_draftQty.containsKey(k)) {
        _draftQty.remove(k);
      } else {
        _draftQty[k] = 1;
      }
    });
  }

  void _setQty(PosPurchaseSearchSuggestion s, double qty) {
    final k = _key(s);
    setState(() {
      if (qty <= 0) {
        _draftQty.remove(k);
      } else {
        _draftQty[k] = qty;
      }
    });
  }

  void _confirm() {
    final picks = <PosPurchaseLookupPick>[];
    for (final s in _items) {
      final k = _key(s);
      final qty = _draftQty[k];
      if (qty == null || qty <= 0) continue;
      picks.add(PosPurchaseLookupPick(
        product: s.product,
        variantId: s.variantId,
        unitId: s.unitId,
        unitLabel: s.unitLabel,
        qty: qty,
      ));
    }
    // Giữ thứ tự chọn: nếu muốn, iterate draft keys. Đủ theo list hiện tại.
    Navigator.pop(context, picks);
  }

  @override
  void initState() {
    super.initState();
    _loadCategories();
    _load('');
    _search.addListener(() => _load(_search.text.trim()));
  }

  @override
  void dispose() {
    _search.dispose();
    _productScroll.dispose();
    _categoryScroll.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    final res = await widget.api.getPosProductCategories();
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is List) {
      setState(() {
        _categories = (res['data'] as List)
            .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
            .toList();
        _loadingCategories = false;
      });
    } else {
      setState(() => _loadingCategories = false);
    }
  }

  void _selectCategory(String? id) {
    if (_categoryId == id) return;
    setState(() => _categoryId = id);
    _load(_search.text.trim());
  }

  Future<void> _load(String q) async {
    setState(() => _loading = true);
    final res = await widget.api.getPosProducts(
      search: q.isEmpty ? null : q,
      categoryId: _categoryId,
      isDirectSale: widget.sellMode ? true : null,
      pageSize: 100,
    );
    final products = <PosProduct>[];
    if (res['isSuccess'] == true && res['data'] is Map) {
      final raw = (res['data'] as Map)['items'] as List? ?? [];
      products.addAll(
          raw.map((e) => PosProduct.fromJson(e as Map<String, dynamic>)));
    }
    final items = await _expandProductSuggestions(
      widget.api,
      products,
      sellMode: widget.sellMode,
    );
    if (mounted) {
      setState(() {
        _loading = false;
        _items = items;
      });
    }
  }

  List<Widget> _categoryButtons({bool horizontal = false}) {
    final widgets = <Widget>[
      _categoryButton('Tất cả', null, depth: 0, horizontal: horizontal),
    ];
    for (final node in buildPosCategoryTree(_categories)) {
      widgets.addAll(_categoryNodeButtons(node, horizontal: horizontal));
    }
    return widgets;
  }

  List<Widget> _categoryNodeButtons(PosCategoryNode node, {bool horizontal = false}) {
    final widgets = <Widget>[
      _categoryButton(node.item.name, node.item.id, depth: node.depth, horizontal: horizontal),
    ];
    for (final child in node.children) {
      widgets.addAll(_categoryNodeButtons(child, horizontal: horizontal));
    }
    return widgets;
  }

  Widget _categoryButton(String label, String? id, {required int depth, bool horizontal = false}) {
    final selected = _categoryId == id;
    if (horizontal) {
      return Padding(
        padding: EdgeInsets.only(right: 6, left: depth > 0 ? 2 : 0),
        child: Material(
          color: selected ? _blue.withOpacity(0.1) : SboxColors.slate100,
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => _selectCategory(id),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: selected ? _blue : SboxColors.slate300,
                ),
              ),
              child: Text(
                tr(label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? _blue : PosTheme.textPrimary,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(4 + depth * 6.0, 2, 4, 2),
      child: Material(
        color: selected ? _blue.withOpacity(0.1) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => _selectCategory(id),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: selected ? _blue : SboxColors.slate200,
              ),
            ),
            child: Text(
              tr(label),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: selected ? _blue : PosTheme.textPrimary,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      expand: false,
      builder: (_, __) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr(_draftQty.isEmpty
                          ? 'Chọn hàng hóa'
                          : 'Đã chọn ${_draftQty.length}'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_draftQty.isNotEmpty)
                    TextButton(
                      onPressed: _confirm,
                      child: Text(tr('Thêm ${_draftQty.length}')),
                    ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final searchField = TextField(
                    controller: _search,
                    onTap: posShowSoftKeyboardOnFieldTap,
                    decoration: InputDecoration(
                      hintText: tr('Tìm mã, tên hàng hóa…'),
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: PosBarcodeScanIcon(
                        controller: _search,
                        iconSize: 20,
                        onScanned: (code) {
                          // ignore: discarded_futures
                          _load(code);
                        },
                      ),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                      isDense: true,
                      filled: true,
                      fillColor: SboxColors.slate50,
                    ),
                  );
                  final categoryStrip = SizedBox(
                    height: 44,
                    child: _loadingCategories
                        ? const Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : Scrollbar(
                            controller: _categoryScroll,
                            thumbVisibility: true,
                            child: ListView(
                              controller: _categoryScroll,
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              children: _categoryButtons(horizontal: true),
                            ),
                          ),
                  );
                  if (constraints.maxWidth >= 420) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(flex: 3, child: searchField),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: categoryStrip),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      searchField,
                      const SizedBox(height: 8),
                      categoryStrip,
                    ],
                  );
                },
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                      ? Center(
                          child: Text(tr('Không có hàng hóa'),
                            style: TextStyle(
                              fontSize: 13,
                              color: SboxColors.slate600,
                            ),
                          ),
                        )
                      : Scrollbar(
                          controller: _productScroll,
                          thumbVisibility: true,
                          child: ListView.separated(
                            controller: _productScroll,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            itemCount: _items.length,
                            separatorBuilder: (_, __) => Divider(
                              height: 1,
                              color: SboxColors.slate200,
                            ),
                            itemBuilder: (_, i) {
                              final s = _items[i];
                              final k = _key(s);
                              final selected = _draftQty.containsKey(k);
                              return _SuggestionTile(
                                suggestion: s,
                                moneyFmt: _moneyFmt,
                                sellMode: widget.sellMode,
                                compact: true,
                                selected: selected,
                                qty: _draftQty[k],
                                onQtyChanged: (v) => _setQty(s, v),
                                onTap: () => _toggle(s),
                              );
                            },
                          ),
                        ),
            ),
            if (_draftQty.isNotEmpty)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      onPressed: _confirm,
                      style: FilledButton.styleFrom(
                        backgroundColor: _blue,
                      ),
                      child: Text(
                        tr('Thêm ${_draftQty.length} sản phẩm vào phiếu'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}
