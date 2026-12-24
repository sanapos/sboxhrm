import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import '../../providers/auth_provider.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/customer_display_media.dart';
import '../../utils/customer_display_promos.dart';
import 'pos_category_chip_bar.dart';
import 'pos_theme.dart';

String _price(double v) => '${NumberFormat('#,##0', 'vi_VN').format(v)} đ';

/// Ảnh sản phẩm đúng như màn khách tải (link công khai).
Widget _productPhoto(ApiService api, PosProduct p, {double iconSize = 26}) {
  final url = resolveCustomerDisplayMediaUrl(api, p.imageUrl);
  Widget empty(IconData icon) => ColoredBox(
        color: SboxColors.slate100,
        child: Center(child: Icon(icon, size: iconSize, color: SboxColors.slate400)),
      );
  if (url.isEmpty) return empty(Icons.image_not_supported_outlined);
  return CachedNetworkImage(
    imageUrl: url,
    fit: BoxFit.cover,
    memCacheWidth: 280,
    placeholder: (_, __) => const ColoredBox(color: SboxColors.slate100),
    errorWidget: (_, __, ___) => empty(Icons.broken_image_outlined),
  );
}

/// Thiết lập màn hình phụ: chọn những sản phẩm được chiếu ảnh cho khách.
/// Chưa chọn món nào = chiếu chung các món đầu thực đơn.
class PosDisplayProductsField extends StatefulWidget {
  const PosDisplayProductsField({
    super.key,
    required this.ids,
    required this.enabled,
    required this.onChanged,
  });

  final List<String> ids;
  final bool enabled;
  final Future<void> Function(List<String> ids) onChanged;

  @override
  State<PosDisplayProductsField> createState() => _PosDisplayProductsFieldState();
}

class _PosDisplayProductsFieldState extends State<PosDisplayProductsField> {
  final _api = ApiService();
  final _known = <String, PosProduct>{};
  bool _loading = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolve());
  }

  @override
  void didUpdateWidget(covariant PosDisplayProductsField old) {
    super.didUpdateWidget(old);
    if (widget.ids.any((id) => !_known.containsKey(id) && !old.ids.contains(id))) unawaited(_resolve());
  }

  Future<void> _resolve() async {
    final need = [for (final id in widget.ids) if (!_known.containsKey(id)) id];
    if (need.isEmpty) return;
    final gen = ++_gen;
    setState(() => _loading = true);
    final storeId = Provider.of<AuthProvider>(context, listen: false).user?.storeId;
    var found = const <PosProduct>[];
    try {
      found = await loadCustomerDisplayProducts(_api, need, storeId: storeId);
    } catch (_) {}
    if (!mounted || gen != _gen) return;
    setState(() {
      for (final p in found) {
        _known[p.id.toLowerCase()] = p;
      }
      _loading = false;
    });
  }

  Future<void> _pick() async {
    final picked = await showPosDisplayProductPicker(context, api: _api, selectedIds: widget.ids, known: _known);
    if (picked == null || !mounted) return;
    for (final p in picked.products) {
      _known[p.id.toLowerCase()] = p;
    }
    await widget.onChanged(picked.ids);
  }

  @override
  Widget build(BuildContext context) {
    final ids = widget.ids;
    final shown = [for (final id in ids) if (_known[id] case final p?) p];
    final missing = [for (final id in ids) if (!_known.containsKey(id)) id];
    final on = widget.enabled;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr('Sản phẩm được chiếu'),
            style: const TextStyle(fontWeight: FontWeight.w700, color: SboxColors.slate800)),
        const SizedBox(height: 2),
        Text(
          ids.isEmpty
              ? tr('Đang chiếu chung các món đầu thực đơn. Chọn sản phẩm để chỉ chiếu những món bạn muốn')
              : tr('Chỉ chiếu ${ids.length} sản phẩm đã chọn, theo thứ tự chọn'),
          style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: on ? _pick : null,
            icon: Icon(ids.isEmpty ? Icons.add : Icons.edit_outlined, size: 18),
            label: Text(ids.isEmpty ? tr('Chọn sản phẩm') : tr('Thêm / bớt sản phẩm')),
          ),
          if (ids.isNotEmpty)
            OutlinedButton.icon(
              onPressed: on ? () => widget.onChanged(const []) : null,
              icon: const Icon(Icons.restart_alt, size: 18),
              label: Text(tr('Chiếu chung như cũ')),
            ),
        ]),
        if (_loading)
          const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator(minHeight: 2))
        else if (missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              const Icon(Icons.info_outline, size: 18, color: SboxColors.slate500),
              const SizedBox(width: 6),
              Expanded(
                child: Text(tr('${missing.length} sản phẩm đã chọn không còn bán hoặc chưa có ảnh nên không chiếu'),
                    style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
              ),
              TextButton(
                onPressed: on
                    ? () => widget.onChanged([for (final id in ids) if (_known.containsKey(id)) id])
                    : null,
                child: Text(tr('Bỏ khỏi danh sách')),
              ),
            ]),
          ),
        if (shown.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 132,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: shown.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => _card(shown[i], i + 1, on),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _card(PosProduct p, int order, bool on) => SizedBox(
        width: 120,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              ClipRRect(borderRadius: BorderRadius.circular(10), child: _productPhoto(_api, p)),
              Positioned(top: 4, left: 4, child: _OrderBadge(order)),
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  tooltip: tr('Bỏ'),
                  onPressed: on
                      ? () => widget.onChanged([
                            for (final id in widget.ids)
                              if (id != p.id.toLowerCase()) id
                          ])
                      : null,
                  icon: const DecoratedBox(
                    decoration: BoxDecoration(color: SboxColors.textSecondary, shape: BoxShape.circle),
                    child: Padding(
                      padding: EdgeInsets.all(3),
                      child: Icon(Icons.close, size: 16, color: Colors.white),
                    ),
                  ),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 4),
          Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
        ]),
      );
}

