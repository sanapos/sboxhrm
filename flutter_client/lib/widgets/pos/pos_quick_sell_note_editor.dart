import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import '../../models/pos_quick_sell_note.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/paged_load_utils.dart';
import '../../utils/pos_category_tree.dart';
import '../../utils/pos_qty_rules.dart';
import '../notification_overlay.dart';
import 'pos_form_keyboard.dart';
import 'pos_h_scroll_chip_row.dart';
import 'pos_product_image.dart';
import 'pos_sell_category_rail.dart';
import 'pos_theme.dart';
import 'pos_touch_ui.dart';

/// Cuộn danh sách món bằng ngón tay: một cái vẩy đi khoảng một màn rồi dừng. Quán tính mặc định cho tới 8000 px/giây,
/// vẩy mạnh là trôi qua nhiều màn, mất chỗ đang tìm.
class PosSteadyScrollPhysics extends ClampingScrollPhysics {
  const PosSteadyScrollPhysics({super.parent});

  @override
  PosSteadyScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      PosSteadyScrollPhysics(parent: buildParent(ancestor));

  @override
  double get maxFlingVelocity => 1600;

  /// Vẩy liên tiếp không cộng dồn tốc độ.
  @override
  double carriedMomentum(double existingVelocity) => 0;
}

/// Soạn một mục sổ tay: tên, ghi chú, danh sách món + số phần.
///
/// Màn rộng: bên trái là món theo nhóm, bên phải là mục đang soạn — chạm món nào vào ngay món đó. Điện thoại: hai phần
/// nằm trên hai trang của cùng một bảng, chọn xong nhiều món mới quay lại.
class PosQuickSellNoteEditor extends StatefulWidget {
  const PosQuickSellNoteEditor({
    super.key,
    required this.api,
    required this.note,
    required this.title,
    this.unsaved = false,
  });

  final ApiService api;
  final PosQuickSellNote note;
  final String title;

  /// [note] đang có nội dung chưa lưu (lưu giỏ thành sổ, hoặc lần lưu trước bị lỗi) — đóng bảng phải hỏi.
  final bool unsaved;

  /// Máy chủ từ chối cả mục khi quá số món / số lượng này.
  static const int maxItems = 100;
  static const double maxQty = 9999;

  /// Bảng rộng từ mức này trở lên thì chia đôi.
  static const double splitWidth = 720;

  static Future<PosQuickSellNote?> show(
    BuildContext context, {
    required ApiService api,
    required PosQuickSellNote note,
    required String title,
    bool unsaved = false,
  }) {
    return showDialog<PosQuickSellNote>(
      context: context,
      barrierDismissible: false,
      useSafeArea: false,
      builder: (_) => PosQuickSellNoteEditor(api: api, note: note, title: title, unsaved: unsaved),
    );
  }

  @override
  State<PosQuickSellNoteEditor> createState() => _PosQuickSellNoteEditorState();
}

