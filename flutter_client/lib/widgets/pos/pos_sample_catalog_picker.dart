import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../services/api_service.dart';
import '../../models/pos_product.dart';
import 'pos_quick_add_barcode_sheet.dart';
import 'pos_theme.dart';

import '../../theme/sbox_tokens.dart';
/// Duyệt catalog mẫu (món / đồ uống / hàng đóng gói) → thêm nhanh về cửa hàng.
Future<PosProduct?> showPosSampleCatalogPicker(
  BuildContext context,
  ApiService api, {
  String? initialKind,
  List<PosCatalogItem>? categories,
}) {
  return showModalBottomSheet<PosProduct>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _SampleCatalogPicker(
      api: api,
      initialKind: initialKind,
      categories: categories ?? const [],
    ),
  );
}

class _SampleCatalogPicker extends StatefulWidget {
  const _SampleCatalogPicker({
    required this.api,
    this.initialKind,
    required this.categories,
  });
  final ApiService api;
  final String? initialKind;
  final List<PosCatalogItem> categories;

  @override
  State<_SampleCatalogPicker> createState() => _SampleCatalogPickerState();
}

class _SampleCatalogPickerState extends State<_SampleCatalogPicker>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _searchCtrl = TextEditingController();
  final _money = NumberFormat('#,##0', 'vi_VN');
  bool _loading = true;
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _categories = [];
  String? _categoryFilter;
  // Cache future ảnh theo id mẫu — tránh tải lại/giải mã lại mỗi lần rebuild
  final Map<String, Future<Uint8List?>> _imageFutures = {};

  Future<Uint8List?> _imageBytes(String id) => _imageFutures.putIfAbsent(
        id,
        () => widget.api.getPosSampleCatalogImageBytes(id).then(
              (b) => b == null ? null : Uint8List.fromList(b),
            ),
      );

  static const _kinds = [
    (null, 'Tất cả'),
    ('Food', 'Món ăn'),
    ('Drink', 'Đồ uống'),
    ('Packaged', 'Có mã vạch'),
  ];

  @override
  void initState() {
    super.initState();
    var idx = 0;
    if (widget.initialKind != null) {
      idx = _kinds.indexWhere((k) => k.$1 == widget.initialKind);
      if (idx < 0) idx = 0;
    }
    _tabs = TabController(length: _kinds.length, vsync: this, initialIndex: idx);
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) _load();
    });
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final kind = _kinds[_tabs.index].$1;
    final res = await widget.api.getPosSampleCatalog(
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      kind: kind,
      category: _categoryFilter,
      pageSize: 100,
    );
    if (!mounted) return;
    final data = res['data'];
    final list = data is Map ? data['items'] : null;
    _items = list is List
        ? list
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : [];
    final cats = data is Map ? data['categories'] : null;
    if (cats is List) {
      _categories = cats
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    setState(() => _loading = false);
  }

  Future<void> _pick(Map<String, dynamic> sample) async {
    final hint = PosBarcodeHint.fromSample(sample);
    final created = await showPosQuickAddByBarcode(
      context,
      widget.api,
      hint,
      categories: widget.categories,
    );
    if (created != null && mounted) {
      Navigator.pop(context, created);
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height * 0.88;
    return SizedBox(
      height: h,
      child: Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: PosTheme.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Thêm từ menu / catalog mẫu'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              tr('Danh sách đã lọc theo ngành cửa hàng. Chọn món mẫu — xác nhận loại hàng, ĐVT, thuế. Ảnh dùng chung.'),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
            ),
          ),
          TabBar(
            controller: _tabs,
            isScrollable: true,
            labelColor: PosTheme.kiotBlue,
            tabs: [for (final k in _kinds) Tab(text: tr(k.$2))],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: tr('Tìm tên / mã vạch…'),
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: _load,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onSubmitted: (_) => _load(),
            ),
          ),
          if (_categories.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(tr('Tất cả nhóm')),
                      selected: _categoryFilter == null,
                      onSelected: (_) {
                        setState(() => _categoryFilter = null);
                        _load();
                      },
                    ),
                  ),
                  for (final c in _categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilterChip(
                        label: Text('${c['name']}'),
                        selected: _categoryFilter == '${c['name']}',
                        onSelected: (_) {
                          final name = '${c['name']}';
                          setState(() => _categoryFilter =
                              _categoryFilter == name ? null : name);
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? Center(child: Text(tr('Không có mẫu phù hợp')))
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 180,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.78,
                        ),
                        itemCount: _items.length,
                        itemBuilder: (_, i) => _tile(_items[i]),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> s) {
    final id = s['id']?.toString() ?? '';
    final name = s['name']?.toString() ?? '';
    final unit = s['unitName']?.toString() ?? '';
    final price = s['defaultPrice'];
    final priceText = price is num ? _money.format(price) : '—';
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _pick(s),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: PosTheme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(10)),
                  child: ColoredBox(
                    color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF5F7FA)),
                    child: id.isEmpty
                        ? const Icon(Icons.restaurant_menu_outlined)
                        : FutureBuilder<Uint8List?>(
                            future: _imageBytes(id),
                            builder: (_, snap) {
                              if (snap.connectionState ==
                                  ConnectionState.waiting) {
                                return const Center(
                                  child: SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                );
                              }
                              if (snap.hasData &&
                                  snap.data != null &&
                                  snap.data!.isNotEmpty) {
                                return Image.memory(
                                  snap.data!,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, __, ___) => Icon(
                                    (s['kind']?.toString() == 'Drink')
                                        ? Icons.local_cafe_outlined
                                        : (s['kind']?.toString() == 'Food')
                                            ? Icons.restaurant_outlined
                                            : Icons.inventory_2_outlined,
                                    color: SboxColors.slate500,
                                  ),
                                );
                              }
                              final url = s['imageUrl']?.toString().trim();
                              if (url != null && url.isNotEmpty) {
                                final full = widget.api.getFileUrl(url);
                                if (full.isNotEmpty) {
                                  return Image.network(
                                    full,
                                    fit: BoxFit.cover,
                                    headers: widget.api.imageHeadersFor(full),
                                    errorBuilder: (_, __, ___) => Icon(
                                      Icons.image_not_supported_outlined,
                                      color: SboxColors.slate500,
                                    ),
                                  );
                                }
                              }
                              return Icon(
                                (s['kind']?.toString() == 'Drink')
                                    ? Icons.local_cafe_outlined
                                    : (s['kind']?.toString() == 'Food')
                                        ? Icons.restaurant_outlined
                                        : Icons.inventory_2_outlined,
                                color: SboxColors.slate500,
                              );
                            },
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if ((s['productType'] ?? '').toString().isNotEmpty)
                          posProductTypeLabel(posProductTypeFromString(
                              s['productType']?.toString())),
                        if ((s['categoryName'] ?? '').toString().isNotEmpty)
                          s['categoryName'],
                        priceText,
                        if (unit.isNotEmpty) unit,
                        if ((s['brandName'] ?? '').toString().isNotEmpty)
                          s['brandName'],
                      ].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
                      style: const TextStyle(
                        fontSize: 11,
                        color: PosTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