class _OrderBadge extends StatelessWidget {
  const _OrderBadge(this.order);

  final int order;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: PosTheme.kiotBlue, borderRadius: BorderRadius.circular(12)),
        child: Text('$order',
            style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
      );
}

/// Kết quả hộp chọn: mã theo thứ tự chọn, và thông tin các món vừa thấy (khỏi tải lại).
class PosDisplayProductPick {
  const PosDisplayProductPick(this.ids, this.products);

  final List<String> ids;
  final List<PosProduct> products;
}

Future<PosDisplayProductPick?> showPosDisplayProductPicker(
  BuildContext context, {
  required ApiService api,
  required List<String> selectedIds,
  Map<String, PosProduct> known = const {},
}) {
  final size = MediaQuery.sizeOf(context);
  final body = PosDisplayProductPicker(api: api, selectedIds: selectedIds, known: known);
  return showDialog<PosDisplayProductPick>(
    context: context,
    builder: (_) => size.width < 700
        ? Dialog.fullscreen(child: SafeArea(child: body))
        : Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(width: 920, height: size.height, child: body),
          ),
  );
}

/// Lưới món theo thực đơn: tìm, lọc nhóm, chạm để chọn / bỏ. Món chưa có ảnh không chọn được.
class PosDisplayProductPicker extends StatefulWidget {
  const PosDisplayProductPicker({
    super.key,
    required this.api,
    required this.selectedIds,
    this.known = const {},
  });

  final ApiService api;
  final List<String> selectedIds;
  final Map<String, PosProduct> known;

  @override
  State<PosDisplayProductPicker> createState() => _PosDisplayProductPickerState();
}

class _PosDisplayProductPickerState extends State<PosDisplayProductPicker> {
  static const _pageSize = 60;

  late final List<String> _selected = [...widget.selectedIds];
  late final _known = {...widget.known};
  final _searchCtrl = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  List<PosCatalogItem> _categories = const [];
  String? _categoryId;
  final _items = <PosProduct>[];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  String? _error;
  int _gen = 0;