class _PosQuickSellNoteEditorState extends State<PosQuickSellNoteEditor> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _descCtrl;
  final _nameFocus = FocusNode();
  final _formScroll = ScrollController();

  /// Xoay máy đổi bố cục vẫn giữ nhóm, từ khóa và chỗ đang cuộn.
  final _browserKey = GlobalKey();
  late List<PosQuickSellNoteItem> _items;
  String? _nameError;
  late bool _dirty = widget.unsaved;

  /// Điện thoại: đang ở trang chọn món.
  bool _browsing = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.note.name);
    _descCtrl = TextEditingController(text: widget.note.description ?? '');
    _items = List.of(widget.note.items);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _nameFocus.dispose();
    _formScroll.dispose();
    super.dispose();
  }

  /// Dòng của món ở loại / đơn vị mặc định; khác loại / đơn vị (lưu từ giỏ) là dòng riêng.
  int _plainIndex(String productId) => _items
      .indexWhere((e) => e.productId == productId && e.variantId == null && e.unitId == null);

  double _pickedQty(String productId) {
    final i = _plainIndex(productId);
    return i < 0 ? 0 : _items[i].qty;
  }

  void _addProduct(PosProduct p) {
    final i = _plainIndex(p.id);
    if (i >= 0) {
      _changeQty(i, 1);
      return;
    }
    if (_items.length >= PosQuickSellNoteEditor.maxItems) {
      NotificationOverlayManager().showWarning(
        title: tr('Chưa thêm được'),
        message: tr('Một mục sổ tay tối đa 100 món'),
      );
      return;
    }
    setState(() {
      _dirty = true;
      _items = [
        ..._items,
        PosQuickSellNoteItem(productId: p.id, productName: p.name, price: p.basePrice),
      ];
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_formScroll.hasClients) return;
      _formScroll.jumpTo(_formScroll.position.maxScrollExtent);
    });
  }

  /// Nút «−» trên ô món: còn 1 phần thì bỏ hẳn món.
  void _removeOne(PosProduct p) {
    final i = _plainIndex(p.id);
    if (i < 0) return;
    if (_stepQty(_items[i].qty, -1) == null) {
      _removeAt(i);
    } else {
      _changeQty(i, -1);
    }
  }

  void _removeAt(int i) => setState(() {
        _dirty = true;
        _items = [..._items]..removeAt(i);
      });

  void _changeQty(int index, double delta) {
    final cur = _items[index];
    final next = _stepQty(cur.qty, delta);
    if (next == null) return;
    setState(() {
      _dirty = true;
      _items = [..._items]..[index] = cur.copyWith(qty: next);
    });
  }

  /// Số lẻ (0,5 kg lưu từ giỏ): «+» lên số nguyên kế tiếp, «−» xuống số nguyên liền dưới — trước đây 0,5 «+» ra 1,5
  /// và không bớt được. null = không đổi được (đã ở mức thấp nhất / cao nhất).
  static double? _stepQty(double qty, double delta) {
    final whole = (qty - qty.roundToDouble()).abs() < 0.0001;
    if (delta > 0) {
      final next = whole ? qty.roundToDouble() + 1 : qty.floorToDouble() + 1;
      return next <= PosQuickSellNoteEditor.maxQty ? next : null;
    }
    final next = whole ? qty.roundToDouble() - 1 : qty.floorToDouble();
    return next >= 1 ? next : null;
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() {
        _browsing = false;
        _nameError = tr('Nhập tên cho mục này');
      });
      _nameFocus.requestFocus();
      return;
    }
    final desc = _descCtrl.text.trim();
    Navigator.pop(
      context,
      widget.note.copyWith(
        name: name,
        description: desc.isEmpty ? null : desc,
        clearDescription: desc.isEmpty,
        items: _items,
      ),
    );
  }

  void _setBrowsing(bool on) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _browsing = on);
  }

  /// Nút X / phím Back: chọn cả chục món rồi lỡ tay đóng thì phải hỏi.
  Future<void> _close(bool split) async {
    if (_browsing && !split) {
      _setBrowsing(false);
      return;
    }
    if (_dirty) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Bỏ thay đổi?')),
          content: Text(tr('Các món vừa chọn trong mục này chưa được lưu.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Ở lại'))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SboxColors.dangerText),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Bỏ thay đổi')),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) return;
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final split = width >= PosQuickSellNoteEditor.splitWidth;
    final browser = _ProductBrowser(
      key: _browserKey,
      api: widget.api,
      useRail: split,
      qtyOf: _pickedQty,
      onAdd: _addProduct,
      onRemove: _removeOne,
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close(split));
      },
      child: wrapPosFormDialog(
        context,
        Dialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          clipBehavior: Clip.antiAlias,
          insetPadding: split ? const EdgeInsets.all(12) : EdgeInsets.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(split ? 14 : 0)),
          child: SafeArea(
            child: SizedBox(
              width: split ? 1180 : width,
              height: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(split),
                  const Divider(height: 1, color: PosTheme.border),
                  Expanded(
                    child: split
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: browser),
                              const VerticalDivider(width: 1, color: PosTheme.border),
                              SizedBox(width: width >= 1100 ? 380 : 320, child: _form(split)),
                            ],
                          )
                        : IndexedStack(
                            index: _browsing ? 1 : 0,
                            sizing: StackFit.expand,
                            children: [_form(split), browser],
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

  /// Nút lưu nằm trên đầu: bàn phím ảo bật lên vẫn còn trong tầm nhìn.
  Widget _header(bool split) {
    final picking = _browsing && !split;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: tr(picking ? 'Quay lại' : 'Đóng'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(picking ? Icons.arrow_back : Icons.close),
            onPressed: () => _close(split),
          ),
          Expanded(
            child: Text(
              tr(picking ? 'Chọn món' : widget.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
            onPressed: picking ? () => _setBrowsing(false) : _save,
            child: Text(picking
                ? (_items.isEmpty ? tr('Xong') : '${tr('Xong')} (${_items.length})')
                : tr('Lưu')),
          ),
        ],
      ),
    );
  }

  Widget _form(bool split) {
    return CustomScrollView(
      controller: _formScroll,
      physics: const PosSteadyScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _nameCtrl,
                  focusNode: _nameFocus,
                  // Màn cảm ứng: mở bảng là chọn món ngay, bàn phím ảo không bật lên che mất nửa bảng.
                  autofocus: split && !posIsTouchUi(),
                  maxLength: 200,
                  textCapitalization: TextCapitalization.sentences,
                  onTap: posShowSoftKeyboardOnFieldTap,
                  decoration: InputDecoration(
                    labelText: tr('Tên mục'),
                    hintText: tr('vd: Mâm 4 người'),
                    errorText: _nameError,
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) {
                    _dirty = true;
                    if (_nameError != null) setState(() => _nameError = null);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _descCtrl,
                  maxLength: 500,
                  textCapitalization: TextCapitalization.sentences,
                  onTap: posShowSoftKeyboardOnFieldTap,
                  onChanged: (_) => _dirty = true,
                  decoration: InputDecoration(
                    labelText: tr('Ghi chú (không bắt buộc)'),
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  tr('Món trong mục (${_items.length})'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
                if (!split) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                    onPressed: () => _setBrowsing(true),
                    icon: const Icon(Icons.add, size: 20),
                    label: Text(tr('Thêm món')),
                  ),
                ],
                if (_items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      tr(split
                          ? 'Chưa có món nào — chạm món ở bên trái để thêm.'
                          : 'Chưa có món nào — bấm «Thêm món».'),
                      style: TextStyle(fontSize: 13, color: SboxColors.slate600),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 4, 0, 16),
          sliver: SliverList.separated(
            itemCount: _items.length,
            separatorBuilder: (_, __) => const Divider(height: 1, color: PosTheme.border),
            itemBuilder: (_, i) => _itemRow(i),
          ),
        ),
      ],
    );
  }

  Widget _itemRow(int i) {
    final item = _items[i];
    const touch = BoxConstraints(minWidth: 44, minHeight: 48);
    return Row(
      children: [
        Expanded(
          child: Text(
            item.displayName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14),
          ),
        ),
        IconButton(
          tooltip: tr('Bớt'),
          constraints: touch,
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.remove_circle_outline, size: 24),
          onPressed: _stepQty(item.qty, -1) == null ? null : () => _changeQty(i, -1),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 28),
          child: Text(
            PosQtyRules.format(item.qty),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          tooltip: tr('Thêm'),
          constraints: touch,
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.add_circle_outline, size: 24),
          onPressed: _stepQty(item.qty, 1) == null ? null : () => _changeQty(i, 1),
        ),
        IconButton(
          tooltip: tr('Bỏ món'),
          constraints: touch,
          padding: EdgeInsets.zero,
          icon: Icon(Icons.delete_outline, size: 22, color: SboxColors.dangerText),
          onPressed: () => _removeAt(i),
        ),
      ],
    );
  }
}

/// Món đã tải của một cặp nhóm + từ khóa.
class _ProductPage {
  final items = <PosProduct>[];
  final ids = <String>{};
  int nextPage = 1;
  bool hasMore = true;
  bool loading = false;
  String? error;
  double offset = 0;
}

/// Món đang bán theo nhóm + ô tìm. Tải từng trang theo nhóm từ máy chủ (trước đây mỗi lần mở tải cả danh mục).
class _ProductBrowser extends StatefulWidget {
  const _ProductBrowser({
    super.key,
    required this.api,
    required this.useRail,
    required this.qtyOf,
    required this.onAdd,
    required this.onRemove,
  });

  final ApiService api;

  /// Nhóm hàng là cột dọc bên trái (màn rộng) hay hàng chip ngang (điện thoại).
  final bool useRail;
  final double Function(String productId) qtyOf;
  final ValueChanged<PosProduct> onAdd;
  final ValueChanged<PosProduct> onRemove;

  @override
  State<_ProductBrowser> createState() => _ProductBrowserState();
}

class _ProductBrowserState extends State<_ProductBrowser> {
  static const _pageSize = 100;

  final _money = NumberFormat('#,###', 'vi_VN');
  final _searchCtrl = TextEditingController();
  final _scroll = ScrollController();
  final _pages = <String, _ProductPage>{};
  Timer? _debounce;
  List<PosCatalogItem> _categories = const [];
  bool _loadingCategories = true;
  String? _categoryId;
  String _query = '';