  bool get _full => _selected.length >= customerDisplayMaxProducts;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 600) unawaited(_loadMore());
    });
    unawaited(_loadCategories());
    unawaited(_reload());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    final res = await widget.api.getPosProductCategories();
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() {
      _categories = [
        for (final e in res['data'] as List)
          if (e is Map) PosCatalogItem.fromJson(Map<String, dynamic>.from(e)),
      ];
    });
  }

  Future<void> _reload() {
    _gen++;
    _items.clear();
    _page = 0;
    _hasMore = true;
    _loading = false;
    return _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore || !mounted) return;
    final gen = _gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    final q = _searchCtrl.text.trim();
    final res = await widget.api.getPosProducts(
      search: q.isEmpty ? null : q,
      categoryId: _categoryId,
      isDirectSale: true,
      page: _page + 1,
      pageSize: _pageSize,
    );
    if (!mounted || gen != _gen) return;
    final data = res['data'];
    final raw = data is Map ? (data['items'] ?? data['Items']) : null;
    setState(() {
      _loading = false;
      if (res['isSuccess'] != true || raw is! List) {
        _hasMore = false;
        _error = res['message']?.toString() ?? tr('Không tải được danh sách sản phẩm');
        return;
      }
      _page++;
      _hasMore = raw.length >= _pageSize;
      for (final e in raw) {
        if (e is! Map) continue;
        final p = PosProduct.fromJson(Map<String, dynamic>.from(e));
        _items.add(p);
        if (customerDisplayCanShow(p)) _known[p.id.toLowerCase()] = p;
      }
    });
    // Trang đầu chưa đầy khung thì không cuộn được — tải tiếp luôn.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent <= 0) unawaited(_loadMore());
    });
  }

  void _toggle(PosProduct p) {
    final id = p.id.toLowerCase();
    setState(() {
      if (!_selected.remove(id) && !_full) _selected.add(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 8, 6),
          child: Row(children: [
            Expanded(
              child: Text(tr('Chọn sản phẩm chiếu lên màn hình phụ'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              tooltip: tr('Đóng'),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              isDense: true,
              hintText: tr('Theo mã, tên hàng'),
              prefixIcon: const Icon(Icons.search, size: 20),
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 400), () => unawaited(_reload()));
            },
          ),
        ),
        if (_categories.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: PosCategoryChipBar(
              categories: _categories,
              value: _categoryId,
              onChanged: (v) {
                setState(() => _categoryId = v);
                unawaited(_reload());
              },
            ),
          ),
        const Divider(height: 1, color: SboxColors.border),
        Expanded(child: _grid()),
        const Divider(height: 1, color: SboxColors.border),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          child: Row(children: [
            Expanded(
              child: Text(
                _full
                    ? tr('Đã chọn đủ $customerDisplayMaxProducts sản phẩm')
                    : tr('Đã chọn ${_selected.length}/$customerDisplayMaxProducts'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (_selected.isNotEmpty)
              TextButton(onPressed: () => setState(_selected.clear), child: Text(tr('Bỏ chọn hết'))),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                PosDisplayProductPick([
                  ..._selected
                ], [
                  for (final id in _selected)
                    if (_known[id] case final p?) p,
                ]),
              ),
              child: Text(tr('Xong')),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _grid() {
    if (_items.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_error ?? tr('Không có hàng phù hợp'), style: const TextStyle(color: SboxColors.slate600)),
          if (_error != null)
            TextButton(onPressed: () => unawaited(_reload()), child: Text(tr('Thử lại'))),
        ]),
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 160,
        mainAxisExtent: 166,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: _items.length + (_hasMore ? 1 : 0),
      itemBuilder: (_, i) =>
          i < _items.length ? _tile(_items[i]) : const Center(child: CircularProgressIndicator()),
    );
  }

  Widget _tile(PosProduct p) {
    final at = _selected.indexOf(p.id.toLowerCase());
    final on = at >= 0;
    final ok = customerDisplayCanShow(p);
    return Opacity(
      opacity: on || (ok && !_full) ? 1 : 0.45,
      child: Material(
        color: on ? SboxColors.brand50 : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: on ? PosTheme.kiotBlue : SboxColors.border, width: on ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: on || (ok && !_full) ? () => _toggle(p) : null,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: Stack(fit: StackFit.expand, children: [
                _productPhoto(widget.api, p),
                if (on) Positioned(top: 6, left: 6, child: _OrderBadge(at + 1)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                Text(ok ? _price(p.basePrice) : tr('Chưa có ảnh'),
                    maxLines: 1, style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