  String get _key => '${_categoryId ?? ''}|$_query';
  _ProductPage get _page => _pages.putIfAbsent(_key, _ProductPage.new);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_loadCategories());
    unawaited(_loadMore());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final pos = _scroll.position;
    _page.offset = pos.pixels;
    if (_page.error == null && pos.pixels > pos.maxScrollExtent - 600) unawaited(_loadMore());
  }

  Future<void> _loadCategories() async {
    final res = await widget.api.getPosProductCategories();
    if (!mounted) return;
    final data = res['data'];
    setState(() {
      _loadingCategories = false;
      if (res['isSuccess'] == true && data is List) {
        _categories = data
            .whereType<Map>()
            .map((e) => PosCatalogItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    });
  }

  Future<void> _loadMore() async {
    final page = _page;
    if (page.loading || !page.hasMore) return;
    final category = _categoryId;
    final query = _query;
    page
      ..loading = true
      ..error = null;
    if (mounted) setState(() {});
    // Cả trang bị lọc hết (topping, nguyên liệu) thì lấy tiếp trang sau, không để danh sách trống giả.
    var added = 0;
    while (added == 0 && page.hasMore) {
      final res = await widget.api.getPosSellProducts(
        search: query.isEmpty ? null : query,
        categoryId: category,
        page: page.nextPage,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        page.error = (res['message'] ?? 'Không tải được danh sách món').toString();
        break;
      }
      final maps = mapsFromPagedApiData(res['data']);
      final total = totalCountFromPagedApiData(res['data']);
      page.hasMore = maps.length >= _pageSize && (total <= 0 || page.nextPage * _pageSize < total);
      page.nextPage++;
      for (final p in maps.map(PosProduct.fromJson)) {
        if (!p.isActive || !p.isDirectSale || p.isTopping || !page.ids.add(p.id)) continue;
        page.items.add(p);
        added++;
      }
    }
    page.loading = false;
    setState(() {});
  }

  void _show({required String? categoryId, required String query}) {
    if (categoryId == _categoryId && query == _query) return;
    setState(() {
      _categoryId = categoryId;
      _query = query;
    });
    final page = _page;
    if (page.items.isEmpty) unawaited(_loadMore());
    // Quay lại nhóm đã xem: đứng đúng chỗ cũ.
    final offset = page.offset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  void _onSearchChanged(String raw) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _show(categoryId: _categoryId, query: raw.trim());
    });
    setState(() {}); // hiện / ẩn nút xóa chữ
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _searchBar(),
        if (!widget.useRail && _categories.isNotEmpty) _chips(),
        Expanded(child: _grid()),
      ],
    );
    if (!widget.useRail || (!_loadingCategories && _categories.isEmpty)) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PosSellCategoryRail(
          categories: _categories,
          value: _categoryId,
          loading: _loadingCategories,
          onChanged: (id) => _show(categoryId: id, query: _query),
        ),
        Expanded(child: body),
      ],
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: TextField(
        controller: _searchCtrl,
        onChanged: _onSearchChanged,
        onTap: posShowSoftKeyboardOnFieldTap,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: tr('Tìm tên, mã hàng, mã vạch…'),
          isDense: true,
          prefixIcon: const Icon(Icons.search, size: 20, color: PosTheme.textSecondary),
          suffixIcon: _searchCtrl.text.isEmpty
              ? null
              : IconButton(
                  tooltip: tr('Xóa'),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _searchCtrl.clear();
                    _onSearchChanged('');
                  },
                ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    );
  }

  Widget _chips() {
    final nodes = <PosCategoryNode>[];
    void walk(PosCategoryNode n) {
      nodes.add(n);
      n.children.forEach(walk);
    }

    buildPosCategoryTree(_categories).forEach(walk);
    return PosHScrollChipRow(
      children: [
        _chip(tr('Tất cả'), null),
        for (final n in nodes) _chip(trLabel(n.item.name), n.item.id),
      ],
    );
  }

  Widget _chip(String label, String? id) {
    final selected = _categoryId == id;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: PosTheme.kiotBlue,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: selected ? Colors.white : PosTheme.textPrimary,
      ),
      onSelected: (_) => _show(categoryId: id, query: _query),
    );
  }

  Widget _grid() {
    final page = _page;
    if (page.items.isEmpty) {
      if (page.loading) return const Center(child: CircularProgressIndicator());
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: page.error != null
              ? _retry(page.error!)
              : Text(
                  tr(_query.isEmpty ? 'Không có hàng hóa' : 'Không tìm thấy "$_query"'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: SboxColors.slate600),
                ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final columns = (box.maxWidth / 250).floor().clamp(1, 4);
        final line = MediaQuery.textScalerOf(context).scale(13) * 1.25;
        return Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          // Thanh cuộn kéo được nuốt chạm ở mép phải ô món.
          interactive: posIsTouchUi() ? false : null,
          child: CustomScrollView(
            controller: _scroll,
            physics: const PosSteadyScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    // Tên 2 dòng + giá.
                    mainAxisExtent: (line * 3 + 20).clamp(64.0, 160.0),
                  ),
                  itemCount: page.items.length,
                  itemBuilder: (_, i) => _tile(page.items[i]),
                ),
              ),
              if (page.loading || page.error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: Center(
                      child: page.error != null
                          ? _retry(page.error!)
                          : const CircularProgressIndicator(),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _retry(String message) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(message),
              textAlign: TextAlign.center, style: TextStyle(color: SboxColors.dangerText)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _loadMore,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(tr('Thử lại')),
          ),
        ],
      );

  /// Chạm cả ô = thêm 1 phần, chạm tiếp = thêm nữa. Đã chọn thì ô đổi màu, có số phần và nút bớt.
  Widget _tile(PosProduct p) {
    final qty = widget.qtyOf(p.id);
    final picked = qty > 0;
    final radius = BorderRadius.circular(10);
    return Material(
      color: picked ? PosTheme.kiotBlueLight : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: picked ? PosTheme.kiotBlue : PosTheme.border,
          width: picked ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => widget.onAdd(p),
        child: Row(
          children: [
            const SizedBox(width: 8),
            PosProductImage(
              productId: p.id,
              imageUrl: p.imageUrl,
              idFallback: false,
              size: 44,
              borderRadius: 8,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, height: 1.25, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${_money.format(p.basePrice)}đ',
                    maxLines: 1,
                    style: const TextStyle(
                        fontSize: 12, height: 1.25, color: PosTheme.textSecondary),
                  ),
                ],
              ),
            ),
            if (picked) ...[
              IconButton(
                tooltip: tr('Bớt'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.remove_circle_outline, size: 24, color: PosTheme.kiotBlue),
                onPressed: () => widget.onRemove(p),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Text(
                  '×${PosQtyRules.format(qty)}',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700, color: PosTheme.kiotBlue),
                ),
              ),
            ] else
              const Padding(
                padding: EdgeInsets.only(left: 4, right: 10),
                child: Icon(Icons.add_circle_outline, size: 24, color: PosTheme.kiotBlue),
              ),
          ],
        ),
      ),
    );
  }
}
